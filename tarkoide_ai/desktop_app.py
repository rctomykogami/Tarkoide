"""Unified TARKOIDE Desktop 2.0 Application Entrypoint (System Tray + Gateway + Multi-PC + MCP).

Supports three execution modes from a single `Tarkoide.exe` binary (no Python needed on user PC):
1. Default (`Tarkoide.exe`):
   - Enforces single-instance Windows Mutex (`Local\\TarkoideDesktopV2`).
   - Starts localhost Universal AI Gateway (`127.0.0.1:8742`: Desktop UI + REST + OpenAPI + MCP HTTP).
   - Starts background Multi-PC watcher thread.
   - Opens native frameless Desktop window (unless `--minimized` is passed).
   - Runs lightweight Windows System Tray icon (`pystray`) with quick menu & Startup toggle.
2. MCP stdio mode (`Tarkoide.exe --mcp`):
   - Runs standard MCP JSON-RPC 2.0 over stdin/stdout so ANY AI client can connect directly
     to `Tarkoide.exe --mcp` without installing Python.
3. CLI mode (`Tarkoide.exe --cli <subcommand> ...`):
   - Delegates to `tarkoide_ai.cli.main(...)`.
"""

from __future__ import annotations

import ctypes
import json
import logging
from logging.handlers import RotatingFileHandler
import os
import subprocess
import sys
import threading
import time
import urllib.request
import webbrowser
from pathlib import Path
from typing import Dict, List, Optional

from . import APP_NAME, __version__
from .config import default_app_data_dir, load_config
from .consolidator import TarkoideConsolidator
from .google_cloud import (
    get_valid_access_token,
    load_saved_tokens,
    sync_local_logs_directly_to_sheets,
)
from .http_api import create_http_server
from .local_db import sync_local_logs_to_local_db
from .mcp_server import run_stdio_server
from .multi_pc import (
    default_ai_exports_dir,
    export_universal_ai_bundle,
    find_eft_logs_root,
    run_multi_pc_cycle,
)
from .store import load_rich_catalog_cached_only
from .tarkov_tracker import (
    compute_push_plan_to_tracker,
    fetch_tracker_account_and_progress,
    load_tracker_token,
    push_tasks_to_tracker,
)

try:
    import winreg  # type: ignore[import-not-found]
except ImportError:
    winreg = None

MUTEX_NAME = r"Local\TarkoideDesktopV2"
STARTUP_REG_PATH = r"Software\Microsoft\Windows\CurrentVersion\Run"
STARTUP_VALUE_NAME = "TarkoideDesktop"

_LOGGER = logging.getLogger("tarkoide.desktop")


def get_diagnostic_log_path(app_dir: Optional[Path] = None) -> Path:
    return (app_dir or default_app_data_dir()) / "tarkoide.log"


def setup_diagnostic_logging(app_dir: Optional[Path] = None) -> Path:
    """Configure lightweight rotating file logging (max 512 KB x 2) inside app data dir."""
    log_path = get_diagnostic_log_path(app_dir)
    try:
        log_path.parent.mkdir(parents=True, exist_ok=True)
        if not any(
            isinstance(h, RotatingFileHandler) and Path(getattr(h, "baseFilename", "")) == log_path
            for h in _LOGGER.handlers
        ):
            handler = RotatingFileHandler(
                str(log_path),
                maxBytes=512 * 1024,
                backupCount=1,
                encoding="utf-8",
            )
            handler.setFormatter(
                logging.Formatter("%(asctime)s [%(levelname)s] %(message)s", "%Y-%m-%d %H:%M:%S")
            )
            _LOGGER.addHandler(handler)
            _LOGGER.setLevel(logging.INFO)
            _LOGGER.propagate = False
    except OSError:
        pass
    return log_path


def _show_fatal_error_box(title: str, message: str) -> None:
    if os.name == "nt":
        try:
            ctypes.windll.user32.MessageBoxW(None, str(message), str(title), 0x00000010)
        except Exception:  # noqa: BLE001
            pass


