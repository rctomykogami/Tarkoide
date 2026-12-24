"""Cross-mode native Windows file & folder dialogs for TARKOIDE (Python + frozen EXE).

Uses Windows' native in-process COM `IFileOpenDialog` (`ctypes`) on a dedicated STA
thread with an invisible `WS_EX_TOPMOST` layered owner window so dialogs:
- Always open visibly on top of the active TARKOIDE Edge app window (never hidden
  behind the window by Windows' foreground lock or `SW_HIDE`).
- Never flash a black console window and have zero dependency on `tkinter` or
  `powershell.exe` startup overhead.
- Work identically when running from Python source OR PyInstaller `Tarkoide.exe`.
"""

from __future__ import annotations

import ctypes
import subprocess
import sys
import threading
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

_DIALOG_LOCK = threading.Lock()

# Windows COM / Shell constants
_COINIT_APARTMENTTHREADED = 0x2
_COINIT_DISABLE_OLE1DDE = 0x4
_CLSCTX_ALL = 0x17
_HRESULT_CANCELLED = 0x800704C7
_SIGDN_FILESYSPATH = 0x80058000

_FOS_NOCHANGEDIR = 0x00000008
_FOS_PICKFOLDERS = 0x00000020
_FOS_FORCEFILESYSTEM = 0x00000040
_FOS_PATHMUSTEXIST = 0x00000800
_FOS_FILEMUSTEXIST = 0x00001000

_WS_POPUP = 0x80000000
_WS_EX_TOPMOST = 0x00000008
_WS_EX_TOOLWINDOW = 0x00000080
_WS_EX_LAYERED = 0x00080000
_LWA_ALPHA = 0x00000002
_SW_SHOW = 5
_HWND_TOPMOST = -1
_SWP_SHOWWINDOW = 0x0040
_SM_CXSCREEN = 0
_SM_CYSCREEN = 1

_CLSID_FILE_OPEN_DIALOG = "{DC1C5A9C-E88A-4dde-A5A1-60F82A20AEF7}"
_IID_IFILE_OPEN_DIALOG = "{d57c7288-d4ad-4768-be02-9d969532d960}"
_IID_ISHELL_ITEM = "{43826d1e-e718-42ee-bc55-a1e261c37bfe}"


def _format_filter_specs(filetypes: Optional[List[Tuple[str, str]]]) -> List[Tuple[str, str]]:
    """Normalize `(label, space_or_semicolon_patterns)` tuples for Windows COM dialogs."""
    raw = filetypes or [("Todos los archivos (*.*)", "*.*")]
    out: List[Tuple[str, str]] = []
    for label, pattern in raw:
        parts = [p.strip() for p in str(pattern).replace(";", " ").split() if p.strip()]
        win_pat = ";".join(parts) if parts else "*.*"
        out.append((str(label), win_pat))
    return out


def _resolve_initial_dir(initial_dir: Optional[Path]) -> Path:
    if initial_dir:
        try:
            p = Path(initial_dir)
            if p.is_file():
                p = p.parent
            if p.is_dir():
                return p
        except OSError:
            pass
    return Path.home()


def _ps_quote(value: str) -> str:
    return value.replace("'", "''")


if sys.platform == "win32":
    import ctypes.wintypes as _wt

    class _GUID(ctypes.Structure):
        _fields_ = [
            ("Data1", _wt.DWORD),
            ("Data2", _wt.WORD),
            ("Data3", _wt.WORD),
            ("Data4", ctypes.c_ubyte * 8),
        ]

        @classmethod
        def from_str(cls, text: str) -> "_GUID":
            g = cls()
            ole32 = ctypes.windll.ole32
            ole32.CLSIDFromString.argtypes = [_wt.LPCWSTR, ctypes.c_void_p]
            ole32.CLSIDFromString.restype = ctypes.c_long
            hr = ole32.CLSIDFromString(text, ctypes.byref(g))
            if hr != 0:
                raise OSError(f"CLSIDFromString({text}) failed: 0x{hr & 0xFFFFFFFF:08x}")
            return g

    class _COMDLG_FILTERSPEC(ctypes.Structure):
        _fields_ = [
            ("pszName", _wt.LPCWSTR),
            ("pszSpec", _wt.LPCWSTR),
        ]


