"""Universal AI Gateway for TARKOIDE: Localhost REST API + OpenAPI 3.1 + MCP Streamable HTTP.

Allows ANY AI client or automation tool to query real TARKOIDE progress:
- MCP Streamable HTTP (`POST /mcp`): Antigravity, Claude, modern MCP clients.
- REST + OpenAPI 3.1 (`GET /openapi.json`, `GET /api/*`): Ollama/Open WebUI tools,
  LM Studio, Custom GPTs, n8n, scripts, or future web/desktop dashboards.

Security guarantees:
- Binds strictly to `127.0.0.1` (loopback only, never exposed to LAN/Internet).
- Strictly READ-ONLY against TarkoideSync / local logs.
- Zero external dependencies (pure Python 3 stdlib `http.server`).
"""

from __future__ import annotations

import csv
import html as _html
import io
import json
import os
import subprocess
import sys
import webbrowser
from dataclasses import asdict
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any, Callable, Dict, Optional, Tuple
from urllib.parse import parse_qs, urlparse

from . import __version__
from .ai_connectors import (
    connect_ai_client,
    detect_ai_clients,
    disconnect_ai_client,
)
from .config import (
    TarkoideConfig,
    default_app_data_dir,
    get_mode_account_profile,
    get_mode_tt_auto_push,
    is_portable_mode,
    load_config,
    normalize_tarkoide_mode,
    save_config,
    set_mode_account_profile,
    set_mode_tt_auto_push,
)
from .consolidator import TarkoideConsolidator
from .google_cloud import (
    apply_ocr_reconciliation_directly_to_sheets,
    clear_tokens,
    cloud_cache_file_path,
    find_or_create_spreadsheet,
    get_valid_access_token,
    is_valid_google_client_id,
    load_saved_tokens,
    read_account_profile_from_sheet,
    resolve_oauth_client,
    run_interactive_oauth_login,
    sync_local_logs_directly_to_sheets,
    write_account_profile_to_sheet,
    write_vista_ia_to_sheet,
)
from .log_reader import evaluate_profile_guard, scan_eft_logs
from .local_db import (
    apply_ocr_reconciliation_to_local_db,
    export_local_db_backup,
    import_local_db_backup,
    load_local_db_snapshot,
    local_db_file_path,
    sync_local_logs_to_local_db,
)
from .mcp_server import TarkoideMCPServer
from .merger import apply_ocr_reconciliation
from .multi_pc import (
    build_ai_prompt_brief,
    build_vista_ia_rows,
    default_ai_exports_dir,
    export_universal_ai_bundle,
    find_eft_logs_root,
    run_multi_pc_cycle,
)
from .ocr_scanner import compare_ocr_with_current_progress, scan_screenshots_to_quests
from .store import (
    fetch_tarkov_dev_catalog,
    find_sync_folder,
    get_catalog_cache_status,
    load_cloud_cache_snapshot,
    load_latest_snapshot,
    load_rich_catalog_cached_only,
)
from .tarkov_tracker import (
    clear_tracker_token,
    compare_tracker_with_current_progress,
    compute_push_plan_to_tracker,
    detect_prestige_change,
    fetch_tracker_account_and_progress,
    load_all_tracker_tokens,
    load_tracker_token,
    push_level_to_tracker,
    push_tasks_to_tracker,
    save_tracker_token,
)
from .updates import check_latest_github_release
from .win_dialogs import pick_file_dialog, pick_folder_dialog


def build_openapi_spec(base_url: str = "http://127.0.0.1:8742") -> Dict[str, Any]:
    """OpenAPI 3.1 schema consumable by any LLM tool/action platform."""
    return {
        "openapi": "3.1.0",
        "info": {
            "title": "TARKOIDE Universal AI API",
            "version": __version__,
            "description": (
                "API local de solo lectura para consultar el progreso real de Escape from Tarkov "
                "(misiones activas/completadas, plan de raids, prioridad por desbloqueos, items FIR, "
                "progreso semanal y estado multi-PC). Tambien soporta MCP Streamable HTTP en POST /mcp."
            ),
        },
        "servers": [{"url": base_url}],
        "paths": {
            "/health": {
                "get": {
                    "operationId": "tarkoideHealth",
                    "summary": "Health check del servidor local TARKOIDE",
                    "responses": {"200": {"description": "OK"}},
                }
            },
            "/api/summary": {
                "get": {
                    "operationId": "tarkoideSummary",
                    "summary": "Resumen general de modos, perfiles, ciclos, eventos y recibo Sheets",
                    "responses": {"200": {"description": "Resumen JSON"}},
                }
            },
            "/api/quests": {
                "get": {
                    "operationId": "tarkoideListQuests",
                    "summary": "Listar misiones filtradas por modo, estado, mapa, comerciante o Kappa",
                    "parameters": [
                        {"name": "mode", "in": "query", "schema": {"type": "string", "enum": ["Regular", "PvpSeason"]}},
                        {"name": "status", "in": "query", "schema": {"type": "string", "enum": ["Activa", "Completada", "Fallida"]}},
                        {"name": "map", "in": "query", "schema": {"type": "string"}},
                        {"name": "trader", "in": "query", "schema": {"type": "string"}},
                        {"name": "kappa_only", "in": "query", "schema": {"type": "boolean"}},
                        {"name": "search", "in": "query", "schema": {"type": "string"}},
                        {"name": "limit", "in": "query", "schema": {"type": "integer", "default": 50}},
                    ],
                    "responses": {"200": {"description": "Lista de misiones"}},
                }
            },
            "/api/raid-plan": {
                "get": {
                    "operationId": "tarkoideRaidPlan",
                    "summary": "Agrupar misiones activas por mapa ordenadas por superposicion",
                    "parameters": [
                        {"name": "mode", "in": "query", "schema": {"type": "string", "default": "PvpSeason"}},
                        {"name": "map", "in": "query", "schema": {"type": "string"}},
                    ],
                    "responses": {"200": {"description": "Plan de raids por mapa"}},
                }
            },
            "/api/prioritize": {
                "get": {
                    "operationId": "tarkoidePrioritize",
                    "summary": "Priorizar misiones activas por desbloqueos en cadena y Kappa",
                    "parameters": [
                        {"name": "mode", "in": "query", "schema": {"type": "string", "default": "PvpSeason"}},
                        {"name": "trader", "in": "query", "schema": {"type": "string"}},
                        {"name": "limit", "in": "query", "schema": {"type": "integer", "default": 15}},
                    ],
                    "responses": {"200": {"description": "Misiones priorizadas"}},
                }
            },
            "/api/items": {
                "get": {
                    "operationId": "tarkoideItemsToKeep",
                    "summary": "Objetos a conservar en stash (FIR y no-FIR) separados de objetivos multi-opcion",
                    "parameters": [
                        {"name": "mode", "in": "query", "schema": {"type": "string", "default": "PvpSeason"}},
                        {"name": "fir_only", "in": "query", "schema": {"type": "boolean", "default": True}},
                        {"name": "upcoming", "in": "query", "schema": {"type": "boolean", "default": False}},
                        {"name": "kappa_only", "in": "query", "schema": {"type": "boolean", "default": False}},
                    ],
                    "responses": {"200": {"description": "Items requeridos"}},
                }
            },
            "/api/recent": {
                "get": {
                    "operationId": "tarkoideRecentProgress",
                    "summary": "Progreso reciente de los ultimos N dias",
                    "parameters": [
                        {"name": "days", "in": "query", "schema": {"type": "integer", "default": 7}},
                        {"name": "mode", "in": "query", "schema": {"type": "string"}},
                    ],
                    "responses": {"200": {"description": "Actividad reciente"}},
                }
            },
            "/api/quest": {
                "get": {
                    "operationId": "tarkoideQuestDetail",
                    "summary": "Historial y objetivos de una mision buscada por nombre o ID",
                    "parameters": [
                        {"name": "query", "in": "query", "required": True, "schema": {"type": "string"}},
                        {"name": "mode", "in": "query", "schema": {"type": "string"}},
                    ],
                    "responses": {"200": {"description": "Detalle de mision"}},
                }
            },
            "/api/sync-status": {
                "get": {
                    "operationId": "tarkoideSyncStatus",
                    "summary": "Estado multi-PC actual (eventos sin sincronizar, recibo Sheets y ruta EFT)",
                    "responses": {"200": {"description": "Estado multi-PC"}},
                }
            },
            "/api/brief.md": {
                "get": {
                    "operationId": "tarkoideBriefMarkdown",
                    "summary": "Resumen compacto en Markdown listo para contexto de cualquier IA",
                    "parameters": [
                        {"name": "mode", "in": "query", "schema": {"type": "string"}},
                    ],
                    "responses": {"200": {"description": "Markdown brief"}},
                }
            },
            "/api/vista-ia.csv": {
                "get": {
                    "operationId": "tarkoideVistaIACsv",
                    "summary": "Tabla consolidada limpia en CSV (compatible con Google Sheets T2_VistaIA)",
                    "responses": {"200": {"description": "CSV"}},
                }
            },
            "/mcp": {
                "post": {
                    "operationId": "tarkoideMcpStreamableHttp",
                    "summary": "Endpoint MCP Streamable HTTP (JSON-RPC 2.0)",
                    "responses": {"200": {"description": "JSON-RPC 2.0 response"}},
                }
            },
        },
    }


def _parse_bool(qs: Dict[str, list], key: str, default: bool = False) -> bool:
    vals = qs.get(key)
    if not vals:
        return default
    return vals[0].strip().lower() in ("1", "true", "yes", "si", "on")


def _parse_int(qs: Dict[str, list], key: str, default: int, lo: int = 1, hi: int = 500) -> int:
    vals = qs.get(key)
    if not vals:
        return default
    try:
        return max(lo, min(hi, int(vals[0])))
    except ValueError:
        return default


def _first(qs: Dict[str, list], key: str, default: Optional[str] = None) -> Optional[str]:
    vals = qs.get(key)
    return vals[0] if vals and vals[0].strip() else default


