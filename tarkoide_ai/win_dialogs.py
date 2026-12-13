"""Cross-mode native Windows file & folder dialogs for TARKOIDE (Python + frozen EXE).

Guarantees:
- Never flashes a black console window (`CREATE_NO_WINDOW` + `SW_HIDE`).
- Works identically when running from Python source OR from PyInstaller `Tarkoide.exe`.
"""

from __future__ import annotations

import subprocess
import sys
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple


def _hidden_run_kwargs(timeout: int = 180) -> Dict[str, Any]:
    kwargs: Dict[str, Any] = {
        "capture_output": True,
        "text": True,
        "encoding": "utf-8",
        "check": False,
        "timeout": timeout,
    }
    if sys.platform == "win32":
        si = subprocess.STARTUPINFO()
        si.dwFlags |= subprocess.STARTF_USESHOWWINDOW
        si.wShowWindow = 0  # SW_HIDE
        kwargs["startupinfo"] = si
        kwargs["creationflags"] = getattr(subprocess, "CREATE_NO_WINDOW", 0x08000000)
    return kwargs


def _ps_quote(value: str) -> str:
    return value.replace("'", "''")


def pick_file_dialog(
    title: str,
    initial_dir: Optional[Path] = None,
    filetypes: Optional[List[Tuple[str, str]]] = None,
) -> str:
    """Open native Windows File Explorer to select a single file. Returns path or ''."""
    start_dir = initial_dir if (initial_dir and initial_dir.is_dir()) else Path.home()
    ftypes = filetypes or [("Todos los archivos (*.*)", "*.*")]
    run_kw = _hidden_run_kwargs()

    if not getattr(sys, "frozen", False):
        tk_script = (
            "import tkinter as tk; from tkinter import filedialog; "
            "root = tk.Tk(); root.withdraw(); root.attributes('-topmost', True); "
            f"sel = filedialog.askopenfilename(parent=root, initialdir={repr(str(start_dir))}, "
            f"title={repr(title)}, filetypes={repr(ftypes)}); "
            "root.destroy(); print(sel or '')"
        )
        proc = subprocess.run([sys.executable, "-c", tk_script], **run_kw)
        out = (proc.stdout or "").strip()
        return str(Path(out)) if out else ""

    # Frozen EXE path: native WinForms OpenFileDialog via hidden STA PowerShell
    ps_filters = []
    for label, pattern in ftypes:
        win_pat = ";".join(p.strip() for p in pattern.split() if p.strip())
        ps_filters.append(f"{label}|{win_pat}")
    filter_str = _ps_quote("|".join(ps_filters))
    ps_script = (
        "Add-Type -AssemblyName System.Windows.Forms; "
        "$dlg = New-Object System.Windows.Forms.OpenFileDialog; "
        f"$dlg.Title = '{_ps_quote(title)}'; "
        f"$dlg.Filter = '{filter_str}'; "
        f"if (Test-Path -LiteralPath '{_ps_quote(str(start_dir))}') {{ $dlg.InitialDirectory = '{_ps_quote(str(start_dir))}' }}; "
        "$owner = New-Object System.Windows.Forms.Form; $owner.TopMost = $true; "
        "if ($dlg.ShowDialog($owner) -eq [System.Windows.Forms.DialogResult]::OK) { Write-Output $dlg.FileName }; "
        "$owner.Dispose()"
    )
    proc = subprocess.run(
        ["powershell.exe", "-NoProfile", "-STA", "-WindowStyle", "Hidden", "-Command", ps_script],
        **run_kw,
    )
    out = (proc.stdout or "").strip()
    return str(Path(out)) if out else ""


def pick_folder_dialog(
    title: str,
    initial_dir: Optional[Path] = None,
) -> str:
    """Open native Windows File Explorer to select a folder. Returns path or ''."""
    start_dir = initial_dir if (initial_dir and initial_dir.is_dir()) else Path.home()
    run_kw = _hidden_run_kwargs()

    if not getattr(sys, "frozen", False):
        tk_script = (
            "import tkinter as tk; from tkinter import filedialog; "
            "root = tk.Tk(); root.withdraw(); root.attributes('-topmost', True); "
            f"sel = filedialog.askdirectory(parent=root, initialdir={repr(str(start_dir))}, "
            f"title={repr(title)}, mustexist=True); "
            "root.destroy(); print(sel or '')"
        )
        proc = subprocess.run([sys.executable, "-c", tk_script], **run_kw)
        out = (proc.stdout or "").strip()
        return str(Path(out)) if out else ""

    # Frozen EXE path: modern Explorer folder picker via hidden STA PowerShell
    ps_script = (
        "Add-Type -AssemblyName System.Windows.Forms; "
        "$dlg = New-Object System.Windows.Forms.OpenFileDialog; "
        f"$dlg.Title = '{_ps_quote(title)}'; "
        "$dlg.ValidateNames = $false; $dlg.CheckFileExists = $false; $dlg.CheckPathExists = $true; "
        "$dlg.FileName = 'Seleccionar esta carpeta'; "
        f"if (Test-Path -LiteralPath '{_ps_quote(str(start_dir))}') {{ $dlg.InitialDirectory = '{_ps_quote(str(start_dir))}' }}; "
        "$owner = New-Object System.Windows.Forms.Form; $owner.TopMost = $true; "
        "if ($dlg.ShowDialog($owner) -eq [System.Windows.Forms.DialogResult]::OK) { "
        "  $p = [System.IO.Path]::GetDirectoryName($dlg.FileName); "
        "  if ($p) { Write-Output $p } "
        "}; "
        "$owner.Dispose()"
    )
    proc = subprocess.run(
        ["powershell.exe", "-NoProfile", "-STA", "-WindowStyle", "Hidden", "-Command", ps_script],
        **run_kw,
    )
    out = (proc.stdout or "").strip()
    return str(Path(out)) if out else ""
