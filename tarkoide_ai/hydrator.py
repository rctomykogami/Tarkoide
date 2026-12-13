"""Cloud-to-Core Hydrator for TARKOIDE (Fase 6 — Caso 1: PC nueva).

Reconstructs a schema-valid, SHA-256-verified local Core (`evidencia-v1.json`,
`ciclos-v1.json`, `almacen.lock`, and pre-wipe base snapshot `manifest.json`)
from a verified `TarkoideSync` snapshot (`tarkoide2-seguimiento-<sha256>.json`).

Safety guarantees:
- Strictly READ-ONLY against `TarkoideSync`.
- Refuses to overwrite an existing non-hydrated local Core unless `force=True`.
- Preserves original `EventoID` in `EventoIDOriginal` and writes a
  `hidratado-desde-nube.json` guard marker so v16 never accidentally pushes
  re-hashed synthetic keys back into production Google Sheets.
"""

from __future__ import annotations

import json
import re
from collections import defaultdict
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

from .store import (
    LoadedSnapshot,
    find_sync_folder,
    load_latest_snapshot,
    sha256_bytes,
)

EVENT_TYPE_TO_STATE = {
    10: "Aceptada",
    11: "Fallida",
    12: "Completada",
}


class HydrationSafetyError(RuntimeError):
    """Raised when hydration would overwrite an unverified/production local Core."""


def _compact_json_bytes(obj: Any) -> bytes:
    return json.dumps(obj, ensure_ascii=False, separators=(",", ":")).encode("utf-8")


def _build_core_event(ev: Dict[str, Any]) -> Dict[str, Any]:
    event_id = str(ev["EventoID"])
    perfil = str(ev["Perfil"])
    modo = str(ev["Modo"])
    mision_id = str(ev["MisionID"])
    tipo = int(ev["Tipo"])
    estado = EVENT_TYPE_TO_STATE[tipo]
    fecha_log = str(ev["FechaLog"])

    # Synthetic deterministic session/file satisfying Agent2 v16 Get-BlockKey regex
    # while never colliding with real EFT `log_YYYY.MM.DD_...` sessions
    sesion = f"log_cloud_{event_id[:16]}"
    archivo = "cloud-push-notifications_000.log"
    orden = 1
    clave_origen = f"{perfil}|{sesion}|{archivo}|{orden}|{tipo}|{mision_id}"

    return {
        "ClaveOrigen": clave_origen,
        "HuellaPerfil": perfil,
        "Modo": modo,
        "Ciclo": "Sin verificar",
        "MisionID": mision_id,
        "Tipo": tipo,
        "Estado": estado,
        "FechaLog": fecha_log,
        "Sesion": sesion,
        "Archivo": archivo,
        "Orden": orden,
        "EventoIDOriginal": event_id,
    }


def _group_events_by_profile(events: List[Dict[str, Any]]) -> List[Dict[str, Any]]:
    grouped: Dict[Tuple[str, str], List[Dict[str, Any]]] = defaultdict(list)
    for ev in events:
        grouped[(ev["HuellaPerfil"], ev["Modo"])].append(ev)

    profiles: List[Dict[str, Any]] = []
    for (huella, modo) in sorted(grouped.keys(), key=lambda k: (k[1], k[0])):
        evs = sorted(grouped[(huella, modo)], key=lambda e: (e["FechaLog"], e["ClaveOrigen"]))
        profiles.append(
            {
                "HuellaPerfil": huella,
                "Modo": modo,
                "Eventos": evs,
            }
        )
    return profiles


