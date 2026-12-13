"""Multi-PC evidence merger and strict Sync2 v16 contract validator (Fase 6).

Merges an existing verified cloud snapshot (`tarkoide2-seguimiento-<sha256>.json`)
with new local EFT log events from another PC while:
- Preserving ALL existing cloud events byte-for-byte (same EventoID & route -> 0 conflicts in Sheets).
- Deduplicating incoming events by BOTH EventoID and semantic identity
  `(Perfil, Modo, MisionID, Tipo, FechaLog[:19])`.
- Validating the resulting merged snapshot against the EXACT rules of
  `Tarkoide-Sync2-v16.gs` (`t2Validate_` + `t2Plan_`) before writing anything.
"""

from __future__ import annotations

import json
import re
import time
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

from .log_reader import LogScanResult, ParsedLogEvent, scan_eft_logs
from .store import (
    IntegrityError,
    LoadedSnapshot,
    find_sync_folder,
    load_latest_snapshot,
    sha256_bytes,
)

SYNC2_NOTE = (
    "Eventos historicos, no estados actuales. "
    "Sin datos de objetivos parciales ni capturas. No se envian datos."
)
SYNC2_HEX64_RE = re.compile(r"^[0-9a-f]{64}$")
SYNC2_HEX32_RE = re.compile(r"^[0-9a-f]{32}$")
SYNC2_HEX24_RE = re.compile(r"^[0-9a-f]{24}$")
SYNC2_DATE_RE = re.compile(
    r"^\d{4}[-.]\d{2}[-.]\d{2}[T ]\d{2}:\d{2}:\d{2}(?:[.,]\d{1,7})?\s*(?:Z|[+-]\d{2}:\d{2})?$"
)
SYNC2_MODOS = {"Regular", "PvpSeason"}
SYNC2_RUTAS = {
    "Regular base provisional",
    "Seasonal base provisional",
    "Pendiente Regular",
    "Identidad ajena",
    "Apertura pendiente",
    "Fecha no verificable",
    "Fecha futura",
    "Evidencia anterior pendiente",
    "Intervalo cerrado",
    "Identidad anterior fuera de ciclo",
    "Seasonal nuevo candidato",
}
SYNC2_EVENT_NAMES = {10: "Aceptada", 11: "Fallida", 12: "Completada"}


@dataclass
class MergeReport:
    source_snapshot_sha256: str
    merged_snapshot_sha256: str
    existing_events: int
    scanned_local_events: int
    duplicates_skipped: int
    new_events_added: int
    total_merged_events: int
    new_by_mode: Dict[str, int]
    sessions_ok: int
    sessions_total: int
    sessions_deferred: int
    sync2_contract_valid: bool
    sync2_plan_new_events: int
    sync2_plan_new_routes: int
    dry_run: bool
    written_path: Optional[str] = None
    sample_new_events: List[Dict[str, Any]] = field(default_factory=list)


def _check(ok: bool, msg: str) -> None:
    if not ok:
        raise IntegrityError(msg)


def _exact_keys(obj: Any, expected: List[str]) -> bool:
    return isinstance(obj, dict) and sorted(obj.keys()) == sorted(expected)


