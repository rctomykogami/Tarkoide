"""Autonomous Multi-PC sync engine and universal EFT installation detector (Fase 6).

Works on ANY Windows PC without hardcoded paths:
1. Auto-detects Escape from Tarkov `Logs` (Steam registry + libraryfolders.vdf + BSG paths).
2. Auto-detects `TarkoideSync` (Google Drive mount or TARKOIDE_SYNC_DIR).
3. Runs strictly additive, SHA-256-verified merges (0 duplicates, Sync2 v16 contract valid).
4. Optionally refreshes the local hydrated Core and universal AI export bundle
   (`estado_tarkoide.md`, `estado_tarkoide.json`, `vista_ia.csv`).
"""

from __future__ import annotations

import csv
import io
import json
import os
import re
import socket
import time
from dataclasses import asdict, dataclass
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Dict, List, Optional

from .consolidator import TarkoideConsolidator
from .hydrator import hydrate_from_sync_folder
from .merger import run_merge_from_sync_folder
from .store import find_sync_folder, load_latest_snapshot

try:
    import winreg  # type: ignore[import-not-found]
except ImportError:
    winreg = None


def default_ai_exports_dir() -> Path:
    env_dir = os.environ.get("TARKOIDE_AI_EXPORTS_DIR")
    if env_dir:
        return Path(env_dir)
    local_app = os.environ.get("LOCALAPPDATA")
    if local_app:
        return Path(local_app) / "TarkoideAI" / "exports"
    return Path.home() / ".cache" / "tarkoide_ai" / "exports"


def default_status_file() -> Path:
    local_app = os.environ.get("LOCALAPPDATA")
    if local_app:
        return Path(local_app) / "TarkoideAI" / "multi_pc_status.json"
    return Path.home() / ".cache" / "tarkoide_ai" / "multi_pc_status.json"


def find_eft_logs_root(explicit_path: Optional[str] = None) -> Optional[Path]:
    """Auto-detect Escape from Tarkov Logs folder on any Windows PC (Steam or BSG)."""
    if explicit_path:
        p = Path(explicit_path)
        return p if p.is_dir() else None

    env_dir = os.environ.get("TARKOIDE_LOGS_DIR")
    if env_dir:
        p = Path(env_dir)
        if p.is_dir():
            return p

    steam_roots: List[Path] = []
    if winreg is not None:
        reg_paths = [
            (winreg.HKEY_CURRENT_USER, r"Software\Valve\Steam"),
            (winreg.HKEY_LOCAL_MACHINE, r"SOFTWARE\WOW6432Node\Valve\Steam"),
            (winreg.HKEY_LOCAL_MACHINE, r"SOFTWARE\Valve\Steam"),
        ]
        for hive, subkey in reg_paths:
            try:
                with winreg.OpenKey(hive, subkey) as key:
                    for val_name in ("SteamPath", "InstallPath"):
                        try:
                            val, _ = winreg.QueryValueEx(key, val_name)
                            if val and Path(val).is_dir():
                                p = Path(val).resolve()
                                if p not in steam_roots:
                                    steam_roots.append(p)
                        except OSError:
                            continue
            except OSError:
                continue

    libraries: List[Path] = list(steam_roots)
    for root in list(steam_roots):
        vdf = root / "steamapps" / "libraryfolders.vdf"
        if vdf.is_file():
            try:
                txt = vdf.read_text(encoding="utf-8", errors="ignore")
                for m in re.finditer(r'(?m)^\s*"path"\s+"([^"\r\n]+)"', txt):
                    lib = Path(m.group(1).replace("\\\\", "\\"))
                    if lib.is_dir() and lib not in libraries:
                        libraries.append(lib)
            except OSError:
                continue

    candidates: List[Path] = []
    for lib in libraries:
        for rel in (
            r"steamapps\common\Escape from Tarkov\build\Logs",
            r"steamapps\common\Escape from Tarkov\Logs",
        ):
            c = lib / rel
            if c.is_dir() and c not in candidates:
                candidates.append(c)

    # Check standard BSG Launcher paths & Uninstall registry
    if winreg is not None:
        for subkey in (
            r"SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\EscapeFromTarkov",
            r"SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\EscapeFromTarkov",
        ):
            try:
                with winreg.OpenKey(winreg.HKEY_LOCAL_MACHINE, subkey) as key:
                    val, _ = winreg.QueryValueEx(key, "InstallLocation")
                    if val:
                        for sub in ("build\\Logs", "Logs"):
                            c = Path(val) / sub
                            if c.is_dir() and c not in candidates:
                                candidates.append(c)
            except OSError:
                continue

    for static in (
        r"C:\Battlestate Games\Escape from Tarkov\Logs",
        r"C:\Battlestate Games\EFT\Logs",
        r"D:\Battlestate Games\Escape from Tarkov\Logs",
        r"D:\Battlestate Games\EFT\Logs",
    ):
        c = Path(static)
        if c.is_dir() and c not in candidates:
            candidates.append(c)

    return candidates[0] if candidates else None