def hydrate_core_from_snapshot(
    snapshot: LoadedSnapshot,
    core_dir: Path,
    backups_dir: Path,
    force: bool = False,
) -> Dict[str, Any]:
    """Build a verified v16-compatible local Core + Cycles + Base Backup from a cloud snapshot."""
    core_dir = Path(core_dir)
    backups_dir = Path(backups_dir)

    marker_path = core_dir / "hidratado-desde-nube.json"
    evidencia_path = core_dir / "evidencia-v1.json"

    if evidencia_path.exists() and not marker_path.exists() and not force:
        raise HydrationSafetyError(
            f"Ya existe un Core local original en {core_dir} sin marcador de hidratacion. "
            "No se sobrescribio por seguridad (usa --force solo si estas seguro)."
        )

    # Validate 3-cycle structure required by Agent2 v16
    if len(snapshot.cycles) != 3:
        raise ValueError(
            f"Agent2 v16 requiere 3 ciclos en el snapshot; encontrados: {len(snapshot.cycles)}"
        )

    reg_cycles = [c for c in snapshot.cycles if c.get("Modo") == "Regular"]
    old_cycles = [
        c
        for c in snapshot.cycles
        if c.get("Modo") == "PvpSeason" and c.get("Nombre") == "Seasonal - base anterior"
    ]
    next_cycles = [
        c
        for c in snapshot.cycles
        if c.get("Modo") == "PvpSeason" and c.get("Nombre") == "Seasonal - siguiente"
    ]
    if len(reg_cycles) != 1 or len(old_cycles) != 1 or len(next_cycles) != 1:
        raise ValueError("Estructura de 3 ciclos incompatible con Agent2 v16.")

    reg_c, old_c, next_c = reg_cycles[0], old_cycles[0], next_cycles[0]

    # Convert all snapshot events into Core events and split base vs post-base
    all_core_events: List[Dict[str, Any]] = []
    base_core_events: List[Dict[str, Any]] = []
    claves_by_cycle_id: Dict[str, List[str]] = defaultdict(list)
    profile_by_mode: Dict[str, str] = {}

    for raw_ev in snapshot.events:
        core_ev = _build_core_event(raw_ev)
        all_core_events.append(core_ev)
        profile_by_mode.setdefault(core_ev["Modo"], core_ev["HuellaPerfil"])

        base_id = raw_ev.get("BaseProvisionalID")
        if base_id:
            base_core_events.append(core_ev)
            claves_by_cycle_id[str(base_id)].append(core_ev["ClaveOrigen"])

    reg_id = str(reg_c["Id"])
    old_id = str(old_c["Id"])
    next_id = str(next_c["Id"])

    if len(claves_by_cycle_id[reg_id]) != int(reg_c["EventosBase"]):
        raise ValueError("Conteo de claves base Regular no coincide con el snapshot.")
    if len(claves_by_cycle_id[old_id]) != int(old_c["EventosBase"]):
        raise ValueError("Conteo de claves base Seasonal no coincide con el snapshot.")

    reg_huella = profile_by_mode.get("Regular")
    pvp_huella = profile_by_mode.get("PvpSeason")
    if not reg_huella or not pvp_huella:
        raise ValueError("Faltan perfiles Regular o PvpSeason en el snapshot.")

    # Build base snapshot document (only the 469 base events) and full Core document (all 475 events)
    base_doc = {
        "Esquema": 1,
        "Tipo": "Evidencia historica sin ciclo verificado",
        "Perfiles": _group_events_by_profile(base_core_events),
    }
    full_doc = {
        "Esquema": 1,
        "Tipo": "Evidencia historica sin ciclo verificado",
        "Perfiles": _group_events_by_profile(all_core_events),
    }

    base_bytes = _compact_json_bytes(base_doc)
    base_sha256 = sha256_bytes(base_bytes)
    full_bytes = _compact_json_bytes(full_doc)
    full_sha256 = sha256_bytes(full_bytes)

    now_utc = datetime.now(timezone.utc)
    stamp = now_utc.strftime("%Y%m%d-%H%M%S")
    # Strict regex expected by Read-CycleView: ^prewipe-[0-9]{8}-[0-9]{6}-[0-9a-f]{32}$
    backup_name = f"prewipe-{stamp}-{snapshot.snapshot_sha256[:32]}"
    if not re.match(r"^prewipe-[0-9]{8}-[0-9]{6}-[0-9a-f]{32}$", backup_name):
        raise ValueError(f"Nombre de respaldo invalido: {backup_name}")

    backup_folder = backups_dir / backup_name
    backup_folder.mkdir(parents=True, exist_ok=True)
    core_dir.mkdir(parents=True, exist_ok=True)

    # Write pre-wipe base backup snapshot + manifest
    (backup_folder / "evidencia-v1.json").write_bytes(base_bytes)
    manifest = {
        "Esquema": 1,
        "Tipo": "Snapshot de evidencia historica",
        "Archivo": "evidencia-v1.json",
        "SHA256": base_sha256,
        "TotalEventos": len(base_core_events),
        "CapturadoUTC": now_utc.strftime("%Y-%m-%dT%H:%M:%S.000Z"),
        "OrigenHidratacionSnapshotSHA256": snapshot.snapshot_sha256,
    }
    (backup_folder / "manifest.json").write_bytes(_compact_json_bytes(manifest))

    # Write full Core + lock + ciclos-v1.json
    evidencia_path.write_bytes(full_bytes)
    (core_dir / "almacen.lock").write_bytes(b"")

    ciclos_doc = {
        "Esquema": 1,
        "Tipo": "Registro provisional de ciclos",
        "CreadoUTC": now_utc.strftime("%Y-%m-%dT%H:%M:%S.000Z"),
        "Respaldo": backup_name,
        "SHA256Base": base_sha256,
        "TotalBase": len(base_core_events),
        "Ciclos": [
            {
                "CicloID": reg_id,
                "Modo": "Regular",
                "Nombre": str(reg_c["Nombre"]),
                "Estado": str(reg_c["Estado"]),
                "HuellaPerfil": reg_huella,
                "EventosBase": len(claves_by_cycle_id[reg_id]),
                "ClavesBase": sorted(claves_by_cycle_id[reg_id]),
                "Habilitado": False,
                "InicioUTC": None,
                "FinUTC": None,
            },
            {
                "CicloID": old_id,
                "Modo": "PvpSeason",
                "Nombre": str(old_c["Nombre"]),
                "Estado": str(old_c["Estado"]),
                "HuellaPerfil": pvp_huella,
                "EventosBase": len(claves_by_cycle_id[old_id]),
                "ClavesBase": sorted(claves_by_cycle_id[old_id]),
                "Habilitado": False,
                "InicioUTC": None,
                "FinUTC": None,
            },
            {
                "CicloID": next_id,
                "Modo": "PvpSeason",
                "Nombre": str(next_c["Nombre"]),
                "Estado": str(next_c["Estado"]),
                "PerfilAnterior": pvp_huella,
                "HuellaPerfil": None,
                "EventosBase": 0,
                "ClavesBase": [],
                "Habilitado": False,
                "InicioUTC": None,
                "FinUTC": None,
            },
        ],
    }
    ciclos_bytes = _compact_json_bytes(ciclos_doc)
    ciclos_sha256 = sha256_bytes(ciclos_bytes)
    (core_dir / "ciclos-v1.json").write_bytes(ciclos_bytes)

    # Write hydration safety marker
    marker = {
        "Esquema": 1,
        "Tipo": "Core local hidratado desde TarkoideSync",
        "HidratadoUTC": now_utc.strftime("%Y-%m-%dT%H:%M:%S.000Z"),
        "SourceSnapshotSHA256": snapshot.snapshot_sha256,
        "SourceCoreSHA256": snapshot.core_sha256,
        "SourcePath": snapshot.source_path,
        "HydratedCoreSHA256": full_sha256,
        "HydratedCiclosSHA256": ciclos_sha256,
        "BackupFolder": str(backup_folder),
        "TotalEventos": len(all_core_events),
        "BaseEventos": len(base_core_events),
        "PostBaseEventos": len(all_core_events) - len(base_core_events),
        "SyncPushGuard": (
            "NO apuntar -CarpetaSync de Agent2 v16 al TarkoideSync de produccion desde "
            "un Core hidratado hasta completar el contrato multi-PC de Fase 6 (evita re-hashear EventoID)."
        ),
    }
    marker_path.write_text(
        json.dumps(marker, ensure_ascii=False, indent=2), encoding="utf-8"
    )
    return marker


def hydrate_from_sync_folder(
    core_dir: Path,
    backups_dir: Path,
    sync_dir: Optional[str] = None,
    force: bool = False,
) -> Dict[str, Any]:
    folder = find_sync_folder(sync_dir)
    if folder is None:
        raise FileNotFoundError(
            "No se encontro TarkoideSync. Pasa --sync-dir o define TARKOIDE_SYNC_DIR."
        )
    snapshot = load_latest_snapshot(folder)
    return hydrate_core_from_snapshot(
        snapshot=snapshot,
        core_dir=core_dir,
        backups_dir=backups_dir,
        force=force,
    )