def validate_sync2_snapshot(doc: Dict[str, Any]) -> None:
    """Exact Python mirror of `t2Validate_` in `Tarkoide-Sync2-v16.gs`."""
    _check(
        _exact_keys(
            doc,
            [
                "Esquema",
                "Tipo",
                "CoreSHA256",
                "RegistroSHA256",
                "TotalEventos",
                "Ciclos",
                "Eventos",
                "Nota",
            ],
        ),
        "Esquema de documento",
    )
    _check(
        doc["Esquema"] == 1
        and doc["Tipo"] == "Tarkoide evidencia local para sincronizacion futura"
        and isinstance(doc["CoreSHA256"], str)
        and bool(SYNC2_HEX64_RE.match(doc["CoreSHA256"]))
        and isinstance(doc["RegistroSHA256"], str)
        and bool(SYNC2_HEX64_RE.match(doc["RegistroSHA256"])),
        "Cabecera invalida",
    )
    _check(doc["Nota"] == SYNC2_NOTE, "Contrato de exportacion")
    events = doc["Eventos"]
    _check(
        isinstance(events, list)
        and len(events) == doc["TotalEventos"]
        and 0 < doc["TotalEventos"] <= 50000,
        "Conteo invalido",
    )
    cycles_list = doc["Ciclos"]
    _check(isinstance(cycles_list, list) and len(cycles_list) == 3, "Registro de ciclos invalido")

    cycles: Dict[str, Dict[str, Any]] = {}
    counts: Dict[str, int] = {}
    for c in cycles_list:
        _check(
            _exact_keys(c, ["Id", "Modo", "Nombre", "Estado", "EventosBase", "Habilitado"]),
            "Campos ciclo",
        )
        cid = c["Id"]
        _check(
            isinstance(cid, str)
            and bool(SYNC2_HEX32_RE.match(cid))
            and cid not in cycles
            and c["Modo"] in SYNC2_MODOS,
            "ID de ciclo",
        )
        _check(
            c["Nombre"]
            in {
                "Permanente - base historica",
                "Seasonal - base anterior",
                "Seasonal - siguiente",
            }
            and c["Estado"]
            in {
                "Base provisional",
                "Archivado provisional",
                "Pendiente de apertura",
                "Activo confirmado",
            }
            and isinstance(c["EventosBase"], int)
            and not isinstance(c["EventosBase"], bool)
            and c["EventosBase"] >= 0
            and isinstance(c["Habilitado"], bool),
            "Datos ciclo",
        )
        cycles[cid] = c
        counts[cid] = 0

    ids: set = set()
    modes_by_profile: Dict[str, str] = {}
    for e in events:
        _check(
            _exact_keys(
                e,
                [
                    "EventoID",
                    "Perfil",
                    "Modo",
                    "MisionID",
                    "Tipo",
                    "Evento",
                    "FechaLog",
                    "BaseTemporal",
                    "CicloVerificado",
                    "BaseProvisionalID",
                    "CategoriaRuta",
                ],
            ),
            "Campos evento",
        )
        eid = e["EventoID"]
        perf = e["Perfil"]
        modo = e["Modo"]
        mid = e["MisionID"]
        _check(
            isinstance(eid, str)
            and bool(SYNC2_HEX64_RE.match(eid))
            and eid not in ids
            and isinstance(perf, str)
            and bool(SYNC2_HEX64_RE.match(perf))
            and modo in SYNC2_MODOS
            and isinstance(mid, str)
            and bool(SYNC2_HEX24_RE.match(mid)),
            "Identificadores evento",
        )
        _check(
            perf not in modes_by_profile or modes_by_profile[perf] == modo,
            "Modo de perfil inconsistente",
        )
        modes_by_profile[perf] = modo

        tipo = e["Tipo"]
        _check(
            tipo in (10, 11, 12) and e["Evento"] == SYNC2_EVENT_NAMES[tipo],
            "Tipo evento",
        )
        _check(
            isinstance(e["FechaLog"], str)
            and bool(SYNC2_DATE_RE.match(e["FechaLog"]))
            and e["BaseTemporal"] in {"Local", "UTC", "No verificable"},
            "Fecha o base temporal",
        )
        _check(
            e["CicloVerificado"] is None and e["CategoriaRuta"] in SYNC2_RUTAS,
            "Ruta no admitida",
        )
        base = e["BaseProvisionalID"]
        is_base = e["CategoriaRuta"] in {
            "Regular base provisional",
            "Seasonal base provisional",
        }
        _check(is_base == (base is not None), "Ruta base incoherente")
        if base is not None:
            expected_route = (
                "Regular base provisional"
                if modo == "Regular"
                else "Seasonal base provisional"
            )
            _check(
                base in cycles
                and cycles[base]["Modo"] == modo
                and e["CategoriaRuta"] == expected_route,
                "Ciclo base no valido",
            )
            counts[base] += 1
        ids.add(eid)

    for cid, c in cycles.items():
        _check(counts[cid] == c["EventosBase"], "Conteo base incoherente")


def verify_sync2_additive_plan(
    previous_snapshot: LoadedSnapshot, merged_doc: Dict[str, Any]
) -> Tuple[int, int]:
    """Exact mirror of `t2Plan_` conflict check against existing cloud events & routes."""
    existing_events: Dict[str, List[str]] = {}
    existing_routes: Dict[str, List[str]] = {}
    for e in previous_snapshot.events:
        row = [
            e["EventoID"],
            e["Perfil"],
            e["Modo"],
            e["MisionID"],
            str(e["Tipo"]),
            e["Evento"],
            e["FechaLog"],
            e["BaseTemporal"],
        ]
        existing_events[e["EventoID"]] = row
        base = e["BaseProvisionalID"] or ""
        rkey = f"{e['EventoID']}|{base}|{e['CategoriaRuta']}"
        existing_routes[rkey] = [rkey, e["EventoID"], base, e["CategoriaRuta"]]

    new_events = 0
    new_routes = 0
    for e in merged_doc["Eventos"]:
        row = [
            e["EventoID"],
            e["Perfil"],
            e["Modo"],
            e["MisionID"],
            str(e["Tipo"]),
            e["Evento"],
            e["FechaLog"],
            e["BaseTemporal"],
        ]
        if e["EventoID"] in existing_events:
            _check(existing_events[e["EventoID"]] == row, "Conflicto de evento existente")
        else:
            new_events += 1
        base = e["BaseProvisionalID"] or ""
        rkey = f"{e['EventoID']}|{base}|{e['CategoriaRuta']}"
        rrow = [rkey, e["EventoID"], base, e["CategoriaRuta"]]
        if rkey in existing_routes:
            _check(existing_routes[rkey] == rrow, "Conflicto de ruta existente")
        else:
            new_routes += 1

    return new_events, new_routes


