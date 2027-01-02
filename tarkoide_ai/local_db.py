"""Autonomous local-first JSON database & portable backup engine for TARKOIDE.

Allows TARKOIDE to operate 100% standalone with ZERO Google account or cloud dependency:
- Stores append-only quest events atomically in `local_db.json` inside `default_app_data_dir()`
  (automatically portable inside `TarkoideData/local_db.json` when Portable Mode is active).
- Enforces the exact same fail-closed Multi-PC / Shared-PC Account Guard and Operational
  daily/weekly quest filtering as Google Sheets direct sync.
- Supports OCR & TarkovTracker additive reconciliation directly into `local_db.json`.
- Supports 1-click portable `.json` backup export and strictly additive deduplicated import.
"""

from __future__ import annotations

import json
import re
import time
from pathlib import Path
from typing import Any, Dict, List, Optional, Set, Tuple

from .config import default_app_data_dir
from .log_reader import evaluate_profile_guard, scan_eft_logs
from .store import LoadedSnapshot, sha256_bytes

HEX24_RE = re.compile(r"^[0-9a-f]{24}$")
EVENT_NAMES = {10: "Aceptada", 11: "Fallida", 12: "Completada"}


def local_db_file_path(app_dir: Optional[Path] = None) -> Path:
    return (app_dir or default_app_data_dir()) / "local_db.json"


def _semantic_key(ev: Dict[str, Any]) -> Tuple[str, str, str, int, str]:
    return (
        str(ev.get("Perfil") or ""),
        str(ev.get("Modo") or ""),
        str(ev.get("MisionID") or ""),
        int(ev.get("Tipo") or 0),
        str(ev.get("FechaLog") or "").replace(".", "-", 2)[:19],
    )


def _normalize_event_dict(
    ev: Dict[str, Any], default_route: str = "Base local autonoma"
) -> Optional[Dict[str, Any]]:
    if not isinstance(ev, dict):
        return None
    eid = str(ev.get("EventoID") or "").strip()
    perf = str(ev.get("Perfil") or "").strip()
    modo = str(ev.get("Modo") or "").strip()
    mid = str(ev.get("MisionID") or "").strip()
    try:
        tipo = int(ev.get("Tipo") or 0)
    except (TypeError, ValueError):
        return None
    fecha = str(ev.get("FechaLog") or "").strip()
    if not (eid and perf and modo and mid and tipo in EVENT_NAMES):
        return None
    return {
        "EventoID": eid,
        "Perfil": perf,
        "Modo": modo,
        "MisionID": mid,
        "Tipo": tipo,
        "Evento": str(ev.get("Evento") or EVENT_NAMES.get(tipo, "")).strip(),
        "FechaLog": fecha,
        "BaseTemporal": str(ev.get("BaseTemporal") or "Local").strip() or "Local",
        "CicloVerificado": ev.get("CicloVerificado"),
        "BaseProvisionalID": ev.get("BaseProvisionalID"),
        "CategoriaRuta": str(ev.get("CategoriaRuta") or default_route).strip() or default_route,
    }


def empty_local_snapshot(app_dir: Optional[Path] = None) -> LoadedSnapshot:
    path = local_db_file_path(app_dir)
    digest = sha256_bytes(b"[]")
    return LoadedSnapshot(
        source_type="local_db",
        source_path=str(path),
        snapshot_sha256=digest,
        core_sha256=digest,
        registro_sha256=digest,
        total_events=0,
        cycles=[],
        events=[],
        receipt=None,
    )