def _bind_http_server_with_fallback(
    preferred_port: int,
    sync_dir: Optional[str],
    logs_dir: Optional[str],
    on_window_closed,
    on_window_active,
):
    """Bind localhost HTTP server to preferred_port, falling back to nearby ports if busy."""
    candidates = [preferred_port] + [preferred_port + offset for offset in range(1, 11)] + [0]
    last_exc: Optional[OSError] = None
    for cand in candidates:
        try:
            srv = create_http_server(
                host="127.0.0.1",
                port=cand,
                sync_dir=sync_dir,
                logs_dir=logs_dir,
                on_window_closed=on_window_closed,
                on_window_active=on_window_active,
            )
            return srv, int(srv.server_address[1])
        except OSError as exc:
            last_exc = exc
            _LOGGER.warning("Puerto 127.0.0.1:%s ocupado (%s); probando siguiente...", cand, exc)
            continue
    raise last_exc or OSError("No se pudo abrir ningun puerto local disponible.")


def _maybe_auto_push_tarkovtracker_bg(live_cfg) -> Optional[int]:
    """Push newly synced progress to TarkovTracker when auto_push + WP token are active."""
    if not getattr(live_cfg, "tarkovtracker_auto_push", False):
        return None
    saved_tt = load_tracker_token()
    if not saved_tt or "WP" not in (saved_tt.get("permissions") or []):
        return None
    try:
        prog = fetch_tracker_account_and_progress(
            token=saved_tt["token"], host=saved_tt["host"]
        )
        tmode = prog.get("mapped_tarkoide_mode") or live_cfg.default_mode or "Regular"
        c_now = TarkoideConsolidator.from_sync_folder(allow_network_catalog=False)
        curr = c_now.list_quests(mode=tmode, limit=500)
        cat = load_rich_catalog_cached_only(
            "pvp-season" if tmode == "PvpSeason" else "regular"
        )
        valid_ids = {str(k).lower() for k in (cat or {}).keys()} if cat else None
        plan = compute_push_plan_to_tracker(curr, prog, valid_catalog_ids=valid_ids)
        if not plan:
            return 0
        res = push_tasks_to_tracker(
            token=saved_tt["token"], updates=plan, host=saved_tt["host"]
        )
        return int(res.get("pushed_count", 0))
    except Exception as exc:  # noqa: BLE001
        _LOGGER.warning("Auto-push TarkovTracker omitido: %s", exc)
        return None


def get_bundle_root() -> Path:
    """Return project root (from source) or PyInstaller `_MEIPASS` extraction root."""
    meipass = getattr(sys, "_MEIPASS", None)
    if meipass:
        return Path(meipass)
    return Path(__file__).resolve().parent.parent


def get_startup_command() -> str:
    """Compute exact command registered for Windows user-login auto-start."""
    if getattr(sys, "frozen", False):
        return f'"{sys.executable}" --minimized'
    root = get_bundle_root()
    script = root / "scripts" / "launch-tarkoide-tray.ps1"
    return (
        f'powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass '
        f'-File "{script}" -Minimizado'
    )


def is_windows_startup_enabled() -> bool:
    if winreg is None:
        return False
    try:
        with winreg.OpenKey(winreg.HKEY_CURRENT_USER, STARTUP_REG_PATH, 0, winreg.KEY_READ) as key:
            val, _ = winreg.QueryValueEx(key, STARTUP_VALUE_NAME)
            return bool(str(val).strip())
    except OSError:
        return False


def set_windows_startup(enabled: bool) -> bool:
    if winreg is None:
        return False
    with winreg.OpenKey(
        winreg.HKEY_CURRENT_USER, STARTUP_REG_PATH, 0, winreg.KEY_SET_VALUE
    ) as key:
        if enabled:
            winreg.SetValueEx(key, STARTUP_VALUE_NAME, 0, winreg.REG_SZ, get_startup_command())
        else:
            try:
                winreg.DeleteValue(key, STARTUP_VALUE_NAME)
            except FileNotFoundError:
                pass
    return is_windows_startup_enabled()


def _runtime_instance_path(app_dir: Optional[Path] = None) -> Path:
    return (app_dir or default_app_data_dir()) / "runtime_instance.json"


def _write_runtime_instance(port: int, url: str, app_dir: Optional[Path] = None) -> None:
    p = _runtime_instance_path(app_dir)
    try:
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(
            json.dumps({"pid": os.getpid(), "port": int(port), "url": url}),
            encoding="utf-8",
        )
    except OSError:
        pass