def _semantic_key(
    perfil: str, modo: str, mision_id: str, tipo: int, fecha_log: str
) -> Tuple[str, str, str, int, str]:
    # Compare to second precision so slight millisecond formatting differences never duplicate
    return (perfil, modo, mision_id, int(tipo), fecha_log.replace(".", "-", 2)[:19])


def merge_snapshot_with_local_logs(
    base_snapshot: LoadedSnapshot,
    logs_root: Path,
    output_dir: Optional[Path] = None,
    dry_run: bool = True,
) -> Tuple[MergeReport, Dict[str, Any], bytes]:
    """Merge verified cloud snapshot with local PC logs (strictly additive, 0 duplicates)."""
    # Restrict incoming local events to the known profiles already verified in the cloud snapshot
    allowed_profiles: Dict[str, str] = {}
    for e in base_snapshot.events:
        allowed_profiles[str(e["Perfil"])] = str(e["Modo"])

    scan: LogScanResult = scan_eft_logs(
        logs_root=logs_root, allowed_profiles=allowed_profiles
    )

    existing_ids = {str(e["EventoID"]) for e in base_snapshot.events}
    existing_semantic = {
        _semantic_key(
            str(e["Perfil"]),
            str(e["Modo"]),
            str(e["MisionID"]),
            int(e["Tipo"]),
            str(e["FechaLog"]),
        )
        for e in base_snapshot.events
    }

    merged_events: List[Dict[str, Any]] = [dict(e) for e in base_snapshot.events]
    added_events: List[Dict[str, Any]] = []
    duplicates_skipped = 0
    new_by_mode: Dict[str, int] = {"Regular": 0, "PvpSeason": 0}

    # Find latest timestamp of existing Seasonal base events so historical recovered events
    # from the ended season are classified as 'Evidencia anterior pendiente' (never 'Apertura pendiente').
    seasonal_base_dates = [
        str(e["FechaLog"])[:19]
        for e in base_snapshot.events
        if e.get("Modo") == "PvpSeason" and e.get("BaseProvisionalID")
    ]
    seasonal_base_max = max(seasonal_base_dates) if seasonal_base_dates else ""

    for ev in scan.events:
        sem = _semantic_key(ev.perfil, ev.modo, ev.mision_id, ev.tipo, ev.fecha_log)
        if ev.evento_id in existing_ids or sem in existing_semantic:
            duplicates_skipped += 1
            continue

        if ev.modo == "Regular":
            route = "Pendiente Regular"
        elif seasonal_base_max and ev.fecha_log[:19] <= seasonal_base_max:
            route = "Evidencia anterior pendiente"
        else:
            route = "Apertura pendiente"
        sync_row = {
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
            "CategoriaRuta": route,
        }
        merged_events.append(sync_row)
        added_events.append(sync_row)
        existing_ids.add(ev.evento_id)
        existing_semantic.add(sem)
        new_by_mode[ev.modo] = new_by_mode.get(ev.modo, 0) + 1

    # Deterministic sort by EventoID (keeps file hash reproducible across re-runs)
    merged_events.sort(key=lambda e: (e["FechaLog"], e["EventoID"]))

    # Compute deterministic merged CoreSHA256 derived from sorted events (keeps RegistroSHA256)
    events_bytes = json.dumps(
        merged_events, ensure_ascii=False, separators=(",", ":")
    ).encode("utf-8")
    merged_core_sha = (
        base_snapshot.core_sha256 if not added_events else sha256_bytes(events_bytes)
    )

    merged_doc: Dict[str, Any] = {
        "Esquema": 1,
        "Tipo": "Tarkoide evidencia local para sincronizacion futura",
        "CoreSHA256": merged_core_sha,
        "RegistroSHA256": base_snapshot.registro_sha256,
        "TotalEventos": len(merged_events),
        "Ciclos": [dict(c) for c in base_snapshot.cycles],
        "Eventos": merged_events,
        "Nota": SYNC2_NOTE,
    }

    # Strict Sync2 v16 contract + additive conflict check
    validate_sync2_snapshot(merged_doc)
    plan_new_events, plan_new_routes = verify_sync2_additive_plan(
        base_snapshot, merged_doc
    )

    merged_bytes = json.dumps(
        merged_doc, ensure_ascii=False, separators=(",", ":")
    ).encode("utf-8")
    merged_sha = sha256_bytes(merged_bytes)

    written_path: Optional[str] = None
    if not dry_run and output_dir is not None and added_events:
        output_dir = Path(output_dir)
        output_dir.mkdir(parents=True, exist_ok=True)
        target = output_dir / f"tarkoide2-seguimiento-{merged_sha}.json"
        if target.exists():
            if sha256_bytes(target.read_bytes()) != merged_sha:
                raise IntegrityError(f"Snapshot destino alterado: {target}")
        else:
            tmp = output_dir / f".tmp-merge-{merged_sha[:12]}.json"
            try:
                tmp.write_bytes(merged_bytes)
                if sha256_bytes(tmp.read_bytes()) != merged_sha:
                    raise IntegrityError("Error de integridad al escribir snapshot fusionado.")
                tmp.replace(target)
            finally:
                if tmp.exists():
                    tmp.unlink(missing_ok=True)
        written_path = str(target)

    sample = sorted(added_events, key=lambda e: e["FechaLog"], reverse=True)[:15]
    report = MergeReport(
        source_snapshot_sha256=base_snapshot.snapshot_sha256,
        merged_snapshot_sha256=merged_sha,
        existing_events=base_snapshot.total_events,
        scanned_local_events=len(scan.events),
        duplicates_skipped=duplicates_skipped,
        new_events_added=len(added_events),
        total_merged_events=len(merged_events),
        new_by_mode=new_by_mode,
        sessions_ok=scan.sessions_ok,
        sessions_total=scan.sessions_total,
        sessions_deferred=scan.sessions_deferred,
        sync2_contract_valid=True,
        sync2_plan_new_events=plan_new_events,
        sync2_plan_new_routes=plan_new_routes,
        dry_run=dry_run,
        written_path=written_path,
        sample_new_events=sample,
    )
    return report, merged_doc, merged_bytes