def load_local_db_snapshot(
    app_dir: Optional[Path] = None,
    create_empty_fallback: bool = False,
) -> Optional[LoadedSnapshot]:
    """Load `local_db.json` if present and valid; optionally return an empty snapshot."""
    path = local_db_file_path(app_dir)
    if not path.is_file():
        return empty_local_snapshot(app_dir) if create_empty_fallback else None
    try:
        raw = path.read_bytes()
        doc = json.loads(raw.decode("utf-8-sig"))
        if not isinstance(doc, dict):
            return empty_local_snapshot(app_dir) if create_empty_fallback else None
        events = doc.get("Eventos")
        if not isinstance(events, list):
            return empty_local_snapshot(app_dir) if create_empty_fallback else None
        digest = sha256_bytes(raw)
        return LoadedSnapshot(
            source_type="local_db",
            source_path=str(path),
            snapshot_sha256=str(doc.get("CoreSHA256") or digest),
            core_sha256=str(doc.get("CoreSHA256") or digest),
            registro_sha256=str(doc.get("RegistroSHA256") or digest),
            total_events=len(events),
            cycles=list(doc.get("Ciclos") or []),
            events=events,
            receipt=None,
        )
    except (OSError, json.JSONDecodeError):
        return empty_local_snapshot(app_dir) if create_empty_fallback else None


def save_local_db_snapshot(
    events: List[Dict[str, Any]],
    app_dir: Optional[Path] = None,
    cycles: Optional[List[Dict[str, Any]]] = None,
    profile: Optional[Dict[str, Any]] = None,
) -> LoadedSnapshot:
    """Persist events atomically to `local_db.json`."""
    path = local_db_file_path(app_dir)
    path.parent.mkdir(parents=True, exist_ok=True)
    now_utc = time.strftime("%Y-%m-%dT%H:%M:%S.000Z", time.gmtime())
    canonical_bytes = json.dumps(
        events, ensure_ascii=False, separators=(",", ":")
    ).encode("utf-8")
    digest = sha256_bytes(canonical_bytes)
    doc: Dict[str, Any] = {
        "Esquema": 1,
        "Tipo": "Tarkoide base local autonoma",
        "SourcePath": str(path),
        "CoreSHA256": digest,
        "RegistroSHA256": digest,
        "TotalEventos": len(events),
        "ActualizadoUTC": now_utc,
        "Ciclos": list(cycles or []),
        "Eventos": events,
    }
    if profile:
        doc["PerfilPMC"] = dict(profile)
    tmp = path.with_suffix(".tmp")
    tmp.write_text(json.dumps(doc, ensure_ascii=False), encoding="utf-8")
    tmp.replace(path)
    return LoadedSnapshot(
        source_type="local_db",
        source_path=str(path),
        snapshot_sha256=digest,
        core_sha256=digest,
        registro_sha256=digest,
        total_events=len(events),
        cycles=list(cycles or []),
        events=events,
        receipt=None,
    )