def build_vista_ia_rows(consolidator: TarkoideConsolidator) -> List[List[Any]]:
    """Build clean flat tabular rows suitable for Google Sheets (`T2_VistaIA`) or CSV."""
    header = [
        "Modo",
        "MisionID",
        "Nombre",
        "Estado",
        "Comerciante",
        "MapaPrincipal",
        "Mapas",
        "Kappa",
        "NivelMin",
        "DesbloqueaCadena",
        "UltimoEvento",
        "TotalEventos",
        "Wiki",
    ]

    unlock_map: Dict[tuple, int] = {}
    for mode in ("Regular", "PvpSeason"):
        prio = consolidator.prioritize_quests(mode=mode, limit=500)
        for item in prio.get("prioritized") or []:
            unlock_map[(mode, item["quest_id"])] = int(item.get("total_chain_unlocks", 0))

    rows: List[List[Any]] = [header]
    for q in consolidator.list_quests(limit=5000):
        mode = q["mode"]
        qid = q["quest_id"]
        kappa = "Si" if q["kappa_required"] is True else ("No" if q["kappa_required"] is False else "")
        rows.append(
            [
                mode,
                qid,
                q["name"],
                q["status"],
                q["trader"],
                q["primary_map"],
                ", ".join(q.get("maps") or []),
                kappa,
                "" if q["min_level"] is None else q["min_level"],
                unlock_map.get((mode, qid), 0),
                q["last_event_time"],
                q["event_count"],
                q["wiki_link"],
            ]
        )
    return rows


def find_drive_ai_folder() -> Optional[Path]:
    """Locate or create a clean `Tarkoide_IA` folder in local Google Drive (NEVER inside TarkoideSync)."""
    import string

    for letter in string.ascii_uppercase:
        root = Path(f"{letter}:\\")
        if not root.exists():
            continue
        for drive_dir in ("Mi unidad", "My Drive"):
            base = root / drive_dir
            if base.is_dir():
                target = base / "Tarkoide_IA"
                try:
                    target.mkdir(parents=True, exist_ok=True)
                    return target
                except OSError:
                    continue
    return None


def export_universal_ai_bundle(
    consolidator: TarkoideConsolidator,
    export_dir: Path,
    also_sync_drive_ai: bool = True,
) -> Dict[str, Any]:
    """Write universal, AI-agnostic snapshot files (Markdown, JSON, CSV) atomically.

    Also mirrors `TARKOIDE_Estado_IA.md` and `TARKOIDE_VistaIA.csv` to `Google Drive/Tarkoide_IA`
    (never touching TarkoideSync) so Gemini, ChatGPT, Claude, and DeepSeek on web/mobile
    always have the latest progress ready to read or attach.
    """
    export_dir = Path(export_dir)
    export_dir.mkdir(parents=True, exist_ok=True)

    summary = consolidator.get_summary()
    md_text = build_ai_prompt_brief(consolidator)
    json_payload = {
        "generated_utc": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "host": socket.gethostname(),
        "summary": summary,
        "modes": {
            mode: {
                "raid_plan": consolidator.plan_raid(mode=mode),
                "prioritized_top_20": consolidator.prioritize_quests(mode=mode, limit=20),
                "items_to_keep_fir": consolidator.items_to_keep(mode=mode, fir_only=True),
                "recent_7d": consolidator.recent_progress(days=7, mode=mode),
                "active_quests": consolidator.list_quests(
                    mode=mode, status="Activa", include_objectives=False, limit=500
                ),
            }
            for mode in sorted(summary.get("modes", {}).keys())
        },
    }

    rows = build_vista_ia_rows(consolidator)
    csv_buf = io.StringIO()
    writer = csv.writer(csv_buf)
    writer.writerows(rows)
    csv_text = csv_buf.getvalue()

    md_path = export_dir / "estado_tarkoide.md"
    json_path = export_dir / "estado_tarkoide.json"
    csv_path = export_dir / "vista_ia.csv"

    md_path.write_text(md_text, encoding="utf-8")
    json_path.write_text(
        json.dumps(json_payload, ensure_ascii=False, indent=2), encoding="utf-8"
    )
    csv_path.write_text(csv_text, encoding="utf-8-sig")

    drive_ai_md: Optional[str] = None
    drive_ai_csv: Optional[str] = None
    skip_drive_mirror = False
    if also_sync_drive_ai:
        try:
            from .config import load_config

            # When direct Google OAuth is active, Drive API uploads the single canonical TARKOIDE_Estado_IA.md
            skip_drive_mirror = load_config().sync_backend == "google_oauth"
        except Exception:  # noqa: BLE001
            skip_drive_mirror = False
    if also_sync_drive_ai and not skip_drive_mirror:
        drive_ai_dir = find_drive_ai_folder()
        if drive_ai_dir is not None and "tarkoidesync" not in str(drive_ai_dir).lower():
            try:
                d_md = drive_ai_dir / "TARKOIDE_Estado_IA.md"
                d_csv = drive_ai_dir / "TARKOIDE_VistaIA.csv"
                d_md.write_text(md_text, encoding="utf-8")
                d_csv.write_text(csv_text, encoding="utf-8-sig")
                drive_ai_md = str(d_md)
                drive_ai_csv = str(d_csv)
            except OSError:
                pass

    return {
        "export_dir": str(export_dir),
        "markdown": str(md_path),
        "json": str(json_path),
        "csv": str(csv_path),
        "drive_ai_markdown": drive_ai_md,
        "drive_ai_csv": drive_ai_csv,
        "vista_ia_rows": len(rows) - 1,
    }