def _read_runtime_instance(app_dir: Optional[Path] = None) -> Optional[Dict[str, object]]:
    p = _runtime_instance_path(app_dir)
    if not p.is_file():
        return None
    try:
        data = json.loads(p.read_text(encoding="utf-8"))
        return data if isinstance(data, dict) else None
    except (OSError, json.JSONDecodeError):
        return None


def _clear_runtime_instance(app_dir: Optional[Path] = None) -> None:
    p = _runtime_instance_path(app_dir)
    try:
        if p.is_file():
            p.unlink(missing_ok=True)
    except OSError:
        pass


def focus_existing_tarkoide_window(title_prefix: str = "TARKOIDE ") -> bool:
    """Locate an already open/minimized TARKOIDE window on Windows and bring it to front."""
    if os.name != "nt":
        return False
    try:
        import ctypes.wintypes as wt

        user32 = ctypes.windll.user32
        found_hwnds: List[int] = []
        enum_proc_type = ctypes.WINFUNCTYPE(wt.BOOL, wt.HWND, wt.LPARAM)

        def _cb(hwnd, _lparam):
            if not (user32.IsWindowVisible(hwnd) or user32.IsIconic(hwnd)):
                return True
            length = user32.GetWindowTextLengthW(hwnd)
            if length <= 0:
                return True
            buf = ctypes.create_unicode_buffer(length + 1)
            user32.GetWindowTextW(hwnd, buf, length + 1)
            title = buf.value or ""
            if title.startswith(title_prefix) and "Asistente" in title:
                found_hwnds.append(int(hwnd))
                return False
            return True

        user32.EnumWindows(enum_proc_type(_cb), 0)
        if not found_hwnds:
            return False

        hwnd = found_hwnds[0]
        SW_RESTORE = 9
        SW_SHOW = 5
        HWND_TOPMOST = -1
        HWND_NOTOPMOST = -2
        SWP_NOMOVE = 0x0002
        SWP_NOSIZE = 0x0001
        SWP_SHOWWINDOW = 0x0040

        if user32.IsIconic(hwnd):
            user32.ShowWindow(hwnd, SW_RESTORE)
        else:
            user32.ShowWindow(hwnd, SW_SHOW)
        # Brief topmost toggle bypasses Windows foreground lock cleanly without leaving window stuck topmost
        user32.SetWindowPos(hwnd, wt.HWND(HWND_TOPMOST), 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_SHOWWINDOW)
        user32.SetWindowPos(hwnd, wt.HWND(HWND_NOTOPMOST), 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_SHOWWINDOW)
        user32.BringWindowToTop(hwnd)
        user32.SetForegroundWindow(hwnd)
        return True
    except Exception:  # noqa: BLE001
        return False


def open_desktop_window(url: str) -> Optional[subprocess.Popen]:
    """Open TARKOIDE Desktop UI in a compact native Edge app window with its own profile."""
    from .config import default_app_data_dir

    app_profile = default_app_data_dir() / "app_window"
    app_profile.mkdir(parents=True, exist_ok=True)
    edge_candidates = [
        Path(os.environ.get("ProgramFiles(x86)", r"C:\Program Files (x86)"))
        / "Microsoft"
        / "Edge"
        / "Application"
        / "msedge.exe",
        Path(os.environ.get("ProgramFiles", r"C:\Program Files"))
        / "Microsoft"
        / "Edge"
        / "Application"
        / "msedge.exe",
    ]
    for edge in edge_candidates:
        if edge.is_file():
            try:
                return subprocess.Popen(
                    [
                        str(edge),
                        f"--app={url}",
                        f"--user-data-dir={app_profile}",
                        "--window-size=1080,720",
                        "--window-position=140,60",
                        "--no-first-run",
                        "--no-default-browser-check",
                    ],
                    close_fds=True,
                )
            except OSError:
                break
    webbrowser.open(url)
    return None