def sync_local_logs_to_local_db(
    logs_root: Optional[Path] = None,
    app_dir: Optional[Path] = None,
    trusted_profiles: Optional[Dict[str, str]] = None,
    ignored_profiles: Optional[List[str]] = None,
    valid_quest_ids: Optional[Set[str]] = None,
    dry_run: bool = False,
    seed_events: Optional[List[Dict[str, Any]]] = None,
) -> Dict[str, Any]:
    """Scan local EFT logs and append new verified events directly into `local_db.json`."""
    existing_snap = load_local_db_snapshot(app_dir, create_empty_fallback=True)
    assert existing_snap is not None
    base_events: List[Dict[str, Any]] = list(existing_snap.events)
    events_before = len(base_events)

    existing_ids = {str(e["EventoID"]) for e in base_events if e.get("EventoID")}
    existing_sem = {_semantic_key(e) for e in base_events}

    new_events: List[Dict[str, Any]] = []
    skipped = 0
    scanned = 0
    operational_skipped = 0
    sessions_ok = 0
    sessions_total = 0

    if seed_events:
        for raw_ev in seed_events:
            norm = _normalize_event_dict(raw_ev, default_route="Migrado a base local")
            if norm is None:
                continue
            sem = _semantic_key(norm)
            if norm["EventoID"] in existing_ids or sem in existing_sem:
                skipped += 1
                continue
            existing_ids.add(norm["EventoID"])
            existing_sem.add(sem)
            new_events.append(norm)

    guard_report: Dict[str, Any] = {
        "status": "no_logs",
        "needs_selection": False,
        "local_accounts": [],
        "matched_accounts_count": 0,
        "foreign_accounts_count": 0,
        "unacknowledged_foreign_count": 0,
        "blocked_events_count": 0,
        "message": "No se detectaron logs locales de Escape from Tarkov en esta PC.",
    }

    if logs_root is not None and Path(logs_root).is_dir():
        known_events = base_events + new_events
        known_profiles = {
            str(e["Perfil"]): str(e["Modo"])
            for e in known_events
            if e.get("Perfil") and e.get("Modo")
        }
        discovery = scan_eft_logs(Path(logs_root), allowed_profiles=None)
        sessions_ok = discovery.sessions_ok
        sessions_total = discovery.sessions_total
        guard_report = dict(
            evaluate_profile_guard(
                local_accounts=discovery.accounts_summary,
                cloud_profiles=known_profiles,
                trusted_profiles=trusted_profiles,
                ignored_profiles=ignored_profiles,
            )
        )
        eff_allowed = guard_report.get("effective_allowed_profiles")
        if eff_allowed is None:
            allowed_events = discovery.events
            blocked_count = 0
        else:
            allowed_events = []
            blocked_count = 0
            for ev in discovery.events:
                if ev.perfil in eff_allowed and eff_allowed[ev.perfil] == ev.modo:
                    allowed_events.append(ev)
                else:
                    blocked_count += 1
        guard_report["blocked_events_count"] = blocked_count
        scanned = len(allowed_events)

        for ev in allowed_events:
            if valid_quest_ids and ev.mision_id.lower() not in valid_quest_ids:
                operational_skipped += 1
                continue
            sem = (
                ev.perfil,
                ev.modo,
                ev.mision_id,
                ev.tipo,
                ev.fecha_log.replace(".", "-", 2)[:19],
            )
            if ev.evento_id in existing_ids or sem in existing_sem:
                skipped += 1
                continue
            existing_ids.add(ev.evento_id)
            existing_sem.add(sem)
            new_events.append(
                {
                    "EventoID": ev.evento_id,
                    "Perfil": ev.perfil,
                    "Modo": ev.modo,
                    "MisionID": ev.mision_id,
                    "Tipo": ev.tipo,
                    "Evento": ev.evento,
                    "FechaLog": ev.fecha_log,
                    "BaseTemporal": ev.base_temporal,
                    "CicloVerificado": None,
                    "BaseProvisionalID": None,
                    "CategoriaRuta": "Base local autonoma",
                }
            )

    combined_events = base_events + new_events
    db_path = local_db_file_path(app_dir)
    saved_snap = existing_snap
    if not dry_run and (new_events or not db_path.is_file()):
        saved_snap = save_local_db_snapshot(
            combined_events, app_dir=app_dir, cycles=existing_snap.cycles
        )

    return {
        "backend": "local",
        "local_db_path": str(db_path),
        "snapshot_sha256": saved_snap.snapshot_sha256,
        "events_before": events_before,
        "local_events_scanned": scanned,
        "operational_skipped": operational_skipped,
        "duplicates_skipped": skipped,
        "events_appended": len(new_events),
        "total_events_after": len(combined_events),
        "sessions_ok": sessions_ok,
        "sessions_total": sessions_total,
        "dry_run": dry_run,
        "account_guard": {
            "status": guard_report.get("status", "ok"),
            "needs_selection": bool(guard_report.get("needs_selection", False)),
            "matched_accounts_count": int(guard_report.get("matched_accounts_count", 0)),
            "foreign_accounts_count": int(guard_report.get("foreign_accounts_count", 0)),
            "unacknowledged_foreign_count": int(
                guard_report.get("unacknowledged_foreign_count", 0)
            ),
            "blocked_events_count": int(guard_report.get("blocked_events_count", 0)),
            "local_accounts": guard_report.get("local_accounts") or [],
            "message": str(guard_report.get("message") or ""),
        },
    }