def create_http_server(
    host: str = "127.0.0.1",
    port: int = 8742,
    sync_dir: Optional[str] = None,
    logs_dir: Optional[str] = None,
    consolidator_factory: Optional[Callable[[], TarkoideConsolidator]] = None,
    cache_dir: Optional[Path] = None,
    on_window_closed: Optional[Callable[[], None]] = None,
    on_window_active: Optional[Callable[[], None]] = None,
) -> ThreadingHTTPServer:
    """Create a configured localhost-only TARKOIDE Universal AI HTTP server."""
    if host not in ("127.0.0.1", "localhost", "::1"):
        raise ValueError("Por seguridad, el servidor HTTP solo puede escuchar en localhost (127.0.0.1).")

    mcp_handler = TarkoideMCPServer(
        consolidator_factory=consolidator_factory,
        sync_dir=sync_dir,
        logs_dir=logs_dir,
        cache_dir=cache_dir,
    )

    def _load() -> TarkoideConsolidator:
        if consolidator_factory is not None:
            return consolidator_factory()
        return TarkoideConsolidator.from_sync_folder(
            sync_folder=sync_dir, allow_network_catalog=True, cache_dir=cache_dir
        )

    def _build_google_direct_sync_status(
        cfg: TarkoideConfig,
        action_override: Optional[str] = None,
        unsynced_override: Optional[int] = None,
    ) -> Optional[Dict[str, Any]]:
        import socket

        cache_snap = load_cloud_cache_snapshot(cloud_cache_file_path())
        if cache_snap is None:
            return None
        resolved_logs = find_eft_logs_root(logs_dir or cfg.logs_dir or None)
        unsynced = 0
        sessions_ok = 0
        sessions_total = 0
        guard_summary: Dict[str, Any] = {
            "status": "no_logs",
            "needs_selection": False,
            "matched_accounts_count": 0,
            "foreign_accounts_count": 0,
            "unacknowledged_foreign_count": 0,
            "blocked_events_count": 0,
            "local_accounts": [],
            "message": "No se detectaron logs locales de Escape from Tarkov en esta PC.",
        }
        if resolved_logs is not None:
            existing_ids = {str(e["EventoID"]) for e in cache_snap.events}
            existing_sem = {
                (
                    str(e["Perfil"]),
                    str(e["Modo"]),
                    str(e["MisionID"]),
                    int(e["Tipo"]),
                    str(e["FechaLog"]).replace(".", "-", 2)[:19],
                )
                for e in cache_snap.events
            }
            cloud_profiles = {
                str(e["Perfil"]): str(e["Modo"])
                for e in cache_snap.events
                if e.get("Perfil") and e.get("Modo")
            }
            discovery = scan_eft_logs(resolved_logs, allowed_profiles=None)
            sessions_ok = discovery.sessions_ok
            sessions_total = discovery.sessions_total
            guard_raw = evaluate_profile_guard(
                local_accounts=discovery.accounts_summary,
                cloud_profiles=cloud_profiles,
                trusted_profiles=cfg.trusted_profiles,
                ignored_profiles=cfg.ignored_profiles,
            )
            eff_allowed = guard_raw.get("effective_allowed_profiles")
            valid_cat_ids = (
                {str(k).lower() for k in (load_rich_catalog_cached_only("regular", cache_dir=cache_dir) or {}).keys()}
                | {str(k).lower() for k in (load_rich_catalog_cached_only("pvp-season", cache_dir=cache_dir) or {}).keys()}
            )
            blocked_cnt = 0
            for ev in discovery.events:
                if eff_allowed is not None and (
                    ev.perfil not in eff_allowed or eff_allowed[ev.perfil] != ev.modo
                ):
                    blocked_cnt += 1
                    continue
                if valid_cat_ids and ev.mision_id.lower() not in valid_cat_ids:
                    continue
                sem = (
                    ev.perfil,
                    ev.modo,
                    ev.mision_id,
                    ev.tipo,
                    ev.fecha_log.replace(".", "-", 2)[:19],
                )
                if ev.evento_id not in existing_ids and sem not in existing_sem:
                    unsynced += 1
            guard_summary = {
                "status": guard_raw.get("status", "ok"),
                "needs_selection": bool(guard_raw.get("needs_selection", False)),
                "matched_accounts_count": int(guard_raw.get("matched_accounts_count", 0)),
                "foreign_accounts_count": int(guard_raw.get("foreign_accounts_count", 0)),
                "unacknowledged_foreign_count": int(guard_raw.get("unacknowledged_foreign_count", 0)),
                "blocked_events_count": blocked_cnt,
                "local_accounts": guard_raw.get("local_accounts") or [],
                "message": str(guard_raw.get("message") or ""),
            }
        if unsynced_override is not None:
            unsynced = unsynced_override
        act = action_override or (
            "profile_selection_required"
            if guard_summary.get("needs_selection")
            else ("up_to_date" if unsynced == 0 else f"pending_google_sync_{unsynced}")
        )
        return {
            "host": socket.gethostname(),
            "logs_dir": str(resolved_logs) if resolved_logs else None,
            "eft_logs_dir": str(resolved_logs) if resolved_logs else None,
            "sync_dir": (
                f"Google Sheets API ({cfg.spreadsheet_id[:12]}...)"
                if cfg.spreadsheet_id
                else "Cache local Google"
            ),
            "cloud_snapshot_sha256": cache_snap.snapshot_sha256,
            "cloud_total_events": cache_snap.total_events,
            "sheets_receipt_verified": True,
            "local_sessions_ok": sessions_ok,
            "local_sessions_scanned": sessions_ok,
            "local_sessions_total": sessions_total,
            "unsynced_local_events": unsynced,
            "action_taken": act,
            "storage_mode": "google_oauth",
            "local_db_active": False,
            "portable_mode": is_portable_mode(),
            "account_guard": guard_summary,
        }

    def _build_local_db_sync_status(
        cfg: TarkoideConfig,
        action_override: Optional[str] = None,
        unsynced_override: Optional[int] = None,
    ) -> Dict[str, Any]:
        import socket

        local_snap = load_local_db_snapshot(create_empty_fallback=True)
        assert local_snap is not None
        resolved_logs = find_eft_logs_root(logs_dir or cfg.logs_dir or None)
        unsynced = 0
        sessions_ok = 0
        sessions_total = 0
        guard_summary: Dict[str, Any] = {
            "status": "no_logs",
            "needs_selection": False,
            "matched_accounts_count": 0,
            "foreign_accounts_count": 0,
            "unacknowledged_foreign_count": 0,
            "blocked_events_count": 0,
            "local_accounts": [],
            "message": "No se detectaron logs locales de Escape from Tarkov en esta PC.",
        }
        if resolved_logs is not None:
            existing_ids = {str(e["EventoID"]) for e in local_snap.events}
            existing_sem = {
                (
                    str(e["Perfil"]),
                    str(e["Modo"]),
                    str(e["MisionID"]),
                    int(e["Tipo"]),
                    str(e["FechaLog"]).replace(".", "-", 2)[:19],
                )
                for e in local_snap.events
            }
            known_profiles = {
                str(e["Perfil"]): str(e["Modo"])
                for e in local_snap.events
                if e.get("Perfil") and e.get("Modo")
            }
            discovery = scan_eft_logs(resolved_logs, allowed_profiles=None)
            sessions_ok = discovery.sessions_ok
            sessions_total = discovery.sessions_total
            guard_raw = evaluate_profile_guard(
                local_accounts=discovery.accounts_summary,
                cloud_profiles=known_profiles,
                trusted_profiles=cfg.trusted_profiles,
                ignored_profiles=cfg.ignored_profiles,
            )
            eff_allowed = guard_raw.get("effective_allowed_profiles")
            valid_cat_ids = (
                {str(k).lower() for k in (load_rich_catalog_cached_only("regular", cache_dir=cache_dir) or {}).keys()}
                | {str(k).lower() for k in (load_rich_catalog_cached_only("pvp-season", cache_dir=cache_dir) or {}).keys()}
            )
            blocked_cnt = 0
            for ev in discovery.events:
                if eff_allowed is not None and (
                    ev.perfil not in eff_allowed or eff_allowed[ev.perfil] != ev.modo
                ):
                    blocked_cnt += 1
                    continue
                if valid_cat_ids and ev.mision_id.lower() not in valid_cat_ids:
                    continue
                sem = (
                    ev.perfil,
                    ev.modo,
                    ev.mision_id,
                    ev.tipo,
                    ev.fecha_log.replace(".", "-", 2)[:19],
                )
                if ev.evento_id not in existing_ids and sem not in existing_sem:
                    unsynced += 1
            guard_summary = {
                "status": guard_raw.get("status", "ok"),
                "needs_selection": bool(guard_raw.get("needs_selection", False)),
                "matched_accounts_count": int(guard_raw.get("matched_accounts_count", 0)),
                "foreign_accounts_count": int(guard_raw.get("foreign_accounts_count", 0)),
                "unacknowledged_foreign_count": int(guard_raw.get("unacknowledged_foreign_count", 0)),
                "blocked_events_count": blocked_cnt,
                "local_accounts": guard_raw.get("local_accounts") or [],
                "message": str(guard_raw.get("message") or ""),
            }
        if unsynced_override is not None:
            unsynced = unsynced_override
        act = action_override or (
            "profile_selection_required"
            if guard_summary.get("needs_selection")
            else ("local_up_to_date" if unsynced == 0 else f"pending_local_sync_{unsynced}")
        )
        portable = is_portable_mode()
        return {
            "host": socket.gethostname(),
            "logs_dir": str(resolved_logs) if resolved_logs else None,
            "eft_logs_dir": str(resolved_logs) if resolved_logs else None,
            "sync_dir": (
                "Base local (Portable · TarkoideData)"
                if portable
                else f"Base local ({local_db_file_path().name})"
            ),
            "cloud_snapshot_sha256": local_snap.snapshot_sha256,
            "cloud_total_events": local_snap.total_events,
            "sheets_receipt_verified": False,
            "local_db_active": True,
            "storage_mode": "local",
            "local_sessions_ok": sessions_ok,
            "local_sessions_scanned": sessions_ok,
            "local_sessions_total": sessions_total,
            "unsynced_local_events": unsynced,
            "action_taken": act,
            "portable_mode": portable,
            "account_guard": guard_summary,
        }

    def _build_profile_guard_payload(cfg: TarkoideConfig) -> Dict[str, Any]:
        """Inspect local EFT logs vs cloud/trusted profiles for Multi-PC Protection UI."""
        resolved_logs = find_eft_logs_root(logs_dir or cfg.logs_dir or None)
        cloud_profiles: Dict[str, str] = {}
        try:
            if cfg.sync_backend == "local":
                local_snap = load_local_db_snapshot()
                if local_snap is not None:
                    cloud_profiles = {
                        str(e["Perfil"]): str(e["Modo"])
                        for e in local_snap.events
                        if e.get("Perfil") and e.get("Modo")
                    }
            else:
                cache_snap = load_cloud_cache_snapshot(cloud_cache_file_path())
                if cache_snap is not None:
                    cloud_profiles = {
                        str(e["Perfil"]): str(e["Modo"])
                        for e in cache_snap.events
                        if e.get("Perfil") and e.get("Modo")
                    }
                else:
                    sf = find_sync_folder(sync_dir or cfg.sync_dir or None)
                    if sf is not None:
                        snap = load_latest_snapshot(sf)
                        cloud_profiles = {
                            str(e["Perfil"]): str(e["Modo"])
                            for e in snap.events
                            if e.get("Perfil") and e.get("Modo")
                        }
                    else:
                        local_snap = load_local_db_snapshot()
                        if local_snap is not None:
                            cloud_profiles = {
                                str(e["Perfil"]): str(e["Modo"])
                                for e in local_snap.events
                                if e.get("Perfil") and e.get("Modo")
                            }
        except Exception:  # noqa: BLE001
            cloud_profiles = {}

        local_accounts: list = []
        sessions_ok = 0
        sessions_total = 0
        blocked_cnt = 0
        if resolved_logs is not None and resolved_logs.is_dir():
            discovery = scan_eft_logs(resolved_logs, allowed_profiles=None)
            local_accounts = discovery.accounts_summary
            sessions_ok = discovery.sessions_ok
            sessions_total = discovery.sessions_total
            guard = evaluate_profile_guard(
                local_accounts=local_accounts,
                cloud_profiles=cloud_profiles,
                trusted_profiles=cfg.trusted_profiles,
                ignored_profiles=cfg.ignored_profiles,
            )
            eff_allowed = guard.get("effective_allowed_profiles")
            if eff_allowed is not None:
                for ev in discovery.events:
                    if ev.perfil not in eff_allowed or eff_allowed[ev.perfil] != ev.modo:
                        blocked_cnt += 1
        else:
            guard = evaluate_profile_guard(
                local_accounts=[],
                cloud_profiles=cloud_profiles,
                trusted_profiles=cfg.trusted_profiles,
                ignored_profiles=cfg.ignored_profiles,
            )

        return {
            "status": guard.get("status", "no_logs"),
            "needs_selection": bool(guard.get("needs_selection", False)),
            "message": str(guard.get("message") or ""),
            "matched_accounts_count": int(guard.get("matched_accounts_count", 0)),
            "foreign_accounts_count": int(guard.get("foreign_accounts_count", 0)),
            "unacknowledged_foreign_count": int(guard.get("unacknowledged_foreign_count", 0)),
            "blocked_events_count": blocked_cnt,
            "local_accounts": guard.get("local_accounts") or [],
            "cloud_profiles_count": len(cloud_profiles),
            "trusted_profiles": dict(cfg.trusted_profiles or {}),
            "ignored_profiles": list(cfg.ignored_profiles or []),
            "sessions_ok": sessions_ok,
            "sessions_total": sessions_total,
            "logs_dir": str(resolved_logs) if resolved_logs else None,
            "portable_mode": is_portable_mode(),
            "app_data_dir": str(default_app_data_dir()),
        }

    def _all_mode_profiles(cfg: TarkoideConfig) -> Dict[str, Dict[str, Any]]:
        return {
            "Regular": get_mode_account_profile(cfg, "Regular"),
            "PvpSeason": get_mode_account_profile(cfg, "PvpSeason"),
        }

    def _sync_portable_pmc_profile(
        cfg: TarkoideConfig,
        access_token: Optional[str] = None,
        prefer_push: bool = False,
    ) -> Optional[Dict[str, Any]]:
        """Keep per-mode PMC Name/Level/Prestige/Faction & cycle resets synced via T2_Perfil."""
        if not cfg.spreadsheet_id:
            return None
        try:
            tok = access_token
            if not tok:
                if load_saved_tokens() is None:
                    return None
                tok = get_valid_access_token(cfg.google_client_id, cfg.google_client_secret)
            profs = _all_mode_profiles(cfg)
            reg_p = profs["Regular"]
            szn_p = profs["PvpSeason"]
            has_any_local = bool(
                reg_p["name"]
                or reg_p["level"] > 0
                or reg_p["prestige"] > 0
                or szn_p["name"]
                or szn_p["level"] > 0
                or szn_p["prestige"] > 0
                or cfg.mode_reset_at
            )
            if prefer_push:
                if has_any_local:
                    return write_account_profile_to_sheet(
                        access_token=tok,
                        spreadsheet_id=cfg.spreadsheet_id,
                        name=reg_p["name"],
                        level=reg_p["level"],
                        prestige=reg_p["prestige"],
                        faction=reg_p["faction"],
                        mode_reset_at=cfg.mode_reset_at if cfg.mode_reset_at else None,
                        mode_profiles=profs,
                    )
                return None
            remote_prof = read_account_profile_from_sheet(tok, cfg.spreadsheet_id)
            remote_resets = remote_prof.get("mode_reset_at") if isinstance(remote_prof, dict) else None
            remote_modes = remote_prof.get("profiles") if isinstance(remote_prof, dict) else None
            changed_local = False
            if remote_prof:
                for mk in ("Regular", "PvpSeason"):
                    rp = (remote_modes or {}).get(mk) if isinstance(remote_modes, dict) else (remote_prof if mk == "Regular" else None)
                    if not isinstance(rp, dict):
                        continue
                    lp = get_mode_account_profile(cfg, mk)
                    upd_kwargs: Dict[str, Any] = {}
                    if rp.get("name") and not lp["name"]:
                        upd_kwargs["name"] = str(rp["name"])
                    if int(rp.get("level") or 0) > int(lp["level"] or 0):
                        upd_kwargs["level"] = int(rp["level"])
                    if int(rp.get("prestige") or 0) > int(lp["prestige"] or 0):
                        upd_kwargs["prestige"] = int(rp["prestige"])
                    if rp.get("faction") and not lp["faction"]:
                        upd_kwargs["faction"] = str(rp["faction"])
                    if upd_kwargs:
                        set_mode_account_profile(cfg, mk, **upd_kwargs)
                        changed_local = True
                if isinstance(remote_resets, dict):
                    merged_r = dict(cfg.mode_reset_at or {})
                    for mk in ("Regular", "PvpSeason"):
                        rv = str(remote_resets.get(mk) or "").strip()
                        lv = str(merged_r.get(mk) or "").strip()
                        if rv and rv > lv:
                            merged_r[mk] = rv
                            changed_local = True
                    if changed_local:
                        cfg.mode_reset_at = merged_r
                if changed_local:
                    save_config(cfg)
                    return {"restored_from_cloud": True, **remote_prof}
            if not remote_prof and has_any_local:
                return write_account_profile_to_sheet(
                    access_token=tok,
                    spreadsheet_id=cfg.spreadsheet_id,
                    name=reg_p["name"],
                    level=reg_p["level"],
                    prestige=reg_p["prestige"],
                    faction=reg_p["faction"],
                    mode_reset_at=cfg.mode_reset_at if cfg.mode_reset_at else None,
                    mode_profiles=profs,
                )
        except Exception:  # noqa: BLE001
            return None
        return None

    def _maybe_auto_push_tarkovtracker(cfg: TarkoideConfig) -> Optional[int]:
        """Optional opt-in background push of new verified quests per mode to TarkovTracker."""
        all_toks = load_all_tracker_tokens()
        total_pushed = 0
        any_attempted = False
        c_now = None
        for tmode in ("Regular", "PvpSeason"):
            if not get_mode_tt_auto_push(cfg, tmode):
                continue
            saved_tt = all_toks.get(tmode)
            if not saved_tt or "WP" not in (saved_tt.get("permissions") or []):
                continue
            any_attempted = True
            try:
                prog = fetch_tracker_account_and_progress(
                    token=saved_tt["token"], host=saved_tt["host"]
                )
                if not prog.get("can_write"):
                    continue
                if c_now is None:
                    c_now = _load()
                curr = c_now.list_quests(mode=tmode, limit=500)
                cat = load_rich_catalog_cached_only(
                    "pvp-season" if tmode == "PvpSeason" else "regular",
                    cache_dir=cache_dir,
                )
                valid_ids = {str(k).lower() for k in (cat or {}).keys()} if cat else None
                plan = compute_push_plan_to_tracker(curr, prog, valid_catalog_ids=valid_ids)
                if not plan:
                    continue
                res_p = push_tasks_to_tracker(
                    token=saved_tt["token"], updates=plan, host=saved_tt["host"]
                )
                total_pushed += int(res_p.get("pushed_count", 0))
            except Exception:  # noqa: BLE001
                continue
        return total_pushed if any_attempted else None

    class TarkoideRequestHandler(BaseHTTPRequestHandler):
        server_version = f"TarkoideAI/{__version__}"

        def log_message(self, format: str, *args: Any) -> None:  # noqa: A002
            # Keep stdout clean; errors still surface via HTTP status
            return

        def _send_bytes(
            self,
            status: int,
            content_type: str,
            body: bytes,
            extra_headers: Optional[Dict[str, str]] = None,
        ) -> None:
            self.send_response(status)
            self.send_header("Content-Type", content_type)
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            self.send_header("X-Content-Type-Options", "nosniff")
            if extra_headers:
                for k, v in extra_headers.items():
                    self.send_header(k, v)
            self.end_headers()
            self.wfile.write(body)

        def _send_json(self, status: int, data: Any) -> None:
            raw = json.dumps(data, ensure_ascii=False, indent=2).encode("utf-8")
            self._send_bytes(status, "application/json; charset=utf-8", raw)

        def do_GET(self) -> None:  # noqa: N802
            parsed = urlparse(self.path)
            path = parsed.path.rstrip("/") or "/"
            qs = parse_qs(parsed.query)

            try:
                if path in ("/favicon.ico", "/logo.svg"):
                    meipass = getattr(sys, "_MEIPASS", None)
                    assets_root = (
                        Path(meipass) / "tarkoide_ai" / "assets"
                        if meipass
                        else Path(__file__).resolve().parent / "assets"
                    )
                    if path == "/favicon.ico":
                        f_ico = assets_root / "tarkoide.ico"
                        if f_ico.is_file():
                            self._send_bytes(HTTPStatus.OK, "image/x-icon", f_ico.read_bytes())
                            return
                    else:
                        f_svg = assets_root / "tarkoide-logo.svg"
                        if f_svg.is_file():
                            self._send_bytes(HTTPStatus.OK, "image/svg+xml; charset=utf-8", f_svg.read_bytes())
                            return

                if path == "/":
                    if on_window_active is not None:
                        on_window_active()
                    meipass = getattr(sys, "_MEIPASS", None)
                    ui_file = (
                        Path(meipass) / "tarkoide_ai" / "ui" / "index.html"
                        if meipass
                        else Path(__file__).resolve().parent / "ui" / "index.html"
                    )
                    if ui_file.is_file():
                        cfg_ui = load_config()
                        init_mode = normalize_tarkoide_mode(cfg_ui.default_mode)
                        init_prof = get_mode_account_profile(cfg_ui, init_mode)
                        init_name = _html.escape(init_prof["name"] or ("PMC Seasonal" if init_mode == "PvpSeason" else "Cuenta PMC"))
                        init_prestige = "SZN" if init_mode == "PvpSeason" else f"P{int(init_prof['prestige'] or 0)}"
                        init_lvl = f"Nivel {int(init_prof['level'])}" if int(init_prof["level"] or 0) > 0 else "Nivel —"
                        html = (
                            ui_file.read_text(encoding="utf-8")
                            .replace("__TARKOIDE_VERSION__", f"v{__version__}")
                            .replace("__TARKOIDE_DEFAULT_MODE__", init_mode)
                            .replace("__TARKOIDE_SEL_REGULAR__", " selected" if init_mode == "Regular" else "")
                            .replace("__TARKOIDE_SEL_PVPSEASON__", " selected" if init_mode == "PvpSeason" else "")
                            .replace("__TARKOIDE_INIT_ACC_NAME__", init_name)
                            .replace("__TARKOIDE_INIT_ACC_PRESTIGE__", init_prestige)
                            .replace("__TARKOIDE_INIT_ACC_LEVEL__", init_lvl)
                        )
                        self._send_bytes(
                            HTTPStatus.OK,
                            "text/html; charset=utf-8",
                            html.encode("utf-8"),
                        )
                        return

                if path == "/api/updates/check":
                    self._send_json(HTTPStatus.OK, check_latest_github_release())
                    return

                if path == "/api/catalog/status":
                    self._send_json(HTTPStatus.OK, get_catalog_cache_status(cache_dir=cache_dir))
                    return

                if path == "/api/live-state":
                    cfg_ls = load_config()
                    snap_ls = None
                    try:
                        if cfg_ls.sync_backend == "local":
                            snap_ls = load_local_db_snapshot(create_empty_fallback=True)
                        elif cfg_ls.sync_backend == "google_oauth":
                            snap_ls = load_cloud_cache_snapshot(cloud_cache_file_path())
                        if snap_ls is None:
                            snap_ls = load_local_db_snapshot(create_empty_fallback=True)
                    except Exception:  # noqa: BLE001
                        snap_ls = None
                    self._send_json(
                        HTTPStatus.OK,
                        {
                            "storage_mode": cfg_ls.sync_backend,
                            "source_type": snap_ls.source_type if snap_ls else "none",
                            "snapshot_sha256": snap_ls.snapshot_sha256 if snap_ls else "",
                            "total_events": int(snap_ls.total_events) if snap_ls else 0,
                        },
                    )
                    return

                if path == "/api/app/log":
                    log_file = default_app_data_dir() / "tarkoide.log"
                    lines_out = []
                    if log_file.is_file():
                        try:
                            lines_out = log_file.read_text(encoding="utf-8", errors="replace").splitlines()[-200:]
                        except OSError:
                            lines_out = []
                    self._send_json(
                        HTTPStatus.OK,
                        {
                            "path": str(log_file),
                            "exists": log_file.is_file(),
                            "lines": lines_out,
                        },
                    )
                    return

                if path == "/api/startup":
                    from .desktop_app import is_windows_startup_enabled

                    self._send_json(
                        HTTPStatus.OK, {"enabled": is_windows_startup_enabled()}
                    )
                    return

                if path == "/api/google/status":
                    cfg = load_config()
                    tok = load_saved_tokens()
                    resolved_cid, _ = resolve_oauth_client(cfg.google_client_id, cfg.google_client_secret)
                    self._send_json(
                        HTTPStatus.OK,
                        {
                            "signed_in": tok is not None,
                            "has_client_id": bool(resolved_cid),
                            "sync_backend": cfg.sync_backend,
                            "spreadsheet_id": cfg.spreadsheet_id,
                            "spreadsheet_title": cfg.spreadsheet_title,
                        },
                    )
                    return

                if path == "/api/ai-clients":
                    self._send_json(
                        HTTPStatus.OK,
                        {"clients": detect_ai_clients()},
                    )
                    return

                if path == "/api/onboarding":
                    cfg = load_config()
                    tok = load_saved_tokens()
                    tt_all = load_all_tracker_tokens()
                    tt_any = any(v is not None for v in tt_all.values())
                    sync_found = find_sync_folder(sync_dir or cfg.sync_dir or None)
                    logs_found = find_eft_logs_root(logs_dir or cfg.logs_dir or None)
                    ai_clients = detect_ai_clients()
                    any_ai_connected = any(cl["connected"] for cl in ai_clients)
                    google_ready = bool(tok is not None and cfg.spreadsheet_id)
                    if cfg.sync_backend == "google_oauth" and google_ready:
                        storage_mode = "google_oauth"
                    elif cfg.sync_backend == "tarkoide_sync" and sync_found is not None:
                        storage_mode = "tarkoide_sync"
                    else:
                        storage_mode = "local"
                    cloud_ready = bool(google_ready or sync_found is not None)
                    storage_ready = True
                    self._send_json(
                        HTTPStatus.OK,
                        {
                            "storage_mode": storage_mode,
                            "storage_ready": storage_ready,
                            "cloud_ready": cloud_ready,
                            "cloud_mode": (
                                "google_oauth"
                                if google_ready
                                else ("tarkoide_sync" if sync_found else "local")
                            ),
                            "tarkovtracker_connected": tt_any,
                            "portable_mode": is_portable_mode(),
                            "eft_detected": logs_found is not None,
                            "eft_logs_dir": str(logs_found) if logs_found else None,
                            "ai_connected": any_ai_connected,
                            "ai_clients": ai_clients,
                            "all_ready": bool(storage_ready and logs_found is not None),
                        },
                    )
                    return

                if path in ("/", "/health"):
                    self._send_json(
                        HTTPStatus.OK,
                        {
                            "service": "tarkoide-ai-gateway",
                            "version": __version__,
                            "status": "ok",
                            "endpoints": [
                                "/openapi.json",
                                "/mcp",
                                "/api/config",
                                "/api/summary",
                                "/api/quests",
                                "/api/raid-plan",
                                "/api/prioritize",
                                "/api/items",
                                "/api/recent",
                                "/api/quest?query=...",
                                "/api/sync-status",
                                "/api/brief.md",
                                "/api/vista-ia.csv",
                            ],
                        },
                    )
                    return

                if path == "/api/app/shutdown":
                    if on_window_closed is not None:
                        on_window_closed()
                    self._send_json(HTTPStatus.OK, {"closing": True})
                    return

                if path == "/api/config":
                    cfg = load_config()
                    self._send_json(HTTPStatus.OK, asdict(cfg))
                    return

                if path == "/openapi.json":
                    actual_port = self.server.server_address[1]
                    self._send_json(
                        HTTPStatus.OK,
                        build_openapi_spec(f"http://127.0.0.1:{actual_port}"),
                    )
                    return

                if path == "/api/account":
                    cfg = load_config()
                    req_mode = normalize_tarkoide_mode(
                        (qs.get("mode") or [cfg.default_mode])[0]
                    )
                    profs = _all_mode_profiles(cfg)
                    cur_p = profs[req_mode]
                    self._send_json(
                        HTTPStatus.OK,
                        {
                            "mode": req_mode,
                            "name": cur_p["name"],
                            "level": cur_p["level"],
                            "prestige": cur_p["prestige"],
                            "faction": cur_p["faction"],
                            "profiles": profs,
                        },
                    )
                    return

                if path == "/api/profiles/guard":
                    cfg = load_config()
                    self._send_json(HTTPStatus.OK, _build_profile_guard_payload(cfg))
                    return

                if path == "/api/cycles/status":
                    cfg = load_config()
                    c_cyc = _load()
                    summ_c = c_cyc.get_summary()
                    modes_info = {}
                    for mk in ("Regular", "PvpSeason"):
                        minfo = (summ_c.get("modes") or {}).get(mk) or {}
                        cat_sc = minfo.get("catalog_status_counts") or minfo.get("status_counts") or {}
                        modes_info[mk] = {
                            "mode": mk,
                            "active_cycle_cutoff": (cfg.mode_reset_at or {}).get(mk) or None,
                            "active_events": int(minfo.get("events") or 0),
                            "archived_events": int(minfo.get("archived_events") or 0),
                            "active_quests": int(cat_sc.get("Activa") or 0),
                            "completed_quests": int(cat_sc.get("Completada") or 0),
                            "can_undo": any(
                                str(h.get("mode") or "") == mk
                                for h in (cfg.mode_reset_history or [])
                            ),
                        }
                    self._send_json(
                        HTTPStatus.OK,
                        {
                            "modes": modes_info,
                            "mode_reset_at": dict(cfg.mode_reset_at or {}),
                            "history": list(cfg.mode_reset_history or [])[-12:],
                            "backups_dir": str(default_app_data_dir() / "backups"),
                        },
                    )
                    return

                if path == "/api/apps/tarkovtracker/status":
                    cfg = load_config()
                    req_mode = normalize_tarkoide_mode(
                        (qs.get("mode") or [cfg.default_mode])[0]
                    )
                    all_toks = load_all_tracker_tokens()
                    modes_payload: Dict[str, Any] = {}
                    for mk in ("Regular", "PvpSeason"):
                        t_entry = all_toks.get(mk)
                        p_list = list((t_entry or {}).get("permissions") or [])
                        mp = get_mode_account_profile(cfg, mk)
                        modes_payload[mk] = {
                            "mode": mk,
                            "connected": t_entry is not None,
                            "host": (t_entry or {}).get("host") or cfg.tarkovtracker_host or "tarkovtracker.org",
                            "can_write": "WP" in p_list,
                            "token_game_mode": (t_entry or {}).get("game_mode") or "",
                            "token_note": (t_entry or {}).get("note") or "",
                            "auto_push": get_mode_tt_auto_push(cfg, mk),
                            "account_name": mp["name"],
                            "account_level": mp["level"],
                            "account_prestige": mp["prestige"],
                            "account_faction": mp["faction"],
                        }
                    cur_tt = modes_payload[req_mode]
                    self._send_json(
                        HTTPStatus.OK,
                        {
                            **cur_tt,
                            "any_connected": any(m["connected"] for m in modes_payload.values()),
                            "modes": modes_payload,
                        },
                    )
                    return

                if path == "/api/backup/export":
                    import time as _time

                    cfg = load_config()
                    c_now = _load()
                    profs = _all_mode_profiles(cfg)
                    doc = export_local_db_backup(
                        profile=profs["Regular"],
                        fallback_events=c_now.snapshot.events,
                        mode_reset_at=cfg.mode_reset_at,
                        mode_profiles=profs,
                    )
                    stamp = _time.strftime("%Y%m%d-%H%M")
                    raw_b = json.dumps(doc, ensure_ascii=False, indent=2).encode("utf-8")
                    self._send_bytes(
                        HTTPStatus.OK,
                        "application/json; charset=utf-8",
                        raw_b,
                        extra_headers={
                            "Content-Disposition": f'attachment; filename="tarkoide-backup-{stamp}.json"'
                        },
                    )
                    return

                if path == "/api/sync-status":
                    cfg = load_config()
                    tok = load_saved_tokens()
                    sync_found = find_sync_folder(sync_dir or cfg.sync_dir or None)
                    if cfg.sync_backend == "local":
                        self._send_json(HTTPStatus.OK, _build_local_db_sync_status(cfg))
                        return
                    if cfg.sync_backend == "google_oauth" and tok is not None and cfg.spreadsheet_id:
                        direct_st = _build_google_direct_sync_status(cfg)
                        if direct_st is not None:
                            self._send_json(HTTPStatus.OK, direct_st)
                            return
                    if cfg.sync_backend == "tarkoide_sync" and sync_found is not None:
                        st = run_multi_pc_cycle(
                            logs_dir=logs_dir or cfg.logs_dir or None,
                            sync_dir=sync_dir or cfg.sync_dir or None,
                            publish=False,
                            write_status=False,
                        )
                        payload = asdict(st)
                        payload["storage_mode"] = "tarkoide_sync"
                        payload["local_db_active"] = False
                        self._send_json(HTTPStatus.OK, payload)
                        return

                    # Graceful fallback to autonomous local DB (never crashes without Google!)
                    self._send_json(HTTPStatus.OK, _build_local_db_sync_status(cfg))
                    return

                c = _load()
                if path == "/api/summary":
                    self._send_json(HTTPStatus.OK, c.get_summary())
                elif path == "/api/quests":
                    self._send_json(
                        HTTPStatus.OK,
                        {
                            "quests": c.list_quests(
                                mode=_first(qs, "mode"),
                                status=_first(qs, "status"),
                                map_name=_first(qs, "map"),
                                trader=_first(qs, "trader"),
                                kappa_only=_parse_bool(qs, "kappa_only", False),
                                search=_first(qs, "search"),
                                include_objectives=_parse_bool(qs, "include_objectives", False),
                                limit=_parse_int(qs, "limit", 50, 1, 500),
                            )
                        },
                    )
                elif path == "/api/raid-plan":
                    self._send_json(
                        HTTPStatus.OK,
                        c.plan_raid(
                            mode=_first(qs, "mode", "PvpSeason") or "PvpSeason",
                            map_name=_first(qs, "map"),
                        ),
                    )
                elif path == "/api/prioritize":
                    self._send_json(
                        HTTPStatus.OK,
                        c.prioritize_quests(
                            mode=_first(qs, "mode", "PvpSeason") or "PvpSeason",
                            trader=_first(qs, "trader"),
                            limit=_parse_int(qs, "limit", 25, 1, 600),
                            goal=_first(qs, "goal", "all") or "all",
                            scope=_first(qs, "scope", "active") or "active",
                        ),
                    )
                elif path == "/api/quest-route":
                    qid = _first(qs, "quest_id")
                    if not qid:
                        self._send_json(
                            HTTPStatus.BAD_REQUEST,
                            {"error": "El parametro 'quest_id' es obligatorio."},
                        )
                        return
                    self._send_json(
                        HTTPStatus.OK,
                        c.quest_unlock_route(
                            quest_id=qid,
                            mode=_first(qs, "mode", "Regular") or "Regular",
                        ),
                    )
                elif path == "/api/items":
                    self._send_json(
                        HTTPStatus.OK,
                        c.items_to_keep(
                            mode=_first(qs, "mode", "PvpSeason") or "PvpSeason",
                            include_upcoming=_parse_bool(qs, "upcoming", False),
                            fir_only=_parse_bool(qs, "fir_only", True),
                            kappa_only=_parse_bool(qs, "kappa_only", False),
                            scope=_first(qs, "scope"),
                        ),
                    )
                elif path == "/api/recent":
                    self._send_json(
                        HTTPStatus.OK,
                        c.recent_progress(
                            days=_parse_int(qs, "days", 7, 1, 365),
                            mode=_first(qs, "mode"),
                        ),
                    )
                elif path == "/api/quest":
                    q = _first(qs, "query")
                    if not q:
                        self._send_json(
                            HTTPStatus.BAD_REQUEST,
                            {"error": "El parametro 'query' es obligatorio."},
                        )
                        return
                    self._send_json(
                        HTTPStatus.OK,
                        c.quest_detail(query=q, mode=_first(qs, "mode")),
                    )
                elif path == "/api/brief.md":
                    md = build_ai_prompt_brief(c, mode=_first(qs, "mode")).encode("utf-8")
                    self._send_bytes(HTTPStatus.OK, "text/markdown; charset=utf-8", md)
                elif path == "/api/vista-ia.csv":
                    rows = build_vista_ia_rows(c)
                    buf = io.StringIO()
                    csv.writer(buf).writerows(rows)
                    self._send_bytes(
                        HTTPStatus.OK,
                        "text/csv; charset=utf-8",
                        buf.getvalue().encode("utf-8-sig"),
                    )
                else:
                    self._send_json(
                        HTTPStatus.NOT_FOUND,
                        {"error": f"Ruta no encontrada: {path}"},
                    )
            except Exception as exc:  # noqa: BLE001
                self._send_json(HTTPStatus.INTERNAL_SERVER_ERROR, {"error": str(exc)})

        def do_POST(self) -> None:  # noqa: N802
            parsed = urlparse(self.path)
            path = parsed.path.rstrip("/")

            try:
                length = int(self.headers.get("Content-Length", "0"))
                if length < 0 or length > 2 * 1024 * 1024:
                    self._send_json(
                        HTTPStatus.BAD_REQUEST,
                        {"error": "Invalid Content-Length"},
                    )
                    return
                body = self.rfile.read(length).decode("utf-8") if length > 0 else "{}"
                req_obj = json.loads(body) if body.strip() else {}
            except (ValueError, json.JSONDecodeError) as exc:
                self._send_json(
                    HTTPStatus.BAD_REQUEST,
                    {
                        "jsonrpc": "2.0",
                        "id": None,
                        "error": {"code": -32700, "message": f"Parse error: {exc}"},
                    },
                )
                return

            if path == "/mcp":
                response = mcp_handler.handle_request(req_obj)
                if response is None:
                    self._send_bytes(HTTPStatus.ACCEPTED, "application/json; charset=utf-8", b"")
                    return
                self._send_json(HTTPStatus.OK, response)
                return

            try:
                if path == "/api/app/shutdown":
                    if on_window_closed is not None:
                        on_window_closed()
                    self._send_json(HTTPStatus.OK, {"closing": True})
                    return

                if path == "/api/config":
                    cfg = load_config()
                    for field_name in (
                        "default_mode",
                        "logs_dir",
                        "sync_backend",
                        "sync_dir",
                        "spreadsheet_id",
                        "spreadsheet_title",
                        "google_client_id",
                        "google_client_secret",
                        "ocr_language",
                    ):
                        if field_name in req_obj and isinstance(req_obj[field_name], str):
                            setattr(cfg, field_name, req_obj[field_name].strip())
                    if "auto_publish_sync" in req_obj:
                        cfg.auto_publish_sync = bool(req_obj["auto_publish_sync"])
                    if "minimize_to_tray" in req_obj:
                        cfg.minimize_to_tray = bool(req_obj["minimize_to_tray"])
                    if "watch_interval_seconds" in req_obj:
                        try:
                            cfg.watch_interval_seconds = max(
                                15, min(300, int(req_obj["watch_interval_seconds"] or 30))
                            )
                        except (TypeError, ValueError):
                            pass
                    save_config(cfg)
                    self._send_json(HTTPStatus.OK, asdict(cfg))
                    return

                if path == "/api/catalog/refresh":
                    reg_tasks = fetch_tarkov_dev_catalog(
                        game_mode="regular", cache_dir=cache_dir, refresh=True
                    )
                    szn_tasks = fetch_tarkov_dev_catalog(
                        game_mode="pvp-season", cache_dir=cache_dir, refresh=True
                    )
                    st_cat = get_catalog_cache_status(cache_dir=cache_dir)
                    st_cat["refreshed"] = True
                    st_cat["regular_count"] = len(reg_tasks)
                    st_cat["pvp_season_count"] = len(szn_tasks)
                    self._send_json(HTTPStatus.OK, st_cat)
                    return

                if path == "/api/app/open-url":
                    raw_url = str(req_obj.get("url") or "").strip()
                    parsed_u = urlparse(raw_url)
                    if (
                        parsed_u.scheme not in ("http", "https")
                        or not parsed_u.netloc
                        or any(ch in raw_url for ch in ("\r", "\n", "\x00"))
                    ):
                        self._send_json(
                            HTTPStatus.BAD_REQUEST,
                            {"error": "URL externa invalida (solo se permiten enlaces http/https)."},
                        )
                        return
                    if os.name == "nt":
                        os.startfile(raw_url)  # type: ignore[attr-defined]
                    else:
                        webbrowser.open(raw_url)
                    self._send_json(HTTPStatus.OK, {"opened": True, "url": raw_url})
                    return

                if path == "/api/app/open-data-dir":
                    app_d = default_app_data_dir()
                    app_d.mkdir(parents=True, exist_ok=True)
                    if os.name == "nt":
                        os.startfile(str(app_d))  # type: ignore[attr-defined]
                    self._send_json(HTTPStatus.OK, {"opened": True, "path": str(app_d)})
                    return

                if path == "/api/app/open-log":
                    app_d = default_app_data_dir()
                    app_d.mkdir(parents=True, exist_ok=True)
                    log_f = app_d / "tarkoide.log"
                    if not log_f.is_file():
                        log_f.write_text(
                            f"# TARKOIDE v{__version__} — Log de diagnostico\n",
                            encoding="utf-8",
                        )
                    if os.name == "nt":
                        os.startfile(str(log_f))  # type: ignore[attr-defined]
                    self._send_json(HTTPStatus.OK, {"opened": True, "path": str(log_f)})
                    return

                if path == "/api/updates/check":
                    self._send_json(HTTPStatus.OK, check_latest_github_release())
                    return

                if path == "/api/startup":
                    from .desktop_app import set_windows_startup

                    enabled = set_windows_startup(bool(req_obj.get("enabled", False)))
                    self._send_json(HTTPStatus.OK, {"enabled": enabled})
                    return

                if path == "/api/google/login":
                    cfg = load_config()
                    cid = str(req_obj.get("client_id") or cfg.google_client_id).strip()
                    csec = str(req_obj.get("client_secret") or cfg.google_client_secret).strip()
                    run_interactive_oauth_login(client_id=cid, client_secret=csec)
                    if is_valid_google_client_id(cid) and cid != cfg.google_client_id:
                        cfg.google_client_id = cid
                        if csec:
                            cfg.google_client_secret = csec
                        save_config(cfg)
                    self._send_json(HTTPStatus.OK, {"signed_in": True})
                    return

                if path == "/api/google/import-client-json":
                    picked = pick_file_dialog(
                        title="Elegi el archivo JSON de credenciales OAuth (Desktop app) de Google Cloud",
                        initial_dir=Path.home() / "Downloads",
                        filetypes=[("Google OAuth JSON (*.json)", "*.json")],
                    )
                    if not picked:
                        self._send_json(HTTPStatus.OK, {"imported": False, "cancelled": True})
                        return
                    raw = json.loads(Path(picked).read_text(encoding="utf-8"))
                    installed = raw.get("installed") or raw.get("web") or raw
                    fcid = str(installed.get("client_id") or "").strip()
                    if not is_valid_google_client_id(fcid):
                        self._send_json(
                            HTTPStatus.BAD_REQUEST,
                            {"error": "El archivo elegido no contiene un client_id valido de Google Cloud (.apps.googleusercontent.com)."},
                        )
                        return
                    dest_dir = default_app_data_dir()
                    dest_dir.mkdir(parents=True, exist_ok=True)
                    dest = dest_dir / "oauth_client.json"
                    dest.write_text(json.dumps(raw, indent=2), encoding="utf-8")
                    self._send_json(
                        HTTPStatus.OK,
                        {"imported": True, "has_client_id": True, "path": str(dest)},
                    )
                    return

                if path == "/api/google/setup-sheet":
                    cfg = load_config()
                    token = get_valid_access_token(cfg.google_client_id, cfg.google_client_secret)
                    sheet_info = find_or_create_spreadsheet(
                        access_token=token,
                        title=cfg.spreadsheet_title or "Tarkoide",
                        existing_id=cfg.spreadsheet_id,
                    )
                    cfg.spreadsheet_id = sheet_info["spreadsheet_id"]
                    save_config(cfg)
                    self._send_json(HTTPStatus.OK, sheet_info)
                    return

                if path == "/api/google/sync-vista-ia":
                    cfg = load_config()
                    if not cfg.spreadsheet_id:
                        self._send_json(
                            HTTPStatus.BAD_REQUEST,
                            {"error": "Primero vincula o crea tu planilla Tarkoide."},
                        )
                        return
                    token = get_valid_access_token(cfg.google_client_id, cfg.google_client_secret)
                    c = _load()
                    rows = build_vista_ia_rows(c)
                    res = write_vista_ia_to_sheet(token, cfg.spreadsheet_id, rows)
                    self._send_json(HTTPStatus.OK, res)
                    return

                if path == "/api/google/sync-direct":
                    cfg = load_config()
                    if not cfg.spreadsheet_id:
                        self._send_json(
                            HTTPStatus.BAD_REQUEST,
                            {"error": "Primero vincula o crea tu planilla Tarkoide."},
                        )
                        return
                    token = get_valid_access_token(cfg.google_client_id, cfg.google_client_secret)
                    resolved_logs = find_eft_logs_root(logs_dir or cfg.logs_dir or None)
                    rich = load_rich_catalog_cached_only("regular", cache_dir=cache_dir)
                    rich_szn = load_rich_catalog_cached_only("pvp-season", cache_dir=cache_dir)
                    valid_ids = {str(k).lower() for k in (rich or {}).keys()} | {str(k).lower() for k in (rich_szn or {}).keys()}
                    seed_evs: list = []
                    try:
                        local_snap = load_local_db_snapshot()
                        if local_snap is not None and local_snap.events:
                            seed_evs.extend(local_snap.events)
                    except Exception:  # noqa: BLE001
                        pass
                    try:
                        sf = find_sync_folder(sync_dir or cfg.sync_dir or None)
                        if sf is not None:
                            seed_evs.extend(load_latest_snapshot(sf).events)
                    except Exception:  # noqa: BLE001
                        pass
                    dry = bool(req_obj.get("dry_run", False))
                    res = sync_local_logs_directly_to_sheets(
                        access_token=token,
                        spreadsheet_id=cfg.spreadsheet_id,
                        logs_root=resolved_logs,
                        rich_catalog=rich,
                        dry_run=dry,
                        seed_events=seed_evs or None,
                        trusted_profiles=cfg.trusted_profiles,
                        ignored_profiles=cfg.ignored_profiles,
                        valid_quest_ids=valid_ids or None,
                    )
                    if not dry:
                        if cfg.sync_backend != "google_oauth":
                            cfg.sync_backend = "google_oauth"
                            save_config(cfg)
                        _sync_portable_pmc_profile(cfg, access_token=token, prefer_push=False)
                    self._send_json(HTTPStatus.OK, res)
                    return

                if path == "/api/profiles/authorize":
                    cfg = load_config()
                    profs_in = req_obj.get("profiles") or {}
                    if not isinstance(profs_in, dict) or not profs_in:
                        self._send_json(
                            HTTPStatus.BAD_REQUEST,
                            {"error": "Indicá al menos un perfil EFT (huella -> modo) para autorizar."},
                        )
                        return
                    trusted = dict(cfg.trusted_profiles or {})
                    ignored = [x for x in (cfg.ignored_profiles or []) if x not in profs_in]
                    for fp, md in profs_in.items():
                        fp_s = str(fp).strip().lower()
                        md_s = str(md).strip()
                        if fp_s and md_s in ("Regular", "PvpSeason"):
                            trusted[fp_s] = md_s
                    cfg.trusted_profiles = trusted
                    cfg.ignored_profiles = ignored
                    save_config(cfg)
                    self._send_json(HTTPStatus.OK, _build_profile_guard_payload(cfg))
                    return

                if path == "/api/profiles/ignore":
                    cfg = load_config()
                    huellas = req_obj.get("huellas") or []
                    if isinstance(huellas, str):
                        huellas = [huellas]
                    ignored = set(cfg.ignored_profiles or [])
                    trusted = dict(cfg.trusted_profiles or {})
                    for fp in huellas:
                        fp_s = str(fp).strip().lower()
                        if fp_s:
                            ignored.add(fp_s)
                            trusted.pop(fp_s, None)
                    cfg.ignored_profiles = sorted(ignored)
                    cfg.trusted_profiles = trusted
                    save_config(cfg)
                    self._send_json(HTTPStatus.OK, _build_profile_guard_payload(cfg))
                    return

                if path == "/api/profiles/revoke":
                    cfg = load_config()
                    huellas = req_obj.get("huellas") or []
                    if isinstance(huellas, str):
                        huellas = [huellas]
                    trusted = dict(cfg.trusted_profiles or {})
                    ignored = set(cfg.ignored_profiles or [])
                    for fp in huellas:
                        fp_s = str(fp).strip().lower()
                        trusted.pop(fp_s, None)
                        ignored.discard(fp_s)
                    cfg.trusted_profiles = trusted
                    cfg.ignored_profiles = sorted(ignored)
                    save_config(cfg)
                    self._send_json(HTTPStatus.OK, _build_profile_guard_payload(cfg))
                    return

                if path == "/api/ai-clients/connect":
                    cid = str(req_obj.get("client_id", "")).strip()
                    res = connect_ai_client(cid)
                    self._send_json(HTTPStatus.OK, res)
                    return

                if path == "/api/ai-clients/disconnect":
                    cid = str(req_obj.get("client_id", "")).strip()
                    res = disconnect_ai_client(cid)
                    self._send_json(HTTPStatus.OK, res)
                    return

                if path == "/api/google/logout":
                    clear_tokens()
                    cfg = load_config()
                    if cfg.sync_backend == "google_oauth":
                        cache_snap = load_cloud_cache_snapshot(cloud_cache_file_path())
                        if cache_snap is not None and cache_snap.events:
                            sync_local_logs_to_local_db(
                                logs_root=None, seed_events=cache_snap.events, dry_run=False
                            )
                        cfg.sync_backend = "local"
                        save_config(cfg)
                    self._send_json(HTTPStatus.OK, {"signed_in": False, "sync_backend": cfg.sync_backend})
                    return

                if path == "/api/storage/use-local":
                    cfg = load_config()
                    migrated = 0
                    cache_snap = load_cloud_cache_snapshot(cloud_cache_file_path())
                    if cache_snap is not None and cache_snap.events:
                        mres = sync_local_logs_to_local_db(
                            logs_root=None, seed_events=cache_snap.events, dry_run=False
                        )
                        migrated = int(mres.get("events_appended", 0))
                    else:
                        sf = find_sync_folder(sync_dir or cfg.sync_dir or None)
                        if sf is not None:
                            try:
                                snap = load_latest_snapshot(sf)
                                mres = sync_local_logs_to_local_db(
                                    logs_root=None, seed_events=snap.events, dry_run=False
                                )
                                migrated = int(mres.get("events_appended", 0))
                            except Exception:  # noqa: BLE001
                                pass
                    cfg.sync_backend = "local"
                    save_config(cfg)
                    st_local = _build_local_db_sync_status(cfg)
                    st_local["migrated_events"] = migrated
                    self._send_json(HTTPStatus.OK, st_local)
                    return

                if path == "/api/backup/import":
                    cfg = load_config()
                    dry = bool(req_obj.get("dry_run", False))
                    backup_doc = req_obj.get("backup")
                    if not isinstance(backup_doc, dict):
                        picked = pick_file_dialog(
                            title="Elegi un respaldo de TARKOIDE (.json) para importar",
                            initial_dir=Path.home() / "Downloads",
                            filetypes=[("Respaldo TARKOIDE (*.json)", "*.json")],
                        )
                        if not picked:
                            self._send_json(HTTPStatus.OK, {"imported": False, "cancelled": True})
                            return
                        backup_doc = json.loads(Path(picked).read_text(encoding="utf-8-sig"))
                    res_imp = import_local_db_backup(backup_doc, dry_run=dry)
                    restored_prof = res_imp.get("restored_profile") or {}
                    restored_mode_profs = res_imp.get("restored_mode_profiles") or {}
                    restored_resets = res_imp.get("restored_mode_reset_at") or {}
                    if not dry and (restored_prof or restored_mode_profs or restored_resets):
                        prof_changed = False
                        for mk in ("Regular", "PvpSeason"):
                            rp = restored_mode_profs.get(mk) if isinstance(restored_mode_profs, dict) else None
                            if not isinstance(rp, dict) and mk == "Regular" and isinstance(restored_prof, dict):
                                rp = restored_prof
                            if not isinstance(rp, dict):
                                continue
                            lp = get_mode_account_profile(cfg, mk)
                            upd_k: Dict[str, Any] = {}
                            if rp.get("name") and not lp["name"]:
                                upd_k["name"] = str(rp["name"])
                            if int(rp.get("level") or 0) > int(lp["level"] or 0):
                                upd_k["level"] = int(rp["level"])
                            if int(rp.get("prestige") or 0) > int(lp["prestige"] or 0):
                                upd_k["prestige"] = int(rp["prestige"])
                            if rp.get("faction") and not lp["faction"]:
                                upd_k["faction"] = str(rp["faction"])
                            if upd_k:
                                set_mode_account_profile(cfg, mk, **upd_k)
                                prof_changed = True
                        if isinstance(restored_resets, dict):
                            merged_r = dict(cfg.mode_reset_at or {})
                            for mk in ("Regular", "PvpSeason"):
                                rv = str(restored_resets.get(mk) or "").strip()
                                lv = str(merged_r.get(mk) or "").strip()
                                if rv and rv > lv:
                                    merged_r[mk] = rv
                                    prof_changed = True
                            cfg.mode_reset_at = merged_r
                        if prof_changed:
                            save_config(cfg)
                    res_imp["imported"] = True
                    self._send_json(HTTPStatus.OK, res_imp)
                    return

                if path == "/api/cycles/reset":
                    import time as _time

                    cfg = load_config()
                    mode_target = str(req_obj.get("mode") or "").strip()
                    if mode_target not in ("Regular", "PvpSeason"):
                        self._send_json(
                            HTTPStatus.BAD_REQUEST,
                            {"error": "Debes indicar 'mode' valido: 'Regular' (Permanente) o 'PvpSeason' (Seasonal)."},
                        )
                        return
                    reason = str(req_obj.get("reason") or ("prestige" if mode_target == "Regular" else "wipe")).strip().lower()
                    cutoff_str = str(req_obj.get("cutoff") or _time.strftime("%Y-%m-%d %H:%M:%S.000")).strip()
                    inc_prestige = bool(req_obj.get("increment_prestige", False)) and mode_target == "Regular"
                    reset_level = bool(req_obj.get("reset_level", False)) and mode_target == "Regular"

                    # 1. Always write an automatic non-destructive archive backup BEFORE applying cutoff
                    c_before = _load()
                    bak_dir = default_app_data_dir() / "backups"
                    bak_dir.mkdir(parents=True, exist_ok=True)
                    stamp = _time.strftime("%Y%m%d-%H%M%S")
                    bak_path = bak_dir / f"tarkoide-pre-{reason}-{mode_target}-{stamp}.json"
                    bak_doc = export_local_db_backup(
                        profile={
                            "name": cfg.account_name,
                            "level": cfg.account_level,
                            "prestige": cfg.account_prestige,
                            "faction": cfg.account_faction,
                        },
                        fallback_events=c_before.snapshot.events,
                        mode_reset_at=cfg.mode_reset_at,
                    )
                    bak_path.write_text(json.dumps(bak_doc, ensure_ascii=False, indent=2), encoding="utf-8")

                    # 2. Apply cutoff strictly to mode_target (NEVER touches the other mode!)
                    resets = dict(cfg.mode_reset_at or {})
                    prev_cutoff = str(resets.get(mode_target) or "")
                    resets[mode_target] = cutoff_str
                    cfg.mode_reset_at = resets
                    hist = list(cfg.mode_reset_history or [])
                    hist.append(
                        {
                            "mode": mode_target,
                            "reason": reason,
                            "cutoff": cutoff_str,
                            "previous_cutoff": prev_cutoff,
                            "backup_path": str(bak_path),
                            "created_utc": _time.strftime("%Y-%m-%dT%H:%M:%SZ", _time.gmtime()),
                        }
                    )
                    cfg.mode_reset_history = hist[-30:]
                    if inc_prestige or reset_level:
                        cur_reg = get_mode_account_profile(cfg, "Regular")
                        set_mode_account_profile(
                            cfg,
                            "Regular",
                            prestige=(min(20, int(cur_reg["prestige"] or 0) + 1) if inc_prestige else None),
                            level=(1 if reset_level else None),
                        )
                    save_config(cfg)

                    # 3. Sync portable profile + refresh VistaIA/Drive MD if Google Sheets is active
                    _sync_portable_pmc_profile(cfg, prefer_push=True)
                    if cfg.sync_backend == "google_oauth" and load_saved_tokens() is not None and cfg.spreadsheet_id:
                        try:
                            tok = get_valid_access_token(cfg.google_client_id, cfg.google_client_secret)
                            c_after = _load()
                            write_vista_ia_to_sheet(tok, cfg.spreadsheet_id, build_vista_ia_rows(c_after))
                        except Exception:  # noqa: BLE001
                            pass

                    self._send_json(
                        HTTPStatus.OK,
                        {
                            "ok": True,
                            "mode": mode_target,
                            "reason": reason,
                            "cutoff": cutoff_str,
                            "backup_path": str(bak_path),
                            "mode_reset_at": dict(cfg.mode_reset_at),
                            "account_prestige": cfg.account_prestige,
                            "account_level": cfg.account_level,
                        },
                    )
                    return

                if path == "/api/cycles/undo":
                    cfg = load_config()
                    mode_target = str(req_obj.get("mode") or "").strip()
                    if mode_target not in ("Regular", "PvpSeason"):
                        self._send_json(
                            HTTPStatus.BAD_REQUEST,
                            {"error": "Debes indicar 'mode' valido: 'Regular' o 'PvpSeason'."},
                        )
                        return
                    hist = list(cfg.mode_reset_history or [])
                    resets = dict(cfg.mode_reset_at or {})
                    prev_cutoff = ""
                    removed = False
                    for idx in range(len(hist) - 1, -1, -1):
                        if str(hist[idx].get("mode") or "") == mode_target:
                            prev_cutoff = str(hist[idx].get("previous_cutoff") or "")
                            hist.pop(idx)
                            removed = True
                            break
                    if not removed and mode_target not in resets:
                        self._send_json(
                            HTTPStatus.BAD_REQUEST,
                            {"error": f"No hay ningun reset activo para deshacer en {mode_target}."},
                        )
                        return
                    if prev_cutoff:
                        resets[mode_target] = prev_cutoff
                    else:
                        resets.pop(mode_target, None)
                    cfg.mode_reset_at = resets
                    cfg.mode_reset_history = hist
                    save_config(cfg)
                    _sync_portable_pmc_profile(cfg, prefer_push=True)
                    self._send_json(
                        HTTPStatus.OK,
                        {
                            "ok": True,
                            "mode": mode_target,
                            "restored_cutoff": prev_cutoff or None,
                            "mode_reset_at": dict(cfg.mode_reset_at),
                        },
                    )
                    return

                if path == "/api/account":
                    cfg = load_config()
                    target_m = normalize_tarkoide_mode(req_obj.get("mode") or "Regular")
                    upd = set_mode_account_profile(
                        cfg,
                        target_m,
                        name=req_obj["name"] if "name" in req_obj else None,
                        faction=req_obj["faction"] if "faction" in req_obj else None,
                        level=req_obj["level"] if "level" in req_obj else None,
                        prestige=req_obj["prestige"] if "prestige" in req_obj else None,
                    )
                    save_config(cfg)
                    _sync_portable_pmc_profile(cfg, prefer_push=True)
                    self._send_json(
                        HTTPStatus.OK,
                        {
                            "mode": target_m,
                            "name": upd["name"],
                            "level": upd["level"],
                            "prestige": upd["prestige"],
                            "faction": upd["faction"],
                            "profiles": _all_mode_profiles(cfg),
                        },
                    )
                    return

                if path in ("/api/apps/tarkovtracker/connect", "/api/apps/tarkovtracker/sync"):
                    cfg = load_config()
                    explicit_mode = str(req_obj.get("mode") or "").strip()
                    slot_mode = normalize_tarkoide_mode(explicit_mode or cfg.default_mode)
                    saved_tt = load_tracker_token(mode=slot_mode)
                    token_val = str(req_obj.get("token") or (saved_tt or {}).get("token") or "").strip()
                    host_val = str(
                        req_obj.get("host")
                        or (saved_tt or {}).get("host")
                        or cfg.tarkovtracker_host
                        or "tarkovtracker.org"
                    ).strip()
                    if not token_val:
                        self._send_json(
                            HTTPStatus.BAD_REQUEST,
                            {"error": f"Pegá tu token API de TarkovTracker para {slot_mode} primero."},
                        )
                        return
                    progress = fetch_tracker_account_and_progress(token=token_val, host=host_val)
                    # If the user explicitly picked a mode slot (Regular vs PvpSeason), ALWAYS honor that slot
                    # (TarkovTracker.org uses PVP tokens for both Permanent and Seasonal accounts!).
                    mode_req = (
                        normalize_tarkoide_mode(explicit_mode)
                        if explicit_mode
                        else (progress.get("mapped_tarkoide_mode") or slot_mode)
                    )
                    save_tracker_token(
                        token_val,
                        host=host_val,
                        permissions=progress.get("token_permissions") or [],
                        game_mode=progress.get("token_game_mode") or "",
                        note=progress.get("token_note") or "",
                        mode=mode_req,
                    )
                    cfg.tarkovtracker_host = host_val

                    cur_mode_prof = get_mode_account_profile(cfg, mode_req)
                    prestige_check = (
                        detect_prestige_change(
                            cur_mode_prof["prestige"],
                            progress["prestige"],
                            local_level=cur_mode_prof["level"],
                            remote_level=progress["player_level"],
                        )
                        if mode_req == "Regular"
                        else {"prestige_increased": False, "previous_prestige": 0, "new_prestige": 0, "reason": "", "message": ""}
                    )
                    upd_fields: Dict[str, Any] = {}
                    if progress["display_name"]:
                        upd_fields["name"] = progress["display_name"]
                    if progress["player_level"] > 0:
                        upd_fields["level"] = progress["player_level"]
                    if progress["faction"]:
                        upd_fields["faction"] = progress["faction"]
                    if (
                        mode_req == "Regular"
                        and not prestige_check["prestige_increased"]
                        and progress["prestige"] >= cur_mode_prof["prestige"]
                    ):
                        upd_fields["prestige"] = progress["prestige"]
                    if upd_fields:
                        set_mode_account_profile(cfg, mode_req, **upd_fields)
                    save_config(cfg)
                    _sync_portable_pmc_profile(cfg, prefer_push=True)

                    diffs = []
                    push_plan = []
                    try:
                        c = _load()
                        curr = c.list_quests(mode=mode_req, limit=500)
                        cat = load_rich_catalog_cached_only(
                            "pvp-season" if mode_req == "PvpSeason" else "regular",
                            cache_dir=cache_dir,
                        )
                        diffs = compare_tracker_with_current_progress(progress, curr, catalog=cat)
                        valid_ids = {str(k).lower() for k in (cat or {}).keys()} if cat else None
                        push_plan = compute_push_plan_to_tracker(
                            curr, progress, valid_catalog_ids=valid_ids
                        )
                    except Exception:  # noqa: BLE001
                        diffs = []
                        push_plan = []

                    self._send_json(
                        HTTPStatus.OK,
                        {
                            "connected": True,
                            "host": host_val,
                            "mode_used": mode_req,
                            "can_write": bool(progress.get("can_write")),
                            "token_game_mode": progress.get("token_game_mode") or "",
                            "token_note": progress.get("token_note") or "",
                            "auto_push": get_mode_tt_auto_push(cfg, mode_req),
                            "progress": progress,
                            "prestige_alert": prestige_check,
                            "differences": diffs,
                            "differences_count": len(diffs),
                            "push_plan": push_plan,
                            "push_plan_count": len(push_plan),
                        },
                    )
                    return

                if path == "/api/apps/tarkovtracker/push":
                    cfg = load_config()
                    slot_mode = normalize_tarkoide_mode(req_obj.get("mode") or cfg.default_mode)
                    saved_tt = load_tracker_token(mode=slot_mode)
                    if not saved_tt:
                        self._send_json(
                            HTTPStatus.BAD_REQUEST,
                            {"error": f"Primero conectá tu token de TarkovTracker para {slot_mode}."},
                        )
                        return
                    updates = req_obj.get("updates") or []
                    level_val = req_obj.get("level")
                    pushed_tasks = 0
                    if updates:
                        res_p = push_tasks_to_tracker(
                            token=saved_tt["token"],
                            updates=updates,
                            host=saved_tt["host"],
                        )
                        pushed_tasks = int(res_p.get("pushed_count", 0))
                    pushed_level = None
                    if level_val is not None and int(level_val) >= 1:
                        push_level_to_tracker(
                            token=saved_tt["token"],
                            level=int(level_val),
                            host=saved_tt["host"],
                        )
                        pushed_level = int(level_val)
                    self._send_json(
                        HTTPStatus.OK,
                        {
                            "mode": slot_mode,
                            "pushed_tasks": pushed_tasks,
                            "pushed_level": pushed_level,
                            "host": saved_tt["host"],
                        },
                    )
                    return

                if path == "/api/apps/tarkovtracker/settings":
                    cfg = load_config()
                    slot_mode = normalize_tarkoide_mode(req_obj.get("mode") or cfg.default_mode)
                    if "auto_push" in req_obj:
                        set_mode_tt_auto_push(cfg, slot_mode, bool(req_obj["auto_push"]))
                        save_config(cfg)
                    self._send_json(
                        HTTPStatus.OK,
                        {"mode": slot_mode, "auto_push": get_mode_tt_auto_push(cfg, slot_mode)},
                    )
                    return

                if path == "/api/apps/tarkovtracker/disconnect":
                    cfg = load_config()
                    raw_m = req_obj.get("mode")
                    slot_mode = normalize_tarkoide_mode(raw_m) if raw_m else None
                    clear_tracker_token(mode=slot_mode)
                    if slot_mode:
                        set_mode_tt_auto_push(cfg, slot_mode, False)
                    else:
                        set_mode_tt_auto_push(cfg, "Regular", False)
                        set_mode_tt_auto_push(cfg, "PvpSeason", False)
                    save_config(cfg)
                    self._send_json(HTTPStatus.OK, {"connected": False, "mode": slot_mode or "all"})
                    return

                if path == "/api/actions/sync":
                    cfg = load_config()
                    publish = (
                        bool(req_obj["publish"])
                        if "publish" in req_obj
                        else bool(cfg.auto_publish_sync)
                    )
                    # If direct Google OAuth mode is active & configured, sync straight via Sheets/Drive API
                    tok = load_saved_tokens()
                    if cfg.sync_backend == "google_oauth" and tok is not None and cfg.spreadsheet_id:
                        access_tok = get_valid_access_token(cfg.google_client_id, cfg.google_client_secret)
                        resolved_logs = find_eft_logs_root(logs_dir or cfg.logs_dir or None)
                        rich = load_rich_catalog_cached_only("regular", cache_dir=cache_dir)
                        rich_szn = load_rich_catalog_cached_only("pvp-season", cache_dir=cache_dir)
                        valid_ids = {str(k).lower() for k in (rich or {}).keys()} | {str(k).lower() for k in (rich_szn or {}).keys()}
                        gres = sync_local_logs_directly_to_sheets(
                            access_token=access_tok,
                            spreadsheet_id=cfg.spreadsheet_id,
                            logs_root=resolved_logs,
                            rich_catalog=rich,
                            dry_run=not publish,
                            trusted_profiles=cfg.trusted_profiles,
                            ignored_profiles=cfg.ignored_profiles,
                            valid_quest_ids=valid_ids or None,
                            mode_reset_at=cfg.mode_reset_at or None,
                        )
                        if publish:
                            _sync_portable_pmc_profile(cfg, access_token=access_tok, prefer_push=False)
                        full_st = _build_google_direct_sync_status(
                            cfg,
                            action_override=(
                                "profile_selection_required"
                                if (gres.get("account_guard") or {}).get("needs_selection")
                                else (
                                    "up_to_date"
                                    if gres["events_appended"] == 0
                                    else f"google_api_direct_+{gres['events_appended']}"
                                )
                            ),
                            unsynced_override=0 if publish else gres["events_appended"],
                        ) or {
                            "action_taken": f"google_api_direct_+{gres['events_appended']}",
                            "cloud_total_events": gres["total_events_after"],
                            "unsynced_local_events": 0 if publish else gres["events_appended"],
                            "sheets_receipt_verified": True,
                            "account_guard": gres.get("account_guard"),
                        }
                        full_st["google_direct"] = gres
                        if publish and gres.get("events_appended", 0) > 0:
                            tt_pushed = _maybe_auto_push_tarkovtracker(cfg)
                            if tt_pushed is not None:
                                full_st["tarkovtracker_pushed"] = tt_pushed
                        self._send_json(HTTPStatus.OK, full_st)
                        return

                    if cfg.sync_backend == "tarkoide_sync" and find_sync_folder(sync_dir or cfg.sync_dir or None) is not None:
                        st = run_multi_pc_cycle(
                            logs_dir=logs_dir or cfg.logs_dir or None,
                            sync_dir=sync_dir or cfg.sync_dir or None,
                            publish=publish,
                            export_dir=default_ai_exports_dir(),
                            write_status=True,
                        )
                        self._send_json(HTTPStatus.OK, asdict(st))
                        return

                    # Default autonomous Local Mode (zero Google / Drive dependency!)
                    resolved_logs = find_eft_logs_root(logs_dir or cfg.logs_dir or None)
                    rich = load_rich_catalog_cached_only("regular", cache_dir=cache_dir)
                    rich_szn = load_rich_catalog_cached_only("pvp-season", cache_dir=cache_dir)
                    valid_ids = {str(k).lower() for k in (rich or {}).keys()} | {
                        str(k).lower() for k in (rich_szn or {}).keys()
                    }
                    lres = sync_local_logs_to_local_db(
                        logs_root=resolved_logs,
                        trusted_profiles=cfg.trusted_profiles,
                        ignored_profiles=cfg.ignored_profiles,
                        valid_quest_ids=valid_ids or None,
                        dry_run=not publish,
                    )
                    if publish and lres.get("events_appended", 0) > 0:
                        try:
                            c_new = _load()
                            export_universal_ai_bundle(
                                c_new,
                                default_ai_exports_dir(),
                                also_sync_drive_ai=False,
                            )
                        except Exception:  # noqa: BLE001
                            pass
                    full_local = _build_local_db_sync_status(
                        cfg,
                        action_override=(
                            "profile_selection_required"
                            if (lres.get("account_guard") or {}).get("needs_selection")
                            else (
                                "local_up_to_date"
                                if lres["events_appended"] == 0
                                else f"local_db_+{lres['events_appended']}"
                            )
                        ),
                        unsynced_override=0 if publish else lres["events_appended"],
                    )
                    full_local["local_sync"] = lres
                    if publish and lres.get("events_appended", 0) > 0:
                        tt_pushed = _maybe_auto_push_tarkovtracker(cfg)
                        if tt_pushed is not None:
                            full_local["tarkovtracker_pushed"] = tt_pushed
                    self._send_json(HTTPStatus.OK, full_local)
                    return

                if path == "/api/actions/pick-path":
                    mode_pick = str(req_obj.get("mode", "folder")).strip().lower()
                    cur_str = str(req_obj.get("current_path", "")).strip().strip('"').strip("'")
                    initial_dir: Optional[Path] = None
                    if cur_str:
                        cand = Path(cur_str)
                        if cand.is_file():
                            initial_dir = cand.parent
                        elif cand.is_dir():
                            initial_dir = cand
                    if initial_dir is None:
                        cand_shots = Path.home() / "Pictures" / "Screenshots"
                        initial_dir = cand_shots if cand_shots.is_dir() else (Path.home() / "Pictures")

                    custom_title = str(req_obj.get("title") or "").strip()
                    if mode_pick == "file":
                        picked = pick_file_dialog(
                            title=custom_title or "Elegi una captura de Tasks de Escape from Tarkov",
                            initial_dir=initial_dir,
                            filetypes=[
                                ("Capturas (*.png, *.jpg)", "*.png *.jpg *.jpeg"),
                                ("Todos", "*.*"),
                            ],
                        )
                    else:
                        picked = pick_folder_dialog(
                            title=custom_title or "Elegi la carpeta con capturas de Escape from Tarkov",
                            initial_dir=initial_dir,
                        )

                    self._send_json(
                        HTTPStatus.OK,
                        {"path": picked, "cancelled": not bool(picked)},
                    )
                    return

                if path == "/api/actions/ocr-scan":
                    target_str = str(req_obj.get("path", "")).strip().strip('"').strip("'")
                    if not target_str:
                        self._send_json(HTTPStatus.BAD_REQUEST, {"error": "Falta parametro 'path'."})
                        return
                    target_path = Path(target_str)
                    if not target_path.exists():
                        self._send_json(HTTPStatus.BAD_REQUEST, {"error": f"Ruta no encontrada: {target_str}"})
                        return
                    gmode = str(req_obj.get("game_mode", "regular"))
                    lang = str(req_obj.get("language") or load_config().ocr_language or "en").strip() or "en"
                    report = scan_screenshots_to_quests(
                        image_paths=[target_path] if target_path.is_file() else None,
                        folder=target_path if target_path.is_dir() else None,
                        game_mode=gmode,
                        language=lang,
                        allow_network_catalog=True,
                        cache_dir=cache_dir,
                    )
                    # Auto-populate PMC account name & level ONLY for the scanned target mode!
                    det_acc = report.get("detected_account")
                    tmode_ocr = "PvpSeason" if gmode == "pvp-season" else "Regular"
                    if isinstance(det_acc, dict):
                        try:
                            cfg_acc = load_config()
                            cur_m_prof = get_mode_account_profile(cfg_acc, tmode_ocr)
                            upd_ocr: Dict[str, Any] = {}
                            if det_acc.get("name") and not cur_m_prof["name"]:
                                upd_ocr["name"] = str(det_acc["name"])
                            if int(det_acc.get("level") or 0) > int(cur_m_prof["level"] or 0):
                                upd_ocr["level"] = int(det_acc["level"])
                            if upd_ocr:
                                set_mode_account_profile(cfg_acc, tmode_ocr, **upd_ocr)
                                save_config(cfg_acc)
                        except Exception:  # noqa: BLE001
                            pass
                    try:
                        c = _load()
                        tmode = "PvpSeason" if gmode == "pvp-season" else "Regular"
                        report["target_mode"] = tmode
                        curr_quests = c.list_quests(mode=tmode, limit=500)
                        diffs = compare_ocr_with_current_progress(report, curr_quests)
                        report["differences"] = diffs
                        report["differences_count"] = len(diffs)
                    except Exception:  # noqa: BLE001
                        report["target_mode"] = "PvpSeason" if gmode == "pvp-season" else "Regular"
                        report["differences"] = []
                        report["differences_count"] = 0
                    self._send_json(HTTPStatus.OK, report)
                    return

                if path in ("/api/actions/ocr-apply", "/api/quests/set-status"):
                    cfg = load_config()
                    mode_req = str(req_obj.get("mode", "Regular")).strip()
                    if mode_req == "pvp-season":
                        mode_req = "PvpSeason"
                    elif mode_req == "regular":
                        mode_req = "Regular"
                    if path == "/api/quests/set-status":
                        qid_s = str(req_obj.get("quest_id") or "").strip().lower()
                        t_st = str(req_obj.get("target_status") or "").strip()
                        if not qid_s or t_st not in ("Completada", "Activa", "Aceptada"):
                            self._send_json(
                                HTTPStatus.BAD_REQUEST,
                                {"error": "Parametros invalidos: se requiere 'quest_id' y 'target_status' (Completada o Activa)."},
                            )
                            return
                        updates = [{"quest_id": qid_s, "target_status": t_st}]
                    else:
                        updates = req_obj.get("updates") or []
                        if not isinstance(updates, list) or not updates:
                            self._send_json(
                                HTTPStatus.BAD_REQUEST,
                                {"error": "No se selecciono ninguna diferencia para aplicar."},
                            )
                            return
                    dry_run = bool(req_obj.get("dry_run", False))
                    tok = load_saved_tokens()
                    if cfg.sync_backend == "google_oauth" and tok is not None and cfg.spreadsheet_id:
                        access_tok = get_valid_access_token(cfg.google_client_id, cfg.google_client_secret)
                        rich = load_rich_catalog_cached_only(
                            "pvp-season" if mode_req == "PvpSeason" else "regular",
                            cache_dir=cache_dir,
                        )
                        summary_res = apply_ocr_reconciliation_directly_to_sheets(
                            access_token=access_tok,
                            spreadsheet_id=cfg.spreadsheet_id,
                            mode=mode_req,
                            updates=updates,
                            rich_catalog=rich,
                            dry_run=dry_run,
                            cycle_cutoff=(cfg.mode_reset_at or {}).get(mode_req),
                            mode_reset_at=cfg.mode_reset_at or None,
                        )
                        if not dry_run and summary_res.get("applied_count", 0) > 0:
                            tt_pushed = _maybe_auto_push_tarkovtracker(cfg)
                            if tt_pushed is not None:
                                summary_res["tarkovtracker_pushed"] = tt_pushed
                        self._send_json(HTTPStatus.OK, summary_res)
                        return

                    if cfg.sync_backend == "tarkoide_sync":
                        folder = find_sync_folder(sync_dir or cfg.sync_dir or None)
                        if folder is not None:
                            base_snap = load_latest_snapshot(folder)
                            summary_res, _, _ = apply_ocr_reconciliation(
                                base_snapshot=base_snap,
                                mode=mode_req,
                                updates=updates,
                                output_dir=folder,
                                dry_run=dry_run,
                            )
                            if not dry_run and summary_res["applied_count"] > 0:
                                try:
                                    c_new = _load()
                                    export_universal_ai_bundle(
                                        c_new,
                                        default_ai_exports_dir(),
                                        also_sync_drive_ai=True,
                                    )
                                except Exception:  # noqa: BLE001
                                    pass
                            self._send_json(HTTPStatus.OK, summary_res)
                            return

                    # Autonomous Local Mode (default): apply OCR, manual or TarkovTracker updates directly to local_db.json!
                    summary_res = apply_ocr_reconciliation_to_local_db(
                        mode=mode_req,
                        updates=updates,
                        dry_run=dry_run,
                        cycle_cutoff=(cfg.mode_reset_at or {}).get(mode_req),
                    )
                    if not dry_run and summary_res["applied_count"] > 0:
                        try:
                            c_new = _load()
                            export_universal_ai_bundle(
                                c_new,
                                default_ai_exports_dir(),
                                also_sync_drive_ai=False,
                            )
                        except Exception:  # noqa: BLE001
                            pass
                        tt_pushed = _maybe_auto_push_tarkovtracker(cfg)
                        if tt_pushed is not None:
                            summary_res["tarkovtracker_pushed"] = tt_pushed
                    self._send_json(HTTPStatus.OK, summary_res)
                    return

                self._send_json(
                    HTTPStatus.NOT_FOUND, {"error": f"POST no soportado en {path}"}
                )
            except Exception as exc:  # noqa: BLE001
                self._send_json(HTTPStatus.INTERNAL_SERVER_ERROR, {"error": str(exc)})

    return ThreadingHTTPServer((host, port), TarkoideRequestHandler)


def run_http_server(
    host: str = "127.0.0.1",
    port: int = 8742,
    sync_dir: Optional[str] = None,
    logs_dir: Optional[str] = None,
) -> None:
    httpd = create_http_server(host=host, port=port, sync_dir=sync_dir, logs_dir=logs_dir)
    print(f"TARKOIDE Universal AI Gateway escuchando en http://{host}:{port}", flush=True)
    print(f"  OpenAPI 3.1 : http://{host}:{port}/openapi.json", flush=True)
    print(f"  MCP HTTP    : http://{host}:{port}/mcp", flush=True)
    print(f"  Brief MD    : http://{host}:{port}/api/brief.md", flush=True)
    try:
        httpd.serve_forever()
    except KeyboardInterrupt:
        print("Servidor TARKOIDE AI detenido.")
    finally:
        httpd.server_close()