def build_ai_prompt_brief(
    consolidator: TarkoideConsolidator, mode: Optional[str] = None
) -> str:
    """Build a ready-to-paste compact context prompt usable in DeepSeek, ChatGPT, Claude, or Gemini."""
    base_md = consolidator.export_brief_markdown(mode=mode)
    target_modes = [mode] if mode else sorted(consolidator.get_summary().get("modes", {}).keys())
    extra: List[str] = [
        "<!-- TARKOIDE: Pegá o adjuntá este archivo en ChatGPT, Claude, Gemini o DeepSeek -->",
        "Usá estos datos reales de mi progreso en Escape from Tarkov (generados automáticamente por TARKOIDE) para responder mis preguntas sobre raids, prioridades e ítems a conservar. No inventes misiones ni progreso que no figure acá.",
        "",
        base_md.strip(),
        "",
    ]
    for m in target_modes:
        prio = consolidator.prioritize_quests(mode=m, limit=10).get("prioritized") or []
        items = consolidator.items_to_keep(mode=m, fir_only=True).get("items") or []
        if prio:
            extra.append(f"### Top 10 misiones prioritarias ({m})")
            for idx, q in enumerate(prio, 1):
                k = " [KAPPA]" if q.get("kappa_required") else ""
                extra.append(
                    f"{idx}. **{q['name']}** ({q['trader']} · {q['primary_map']}) — desbloquea +{q['total_chain_unlocks']} misiones{k}"
                )
            extra.append("")
        if items:
            extra.append(f"### Ítems Found in Raid a conservar ({m})")
            for it in items[:25]:
                qlist = ", ".join(q["quest_name"] for q in it["quests"][:3])
                extra.append(f"- **{it['item_name']}** x{it['total_count']} ({qlist})")
            extra.append("")
    return "\n".join(extra).strip() + "\n"


@dataclass
class MultiPCStatus:
    checked_utc: str
    host: str
    sync_dir: Optional[str]
    logs_dir: Optional[str]
    cloud_snapshot_sha256: Optional[str]
    cloud_total_events: int
    sheets_receipt_verified: bool
    sheets_imported_utc: Optional[str]
    local_sessions_ok: int
    local_sessions_total: int
    unsynced_local_events: int
    unsynced_by_mode: Dict[str, int]
    action_taken: str
    published_path: Optional[str] = None
    hydrated_core_events: Optional[int] = None
    ai_exports: Optional[Dict[str, Any]] = None