def apply_ocr_reconciliation_to_local_db(
    mode: str,
    updates: List[Dict[str, Any]],
    app_dir: Optional[Path] = None,
    dry_run: bool = False,
    timestamp_local: Optional[str] = None,
    cycle_cutoff: Optional[str] = None,
) -> Dict[str, Any]:
    """Apply verified OCR or TarkovTracker quest updates additively into `local_db.json`."""
    if mode not in ("Regular", "PvpSeason"):
        raise ValueError(f"Modo no valido para reconciliacion local: {mode}")

    existing_snap = load_local_db_snapshot(app_dir, create_empty_fallback=True)
    assert existing_snap is not None
    base_events = list(existing_snap.events)

    mode_events = sorted(
        [e for e in base_events if e.get("Modo") == mode],
        key=lambda e: str(e.get("FechaLog") or ""),
    )
    if mode_events:
        perfil = str(mode_events[-1]["Perfil"])
    else:
        perfil = sha256_bytes(f"local-only|{mode}".encode("utf-8"))

    cut_clean = str(cycle_cutoff or "").strip()
    active_mode_events = (
        [e for e in mode_events if str(e.get("FechaLog") or "") >= cut_clean]
        if cut_clean
        else mode_events
    )
    latest_tipo_by_quest: Dict[str, int] = {
        str(ev["MisionID"]): int(ev["Tipo"]) for ev in active_mode_events
    }
    existing_ids = {str(e["EventoID"]) for e in base_events if e.get("EventoID")}
    now_local = timestamp_local or time.strftime("%Y-%m-%d %H:%M:%S.000")

    new_events: List[Dict[str, Any]] = []
    skipped = 0
    seen_req: set = set()

    for upd in updates:
        qid = str(upd.get("quest_id") or "").strip().lower()
        target_status = str(upd.get("target_status") or "").strip()
        if not HEX24_RE.match(qid):
            skipped += 1
            continue
        if target_status == "Completada":
            tipo, ev_name = 12, "Completada"
        elif target_status in ("Aceptada", "Activa"):
            tipo, ev_name = 10, "Aceptada"
        else:
            skipped += 1
            continue

        if (qid, tipo) in seen_req or latest_tipo_by_quest.get(qid) == tipo:
            skipped += 1
            continue
        seen_req.add((qid, tipo))

        eid_seed = (
            f"ocr-reconcile|{mode}|{perfil}|{qid}|{tipo}|{cut_clean}"
            if cut_clean
            else f"ocr-reconcile|{mode}|{perfil}|{qid}|{tipo}"
        )
        eid = sha256_bytes(eid_seed.encode("utf-8"))
        if eid in existing_ids:
            skipped += 1
            continue
        existing_ids.add(eid)
        latest_tipo_by_quest[qid] = tipo

        new_events.append(
            {
                "EventoID": eid,
                "Perfil": perfil,
                "Modo": mode,
                "MisionID": qid,
                "Tipo": tipo,
                "Evento": ev_name,
                "FechaLog": now_local,
                "BaseTemporal": "Local",
                "CicloVerificado": None,
                "BaseProvisionalID": None,
                "CategoriaRuta": "OCR / App Base Local",
            }
        )

    combined_events = base_events + new_events
    db_path = local_db_file_path(app_dir)
    if not dry_run and new_events:
        save_local_db_snapshot(
            combined_events, app_dir=app_dir, cycles=existing_snap.cycles
        )

    return {
        "mode": mode,
        "backend": "local",
        "local_db_path": str(db_path),
        "applied_count": len(new_events),
        "skipped_count": skipped,
        "total_events_before": len(base_events),
        "total_events_after": len(combined_events),
        "sync2_contract_valid": True,
        "dry_run": dry_run,
    }