def _win32_setup_dll_prototypes() -> Tuple[Any, Any, Any]:
    ole32 = ctypes.windll.ole32
    shell32 = ctypes.windll.shell32
    user32 = ctypes.windll.user32

    ole32.CoInitializeEx.argtypes = [ctypes.c_void_p, _wt.DWORD]
    ole32.CoInitializeEx.restype = ctypes.c_long
    ole32.CoUninitialize.argtypes = []
    ole32.CoUninitialize.restype = None
    ole32.CoCreateInstance.argtypes = [
        ctypes.c_void_p,
        ctypes.c_void_p,
        _wt.DWORD,
        ctypes.c_void_p,
        ctypes.POINTER(ctypes.c_void_p),
    ]
    ole32.CoCreateInstance.restype = ctypes.c_long
    ole32.CoTaskMemFree.argtypes = [ctypes.c_void_p]
    ole32.CoTaskMemFree.restype = None

    shell32.SHCreateItemFromParsingName.argtypes = [
        _wt.LPCWSTR,
        ctypes.c_void_p,
        ctypes.c_void_p,
        ctypes.POINTER(ctypes.c_void_p),
    ]
    shell32.SHCreateItemFromParsingName.restype = ctypes.c_long

    user32.GetSystemMetrics.argtypes = [ctypes.c_int]
    user32.GetSystemMetrics.restype = ctypes.c_int
    user32.CreateWindowExW.argtypes = [
        _wt.DWORD,
        _wt.LPCWSTR,
        _wt.LPCWSTR,
        _wt.DWORD,
        ctypes.c_int,
        ctypes.c_int,
        ctypes.c_int,
        ctypes.c_int,
        _wt.HWND,
        _wt.HMENU,
        _wt.HINSTANCE,
        _wt.LPVOID,
    ]
    user32.CreateWindowExW.restype = _wt.HWND
    user32.SetLayeredWindowAttributes.argtypes = [_wt.HWND, _wt.COLORREF, ctypes.c_ubyte, _wt.DWORD]
    user32.SetLayeredWindowAttributes.restype = _wt.BOOL
    user32.SetWindowPos.argtypes = [
        _wt.HWND,
        _wt.HWND,
        ctypes.c_int,
        ctypes.c_int,
        ctypes.c_int,
        ctypes.c_int,
        _wt.UINT,
    ]
    user32.SetWindowPos.restype = _wt.BOOL
    user32.ShowWindow.argtypes = [_wt.HWND, ctypes.c_int]
    user32.ShowWindow.restype = _wt.BOOL
    user32.SetForegroundWindow.argtypes = [_wt.HWND]
    user32.SetForegroundWindow.restype = _wt.BOOL
    user32.DestroyWindow.argtypes = [_wt.HWND]
    user32.DestroyWindow.restype = _wt.BOOL

    return ole32, shell32, user32