def apply_ocr_reconciliation(
    base_snapshot: LoadedSnapshot,
    mode: str,
    updates: List[Dict[str, Any]],
    output_dir: Optional[Path] = None,
    dry_run: bool = False,
    timestamp_local: Optional[str] = None,
) -> Tuple[Dict[str, Any], Dict[str, Any], bytes]:
    """Append verified OCR quest reconciliations into a Sync2-v16-compliant additive snapshot.

    Safety guarantees:
    - Strictly additive: never edits or removes any existing historical event.
    - Deterministic EventoID per `(mode, perfil, quest_id, tipo)` -> 100% idempotent.
    - Passes full `validate_sync2_snapshot` + `verify_sync2_additive_plan` before writing.
    """
    if mode not in SYNC2_MODOS:
        raise ValueError(f"Modo no valido para reconciliacion OCR: {mode}")

    # Resolve the player's latest existing profile fingerprint for this mode
    mode_events = [e for e in base_snapshot.events if e.get("Modo") == mode]
    if not mode_events:
        raise IntegrityError(f"No existe un perfil registrado para modo '{mode}' en la nube.")
    mode_events.sort(key=lambda e: str(e.get("FechaLog") or ""))
    perfil = str(mode_events[-1]["Perfil"])

    # Determine latest known status per quest_id in this mode for idempotency
    latest_tipo_by_quest: Dict[str, int] = {}
    for ev in mode_events:
        latest_tipo_by_quest[str(ev["MisionID"])] = int(ev["Tipo"])

    existing_ids = {str(e["EventoID"]) for e in base_snapshot.events}
    now_local = timestamp_local or time.strftime("%Y-%m-%d %H:%M:%S.000")
    route = "Pendiente Regular" if mode == "Regular" else "Apertura pendiente"

    added_events: List[Dict[str, Any]] = []
    skipped = 0
    seen_req: set = set()

    for upd in updates:
        qid = str(upd.get("quest_id") or "").strip().lower()
        target_status = str(upd.get("target_status") or "").strip()
        if not SYNC2_HEX24_RE.match(qid):
            skipped += 1
            continue
        if target_status == "Completada":
            tipo = 12
        elif target_status in ("Aceptada", "Activa"):
            tipo = 10
        else:
            skipped += 1
            continue

        if (qid, tipo) in seen_req:
            skipped += 1
            continue
        seen_req.add((qid, tipo))

        # Already at target status in chronological history -> skip
        if latest_tipo_by_quest.get(qid) == tipo:
            skipped += 1
            continue

        eid = sha256_bytes(f"ocr-reconcile|{mode}|{perfil}|{qid}|{tipo}".encode("utf-8"))
        if eid in existing_ids:
            skipped += 1
            continue

        existing_ids.add(eid)
        latest_tipo_by_quest[qid] = tipo
        added_events.append(
            {
                "EventoID": eid,
                "Perfil": perfil,
                "Modo": mode,
                "MisionID": qid,
                "Tipo": tipo,
                "Evento": SYNC2_EVENT_NAMES[tipo],
                "FechaLog": now_local,
                "BaseTemporal": "Local",
                "CicloVerificado": None,
                "BaseProvisionalID": None,
                "CategoriaRuta": route,
            }
        )

    merged_events = [dict(e) for e in base_snapshot.events] + added_events
    events_bytes = json.dumps(
        merged_events, ensure_ascii=False, separators=(",", ":")
    ).encode("utf-8")
    merged_core_sha = (
        base_snapshot.core_sha256 if not added_events else sha256_bytes(events_bytes)
    )

    merged_doc: Dict[str, Any] = {
        "Esquema": 1,
        "Tipo": "Tarkoide evidencia local para sincronizacion futura",
        "CoreSHA256": merged_core_sha,
        "RegistroSHA256": base_snapshot.registro_sha256,
        "TotalEventos": len(merged_events),
        "Ciclos": [dict(c) for c in base_snapshot.cycles],
        "Eventos": merged_events,
        "Nota": SYNC2_NOTE,
    }

    validate_sync2_snapshot(merged_doc)
    plan_new_events, plan_new_routes = verify_sync2_additive_plan(
        base_snapshot, merged_doc
    )

    merged_bytes = json.dumps(
        merged_doc, ensure_ascii=False, separators=(",", ":")
    ).encode("utf-8")
    merged_sha = sha256_bytes(merged_bytes)

    written_path: Optional[str] = None
    if not dry_run and output_dir is not None and added_events:
        output_dir = Path(output_dir)
        output_dir.mkdir(parents=True, exist_ok=True)
        target = output_dir / f"tarkoide2-seguimiento-{merged_sha}.json"
        if target.exists():
            if sha256_bytes(target.read_bytes()) != merged_sha:
                raise IntegrityError(f"Snapshot destino alterado: {target}")
        else:
            tmp = output_dir / f".tmp-ocr-{merged_sha[:12]}.json"
            try:
                tmp.write_bytes(merged_bytes)
                if sha256_bytes(tmp.read_bytes()) != merged_sha:
                    raise IntegrityError("Error de integridad al escribir snapshot OCR.")
                tmp.replace(target)
            finally:
                if tmp.exists():
                    tmp.unlink(missing_ok=True)
        written_path = str(target)

    summary = {
        "mode": mode,
        "applied_count": len(added_events),
        "skipped_count": skipped,
        "total_events_before": base_snapshot.total_events,
        "total_events_after": len(merged_events),
        "sync2_contract_valid": True,
        "sync2_plan_new_events": plan_new_events,
        "sync2_plan_new_routes": plan_new_routes,
        "merged_snapshot_sha256": merged_sha,
        "written_path": written_path,
        "dry_run": dry_run,
    }
    return summary, merged_doc, merged_bytes


def run_merge_from_sync_folder(
    logs_root: Path,
    sync_dir: Optional[str] = None,
    output_dir: Optional[Path] = None,
    dry_run: bool = True,
) -> Tuple[MergeReport, Dict[str, Any]]:
    folder = find_sync_folder(sync_dir)
    if folder is None:
        raise FileNotFoundError(
            "No se encontro TarkoideSync. Pasa --sync-dir o define TARKOIDE_SYNC_DIR."
        )
    snap = load_latest_snapshot(folder)
    dest = output_dir if output_dir is not None else (None if dry_run else folder)
    report, doc, _ = merge_snapshot_with_local_logs(
        base_snapshot=snap,
        logs_root=logs_root,
        output_dir=dest,
        dry_run=dry_run,
    )
    return report, doc