def export_local_db_backup(
    app_dir: Optional[Path] = None,
    profile: Optional[Dict[str, Any]] = None,
    fallback_events: Optional[List[Dict[str, Any]]] = None,
    mode_reset_at: Optional[Dict[str, str]] = None,
    mode_profiles: Optional[Dict[str, Dict[str, Any]]] = None,
) -> Dict[str, Any]:
    """Build a self-contained portable JSON backup document for sharing or migrating across PCs."""
    snap = load_local_db_snapshot(app_dir, create_empty_fallback=False)
    events = list(snap.events) if (snap is not None and snap.events) else list(fallback_events or [])
    canonical = json.dumps(events, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    now_utc = time.strftime("%Y-%m-%dT%H:%M:%S.000Z", time.gmtime())
    return {
        "Esquema": 1,
        "Tipo": "Tarkoide Backup Portable v1",
        "ExportadoUTC": now_utc,
        "TotalEventos": len(events),
        "BackupSHA256": sha256_bytes(canonical),
        "PerfilPMC": dict(profile or {}),
        "PerfilesPorModo": dict(mode_profiles or {}),
        "ModeResetAt": dict(mode_reset_at or {}),
        "Eventos": events,
    }


def import_local_db_backup(
    backup_doc: Dict[str, Any],
    app_dir: Optional[Path] = None,
    dry_run: bool = False,
) -> Dict[str, Any]:
    """Merge a portable `.json` backup strictly additively into `local_db.json` (0 duplicates)."""
    if not isinstance(backup_doc, dict) or not isinstance(backup_doc.get("Eventos"), list):
        raise ValueError("El archivo de respaldo no tiene una lista valida de 'Eventos'.")

    existing_snap = load_local_db_snapshot(app_dir, create_empty_fallback=True)
    assert existing_snap is not None
    base_events = list(existing_snap.events)
    existing_ids = {str(e["EventoID"]) for e in base_events if e.get("EventoID")}
    existing_sem = {_semantic_key(e) for e in base_events}

    imported: List[Dict[str, Any]] = []
    skipped = 0
    for raw_ev in backup_doc.get("Eventos") or []:
        norm = _normalize_event_dict(raw_ev, default_route="Importado desde backup")
        if norm is None:
            skipped += 1
            continue
        sem = _semantic_key(norm)
        if norm["EventoID"] in existing_ids or sem in existing_sem:
            skipped += 1
            continue
        existing_ids.add(norm["EventoID"])
        existing_sem.add(sem)
        imported.append(norm)

    combined_events = base_events + imported
    if not dry_run and (imported or not local_db_file_path(app_dir).is_file()):
        save_local_db_snapshot(
            combined_events,
            app_dir=app_dir,
            cycles=existing_snap.cycles,
            profile=backup_doc.get("PerfilPMC") if isinstance(backup_doc.get("PerfilPMC"), dict) else None,
        )

    restored_profile = (
        dict(backup_doc["PerfilPMC"])
        if isinstance(backup_doc.get("PerfilPMC"), dict)
        else {}
    )
    restored_mode_profiles = (
        {
            str(k): dict(v)
            for k, v in backup_doc["PerfilesPorModo"].items()
            if k in ("Regular", "PvpSeason") and isinstance(v, dict)
        }
        if isinstance(backup_doc.get("PerfilesPorModo"), dict)
        else {}
    )
    restored_resets = (
        {
            str(k): str(v).strip()
            for k, v in backup_doc["ModeResetAt"].items()
            if k in ("Regular", "PvpSeason") and str(v or "").strip()
        }
        if isinstance(backup_doc.get("ModeResetAt"), dict)
        else {}
    )
    return {
        "imported_count": len(imported),
        "duplicates_skipped": skipped,
        "total_events_before": len(base_events),
        "total_events_after": len(combined_events),
        "local_db_path": str(local_db_file_path(app_dir)),
        "restored_profile": restored_profile,
        "restored_mode_profiles": restored_mode_profiles,
        "restored_mode_reset_at": restored_resets,
        "dry_run": dry_run,
    }