def create_tactical_icon_image(size: int = 64):
    """Load official TARKOIDE tactical reticle icon (fallback to procedural if missing)."""
    from PIL import Image, ImageDraw

    asset_png = get_bundle_root() / "tarkoide_ai" / "assets" / "tarkoide-icon-256.png"
    if asset_png.is_file():
        try:
            with Image.open(asset_png) as src:
                return src.convert("RGBA").resize((size, size), Image.Resampling.LANCZOS)
        except Exception:  # noqa: BLE001
            pass

    img = Image.new("RGBA", (size, size), (20, 23, 21, 255))
    draw = ImageDraw.Draw(img)
    pad = max(3, size // 14)
    # Tactical olive border
    draw.rounded_rectangle(
        [pad, pad, size - pad - 1, size - pad - 1],
        radius=max(6, size // 6),
        fill=(26, 31, 27, 255),
        outline=(199, 180, 135, 255),
        width=max(2, size // 20),
    )
    # Bold tactical 'T' glyph in sand gold
    top_y = int(size * 0.25)
    bar_h = max(4, int(size * 0.14))
    left_x = int(size * 0.22)
    right_x = int(size * 0.78)
    draw.rectangle([left_x, top_y, right_x, top_y + bar_h], fill=(199, 180, 135, 255))
    stem_w = max(5, int(size * 0.16))
    cx = size // 2
    draw.rectangle(
        [cx - stem_w // 2, top_y + bar_h, cx + stem_w // 2, int(size * 0.78)],
        fill=(127, 182, 107, 255),
    )
    return img


def _acquire_single_instance_mutex():
    """Return Windows Mutex handle if first instance, or None if another instance is active."""
    if os.name != "nt":
        return object()
    kernel32 = ctypes.windll.kernel32
    handle = kernel32.CreateMutexW(None, False, MUTEX_NAME)
    if not handle:
        return None
    last_err = kernel32.GetLastError()
    ERROR_ALREADY_EXISTS = 183
    if last_err == ERROR_ALREADY_EXISTS:
        kernel32.CloseHandle(handle)
        return None
    return handle


def _release_mutex(handle) -> None:
    if os.name == "nt" and isinstance(handle, int) and handle:
        try:
            ctypes.windll.kernel32.CloseHandle(handle)
        except Exception:  # noqa: BLE001
            pass


def _wait_for_health(url: str, timeout_s: float = 5.0) -> bool:
    deadline = time.time() + timeout_s
    while time.time() < deadline:
        try:
            with urllib.request.urlopen(f"{url}/health", timeout=1) as resp:
                if resp.status == 200:
                    return True
        except Exception:  # noqa: BLE001
            time.sleep(0.15)
    return False


def run_desktop_tray_app(
    minimized: bool = False,
    port_override: Optional[int] = None,
    use_tray: Optional[bool] = None,
) -> int:
    log_path = setup_diagnostic_logging()
    cfg = load_config()
    preferred_port = int(port_override or cfg.api_port or 8742)
    tray_enabled = bool(cfg.minimize_to_tray) if use_tray is None else bool(use_tray)
    if minimized:
        tray_enabled = True

    mutex = _acquire_single_instance_mutex()
    if mutex is None:
        # Already running — bring existing TARKOIDE window to foreground (ZERO duplicate windows!)
        if not minimized:
            if not focus_existing_tarkoide_window():
                live_inst = _read_runtime_instance()
                live_url = (
                    str(live_inst.get("url") or "")
                    if isinstance(live_inst, dict)
                    else ""
                ) or f"http://127.0.0.1:{preferred_port}"
                open_desktop_window(live_url)
        return 0

    stop_event = threading.Event()
    shutdown_timer_lock = threading.Lock()
    shutdown_timer: Dict[str, Optional[threading.Timer]] = {"t": None}

    def _cancel_pending_shutdown() -> None:
        with shutdown_timer_lock:
            t = shutdown_timer["t"]
            if t is not None:
                t.cancel()
                shutdown_timer["t"] = None

    def _schedule_shutdown_on_close() -> None:
        if tray_enabled:
            return
        with shutdown_timer_lock:
            if shutdown_timer["t"] is not None:
                shutdown_timer["t"].cancel()
            # Wait 1.8s so F5 refresh cancels shutdown cleanly, while closing X exits TARKOIDE completely
            t = threading.Timer(1.8, stop_event.set)
            t.daemon = True
            shutdown_timer["t"] = t
            t.start()

    try:
        httpd, port = _bind_http_server_with_fallback(
            preferred_port=preferred_port,
            sync_dir=cfg.sync_dir or None,
            logs_dir=cfg.logs_dir or None,
            on_window_closed=_schedule_shutdown_on_close,
            on_window_active=_cancel_pending_shutdown,
        )
    except Exception as exc:  # noqa: BLE001
        _LOGGER.exception("Error fatal al iniciar servidor local TARKOIDE: %s", exc)
        _release_mutex(mutex)
        _show_fatal_error_box(
            f"{APP_NAME} — Error al iniciar",
            f"No se pudo iniciar el servidor local de TARKOIDE.\n\nDetalle: {exc}\n\nLog: {log_path}",
        )
        return 1

    url = f"http://127.0.0.1:{port}"
    _write_runtime_instance(port=port, url=url)
    _LOGGER.info(
        "Iniciando %s v%s en %s (backend=%s, tray=%s)",
        APP_NAME,
        __version__,
        url,
        cfg.sync_backend,
        tray_enabled,
    )
    server_thread = threading.Thread(target=httpd.serve_forever, daemon=True)
    server_thread.start()

    def _watcher_loop() -> None:
        # Short initial delay so UI initial sync finishes first without contention
        stop_event.wait(12)
        while not stop_event.is_set():
            try:
                live_cfg = load_config()
                resolved_logs = find_eft_logs_root(live_cfg.logs_dir or None)
                rich = load_rich_catalog_cached_only("regular")
                rich_szn = load_rich_catalog_cached_only("pvp-season")
                valid_ids = {str(k).lower() for k in (rich or {}).keys()} | {
                    str(k).lower() for k in (rich_szn or {}).keys()
                }
                if live_cfg.sync_backend == "local":
                    lres = sync_local_logs_to_local_db(
                        logs_root=resolved_logs,
                        trusted_profiles=live_cfg.trusted_profiles,
                        ignored_profiles=live_cfg.ignored_profiles,
                        valid_quest_ids=valid_ids or None,
                        dry_run=not bool(live_cfg.auto_publish_sync),
                    )
                    if lres.get("events_appended", 0) > 0:
                        _LOGGER.info(
                            "Watcher local: +%s eventos (total=%s)",
                            lres.get("events_appended"),
                            lres.get("total_events_after"),
                        )
                        try:
                            c_now = TarkoideConsolidator.from_sync_folder(allow_network_catalog=False)
                            export_universal_ai_bundle(
                                c_now,
                                default_ai_exports_dir(),
                                also_sync_drive_ai=False,
                            )
                        except Exception:  # noqa: BLE001
                            pass
                        _maybe_auto_push_tarkovtracker_bg(live_cfg)
                elif (
                    live_cfg.sync_backend == "google_oauth"
                    and load_saved_tokens() is not None
                    and live_cfg.spreadsheet_id
                ):
                    access_tok = get_valid_access_token(
                        live_cfg.google_client_id, live_cfg.google_client_secret
                    )
                    gres = sync_local_logs_directly_to_sheets(
                        access_token=access_tok,
                        spreadsheet_id=live_cfg.spreadsheet_id,
                        logs_root=resolved_logs,
                        rich_catalog=rich,
                        dry_run=not bool(live_cfg.auto_publish_sync),
                        trusted_profiles=live_cfg.trusted_profiles,
                        ignored_profiles=live_cfg.ignored_profiles,
                        valid_quest_ids=valid_ids or None,
                        mode_reset_at=live_cfg.mode_reset_at or None,
                    )
                    if gres.get("events_appended", 0) > 0:
                        _LOGGER.info(
                            "Watcher Google OAuth: +%s eventos (total=%s)",
                            gres.get("events_appended"),
                            gres.get("total_events_after"),
                        )
                        _maybe_auto_push_tarkovtracker_bg(live_cfg)
                elif live_cfg.sync_backend == "tarkoide_sync":
                    run_multi_pc_cycle(
                        logs_dir=live_cfg.logs_dir or None,
                        sync_dir=live_cfg.sync_dir or None,
                        publish=bool(live_cfg.auto_publish_sync),
                        export_dir=default_ai_exports_dir(),
                        write_status=True,
                    )
                interval = max(15, min(300, int(live_cfg.watch_interval_seconds or 30)))
            except Exception as exc:  # noqa: BLE001
                _LOGGER.warning("Watcher ciclo con aviso: %s", exc)
                interval = 45
            stop_event.wait(interval)

    watcher_thread = threading.Thread(target=_watcher_loop, daemon=True)
    watcher_thread.start()

    _wait_for_health(url, timeout_s=5.0)
    win_proc = None
    if not minimized:
        win_proc = open_desktop_window(url)

    try:
        if not tray_enabled:
            # Close cleanly when the TARKOIDE window is closed (no lingering system tray icon)
            if win_proc is not None:
                launched_at = time.time()

                def _watch_edge_proc() -> None:
                    try:
                        win_proc.wait()
                    except Exception:  # noqa: BLE001
                        pass
                    # Only treat process exit as window close if Edge owned the window (> 3s);
                    # quick handoffs (< 3s) are handled cleanly by the pagehide beacon.
                    if (time.time() - launched_at) >= 3.0:
                        time.sleep(0.5)
                        if shutdown_timer["t"] is None:
                            _schedule_shutdown_on_close()

                threading.Thread(target=_watch_edge_proc, daemon=True).start()
            while not stop_event.is_set():
                time.sleep(0.25)
        else:
            import pystray

            def _on_open(icon, item) -> None:
                if not focus_existing_tarkoide_window():
                    open_desktop_window(url)

            def _on_sync(icon, item) -> None:
                def _do() -> None:
                    try:
                        live_cfg = load_config()
                        st = run_multi_pc_cycle(
                            logs_dir=live_cfg.logs_dir or None,
                            sync_dir=live_cfg.sync_dir or None,
                            publish=bool(live_cfg.auto_publish_sync),
                            export_dir=default_ai_exports_dir(),
                            write_status=True,
                        )
                        icon.notify(
                            f"Eventos nube: {st.cloud_total_events} | Pendientes PC: {st.unsynced_local_events}",
                            "TARKOIDE Sincronizado",
                        )
                    except Exception as exc:  # noqa: BLE001
                        icon.notify(str(exc)[:180], "TARKOIDE Error Sync")

                threading.Thread(target=_do, daemon=True).start()

            def _on_open_exports(icon, item) -> None:
                exp = default_ai_exports_dir()
                exp.mkdir(parents=True, exist_ok=True)
                if os.name == "nt":
                    os.startfile(str(exp))  # type: ignore[attr-defined]

            def _on_toggle_startup(icon, item) -> None:
                set_windows_startup(not is_windows_startup_enabled())

            def _on_exit(icon, item) -> None:
                stop_event.set()
                icon.stop()

            menu = pystray.Menu(
                pystray.MenuItem("Abrir TARKOIDE", _on_open, default=True),
                pystray.MenuItem("Sincronizar ahora", _on_sync),
                pystray.MenuItem("Abrir exportes IA (MD/JSON/CSV)", _on_open_exports),
                pystray.Menu.SEPARATOR,
                pystray.MenuItem(
                    "Iniciar con Windows",
                    _on_toggle_startup,
                    checked=lambda item: is_windows_startup_enabled(),
                ),
                pystray.Menu.SEPARATOR,
                pystray.MenuItem("Salir", _on_exit),
            )
            tray = pystray.Icon(
                "tarkoide",
                create_tactical_icon_image(64),
                f"{APP_NAME} v{__version__} — En ejecución",
                menu,
            )
            tray.run()
    except (ImportError, KeyboardInterrupt):
        stop_event.set()
    finally:
        _cancel_pending_shutdown()
        stop_event.set()
        httpd.shutdown()
        httpd.server_close()
        _clear_runtime_instance()
        _release_mutex(mutex)

    return 0


def main(argv: Optional[List[str]] = None) -> int:
    args = list(sys.argv[1:] if argv is None else argv)

    if "--mcp" in args:
        cfg = load_config()
        run_stdio_server(sync_dir=cfg.sync_dir or None)
        return 0

    if args and args[0] == "--cli":
        from .cli import main as cli_main

        return cli_main(args[1:])

    minimized = "--minimized" in args
    port_override: Optional[int] = None
    if "--port" in args:
        idx = args.index("--port")
        if idx + 1 < len(args):
            port_override = int(args[idx + 1])

    return run_desktop_tray_app(minimized=minimized, port_override=port_override)


if __name__ == "__main__":
    raise SystemExit(main())