def _create_topmost_invisible_owner(user32: Any) -> Optional[int]:
    """Create a 1x1 0%-opacity topmost owner window at screen center so dialogs open on top."""
    cx = max(100, int(user32.GetSystemMetrics(_SM_CXSCREEN)) // 2)
    cy = max(100, int(user32.GetSystemMetrics(_SM_CYSCREEN)) // 2)
    hwnd = user32.CreateWindowExW(
        _WS_EX_TOPMOST | _WS_EX_TOOLWINDOW | _WS_EX_LAYERED,
        "STATIC",
        "",
        _WS_POPUP,
        cx,
        cy,
        1,
        1,
        None,
        None,
        None,
        None,
    )
    if not hwnd:
        return None
    user32.SetLayeredWindowAttributes(hwnd, 0, 0, _LWA_ALPHA)
    user32.SetWindowPos(hwnd, _wt.HWND(_HWND_TOPMOST), cx, cy, 1, 1, _SWP_SHOWWINDOW)
    user32.ShowWindow(hwnd, _SW_SHOW)
    user32.SetForegroundWindow(hwnd)
    return int(hwnd)


def _run_win32_ifile_dialog(
    title: str,
    initial_dir: Path,
    pick_folder: bool,
    filetypes: Optional[List[Tuple[str, str]]] = None,
    dry_run_setup_only: bool = False,
) -> str:
    """Open native Windows Explorer via COM `IFileOpenDialog` on a clean STA thread."""
    result: Dict[str, Any] = {"path": "", "error": None}

    def _worker() -> None:
        ole32, shell32, user32 = _win32_setup_dll_prototypes()
        hr_init = ole32.CoInitializeEx(None, _COINIT_APARTMENTTHREADED | _COINIT_DISABLE_OLE1DDE)
        # S_OK (0) or S_FALSE (1) means we must balance with CoUninitialize
        com_inited = hr_init in (0, 1)
        p_dlg = ctypes.c_void_p()
        owner_hwnd: Optional[int] = None
        dlg_release = None
        try:
            clsid = _GUID.from_str(_CLSID_FILE_OPEN_DIALOG)
            iid_dlg = _GUID.from_str(_IID_IFILE_OPEN_DIALOG)
            iid_item = _GUID.from_str(_IID_ISHELL_ITEM)

            hr = ole32.CoCreateInstance(
                ctypes.byref(clsid),
                None,
                _CLSCTX_ALL,
                ctypes.byref(iid_dlg),
                ctypes.byref(p_dlg),
            )
            if hr != 0 or not p_dlg.value:
                raise OSError(f"CoCreateInstance(FileOpenDialog) failed: 0x{hr & 0xFFFFFFFF:08x}")

            vtable = ctypes.cast(
                ctypes.cast(p_dlg, ctypes.POINTER(ctypes.c_void_p))[0],
                ctypes.POINTER(ctypes.c_void_p),
            )
            dlg_release = ctypes.WINFUNCTYPE(_wt.ULONG, ctypes.c_void_p)(vtable[2])
            dlg_show = ctypes.WINFUNCTYPE(ctypes.c_long, ctypes.c_void_p, _wt.HWND)(vtable[3])
            dlg_set_file_types = ctypes.WINFUNCTYPE(
                ctypes.c_long,
                ctypes.c_void_p,
                _wt.UINT,
                ctypes.POINTER(_COMDLG_FILTERSPEC),
            )(vtable[4])
            dlg_set_options = ctypes.WINFUNCTYPE(ctypes.c_long, ctypes.c_void_p, _wt.DWORD)(vtable[9])
            dlg_get_options = ctypes.WINFUNCTYPE(
                ctypes.c_long, ctypes.c_void_p, ctypes.POINTER(_wt.DWORD)
            )(vtable[10])
            dlg_set_folder = ctypes.WINFUNCTYPE(ctypes.c_long, ctypes.c_void_p, ctypes.c_void_p)(
                vtable[12]
            )
            dlg_set_title = ctypes.WINFUNCTYPE(ctypes.c_long, ctypes.c_void_p, _wt.LPCWSTR)(
                vtable[17]
            )
            dlg_get_result = ctypes.WINFUNCTYPE(
                ctypes.c_long, ctypes.c_void_p, ctypes.POINTER(ctypes.c_void_p)
            )(vtable[20])

            opts = _wt.DWORD(0)
            dlg_get_options(p_dlg, ctypes.byref(opts))
            new_opts = opts.value | _FOS_FORCEFILESYSTEM | _FOS_PATHMUSTEXIST | _FOS_NOCHANGEDIR
            if pick_folder:
                new_opts = (new_opts | _FOS_PICKFOLDERS) & ~_FOS_FILEMUSTEXIST
            else:
                new_opts = (new_opts | _FOS_FILEMUSTEXIST) & ~_FOS_PICKFOLDERS
            hr_opt = dlg_set_options(p_dlg, new_opts)
            if hr_opt != 0:
                raise OSError(f"IFileDialog.SetOptions failed: 0x{hr_opt & 0xFFFFFFFF:08x}")

            dlg_set_title(p_dlg, str(title))

            if not pick_folder:
                specs_list = _format_filter_specs(filetypes)
                specs_arr = (_COMDLG_FILTERSPEC * len(specs_list))(
                    *(_COMDLG_FILTERSPEC(lbl, pat) for lbl, pat in specs_list)
                )
                hr_ft = dlg_set_file_types(p_dlg, len(specs_list), specs_arr)
                if hr_ft != 0:
                    raise OSError(f"IFileDialog.SetFileTypes failed: 0x{hr_ft & 0xFFFFFFFF:08x}")

            if initial_dir.is_dir():
                p_folder = ctypes.c_void_p()
                hr_dir = shell32.SHCreateItemFromParsingName(
                    str(initial_dir),
                    None,
                    ctypes.byref(iid_item),
                    ctypes.byref(p_folder),
                )
                if hr_dir == 0 and p_folder.value:
                    try:
                        dlg_set_folder(p_dlg, p_folder)
                    finally:
                        f_vt = ctypes.cast(
                            ctypes.cast(p_folder, ctypes.POINTER(ctypes.c_void_p))[0],
                            ctypes.POINTER(ctypes.c_void_p),
                        )
                        f_rel = ctypes.WINFUNCTYPE(_wt.ULONG, ctypes.c_void_p)(f_vt[2])
                        f_rel(p_folder)

            if dry_run_setup_only:
                result["path"] = "__SETUP_OK__"
                return

            owner_hwnd = _create_topmost_invisible_owner(user32)
            hr_show = dlg_show(p_dlg, _wt.HWND(owner_hwnd) if owner_hwnd else None)
            if (hr_show & 0xFFFFFFFF) == _HRESULT_CANCELLED:
                result["path"] = ""
                return
            if hr_show != 0:
                raise OSError(f"IFileDialog.Show failed: 0x{hr_show & 0xFFFFFFFF:08x}")

            p_res = ctypes.c_void_p()
            hr_res = dlg_get_result(p_dlg, ctypes.byref(p_res))
            if hr_res == 0 and p_res.value:
                try:
                    res_vt = ctypes.cast(
                        ctypes.cast(p_res, ctypes.POINTER(ctypes.c_void_p))[0],
                        ctypes.POINTER(ctypes.c_void_p),
                    )
                    item_rel = ctypes.WINFUNCTYPE(_wt.ULONG, ctypes.c_void_p)(res_vt[2])
                    get_name = ctypes.WINFUNCTYPE(
                        ctypes.c_long,
                        ctypes.c_void_p,
                        _wt.DWORD,
                        ctypes.POINTER(ctypes.c_void_p),
                    )(res_vt[5])
                    psz = ctypes.c_void_p()
                    hr_dn = get_name(p_res, _SIGDN_FILESYSPATH, ctypes.byref(psz))
                    if hr_dn == 0 and psz.value:
                        try:
                            picked = ctypes.wstring_at(psz.value).strip()
                            result["path"] = str(Path(picked)) if picked else ""
                        finally:
                            ole32.CoTaskMemFree(psz)
                finally:
                    item_rel(p_res)
        except Exception as exc:  # noqa: BLE001
            result["error"] = exc
        finally:
            if owner_hwnd:
                try:
                    user32.DestroyWindow(_wt.HWND(owner_hwnd))
                except Exception:  # noqa: BLE001
                    pass
            if p_dlg.value and dlg_release is not None:
                try:
                    dlg_release(p_dlg)
                except Exception:  # noqa: BLE001
                    pass
            if com_inited:
                ole32.CoUninitialize()

    t = threading.Thread(target=_worker, name="TarkoideWinDialog", daemon=True)
    t.start()
    t.join(timeout=300)
    if result["error"] is not None:
        raise result["error"]
    return str(result["path"] or "")


def _fallback_powershell_dialog(
    title: str,
    start_dir: Path,
    pick_folder: bool,
    filetypes: Optional[List[Tuple[str, str]]] = None,
) -> str:
    """Fallback STA PowerShell WinForms dialog (CREATE_NO_WINDOW only, NEVER SW_HIDE)."""
    owner_setup = (
        "$owner = New-Object System.Windows.Forms.Form; "
        "$owner.TopMost = $true; $owner.ShowInTaskbar = $false; "
        "$owner.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::None; "
        "$owner.Opacity = 0; $owner.Width = 1; $owner.Height = 1; "
        "$owner.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterScreen; "
        "$owner.Show(); $owner.Activate(); "
    )
    if pick_folder:
        ps_script = (
            "Add-Type -AssemblyName System.Windows.Forms; "
            "$dlg = New-Object System.Windows.Forms.OpenFileDialog; "
            f"$dlg.Title = '{_ps_quote(title)}'; "
            "$dlg.ValidateNames = $false; $dlg.CheckFileExists = $false; $dlg.CheckPathExists = $true; "
            "$dlg.FileName = 'Seleccionar esta carpeta'; "
            f"if (Test-Path -LiteralPath '{_ps_quote(str(start_dir))}') {{ $dlg.InitialDirectory = '{_ps_quote(str(start_dir))}' }}; "
            + owner_setup
            + "if ($dlg.ShowDialog($owner) -eq [System.Windows.Forms.DialogResult]::OK) { "
            "  $p = [System.IO.Path]::GetDirectoryName($dlg.FileName); "
            "  if ($p) { Write-Output $p } "
            "}; $owner.Close(); $owner.Dispose()"
        )
    else:
        specs = _format_filter_specs(filetypes)
        filter_str = _ps_quote("|".join(f"{lbl}|{pat}" for lbl, pat in specs))
        ps_script = (
            "Add-Type -AssemblyName System.Windows.Forms; "
            "$dlg = New-Object System.Windows.Forms.OpenFileDialog; "
            f"$dlg.Title = '{_ps_quote(title)}'; "
            f"$dlg.Filter = '{filter_str}'; "
            f"if (Test-Path -LiteralPath '{_ps_quote(str(start_dir))}') {{ $dlg.InitialDirectory = '{_ps_quote(str(start_dir))}' }}; "
            + owner_setup
            + "if ($dlg.ShowDialog($owner) -eq [System.Windows.Forms.DialogResult]::OK) { Write-Output $dlg.FileName }; "
            "$owner.Close(); $owner.Dispose()"
        )

    # IMPORTANT: Use ONLY CREATE_NO_WINDOW (suppresses console) — NEVER SW_HIDE or -WindowStyle Hidden,
    # which hides child GUI dialogs behind the calling application on Windows 10/11!
    run_kw: Dict[str, Any] = {
        "capture_output": True,
        "text": True,
        "encoding": "utf-8",
        "check": False,
        "timeout": 180,
    }
    if sys.platform == "win32":
        run_kw["creationflags"] = getattr(subprocess, "CREATE_NO_WINDOW", 0x08000000)

    proc = subprocess.run(
        ["powershell.exe", "-NoProfile", "-STA", "-Command", ps_script],
        **run_kw,
    )
    out = (proc.stdout or "").strip()
    return str(Path(out)) if out else ""


def pick_file_dialog(
    title: str,
    initial_dir: Optional[Path] = None,
    filetypes: Optional[List[Tuple[str, str]]] = None,
) -> str:
    """Open native OS File Explorer to select a single file. Returns path or ''."""
    start_dir = _resolve_initial_dir(initial_dir)
    ftypes = filetypes or [("Todos los archivos (*.*)", "*.*")]

    with _DIALOG_LOCK:
        if sys.platform == "win32":
            try:
                return _run_win32_ifile_dialog(
                    title=title,
                    initial_dir=start_dir,
                    pick_folder=False,
                    filetypes=ftypes,
                )
            except Exception:  # noqa: BLE001
                return _fallback_powershell_dialog(
                    title=title,
                    start_dir=start_dir,
                    pick_folder=False,
                    filetypes=ftypes,
                )

        tk_script = (
            "import tkinter as tk; from tkinter import filedialog; "
            "root = tk.Tk(); root.withdraw(); root.attributes('-topmost', True); "
            f"sel = filedialog.askopenfilename(parent=root, initialdir={repr(str(start_dir))}, "
            f"title={repr(title)}, filetypes={repr(ftypes)}); "
            "root.destroy(); print(sel or '')"
        )
        proc = subprocess.run(
            [sys.executable, "-c", tk_script],
            capture_output=True,
            text=True,
            encoding="utf-8",
            check=False,
            timeout=180,
        )
        out = (proc.stdout or "").strip()
        return str(Path(out)) if out else ""


def pick_folder_dialog(
    title: str,
    initial_dir: Optional[Path] = None,
) -> str:
    """Open native OS File Explorer to select a folder. Returns path or ''."""
    start_dir = _resolve_initial_dir(initial_dir)

    with _DIALOG_LOCK:
        if sys.platform == "win32":
            try:
                return _run_win32_ifile_dialog(
                    title=title,
                    initial_dir=start_dir,
                    pick_folder=True,
                )
            except Exception:  # noqa: BLE001
                return _fallback_powershell_dialog(
                    title=title,
                    start_dir=start_dir,
                    pick_folder=True,
                )

        tk_script = (
            "import tkinter as tk; from tkinter import filedialog; "
            "root = tk.Tk(); root.withdraw(); root.attributes('-topmost', True); "
            f"sel = filedialog.askdirectory(parent=root, initialdir={repr(str(start_dir))}, "
            f"title={repr(title)}, mustexist=True); "
            "root.destroy(); print(sel or '')"
        )
        proc = subprocess.run(
            [sys.executable, "-c", tk_script],
            capture_output=True,
            text=True,
            encoding="utf-8",
            check=False,
            timeout=180,
        )
        out = (proc.stdout or "").strip()
        return str(Path(out)) if out else ""