def run_multi_pc_cycle(
    logs_dir: Optional[str] = None,
    sync_dir: Optional[str] = None,
    publish: bool = False,
    hydrate_root: Optional[Path] = None,
    export_dir: Optional[Path] = None,
    write_status: bool = True,
) -> MultiPCStatus:
    """Run one safe multi-PC check/merge/hydrate/export cycle."""
    now_utc = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    host = socket.gethostname()

    resolved_sync = find_sync_folder(sync_dir)
    resolved_logs = find_eft_logs_root(logs_dir)

    if resolved_sync is None:
        raise FileNotFoundError(
            "No se encontro TarkoideSync. Conecta Google Drive o define TARKOIDE_SYNC_DIR."
        )

    snap = load_latest_snapshot(resolved_sync)
    action = "up_to_date"
    published_path: Optional[str] = None
    sessions_ok = 0
    sessions_total = 0
    unsynced = 0
    unsynced_by_mode: Dict[str, int] = {"Regular": 0, "PvpSeason": 0}

    if resolved_logs is not None:
        report, _ = run_merge_from_sync_folder(
            logs_root=resolved_logs,
            sync_dir=str(resolved_sync),
            dry_run=not publish,
        )
        sessions_ok = report.sessions_ok
        sessions_total = report.sessions_total
        unsynced = report.new_events_added
        unsynced_by_mode = dict(report.new_by_mode)
        if report.new_events_added > 0:
            if publish and report.written_path:
                action = f"published_{report.new_events_added}_events"
                published_path = report.written_path
                snap = load_latest_snapshot(resolved_sync)
                unsynced = 0
            else:
                action = f"pending_{report.new_events_added}_events_dry_run"
    else:
        action = "no_local_eft_logs_cloud_only"

    hydrated_events: Optional[int] = None
    if hydrate_root is not None:
        marker = hydrate_from_sync_folder(
            core_dir=Path(hydrate_root) / "Core",
            backups_dir=Path(hydrate_root) / "Backups",
            sync_dir=str(resolved_sync),
        )
        hydrated_events = int(marker["TotalEventos"])

    ai_exports_info: Optional[Dict[str, Any]] = None
    if export_dir is not None:
        consolidator = TarkoideConsolidator.from_sync_folder(
            sync_folder=str(resolved_sync), allow_network_catalog=False
        )
        ai_exports_info = export_universal_ai_bundle(consolidator, Path(export_dir))

    status = MultiPCStatus(
        checked_utc=now_utc,
        host=host,
        sync_dir=str(resolved_sync),
        logs_dir=str(resolved_logs) if resolved_logs else None,
        cloud_snapshot_sha256=snap.snapshot_sha256,
        cloud_total_events=snap.total_events,
        sheets_receipt_verified=snap.receipt is not None,
        sheets_imported_utc=(
            snap.receipt.get("ImportadoUTC") if snap.receipt else None
        ),
        local_sessions_ok=sessions_ok,
        local_sessions_total=sessions_total,
        unsynced_local_events=unsynced,
        unsynced_by_mode=unsynced_by_mode,
        action_taken=action,
        published_path=published_path,
        hydrated_core_events=hydrated_events,
        ai_exports=ai_exports_info,
    )

    if write_status:
        try:
            sf = default_status_file()
            sf.parent.mkdir(parents=True, exist_ok=True)
            sf.write_text(
                json.dumps(asdict(status), ensure_ascii=False, indent=2),
                encoding="utf-8",
            )
        except OSError:
            pass

    return status


def watch_multi_pc(
    interval_seconds: int = 60,
    logs_dir: Optional[str] = None,
    sync_dir: Optional[str] = None,
    publish: bool = False,
    hydrate_root: Optional[Path] = None,
    export_dir: Optional[Path] = None,
    max_cycles: Optional[int] = None,
) -> None:
    """Continuous multi-PC watcher loop (graceful Ctrl+C exit)."""
    cycles = 0
    while True:
        cycles += 1
        try:
            st = run_multi_pc_cycle(
                logs_dir=logs_dir,
                sync_dir=sync_dir,
                publish=publish,
                hydrate_root=hydrate_root,
                export_dir=export_dir,
            )
            print(
                f"[{st.checked_utc}] host={st.host} | cloud={st.cloud_total_events} "
                f"| receipt={st.sheets_receipt_verified} | unsynced={st.unsynced_local_events} "
                f"| action={st.action_taken}",
                flush=True,
            )
        except Exception as exc:  # noqa: BLE001
            print(f"[ERROR] Ciclo multi-PC: {exc}", flush=True)

        if max_cycles is not None and cycles >= max_cycles:
            break
        try:
            time.sleep(max(10, int(interval_seconds)))
        except KeyboardInterrupt:
            print("Watcher multi-PC detenido por el usuario.")
            break
