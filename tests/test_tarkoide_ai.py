"""Automated unit and protocol tests for tarkoide_ai (synthetic data only)."""

from __future__ import annotations

import hashlib
import json
import tempfile
import threading
import unittest
import urllib.parse
import urllib.request
from pathlib import Path

from tarkoide_ai.ai_connectors import (
    connect_ai_client,
    detect_ai_clients,
    disconnect_ai_client,
)
from tarkoide_ai.config import (
    TarkoideConfig,
    default_app_data_dir,
    is_portable_mode,
    load_config,
    save_config,
)
from tarkoide_ai.consolidator import TarkoideConsolidator
from tarkoide_ai.desktop_app import (
    _bind_http_server_with_fallback,
    _clear_runtime_instance,
    _read_runtime_instance,
    _write_runtime_instance,
    setup_diagnostic_logging,
)
from tarkoide_ai.google_cloud import (
    CANONICAL_SHEETS,
    GoogleAuthError,
    apply_ocr_reconciliation_directly_to_sheets,
    build_create_spreadsheet_payload,
    cloud_cache_file_path,
    generate_pkce_pair,
    get_valid_access_token,
    load_saved_tokens,
    read_account_profile_from_sheet,
    sanitize_cell_value,
    save_tokens,
    sync_local_logs_directly_to_sheets,
    upload_or_update_drive_markdown,
    write_account_profile_to_sheet,
)
from tarkoide_ai.http_api import create_http_server
from tarkoide_ai.hydrator import HydrationSafetyError, hydrate_core_from_snapshot
from tarkoide_ai.log_reader import compute_huella, evaluate_profile_guard, scan_eft_logs
from tarkoide_ai.local_db import (
    apply_ocr_reconciliation_to_local_db,
    export_local_db_backup,
    import_local_db_backup,
    load_local_db_snapshot,
    sync_local_logs_to_local_db,
)
from tarkoide_ai.mcp_server import TarkoideMCPServer
from tarkoide_ai.merger import (
    SYNC2_NOTE,
    apply_ocr_reconciliation,
    merge_snapshot_with_local_logs,
    validate_sync2_snapshot,
)
from tarkoide_ai.multi_pc import export_universal_ai_bundle, run_multi_pc_cycle
from tarkoide_ai.ocr_scanner import (
    classify_eft_row_visual_status,
    classify_screenshot_screen,
    compare_ocr_with_current_progress,
    extract_eft_account_profile,
    extract_eft_structured_observations,
    infer_completed_prerequisites,
    match_ocr_lines_to_catalog,
)
from tarkoide_ai.store import (
    CATALOG_SCHEMA_VERSION,
    EFT_1_0_OBJECTIVE_PATCHES,
    EFT_GLOBAL_VAR_LL,
    IntegrityError,
    enrich_objective_description,
    get_catalog_cache_status,
    load_cloud_cache_snapshot,
    load_latest_snapshot,
    load_name_catalogs,
    normalize_map_name,
    propagate_same_trader_ll,
)
from tarkoide_ai.tarkov_tracker import (
    clear_tracker_token,
    compare_tracker_with_current_progress,
    compute_push_plan_to_tracker,
    detect_prestige_change,
    fetch_tracker_account_and_progress,
    load_tracker_token,
    parse_tracker_progress_payload,
    push_level_to_tracker,
    push_tasks_to_tracker,
    save_tracker_token,
)
from tarkoide_ai.updates import check_latest_github_release, is_newer_version
from tarkoide_ai.win_dialogs import _format_filter_specs, _run_win32_ifile_dialog


def _sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest().lower()


def _write_synthetic_sync_dir(root: Path) -> tuple[str, dict]:
    q_customs_1 = "a" * 24
    q_customs_2 = "b" * 24
    q_woods_1 = "c" * 24
    q_done = "d" * 24
    q_reg_only = "e" * 24

    events = [
        # PvpSeason: q_customs_1 accepted -> failed -> re-accepted (final: Activa)
        {
            "EventoID": "1" * 64,
            "Perfil": "p" * 64,
            "Modo": "PvpSeason",
            "MisionID": q_customs_1,
            "Tipo": 10,
            "Evento": "Aceptada",
            "FechaLog": "2026-12-01 10:00:00.000",
            "BaseTemporal": "Local",
            "BaseProvisionalID": "730f14d23f2b48c9b2c7f432c8d27212",
            "CategoriaRuta": "Seasonal base provisional",
        },
        {
            "EventoID": "2" * 64,
            "Perfil": "p" * 64,
            "Modo": "PvpSeason",
            "MisionID": q_customs_1,
            "Tipo": 11,
            "Evento": "Fallida",
            "FechaLog": "2026-12-02 12:00:00.000",
            "BaseTemporal": "Local",
            "BaseProvisionalID": "730f14d23f2b48c9b2c7f432c8d27212",
            "CategoriaRuta": "Seasonal base provisional",
        },
        {
            "EventoID": "3" * 64,
            "Perfil": "p" * 64,
            "Modo": "PvpSeason",
            "MisionID": q_customs_1,
            "Tipo": 10,
            "Evento": "Aceptada",
            "FechaLog": "2026-12-05 15:00:00.000",
            "BaseTemporal": "Local",
            "BaseProvisionalID": "730f14d23f2b48c9b2c7f432c8d27212",
            "CategoriaRuta": "Seasonal base provisional",
        },
        # PvpSeason: q_customs_2 active
        {
            "EventoID": "4" * 64,
            "Perfil": "p" * 64,
            "Modo": "PvpSeason",
            "MisionID": q_customs_2,
            "Tipo": 10,
            "Evento": "Aceptada",
            "FechaLog": "2026-12-06 18:00:00.000",
            "BaseTemporal": "Local",
            "BaseProvisionalID": "730f14d23f2b48c9b2c7f432c8d27212",
            "CategoriaRuta": "Seasonal base provisional",
        },
        # PvpSeason: q_woods_1 active
        {
            "EventoID": "5" * 64,
            "Perfil": "p" * 64,
            "Modo": "PvpSeason",
            "MisionID": q_woods_1,
            "Tipo": 10,
            "Evento": "Aceptada",
            "FechaLog": "2026-12-06 19:00:00.000",
            "BaseTemporal": "Local",
            "BaseProvisionalID": "730f14d23f2b48c9b2c7f432c8d27212",
            "CategoriaRuta": "Seasonal base provisional",
        },
        # PvpSeason: q_done accepted then completed
        {
            "EventoID": "6" * 64,
            "Perfil": "p" * 64,
            "Modo": "PvpSeason",
            "MisionID": q_done,
            "Tipo": 10,
            "Evento": "Aceptada",
            "FechaLog": "2026-11-20 10:00:00.000",
            "BaseTemporal": "Local",
            "BaseProvisionalID": "730f14d23f2b48c9b2c7f432c8d27212",
            "CategoriaRuta": "Seasonal base provisional",
        },
        {
            "EventoID": "7" * 64,
            "Perfil": "p" * 64,
            "Modo": "PvpSeason",
            "MisionID": q_done,
            "Tipo": 12,
            "Evento": "Completada",
            "FechaLog": "2026-12-06 20:00:00.000",
            "BaseTemporal": "Local",
            "BaseProvisionalID": None,
            "CategoriaRuta": "Apertura pendiente",
        },
        # Regular: q_reg_only active (must NOT leak into PvpSeason!)
        {
            "EventoID": "8" * 64,
            "Perfil": "r" * 64,
            "Modo": "Regular",
            "MisionID": q_reg_only,
            "Tipo": 10,
            "Evento": "Aceptada",
            "FechaLog": "2026-12-04 09:00:00.000",
            "BaseTemporal": "Local",
            "BaseProvisionalID": "8b40b9f9eda044cfb964aedd49020a0d",
            "CategoriaRuta": "Regular base provisional",
        },
    ]

    snapshot_doc = {
        "Esquema": 1,
        "Tipo": "Tarkoide evidencia local para sincronizacion futura",
        "CoreSHA256": "c" * 64,
        "RegistroSHA256": "d" * 64,
        "TotalEventos": len(events),
        "Ciclos": [
            {
                "Id": "8b40b9f9eda044cfb964aedd49020a0d",
                "Modo": "Regular",
                "Nombre": "Permanente - base historica",
                "Estado": "Base provisional",
                "EventosBase": 1,
                "Habilitado": False,
            },
            {
                "Id": "730f14d23f2b48c9b2c7f432c8d27212",
                "Modo": "PvpSeason",
                "Nombre": "Seasonal - base anterior",
                "Estado": "Base provisional",
                "EventosBase": 6,
                "Habilitado": False,
            },
            {
                "Id": "e8af7fa26cd24e0db8b02cf0fe52bddf",
                "Modo": "PvpSeason",
                "Nombre": "Seasonal - siguiente",
                "Estado": "Pendiente de apertura",
                "EventosBase": 0,
                "Habilitado": False,
            },
        ],
        "Eventos": events,
    }
    raw_snap = json.dumps(snapshot_doc, ensure_ascii=False).encode("utf-8")
    snap_hash = _sha256_bytes(raw_snap)
    (root / f"tarkoide2-seguimiento-{snap_hash}.json").write_bytes(raw_snap)

    receipt_doc = {
        "Esquema": 1,
        "Tipo": "Tarkoide recibo Sheets",
        "SnapshotSHA256": snap_hash,
        "CoreSHA256": "c" * 64,
        "RegistroSHA256": "d" * 64,
        "TotalEventos": len(events),
        "ImportadoUTC": "2026-12-06T23:24:13.075Z",
    }
    (root / f"tarkoide2-recibo-{snap_hash}.json").write_text(
        json.dumps(receipt_doc), encoding="utf-8"
    )

    names_doc = {
        "Esquema": 1,
        "Modo": "pvp-season",
        "Fuente": "https://json.tarkov.dev",
        "CapturadoUTC": "2026-12-06T23:35:20.489Z",
        "Misiones": [
            {"Id": q_customs_1, "Nombre": "Background Check"},
            {"Id": q_customs_2, "Nombre": "Bad Rep Evidence"},
            {"Id": q_woods_1, "Nombre": "Ice Cream Cones"},
            {"Id": q_done, "Nombre": "First in Line"},
        ],
    }
    raw_names = json.dumps(names_doc).encode("utf-8")
    names_hash = _sha256_bytes(raw_names)
    (
        root / f"tarkoide2-nombres-pvp-season-20261206T233520489Z-{names_hash}.json"
    ).write_bytes(raw_names)

    rich_catalog = {
        q_customs_1: {
            "id": q_customs_1,
            "name": "Background Check",
            "minPlayerLevel": 2,
            "kappaRequired": True,
            "wikiLink": "https://escapefromtarkov.fandom.com/wiki/Background_Check",
            "trader": {"id": "t1", "name": "Prapor"},
            "map": {"id": "m1", "name": "Customs"},
            "objectives": [
                {
                    "id": "o1",
                    "type": "findQuestItem",
                    "description": "Obtain the bronze pocket watch on Customs",
                    "optional": False,
                    "maps": [{"id": "m1", "name": "Customs"}],
                }
            ],
        },
        q_customs_2: {
            "id": q_customs_2,
            "name": "Bad Rep Evidence",
            "minPlayerLevel": 6,
            "kappaRequired": True,
            "wikiLink": "https://escapefromtarkov.fandom.com/wiki/Bad_Rep_Evidence",
            "trader": {"id": "t1", "name": "Prapor"},
            "map": {"id": "m1", "name": "Customs"},
            "objectives": [
                {
                    "id": "o2",
                    "type": "giveItem",
                    "description": "Hand over 2 Flash drives",
                    "optional": False,
                    "count": 2,
                    "foundInRaid": True,
                    "maps": [{"id": "m1", "name": "Customs"}],
                    "items": [{"id": "i1", "name": "Secure Flash drive", "shortName": "Flash drive"}],
                }
            ],
        },
        q_woods_1: {
            "id": q_woods_1,
            "name": "Ice Cream Cones",
            "minPlayerLevel": 9,
            "kappaRequired": True,
            "wikiLink": "https://escapefromtarkov.fandom.com/wiki/Ice_Cream_Cones",
            "trader": {"id": "t1", "name": "Prapor"},
            "map": {"id": "m2", "name": "Woods"},
            "taskRequirements": [{"task_id": q_customs_1, "status": ["complete"]}],
            "objectives": [
                {
                    "id": "o3",
                    "type": "giveItem",
                    "description": "Hand over 3 6L31 60-round magazines",
                    "optional": False,
                    "count": 3,
                    "foundInRaid": True,
                    "maps": [{"id": "m2", "name": "Woods"}],
                    "items": [{"id": "i2", "name": "AK-74 6L31 60-round magazine", "shortName": "6L31"}],
                },
                {
                    "id": "o3b",
                    "type": "giveItem",
                    "description": "Hand over any 5 WARTECH rigs",
                    "optional": False,
                    "count": 5,
                    "foundInRaid": True,
                    "maps": [{"id": "m2", "name": "Woods"}],
                    "items": [
                        {"id": "i3", "name": "WARTECH Rig A", "shortName": "Rig A"},
                        {"id": "i4", "name": "WARTECH Rig B", "shortName": "Rig B"},
                    ],
                },
            ],
        },
        q_done: {
            "id": q_done,
            "name": "First in Line",
            "minPlayerLevel": 1,
            "kappaRequired": False,
            "wikiLink": "https://escapefromtarkov.fandom.com/wiki/First_in_Line",
            "trader": {"id": "t2", "name": "Therapist"},
            "map": {"id": "m3", "name": "Ground Zero"},
            "objectives": [],
        },
        q_reg_only: {
            "id": q_reg_only,
            "name": "Regular Exclusive Test",
            "minPlayerLevel": 10,
            "kappaRequired": False,
            "wikiLink": "",
            "trader": {"id": "t3", "name": "Skier"},
            "map": {"id": "m4", "name": "Shoreline"},
            "objectives": [],
        },
    }
    return snap_hash, rich_catalog


class TestTarkoideAI(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.sync_dir = Path(self.tmp.name)
        self.snap_hash, self.rich_catalog = _write_synthetic_sync_dir(self.sync_dir)
        self.snapshot = load_latest_snapshot(self.sync_dir)
        self.names = load_name_catalogs(self.sync_dir)
        self.consolidator = TarkoideConsolidator(
            snapshot=self.snapshot,
            name_catalogs=self.names,
            rich_catalog=self.rich_catalog,
        )

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def test_snapshot_integrity_and_receipt(self) -> None:
        self.assertEqual(self.snapshot.snapshot_sha256, self.snap_hash)
        self.assertEqual(self.snapshot.total_events, 8)
        self.assertIsNotNone(self.snapshot.receipt)
        self.assertEqual(self.snapshot.receipt["ImportadoUTC"], "2026-12-06T23:24:13.075Z")

    def test_tampered_snapshot_fails_closed(self) -> None:
        with tempfile.TemporaryDirectory() as bad_dir:
            bad_path = Path(bad_dir) / f"tarkoide2-seguimiento-{'f' * 64}.json"
            bad_path.write_text('{"Esquema":1,"TotalEventos":0,"Eventos":[]}', encoding="utf-8")
            with self.assertRaises(FileNotFoundError):
                load_latest_snapshot(Path(bad_dir))

    def test_tampered_name_catalog_raises_integrity_error(self) -> None:
        with tempfile.TemporaryDirectory() as bad_dir:
            bad_cat = Path(bad_dir) / f"tarkoide2-nombres-regular-20261206T000000000Z-{'0' * 64}.json"
            bad_cat.write_text('{"Misiones":[]}', encoding="utf-8")
            with self.assertRaises(IntegrityError):
                load_name_catalogs(Path(bad_dir))

    def test_chronological_replay_and_mode_isolation(self) -> None:
        summary = self.consolidator.get_summary()
        self.assertEqual(summary["modes"]["PvpSeason"]["events"], 7)
        self.assertEqual(summary["modes"]["Regular"]["events"], 1)
        self.assertEqual(summary["modes"]["PvpSeason"]["status_counts"]["Activa"], 3)
        self.assertEqual(summary["modes"]["PvpSeason"]["status_counts"]["Completada"], 1)
        self.assertEqual(summary["modes"]["Regular"]["status_counts"]["Activa"], 1)

        # Ensure Regular quest does not leak into PvpSeason queries
        pvp_quests = self.consolidator.list_quests(mode="PvpSeason", status="Activa")
        pvp_names = {q["name"] for q in pvp_quests}
        self.assertEqual(pvp_names, {"Background Check", "Bad Rep Evidence", "Ice Cream Cones"})
        self.assertNotIn("Regular Exclusive Test", pvp_names)

    def test_raid_planner_ranks_maps_by_overlap(self) -> None:
        plan = self.consolidator.plan_raid(mode="PvpSeason")
        self.assertEqual(plan["total_active_quests"], 3)
        self.assertEqual(plan["maps_ranked"][0]["map"], "Customs")
        self.assertEqual(plan["maps_ranked"][0]["active_quest_count"], 2)
        self.assertEqual(plan["maps_ranked"][1]["map"], "Woods")
        self.assertEqual(plan["maps_ranked"][1]["active_quest_count"], 1)

    def test_items_to_keep_fir_aggregation_and_choice_separation(self) -> None:
        items = self.consolidator.items_to_keep(mode="PvpSeason", fir_only=True)
        self.assertTrue(items["rich_catalog_loaded"])
        # Specific items only: Flash drive + 6L31 (multi-choice rigs must NOT be duplicated into items!)
        self.assertEqual(items["total_unique_items"], 2)
        names = {it["item_name"]: it["total_count"] for it in items["items"]}
        self.assertEqual(names["Secure Flash drive"], 2)
        self.assertEqual(names["AK-74 6L31 60-round magazine"], 3)
        self.assertNotIn("WARTECH Rig A", names)
        self.assertEqual(items["choice_objectives_count"], 1)
        self.assertEqual(items["choice_objectives"][0]["count"], 5)

    def test_prioritize_quests_chain_unlocks(self) -> None:
        prio = self.consolidator.prioritize_quests(mode="PvpSeason")
        self.assertEqual(prio["total_active_considered"], 3)
        # Background Check unlocks Ice Cream Cones so it must rank #1
        top = prio["prioritized"][0]
        self.assertEqual(top["name"], "Background Check")
        self.assertEqual(top["total_chain_unlocks"], 1)
        self.assertIn("Ice Cream Cones", top["direct_unlocks"])

    def test_recent_progress_window(self) -> None:
        prog = self.consolidator.recent_progress(
            days=3, mode="PvpSeason", reference_date="2026-12-06 23:59:59"
        )
        # Only events from Dec 4–6 should be included (4 events: 3 Aceptada + 1 Completada)
        self.assertEqual(prog["total_events_in_window"], 4)
        self.assertEqual(prog["counts"]["Aceptada"], 3)
        self.assertEqual(prog["counts"]["Completada"], 1)
        self.assertEqual(prog["counts"]["Fallida"], 0)

    def test_quest_detail_and_markdown_brief(self) -> None:
        detail = self.consolidator.quest_detail("background check", mode="PvpSeason")
        self.assertTrue(detail["found"])
        self.assertEqual(detail["matches"][0]["status"], "Activa")
        self.assertEqual(len(detail["matches"][0]["event_history"]), 3)

        brief = self.consolidator.export_brief_markdown(mode="PvpSeason")
        self.assertIn("Customs (2)", brief)
        self.assertIn("Background Check", brief)

    def test_mcp_server_protocol_end_to_end(self) -> None:
        server = TarkoideMCPServer(consolidator_factory=lambda: self.consolidator)

        # initialize
        init_res = server.handle_request(
            {
                "jsonrpc": "2.0",
                "id": 1,
                "method": "initialize",
                "params": {"protocolVersion": "2024-11-05"},
            }
        )
        self.assertIsNotNone(init_res)
        self.assertEqual(init_res["result"]["serverInfo"]["name"], "tarkoide-mcp")

        # notification returns None
        notif = server.handle_request({"jsonrpc": "2.0", "method": "notifications/initialized"})
        self.assertIsNone(notif)

        # tools/list
        tools_res = server.handle_request({"jsonrpc": "2.0", "id": 2, "method": "tools/list"})
        tool_names = {t["name"] for t in tools_res["result"]["tools"]}
        self.assertIn("tarkoide_plan_raid", tool_names)
        self.assertIn("tarkoide_items_to_keep", tool_names)
        self.assertIn("tarkoide_prioritize", tool_names)

        # tools/call prioritize
        prio_res = server.handle_request(
            {
                "jsonrpc": "2.0",
                "id": 30,
                "method": "tools/call",
                "params": {"name": "tarkoide_prioritize", "arguments": {"mode": "PvpSeason"}},
            }
        )
        prio_payload = json.loads(prio_res["result"]["content"][0]["text"])
        self.assertEqual(prio_payload["prioritized"][0]["name"], "Background Check")

        # tools/call
        call_res = server.handle_request(
            {
                "jsonrpc": "2.0",
                "id": 3,
                "method": "tools/call",
                "params": {"name": "tarkoide_plan_raid", "arguments": {"mode": "PvpSeason"}},
            }
        )
        payload = json.loads(call_res["result"]["content"][0]["text"])
        self.assertEqual(payload["maps_ranked"][0]["map"], "Customs")

        # resources/list & resources/read
        res_list = server.handle_request({"jsonrpc": "2.0", "id": 4, "method": "resources/list"})
        self.assertTrue(len(res_list["result"]["resources"]) >= 3)
        res_read = server.handle_request(
            {
                "jsonrpc": "2.0",
                "id": 5,
                "method": "resources/read",
                "params": {"uri": "tarkoide://brief"},
            }
        )
        self.assertIn("TARKOIDE", res_read["result"]["contents"][0]["text"])

        # unknown method returns -32601
        err_res = server.handle_request({"jsonrpc": "2.0", "id": 6, "method": "nope/invalid"})
        self.assertEqual(err_res["error"]["code"], -32601)

    def test_hydrator_builds_valid_3cycle_core_and_guards_existing(self) -> None:
        with tempfile.TemporaryDirectory() as target_tmp:
            troot = Path(target_tmp)
            core_dir = troot / "Core"
            backups_dir = troot / "Backups"

            marker = hydrate_core_from_snapshot(self.snapshot, core_dir, backups_dir)
            self.assertEqual(marker["TotalEventos"], 8)
            self.assertEqual(marker["BaseEventos"], 7)
            self.assertEqual(marker["PostBaseEventos"], 1)
            self.assertTrue((core_dir / "evidencia-v1.json").is_file())
            self.assertTrue((core_dir / "ciclos-v1.json").is_file())
            self.assertTrue((core_dir / "almacen.lock").is_file())
            self.assertTrue((core_dir / "hidratado-desde-nube.json").is_file())

            ciclos = json.loads((core_dir / "ciclos-v1.json").read_text(encoding="utf-8"))
            self.assertEqual(len(ciclos["Ciclos"]), 3)
            self.assertEqual(ciclos["TotalBase"], 7)

            # Re-hydrating an already hydrated Core succeeds idempotently
            marker2 = hydrate_core_from_snapshot(self.snapshot, core_dir, backups_dir)
            self.assertEqual(marker2["TotalEventos"], 8)

            # Removing the hydration marker simulates a real production Core -> must refuse overwrite!
            (core_dir / "hidratado-desde-nube.json").unlink()
            with self.assertRaises(HydrationSafetyError):
                hydrate_core_from_snapshot(self.snapshot, core_dir, backups_dir)

    def test_multi_pc_merge_deduplicates_and_passes_sync2_contract(self) -> None:
        with tempfile.TemporaryDirectory() as merge_tmp:
            mroot = Path(merge_tmp)
            sync_dir = mroot / "TarkoideSync"
            logs_dir = mroot / "Logs"
            sdir = logs_dir / "log_2026.12.08_10-00-00_1.3.5.1.48982"
            sync_dir.mkdir()
            sdir.mkdir(parents=True)

            reg_fp = compute_huella("Regular", "PlayerPC2", "777")
            pvp_fp = compute_huella("PvpSeason", "PlayerPC2", "777")
            q1 = "a" * 24
            q2 = "b" * 24

            base_events = [
                {
                    "EventoID": "1" * 64,
                    "Perfil": reg_fp,
                    "Modo": "Regular",
                    "MisionID": q1,
                    "Tipo": 10,
                    "Evento": "Aceptada",
                    "FechaLog": "2026-12-01 10:00:00.000",
                    "BaseTemporal": "Local",
                    "CicloVerificado": None,
                    "BaseProvisionalID": "8b40b9f9eda044cfb964aedd49020a0d",
                    "CategoriaRuta": "Regular base provisional",
                },
                {
                    "EventoID": "2" * 64,
                    "Perfil": pvp_fp,
                    "Modo": "PvpSeason",
                    "MisionID": q1,
                    "Tipo": 10,
                    "Evento": "Aceptada",
                    "FechaLog": "2026-12-02 10:00:00.000",
                    "BaseTemporal": "Local",
                    "CicloVerificado": None,
                    "BaseProvisionalID": "730f14d23f2b48c9b2c7f432c8d27212",
                    "CategoriaRuta": "Seasonal base provisional",
                },
            ]
            snap_doc = {
                "Esquema": 1,
                "Tipo": "Tarkoide evidencia local para sincronizacion futura",
                "CoreSHA256": "c" * 64,
                "RegistroSHA256": "d" * 64,
                "TotalEventos": 2,
                "Ciclos": [
                    {
                        "Id": "8b40b9f9eda044cfb964aedd49020a0d",
                        "Modo": "Regular",
                        "Nombre": "Permanente - base historica",
                        "Estado": "Base provisional",
                        "EventosBase": 1,
                        "Habilitado": False,
                    },
                    {
                        "Id": "730f14d23f2b48c9b2c7f432c8d27212",
                        "Modo": "PvpSeason",
                        "Nombre": "Seasonal - base anterior",
                        "Estado": "Base provisional",
                        "EventosBase": 1,
                        "Habilitado": False,
                    },
                    {
                        "Id": "e8af7fa26cd24e0db8b02cf0fe52bddf",
                        "Modo": "PvpSeason",
                        "Nombre": "Seasonal - siguiente",
                        "Estado": "Pendiente de apertura",
                        "EventosBase": 0,
                        "Habilitado": False,
                    },
                ],
                "Eventos": base_events,
                "Nota": SYNC2_NOTE,
            }
            raw_snap = json.dumps(snap_doc, separators=(",", ":")).encode("utf-8")
            snap_hash = _sha256_bytes(raw_snap)
            (sync_dir / f"tarkoide2-seguimiento-{snap_hash}.json").write_bytes(raw_snap)
            base_snap = load_latest_snapshot(sync_dir)

            # PC2 log contains:
            # - 1 duplicate of existing Regular event
            # - 1 brand-new Regular event (Pendiente Regular)
            # - 1 historical old-season PvpSeason event (<= seasonal base date -> Evidencia anterior pendiente)
            (sdir / "2026.12.08_10-00-00 application_000.log").write_text(
                "\n".join(
                    [
                        "2026-12-01 09:59:00.000|Info|application|Session mode: Regular",
                        "2026-12-01 09:59:05.000|Info|application|ProfileId: PlayerPC2 AccountId: 777",
                        "2026-12-01 11:59:00.000|Info|application|Session mode: PvpSeason",
                        "2026-12-01 11:59:05.000|Info|application|ProfileId: PlayerPC2 AccountId: 777",
                        "2026-12-08 11:00:00.000|Info|application|Session mode: Regular",
                        "2026-12-08 11:00:05.000|Info|application|ProfileId: PlayerPC2 AccountId: 777",
                    ]
                ),
                encoding="utf-8",
            )
            (sdir / "2026.12.08_10-00-00 push-notifications_000.log").write_text(
                "\n".join(
                    [
                        f'2026-12-01 10:00:00.000|Info|push-notifications|Got notification | ChatMessageReceived {{"message":{{"type":10,"templateId":"{q1}"}}}}',
                        f'2026-12-01 12:05:00.000|Info|push-notifications|Got notification | ChatMessageReceived {{"message":{{"type":12,"templateId":"{q2}"}}}}',
                        f'2026-12-08 11:15:00.250|Info|push-notifications|Got notification | ChatMessageReceived {{"message":{{"type":12,"templateId":"{q2}"}}}}',
                    ]
                ),
                encoding="utf-8",
            )

            report, merged_doc, _ = merge_snapshot_with_local_logs(
                base_snapshot=base_snap,
                logs_root=logs_dir,
                output_dir=sync_dir,
                dry_run=False,
            )
            self.assertEqual(report.existing_events, 2)
            self.assertEqual(report.scanned_local_events, 3)
            self.assertEqual(report.duplicates_skipped, 1)
            self.assertEqual(report.new_events_added, 2)
            self.assertEqual(report.total_merged_events, 4)
            self.assertTrue(report.sync2_contract_valid)
            self.assertEqual(report.sync2_plan_new_events, 2)
            self.assertIsNotNone(report.written_path)

            # Verify historical PvpSeason event received 'Evidencia anterior pendiente'
            hist_pvp = [
                e for e in merged_doc["Eventos"] if e["Modo"] == "PvpSeason" and e["MisionID"] == q2
            ]
            self.assertEqual(len(hist_pvp), 1)
            self.assertEqual(hist_pvp[0]["CategoriaRuta"], "Evidencia anterior pendiente")

            # Re-running merge against the newly written snapshot must add 0 duplicates (idempotent!)
            latest = load_latest_snapshot(sync_dir)
            report2, _, _ = merge_snapshot_with_local_logs(
                base_snapshot=latest,
                logs_root=logs_dir,
                dry_run=True,
            )
            self.assertEqual(report2.new_events_added, 0)
            self.assertEqual(report2.duplicates_skipped, 3)

            # Verify Sync2 validator fails closed if Nota is tampered
            bad_doc = dict(merged_doc)
            bad_doc["Nota"] = "tampered"
            with self.assertRaises(IntegrityError):
                validate_sync2_snapshot(bad_doc)

    def test_ocr_matcher_and_prerequisite_tree_inference(self) -> None:
        q_chem1 = "1" * 24
        q_chem2 = "2" * 24
        q_chem3 = "3" * 24
        q_bg = "4" * 24
        catalog = {
            q_chem1: {
                "id": q_chem1,
                "name": "Chemical - Part 1",
                "trader": {"name": "Skier"},
                "map": {"name": "Customs"},
                "kappaRequired": True,
                "taskRequirements": [],
            },
            q_chem2: {
                "id": q_chem2,
                "name": "Chemical - Part 2",
                "trader": {"name": "Skier"},
                "map": {"name": "Customs"},
                "kappaRequired": True,
                "taskRequirements": [{"task_id": q_chem1, "status": ["complete"]}],
            },
            q_chem3: {
                "id": q_chem3,
                "name": "Chemical - Part 3",
                "trader": {"name": "Skier"},
                "map": {"name": "Factory"},
                "kappaRequired": True,
                "taskRequirements": [{"task_id": q_chem2, "status": ["complete"]}],
            },
            q_bg: {
                "id": q_bg,
                "name": "Background Check",
                "trader": {"name": "Prapor"},
                "map": {"name": "Customs"},
                "kappaRequired": True,
                "taskRequirements": [],
            },
        }
        # Simulate noisy EFT OCR lines (table columns + minor OCR typo "Backgr0und Check")
        ocr_lines = [
            ("shot1.png", "TASKS"),
            ("shot1.png", "ACTIVE"),
            ("shot1.png", "Chemical - Part 3   Factory   Active"),
            ("shot1.png", "Backgr0und Check   Customs   Ready"),
            ("shot1.png", "Customs"),
            ("shot1.png", "Hand over the item 0/2"),
        ]
        report = match_ocr_lines_to_catalog(ocr_lines, catalog)
        detected_names = {q["name"] for q in report["detected_active"]}
        self.assertEqual(detected_names, {"Chemical - Part 3", "Background Check"})

        # Prerequisite tree MUST infer BOTH Chemical - Part 2 and Chemical - Part 1!
        inferred_names = {q["name"] for q in report["inferred_completed"]}
        self.assertEqual(inferred_names, {"Chemical - Part 1", "Chemical - Part 2"})

        # Direct digit mismatch guard: "Chemical - Part 2" must NOT fuzzy-match "Chemical - Part 1"
        inferred_only = infer_completed_prerequisites([q_chem2], catalog)
        self.assertEqual([x.name for x in inferred_only], ["Chemical - Part 1"])

    def test_ocr_eft_visual_status_filtering_and_diff(self) -> None:
        # 1. Exact RGB visual status classifier (calibrated on real EFT 1.0 UI)
        self.assertEqual(classify_eft_row_visual_status([32, 23, 9], 0, 0), "Aceptada")
        self.assertEqual(classify_eft_row_visual_status([13, 24, 30], 0, 0), "Completada")
        self.assertEqual(classify_eft_row_visual_status([37, 12, 12], 38, 0), "Bloqueada")
        self.assertEqual(classify_eft_row_visual_status([34, 35, 34], 0, 0), "No aceptada")
        self.assertEqual(classify_eft_row_visual_status([20, 42, 20], 0, 12), "Aceptada (Lista para entregar)")
        self.assertEqual(
            classify_eft_row_visual_status([159, 157, 144], 0, 0, selected_status="Completada"),
            "Completada",
        )

        # 2. Screen classifier rejects TARKOIDE & non-EFT full-size screenshots
        tarkoide_img = {
            "file": "tarkoide_ui.png",
            "ok": True,
            "width": 1280,
            "height": 720,
            "lines": [
                {"text": "TARKOIDE", "x": 20, "y": 20, "width": 100, "height": 20},
                {"text": "Escáner OCR local gratuito", "x": 20, "y": 80, "width": 200, "height": 20},
                {"text": "Activas detectadas (25)", "x": 20, "y": 140, "width": 200, "height": 20},
            ],
        }
        stype, _ = classify_screenshot_screen(tarkoide_img)
        self.assertEqual(stype, "non_eft_tarkoide")

        eft_img = {
            "file": "eft_mechanic.png",
            "ok": True,
            "width": 1920,
            "height": 1200,
            "lines": [
                {"text": "TRADING", "x": 58, "y": 27, "width": 65, "height": 13},
                {"text": "SERVICES", "x": 321, "y": 27, "width": 70, "height": 12},
                {"text": "Show completed", "x": 26, "y": 325, "width": 169, "height": 20},
                {"text": "Show locked", "x": 216, "y": 325, "width": 134, "height": 20},
                {"text": "ESSENTIAL TASKS", "x": 54, "y": 531, "width": 157, "height": 14},
                {"text": "A Helping Hand", "x": 620, "y": 253, "width": 166, "height": 23},
                {"text": "completed", "x": 1764, "y": 256, "width": 86, "height": 16},
                # Left quest rows
                {"text": "p Scout", "x": 20, "y": 390, "width": 82, "height": 23, "row_bg_rgb": [32, 23, 9], "lock_red_px": 0, "row_green_px": 0},
                {"text": "Shady Contractor", "x": 88, "y": 658, "width": 151, "height": 17, "row_bg_rgb": [13, 24, 30], "lock_red_px": 0, "row_green_px": 0},
                {"text": "p Hidden Layer", "x": 55, "y": 722, "width": 144, "height": 23, "row_bg_rgb": [37, 12, 12], "lock_red_px": 38, "row_green_px": 0},
                {"text": "p A Helping Hand", "x": 56, "y": 929, "width": 157, "height": 23, "row_bg_rgb": [159, 157, 144], "lock_red_px": 0, "row_green_px": 0},
                {"text": "Broadcast - Part 1", "x": 89, "y": 796, "width": 157, "height": 14, "row_bg_rgb": [34, 35, 34], "lock_red_px": 0, "row_green_px": 0},
                # Right panel objective text (MUST be ignored!)
                {"text": "Complete the task Broadcast - Part 2", "x": 900, "y": 600, "width": 300, "height": 18},
                # Operational tasks divider + daily below (MUST be ignored!)
                {"text": "OPERATIONAL TASKS", "x": 20, "y": 1065, "width": 219, "height": 24},
                {"text": "Introduction", "x": 54, "y": 1128, "width": 136, "height": 14, "row_bg_rgb": [44, 34, 19], "lock_red_px": 0, "row_green_px": 0},
            ],
        }
        obs, files = extract_eft_structured_observations({"images": [tarkoide_img, eft_img]})
        self.assertFalse(files[0]["accepted"])
        self.assertTrue(files[1]["accepted"])
        self.assertEqual(files[1]["screen_type"], "eft_traders_tasks")

        q_scout, q_shady, q_hidden, q_help, q_b1, q_b2, q_intro = [f"{i}" * 24 for i in range(1, 8)]
        mini_cat = {
            q_scout: {"id": q_scout, "name": "Scout", "trader": {"name": "Mechanic"}, "map": {"name": "Factory"}, "taskRequirements": []},
            q_shady: {"id": q_shady, "name": "Shady Contractor", "trader": {"name": "Mechanic"}, "map": {"name": "Woods"}, "taskRequirements": []},
            q_hidden: {"id": q_hidden, "name": "Hidden Layer", "trader": {"name": "Mechanic"}, "map": {"name": "Woods"}, "taskRequirements": [{"task_id": q_intro, "status": ["complete"]}]},
            q_help: {"id": q_help, "name": "A Helping Hand", "trader": {"name": "Mechanic"}, "map": {"name": "Woods"}, "taskRequirements": []},
            q_b1: {"id": q_b1, "name": "Broadcast - Part 1", "trader": {"name": "Mechanic"}, "map": {"name": "Lighthouse"}, "taskRequirements": []},
            q_b2: {"id": q_b2, "name": "Broadcast - Part 2", "trader": {"name": "Mechanic"}, "map": {"name": "Streets"}, "taskRequirements": []},
            q_intro: {"id": q_intro, "name": "Introduction", "trader": {"name": "Mechanic"}, "map": {"name": "Woods"}, "taskRequirements": []},
        }
        rep = match_ocr_lines_to_catalog(obs, mini_cat)
        self.assertEqual([q["name"] for q in rep["detected_active"]], ["Scout"])
        self.assertEqual({q["name"] for q in rep["detected_completed"]}, {"Shady Contractor", "A Helping Hand"})
        self.assertEqual([q["name"] for q in rep["detected_available"]], ["Broadcast - Part 1"])
        self.assertEqual([q["name"] for q in rep["detected_locked"]], ["Hidden Layer"])
        # Locked quest Hidden Layer MUST NOT infer Introduction as completed!
        self.assertEqual(rep["inferred_completed"], [])

        # 3. Diff vs TARKOIDE detects conflict (A Helping Hand Activa in Tarkoide vs Completada in EFT)
        diffs = compare_ocr_with_current_progress(
            rep,
            [
                {"quest_id": q_help, "status": "Activa"},
                {"quest_id": q_scout, "status": "Activa"},
            ],
        )
        by_name = {d["name"]: d for d in diffs}
        self.assertEqual(by_name["A Helping Hand"]["kind"], "conflict")
        self.assertEqual(by_name["A Helping Hand"]["target_status"], "Completada")
        self.assertEqual(by_name["Shady Contractor"]["kind"], "missing_in_tarkoide")
        self.assertNotIn("Scout", by_name)  # matches!

    def test_apply_ocr_reconciliation_additive_sync2_and_idempotent(self) -> None:
        with tempfile.TemporaryDirectory() as rec_tmp:
            rdir = Path(rec_tmp)
            reg_fp = compute_huella("Regular", "OcrPlayer", "888")
            q_existing_reg = "e" * 24
            q_new_reg = "f" * 24
            base_doc = {
                "Esquema": 1,
                "Tipo": "Tarkoide evidencia local para sincronizacion futura",
                "CoreSHA256": "c" * 64,
                "RegistroSHA256": "d" * 64,
                "TotalEventos": 1,
                "Ciclos": [
                    {
                        "Id": "8b40b9f9eda044cfb964aedd49020a0d",
                        "Modo": "Regular",
                        "Nombre": "Permanente - base historica",
                        "Estado": "Base provisional",
                        "EventosBase": 1,
                        "Habilitado": False,
                    },
                    {
                        "Id": "730f14d23f2b48c9b2c7f432c8d27212",
                        "Modo": "PvpSeason",
                        "Nombre": "Seasonal - base anterior",
                        "Estado": "Base provisional",
                        "EventosBase": 0,
                        "Habilitado": False,
                    },
                    {
                        "Id": "e8af7fa26cd24e0db8b02cf0fe52bddf",
                        "Modo": "PvpSeason",
                        "Nombre": "Seasonal - siguiente",
                        "Estado": "Pendiente de apertura",
                        "EventosBase": 0,
                        "Habilitado": False,
                    },
                ],
                "Eventos": [
                    {
                        "EventoID": "1" * 64,
                        "Perfil": reg_fp,
                        "Modo": "Regular",
                        "MisionID": q_existing_reg,
                        "Tipo": 10,
                        "Evento": "Aceptada",
                        "FechaLog": "2026-12-01 10:00:00.000",
                        "BaseTemporal": "Local",
                        "CicloVerificado": None,
                        "BaseProvisionalID": "8b40b9f9eda044cfb964aedd49020a0d",
                        "CategoriaRuta": "Regular base provisional",
                    }
                ],
                "Nota": SYNC2_NOTE,
            }
            raw = json.dumps(base_doc, separators=(",", ":")).encode("utf-8")
            h = _sha256_bytes(raw)
            (rdir / f"tarkoide2-seguimiento-{h}.json").write_bytes(raw)
            base_snap = load_latest_snapshot(rdir)

            summary, merged_doc, _ = apply_ocr_reconciliation(
                base_snapshot=base_snap,
                mode="Regular",
                updates=[
                    {"quest_id": q_existing_reg, "target_status": "Completada"},
                    {"quest_id": q_new_reg, "target_status": "Aceptada"},
                ],
                output_dir=rdir,
                dry_run=False,
            )
            self.assertTrue(summary["sync2_contract_valid"])
            self.assertEqual(summary["applied_count"], 2)
            self.assertEqual(summary["total_events_after"], 3)
            self.assertIsNotNone(summary["written_path"])
            validate_sync2_snapshot(merged_doc)

            # Re-applying the exact same updates against the newly written snapshot must be 100% idempotent (0 added)
            updated_snap = load_latest_snapshot(rdir)
            summary2, _, _ = apply_ocr_reconciliation(
                base_snapshot=updated_snap,
                mode="Regular",
                updates=[
                    {"quest_id": q_existing_reg, "target_status": "Completada"},
                    {"quest_id": q_new_reg, "target_status": "Aceptada"},
                ],
                output_dir=rdir,
                dry_run=False,
            )
            self.assertEqual(summary2["applied_count"], 0)
            self.assertEqual(summary2["skipped_count"], 2)

    def test_universal_ai_export_bundle_and_multi_pc_cycle(self) -> None:
        with tempfile.TemporaryDirectory() as out_tmp:
            out_dir = Path(out_tmp) / "exports"
            info = export_universal_ai_bundle(
                self.consolidator, out_dir, also_sync_drive_ai=False
            )
            self.assertTrue(Path(info["markdown"]).is_file())
            self.assertTrue(Path(info["json"]).is_file())
            self.assertTrue(Path(info["csv"]).is_file())
            self.assertEqual(info["vista_ia_rows"], 5)

            md_text = Path(info["markdown"]).read_text(encoding="utf-8")
            self.assertIn("DeepSeek", md_text)
            self.assertIn("Background Check", md_text)

            csv_text = Path(info["csv"]).read_text(encoding="utf-8-sig")
            self.assertIn("Modo,MisionID,Nombre,Estado", csv_text)
            self.assertIn("Background Check", csv_text)

            # Test multi-PC cycle against synthetic sync dir (cloud-only mode, no local logs)
            st = run_multi_pc_cycle(
                logs_dir=str(Path(out_tmp) / "no_logs"),
                sync_dir=str(self.sync_dir),
                publish=False,
                export_dir=None,
                write_status=False,
            )
            self.assertEqual(st.cloud_total_events, 8)
            self.assertTrue(st.sheets_receipt_verified)
            self.assertEqual(st.action_taken, "no_local_eft_logs_cloud_only")

    def test_http_gateway_rest_openapi_and_mcp_streamable_http(self) -> None:
        httpd = create_http_server(
            host="127.0.0.1",
            port=0,
            consolidator_factory=lambda: self.consolidator,
        )
        port = httpd.server_address[1]
        thread = threading.Thread(target=httpd.serve_forever, daemon=True)
        thread.start()
        try:
            base = f"http://127.0.0.1:{port}"
            # 0. Desktop Web UI served at /
            ui_html = urllib.request.urlopen(f"{base}/", timeout=5).read().decode("utf-8")
            self.assertIn("TARKOIDE", ui_html)
            self.assertIn("Checklist Pre-Raid", ui_html)
            self.assertNotIn('id="btnCopyForAnyAI"', ui_html)
            self.assertIn('id="btnCopyForAnyAI2"', ui_html)
            self.assertIn("Paso 1 · Autorizar tu cuenta de Google", ui_html)
            self.assertIn("Paso 2 · Crear o vincular tu planilla", ui_html)
            self.assertIn("Paso 3 · Primera sincronización directa", ui_html)
            self.assertIn('id="loadingOverlay"', ui_html)
            self.assertIn('id="btnPickOcrFolder"', ui_html)
            self.assertNotIn('id="cfgClientId"', ui_html)
            self.assertIn('id="accountSlotBtn"', ui_html)
            self.assertIn("Vincular Apps", ui_html)
            self.assertIn('id="btnTtConnect"', ui_html)
            self.assertIn('id="prioGoalSelect"', ui_html)
            self.assertIn('id="prioScopeSelect"', ui_html)
            self.assertIn('data-sort="trader"', ui_html)
            self.assertNotIn('value="traders"', ui_html)

            acc_st = json.loads(urllib.request.urlopen(f"{base}/api/account", timeout=5).read().decode("utf-8"))
            self.assertIn("prestige", acc_st)
            tt_st = json.loads(urllib.request.urlopen(f"{base}/api/apps/tarkovtracker/status", timeout=5).read().decode("utf-8"))
            self.assertIn("connected", tt_st)

            # 1. Health, OpenAPI 3.1, Startup & Google status
            health = json.loads(urllib.request.urlopen(f"{base}/health", timeout=5).read().decode("utf-8"))
            self.assertEqual(health["status"], "ok")

            gstat = json.loads(urllib.request.urlopen(f"{base}/api/google/status", timeout=5).read().decode("utf-8"))
            self.assertIn("signed_in", gstat)

            startup_st = json.loads(urllib.request.urlopen(f"{base}/api/startup", timeout=5).read().decode("utf-8"))
            self.assertIn("enabled", startup_st)

            onb = json.loads(urllib.request.urlopen(f"{base}/api/onboarding", timeout=5).read().decode("utf-8"))
            self.assertIn("ai_clients", onb)
            self.assertIn("cloud_ready", onb)

            openapi = json.loads(urllib.request.urlopen(f"{base}/openapi.json", timeout=5).read().decode("utf-8"))
            self.assertEqual(openapi["openapi"], "3.1.0")
            self.assertIn("/api/raid-plan", openapi["paths"])
            self.assertIn("/mcp", openapi["paths"])

            # 2. REST endpoints
            plan = json.loads(urllib.request.urlopen(f"{base}/api/raid-plan?mode=PvpSeason", timeout=5).read().decode("utf-8"))
            self.assertEqual(plan["maps_ranked"][0]["map"], "Customs")

            csv_body = urllib.request.urlopen(f"{base}/api/vista-ia.csv", timeout=5).read().decode("utf-8-sig")
            self.assertIn("Background Check", csv_body)

            # 3. MCP Streamable HTTP (POST /mcp)
            mcp_req = urllib.request.Request(
                f"{base}/mcp",
                data=json.dumps(
                    {
                        "jsonrpc": "2.0",
                        "id": 99,
                        "method": "tools/call",
                        "params": {"name": "tarkoide_prioritize", "arguments": {"mode": "PvpSeason"}},
                    }
                ).encode("utf-8"),
                headers={"Content-Type": "application/json"},
                method="POST",
            )
            mcp_resp = json.loads(urllib.request.urlopen(mcp_req, timeout=5).read().decode("utf-8"))
            prio_data = json.loads(mcp_resp["result"]["content"][0]["text"])
            self.assertEqual(prio_data["prioritized"][0]["name"], "Background Check")
        finally:
            httpd.shutdown()
            httpd.server_close()
            thread.join(timeout=2)

    def test_desktop_config_and_google_cloud_helpers(self) -> None:
        with tempfile.TemporaryDirectory() as app_tmp:
            adir = Path(app_tmp)
            cfg = TarkoideConfig(
                default_mode="PvpSeason",
                sync_backend="google_oauth",
                spreadsheet_id="1TEST_SYNTHETIC_SPREADSHEET_ID_0000000001",
            )
            save_config(cfg, app_dir=adir)
            loaded = load_config(app_dir=adir)
            self.assertEqual(loaded.default_mode, "PvpSeason")
            self.assertEqual(loaded.sync_backend, "google_oauth")
            self.assertEqual(loaded.spreadsheet_id, cfg.spreadsheet_id)

        verifier, challenge = generate_pkce_pair()
        self.assertTrue(len(verifier) >= 40)
        self.assertNotEqual(verifier, challenge)

        payload = build_create_spreadsheet_payload("Tarkoide")
        self.assertEqual(payload["properties"]["title"], "Tarkoide")
        titles = [s["properties"]["title"] for s in payload["sheets"]]
        self.assertEqual(titles, [t for t, _ in CANONICAL_SHEETS])
        self.assertIn("T2_VistaIA", titles)
        self.assertIn("T2_Eventos", titles)

        # Formula injection guard parity
        self.assertEqual(sanitize_cell_value("=IMPORTXML(...)"), "'=IMPORTXML(...)")
        self.assertEqual(sanitize_cell_value("Background Check"), "Background Check")

    def test_one_click_ai_client_connectors_backup_and_preserve_siblings(self) -> None:
        with tempfile.TemporaryDirectory() as home_tmp:
            fake_home = Path(home_tmp) / "home"
            fake_appdata = Path(home_tmp) / "appdata"
            agy_cfg = fake_home / ".gemini" / "config" / "mcp_config.json"
            agy_cfg.parent.mkdir(parents=True, exist_ok=True)
            agy_cfg.write_text(
                json.dumps({"mcpServers": {"other-tool": {"command": "echo"}}}),
                encoding="utf-8",
            )

            before = {c["id"]: c for c in detect_ai_clients(home_dir=fake_home, appdata_dir=fake_appdata)}
            self.assertTrue(before["antigravity"]["installed"])
            self.assertFalse(before["antigravity"]["connected"])

            res = connect_ai_client("antigravity", home_dir=fake_home, appdata_dir=fake_appdata)
            self.assertTrue(res["connected"])
            self.assertIsNotNone(res["backup_path"])
            self.assertTrue(Path(res["backup_path"]).is_file())

            saved = json.loads(agy_cfg.read_text(encoding="utf-8"))
            self.assertIn("other-tool", saved["mcpServers"])
            self.assertIn("tarkoide", saved["mcpServers"])

            after = {c["id"]: c for c in detect_ai_clients(home_dir=fake_home, appdata_dir=fake_appdata)}
            self.assertTrue(after["antigravity"]["connected"])

            disc = disconnect_ai_client("antigravity", home_dir=fake_home, appdata_dir=fake_appdata)
            self.assertFalse(disc["connected"])
            saved_after = json.loads(agy_cfg.read_text(encoding="utf-8"))
            self.assertIn("other-tool", saved_after["mcpServers"])
            self.assertNotIn("tarkoide", saved_after["mcpServers"])

    def test_direct_google_sheets_bidirectional_sync_and_offline_cache(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            troot = Path(tmp)
            app_dir = troot / "app"
            logs_dir = troot / "Logs"
            sdir = logs_dir / "log_2026.12.10_10-00-00_1.3.5.1.48982"
            sdir.mkdir(parents=True)

            reg_fp = compute_huella("Regular", "DirectUser", "555")
            q1 = "a" * 24
            q2 = "b" * 24

            (sdir / "2026.12.10_10-00-00 application_000.log").write_text(
                "\n".join(
                    [
                        "2026-12-10 09:59:00.000|Info|application|Session mode: Regular",
                        "2026-12-10 09:59:05.000|Info|application|ProfileId: DirectUser AccountId: 555",
                    ]
                ),
                encoding="utf-8",
            )
            (sdir / "2026.12.10_10-00-00 push-notifications_000.log").write_text(
                "\n".join(
                    [
                        f'2026-12-10 10:00:00.000|Info|push-notifications|Got notification | ChatMessageReceived {{"message":{{"type":10,"templateId":"{q1}"}}}}',
                        f'2026-12-10 10:05:00.000|Info|push-notifications|Got notification | ChatMessageReceived {{"message":{{"type":12,"templateId":"{q2}"}}}}',
                    ]
                ),
                encoding="utf-8",
            )

            api_calls: list = []

            def fake_api(url: str, access_token: str, method: str = "GET", body=None, timeout: int = 25):
                api_calls.append((method, url, body))
                if "fields=sheets.properties.title" in url:
                    return {"sheets": [{"properties": {"title": "T2_Eventos"}}]}
                if ":batchUpdate" in url:
                    return {}
                if "T2_Eventos%21A2%3AJ" in url:
                    # Sheet already has q1 Accepted -> must be skipped as duplicate!
                    return {
                        "values": [
                            [
                                "9" * 64,
                                reg_fp,
                                "Regular",
                                q1,
                                "10",
                                "Aceptada",
                                "2026-12-10 10:00:00.000",
                                "Local",
                                "2026-12-10T10:00:00Z",
                                "prev",
                            ]
                        ]
                    }
                if ":append" in url:
                    return {"updates": {"updatedRows": len(body["values"])}}
                if "T2_VistaIA" in url and method == "PUT":
                    return {"updatedRows": len(body["values"]), "updatedRange": "T2_VistaIA!A1:M3"}
                return {}

            uploads: list = []

            def fake_upload(url: str, access_token: str, method: str, content_type: str, raw_bytes: bytes, timeout: int = 30):
                uploads.append((method, url, content_type, raw_bytes))
                return {"id": "md_file_1", "name": "TARKOIDE_Estado_IA.md"}

            res = sync_local_logs_directly_to_sheets(
                access_token="fake-token",
                spreadsheet_id="sheet123",
                logs_root=logs_dir,
                rich_catalog=self.rich_catalog,
                app_dir=app_dir,
                dry_run=False,
                api_fn=fake_api,
                upload_fn=fake_upload,
            )
            self.assertEqual(res["tabs_created"], ["T2_VistaIA"])
            self.assertEqual(res["remote_events_before"], 1)
            self.assertEqual(res["local_events_scanned"], 2)
            self.assertEqual(res["duplicates_skipped"], 1)
            self.assertEqual(res["events_appended"], 1)
            self.assertEqual(res["total_events_after"], 2)
            self.assertEqual(res["vista_ia_rows_written"], 3)  # 1 header + 2 quests
            self.assertIsNotNone(res["drive_markdown"])
            self.assertTrue(res["drive_markdown"]["created"])
            self.assertEqual(res["drive_markdown"]["file_id"], "md_file_1")
            self.assertEqual(len(uploads), 1)
            self.assertEqual(uploads[0][0], "POST")
            self.assertIn("multipart/related", uploads[0][2])

            # Test updating existing Drive Markdown file via PATCH
            patch_calls: list = []

            def fake_find_existing(url: str, access_token: str, method: str = "GET", body=None, timeout: int = 25):
                return {"files": [{"id": "existing_md_99", "name": "TARKOIDE_Estado_IA.md"}]}

            def fake_patch(url: str, access_token: str, method: str, content_type: str, raw_bytes: bytes, timeout: int = 30):
                patch_calls.append((method, url, content_type, raw_bytes))
                return {"id": "existing_md_99", "name": "TARKOIDE_Estado_IA.md"}

            upd = upload_or_update_drive_markdown(
                "fake-token",
                "# TARKOIDE updated",
                api_fn=fake_find_existing,
                upload_fn=fake_patch,
            )
            self.assertFalse(upd["created"])
            self.assertEqual(upd["file_id"], "existing_md_99")
            self.assertEqual(patch_calls[0][0], "PATCH")
            self.assertIn("existing_md_99", patch_calls[0][1])

            # Offline cache must load cleanly without TarkoideSync!
            cached = load_cloud_cache_snapshot(cloud_cache_file_path(app_dir))
            self.assertIsNotNone(cached)
            self.assertEqual(cached.total_events, 2)

            # Direct OCR reconciliation to Google Sheets API v4 (clean PC with zero TarkoideSync!)
            q3 = "c" * 24
            ocr_res = apply_ocr_reconciliation_directly_to_sheets(
                access_token="fake-token",
                spreadsheet_id="sheet123",
                mode="Regular",
                updates=[
                    {"quest_id": q1, "target_status": "Aceptada"},  # already Aceptada -> skipped!
                    {"quest_id": q1, "target_status": "Completada"},  # Activa -> Completada -> applied!
                    {"quest_id": q3, "target_status": "Aceptada"},  # missing -> Aceptada -> applied!
                ],
                rich_catalog=self.rich_catalog,
                app_dir=app_dir,
                dry_run=False,
                api_fn=fake_api,
                upload_fn=fake_upload,
            )
            self.assertEqual(ocr_res["backend"], "google_oauth")
            self.assertEqual(ocr_res["applied_count"], 2)
            self.assertEqual(ocr_res["skipped_count"], 1)
            self.assertEqual(ocr_res["total_events_after"], 3)
            self.assertIsNotNone(ocr_res["drive_markdown"])
            cached_after_ocr = load_cloud_cache_snapshot(cloud_cache_file_path(app_dir))
            self.assertIsNotNone(cached_after_ocr)
            self.assertEqual(cached_after_ocr.total_events, 3)

    def test_tarkov_tracker_v2_parsing_prestige_alert_and_ocr_account_extract(self) -> None:
        # 1. OCR account extraction from Traders top-right header
        acc = extract_eft_account_profile(
            {
                "images": [
                    {
                        "ok": True,
                        "width": 1919,
                        "height": 1199,
                        "lines": [
                            {"text": "ThomasOscurov (you)", "x": 1410, "y": 80, "width": 180, "height": 20},
                            {"text": "LVL 26", "x": 1520, "y": 140, "width": 60, "height": 16},
                        ],
                    }
                ]
            }
        )
        self.assertEqual(acc, {"name": "ThomasOscurov", "level": 26})

        # 2. TarkovTracker token persistence + progress parsing + prestige increase alert + diff
        with tempfile.TemporaryDirectory() as tt_tmp:
            adir = Path(tt_tmp)
            save_tracker_token("tt_secret_demo", host="tarkovtracker.org", permissions=["GP", "WP"], game_mode="pvp", app_dir=adir)
            loaded = load_tracker_token(app_dir=adir)
            self.assertEqual(
                loaded,
                {"token": "tt_secret_demo", "host": "tarkovtracker.org", "permissions": ["GP", "WP"], "game_mode": "pvp"},
            )

            q1 = "a" * 24
            q2 = "b" * 24
            q3 = "c" * 24

            def fake_tt(endpoint: str, token: str, host: str, method: str = "GET", body=None):
                if endpoint == "token":
                    return {"success": True, "permissions": ["GP", "WP"], "gameMode": "pvp", "note": "TARKOVPVPPermanente"}
                if endpoint == "progress":
                    return {
                        "success": True,
                        "data": {
                            "displayName": "ThomasOscurov",
                            "playerLevel": 28,
                            "prestige": 1,
                            "pmcFaction": "USEC",
                            "tasksProgress": [
                                {"id": q1, "complete": True},
                                {"id": q2, "complete": True},
                                {"id": q3, "complete": False, "failed": True},
                            ],
                        },
                    }
                return {"success": True, "echo": body}

            prog = fetch_tracker_account_and_progress("tt_secret_demo", api_fn=fake_tt)
            self.assertEqual(prog["display_name"], "ThomasOscurov")
            self.assertEqual(prog["player_level"], 28)
            self.assertEqual(prog["prestige"], 1)
            self.assertTrue(prog["can_write"])
            self.assertEqual(prog["mapped_tarkoide_mode"], "Regular")
            self.assertEqual(prog["completed_count"], 2)

            p_alert = detect_prestige_change(local_prestige=0, remote_prestige=prog["prestige"])
            self.assertTrue(p_alert["prestige_increased"])
            self.assertEqual(p_alert["new_prestige"], 1)

            # Level drop 55 -> 1 also triggers possible wipe/prestige alert
            l_alert = detect_prestige_change(local_prestige=0, remote_prestige=0, local_level=55, remote_level=1)
            self.assertTrue(l_alert["prestige_increased"])
            self.assertEqual(l_alert["reason"], "level_reset")

            # Bidirectional push plan: TARKOIDE -> TarkovTracker (excludes operational IDs not in catalog & never downgrades completed)
            q4 = "d" * 24
            q_daily = "9" * 24
            plan = compute_push_plan_to_tracker(
                tarkoide_quests=[
                    {"quest_id": q1, "name": "AlreadyDone", "trader": "Prapor", "status": "Activa"},  # must NOT downgrade completed!
                    {"quest_id": q4, "name": "A Helping Hand", "trader": "Mechanic", "status": "Completada"},  # must push!
                    {"quest_id": q_daily, "name": "Daily", "trader": "Fence", "status": "Completada"},  # not in catalog -> skipped!
                ],
                tracker_progress=prog,
                valid_catalog_ids={q1, q2, q3, q4},
            )
            self.assertEqual(len(plan), 1)
            self.assertEqual(plan[0]["id"], q4)
            self.assertEqual(plan[0]["state"], "completed")

            pushed = push_tasks_to_tracker("tt_secret_demo", plan, api_fn=fake_tt)
            self.assertEqual(pushed["pushed_count"], 1)
            lvl_res = push_level_to_tracker("tt_secret_demo", 26, api_fn=fake_tt)
            self.assertEqual(lvl_res["level"], 26)

            diffs = compare_tracker_with_current_progress(
                prog,
                current_quests=[
                    {"quest_id": q1, "status": "Completada"},
                    {"quest_id": q2, "status": "Activa"},
                ],
                catalog={q2: {"name": "Delivery From the Past", "trader": {"name": "Prapor"}}},
            )
            self.assertEqual(len(diffs), 1)
            self.assertEqual(diffs[0]["quest_id"], q2)
            self.assertEqual(diffs[0]["kind"], "conflict")
            self.assertEqual(diffs[0]["target_status"], "Completada")

            clear_tracker_token(app_dir=adir)
            self.assertIsNone(load_tracker_token(app_dir=adir))

    def test_prioritize_quests_goals_containers_meta_ammo_and_trader_ll(self) -> None:
        q_act_1 = "a" * 24  # Active in self.snapshot PvpSeason
        q_act_2 = "b" * 24  # Active in self.snapshot PvpSeason
        q_fut_eps = "f" * 24
        q_fut_m80 = "9" * 24
        rich = {
            q_act_1: {
                "id": q_act_1,
                "name": "The Punisher - Part 1",
                "trader": {"name": "Prapor"},
                "traderLevel": 2,
                "map": {"name": "Customs"},
                "kappaRequired": False,
                "taskRequirements": [],
                "craftUnlocks": [{"id": "x1", "name": "5.45x39mm BP gs", "level": 3, "count": 60}],
            },
            q_fut_eps: {
                "id": q_fut_eps,
                "name": "The Punisher - Part 6",
                "trader": {"name": "Prapor"},
                "traderLevel": 3,
                "map": {"name": "Any"},
                "kappaRequired": True,
                "taskRequirements": [{"task_id": q_act_1, "status": ["complete"]}],
                "rewardItems": [{"id": "eps", "name": "Secure container Epsilon", "count": 1}],
            },
            q_act_2: {
                "id": q_act_2,
                "name": "Wet Job - Part 1",
                "trader": {"name": "Peacekeeper"},
                "traderLevel": 3,
                "map": {"name": "Shoreline"},
                "kappaRequired": False,
                "taskRequirements": [],
            },
            q_fut_m80: {
                "id": q_fut_m80,
                "name": "The Cleaner",
                "trader": {"name": "Peacekeeper"},
                "traderLevel": 4,
                "map": {"name": "Shoreline"},
                "taskRequirements": [{"task_id": q_act_2, "status": ["complete"]}],
                "offerUnlocks": [{"id": "m80", "name": "7.62x51mm M80", "level": 4, "trader": "Peacekeeper"}],
            },
        }
        c = TarkoideConsolidator(self.snapshot, rich_catalog=rich)

        # Containers goal must find q_act_1 leading to Epsilon (+1 step) with trader_level=2
        res_c = c.prioritize_quests("PvpSeason", goal="containers", limit=10)
        self.assertEqual(len(res_c["prioritized"]), 1)
        self.assertEqual(res_c["prioritized"][0]["name"], "The Punisher - Part 1")
        self.assertEqual(res_c["prioritized"][0]["trader_level"], 2)
        self.assertIn("Epsilon", res_c["prioritized"][0]["goal_badge"])
        self.assertEqual(res_c["prioritized"][0]["goal_steps"], 1)

        # Meta ammo goal must find q_act_1 (direct Craft 5.45 PP, steps=0) ahead of q_act_2 (-> M80, steps=1)
        res_a = c.prioritize_quests("PvpSeason", goal="meta_ammo", limit=10)
        self.assertEqual(len(res_a["prioritized"]), 2)
        self.assertEqual(res_a["prioritized"][0]["name"], "The Punisher - Part 1")
        self.assertEqual(res_a["prioritized"][0]["goal_steps"], 0)
        self.assertEqual(res_a["prioritized"][1]["name"], "Wet Job - Part 1")
        self.assertEqual(res_a["prioritized"][1]["trader_level"], 3)
        self.assertIn("M80", res_a["prioritized"][1]["goal_badge"])

        # Scope="all" shows future target quests directly + quest_unlock_route traces exact prereqs
        res_all_ammo = c.prioritize_quests("PvpSeason", goal="meta_ammo", scope="all", limit=20)
        names_all = {x["name"] for x in res_all_ammo["prioritized"]}
        self.assertEqual(names_all, {"The Punisher - Part 1", "The Cleaner"})
        self.assertNotIn("traders", {g["id"] for g in res_all_ammo["available_goals"]})

        # Scope="completed" returns only completed catalog quests
        res_done = c.prioritize_quests("PvpSeason", goal="all", scope="completed", limit=20)
        self.assertTrue(all(x["status"] == "Completada" for x in res_done["prioritized"]))

        route = c.quest_unlock_route(q_fut_m80, mode="PvpSeason")
        self.assertEqual([s["name"] for s in route["steps"]], ["Wet Job - Part 1", "The Cleaner"])
        self.assertEqual(route["steps"][0]["status"], "Activa")
        self.assertEqual(route["steps"][1]["status"], "Futura")
        self.assertEqual(route["remaining_steps"], 2)
        self.assertTrue(route["has_prereqs"])

        # Quest with NO prerequisites still reports downstream unlocks & direct rewards (e.g. Shooter Born in Heaven)
        route_root = c.quest_unlock_route(q_act_1, mode="PvpSeason")
        self.assertFalse(route_root["has_prereqs"])
        self.assertEqual(route_root["downstream_count"], 1)
        self.assertEqual(route_root["downstream_steps"][0]["name"], "The Punisher - Part 6")
        self.assertTrue(any("5.45x39mm BP gs" in rw for rw in route_root["direct_rewards"]))

    def test_eft_global_var_ll_propagation_and_unlock_conditions(self) -> None:
        # Verify official EFT 1.0 globalVariable LL mapping includes Peacekeeper LL4 (Special Equipment / The Guide)
        self.assertEqual(len(EFT_GLOBAL_VAR_LL), 27)
        self.assertEqual(EFT_GLOBAL_VAR_LL["6a5ba4c57cbb93b629051591"], ("Peacekeeper", 4))

        q_pk_1 = "1" * 24
        q_pk_2 = "2" * 24
        q_sk_cross = "3" * 24
        q_spec = "4" * 24
        rich = {
            q_pk_1: {
                "id": q_pk_1,
                "name": "Wet Job - Part 3",
                "trader": {"id": "pk", "name": "Peacekeeper"},
                "traderLevel": 3,
                "minPlayerLevel": 19,
                "taskRequirements": [],
            },
            q_pk_2: {
                "id": q_pk_2,
                "name": "Wet Job - Part 4",
                "trader": {"id": "pk", "name": "Peacekeeper"},
                "traderLevel": 1,  # omitted in raw EFT data -> must inherit Peacekeeper LL3!
                "minPlayerLevel": 19,
                "taskRequirements": [{"task_id": q_pk_1, "status": ["complete"]}],
            },
            q_sk_cross: {
                "id": q_sk_cross,
                "name": "Cross Trader Quest",
                "trader": {"id": "sk", "name": "Skier"},
                "traderLevel": 1,  # must NOT inherit Peacekeeper LL3 from another trader!
                "taskRequirements": [{"task_id": q_pk_1, "status": ["complete"]}],
            },
            q_spec: {
                "id": q_spec,
                "name": "Special Equipment",
                "trader": {"id": "pk", "name": "Peacekeeper"},
                "traderLevel": 4,
                "minPlayerLevel": 0,
                "extraRequirements": ["Completar 3 misiones LL4 de Peacekeeper"],
                "taskRequirements": [],
            },
        }
        propagate_same_trader_ll(rich)
        self.assertEqual(rich[q_pk_2]["traderLevel"], 3)
        self.assertEqual(rich[q_sk_cross]["traderLevel"], 1)

        c = TarkoideConsolidator(self.snapshot, rich_catalog=rich)
        rt_spec = c.quest_unlock_route(q_spec, mode="PvpSeason", player_level=15, player_prestige=0)
        self.assertEqual(rt_spec["trader_level"], 4)
        self.assertEqual(
            rt_spec["unlock_conditions"],
            ["Peacekeeper LL4", "Completar 3 misiones LL4 de Peacekeeper"],
        )
        # Future quest with unmet Peacekeeper LL4 -> both conditions stay met=False (yellow)
        self.assertEqual(
            rt_spec["unlock_condition_items"],
            [
                {"label": "Peacekeeper LL4", "met": False},
                {"label": "Completar 3 misiones LL4 de Peacekeeper", "met": False},
            ],
        )

        # Future quest Wet Job - Part 4 (prereq Wet Job - Part 3 is Futura, minPlayerLevel=19):
        # At player_level=26, Nivel PMC >= 19 is ALREADY met=True (green), Peacekeeper LL3 is met=False (yellow),
        # and prereq_total=1 / prereq_remaining=1 (excluding Wet Job - Part 4 itself!)
        rt_wj4 = c.quest_unlock_route(q_pk_2, mode="PvpSeason", player_level=26, player_prestige=0)
        self.assertEqual(rt_wj4["trader_level"], 3)
        self.assertEqual(rt_wj4["unlock_conditions"], ["Peacekeeper LL3", "Nivel PMC ≥ 19"])
        self.assertEqual(
            rt_wj4["unlock_condition_items"],
            [
                {"label": "Peacekeeper LL3", "met": False},
                {"label": "Nivel PMC ≥ 19", "met": True},
            ],
        )
        self.assertEqual(rt_wj4["prereq_total"], 1)
        self.assertEqual(rt_wj4["prereq_remaining"], 1)

        # Active quest (q_act_a = "a"*24 in PvpSeason) with completed prereq (q_done_d = "d"*24):
        # MUST mark ALL unlock conditions met=True (green) and prereq_remaining=0 / prereq_total=1!
        q_act_a = "a" * 24
        q_done_d = "d" * 24
        rich[q_done_d] = {
            "id": q_done_d,
            "name": "Balancing - Part 1",
            "trader": {"id": "ref", "name": "Ref"},
            "traderLevel": 1,
            "taskRequirements": [],
        }
        rich[q_act_a] = {
            "id": q_act_a,
            "name": "Arena Business [PVP ZONE]",
            "trader": {"id": "ref", "name": "Ref"},
            "traderLevel": 1,
            "minPlayerLevel": 10,
            "taskRequirements": [{"task_id": q_done_d, "status": ["complete"]}],
        }
        c2 = TarkoideConsolidator(self.snapshot, rich_catalog=rich)
        rt_ab = c2.quest_unlock_route(q_act_a, mode="PvpSeason", player_level=5, player_prestige=0)
        self.assertEqual(rt_ab["target_status"], "Activa")
        self.assertEqual(rt_ab["prereq_total"], 1)
        self.assertEqual(rt_ab["prereq_remaining"], 0)
        self.assertEqual(
            rt_ab["unlock_condition_items"],
            [{"label": "Nivel PMC ≥ 10", "met": True}],
        )

        # Armor & plates, helmets, injectors & weapons goals match cleanly
        rich[q_spec]["offerUnlocks"] = [
            {"id": "p1", "name": "Cult Locust ballistic plate", "level": 4, "trader": "Peacekeeper"},
            {"id": "h1", "name": "Altyn assault helmet (Olive Drab)", "level": 4, "trader": "Ragman"},
            {"id": "w1", "name": "SIG MCX-SPEAR 6.8x51 assault rifle Default", "level": 4, "trader": "Lightkeeper"},
        ]
        rich[q_spec]["craftUnlocks"] = [
            {"id": "i1", "name": "M.U.L.E. stimulant injector", "level": 3, "count": 1},
        ]
        for gid, expected in (
            ("armor_plates", "Cult Locust (T5)"),
            ("helmets", "Altyn (T5)"),
            ("injectors", "M.U.L.E. (Craft)"),
            ("weapons", "SIG MCX-SPEAR 6.8"),
        ):
            res_g = c.prioritize_quests("PvpSeason", goal=gid, scope="all", limit=20)
            self.assertEqual([x["name"] for x in res_g["prioritized"]], ["Special Equipment"])
            self.assertIn(expected, res_g["prioritized"][0]["goal_badge"])

    def test_multi_pc_shared_pc_account_guard_portable_mode_and_cloud_profile(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            troot = Path(tmp)

            # 1. Portable mode detection via portable.flag / TarkoideData
            anchor = troot / "PortableApp"
            anchor.mkdir()
            self.assertFalse(is_portable_mode(anchor))
            (anchor / "portable.flag").write_text("1", encoding="utf-8")
            self.assertTrue(is_portable_mode(anchor))
            self.assertEqual(default_app_data_dir(anchor), anchor / "TarkoideData")

            # 2. Shared PC logs with 2 DISTINCT EFT accounts (Account 111 & Account 222)
            logs_dir = troot / "Logs"
            s1 = logs_dir / "log_2026.12.10_10-00-00_1.0.0.1"
            s2 = logs_dir / "log_2026.12.11_15-00-00_1.0.0.1"
            s1.mkdir(parents=True)
            s2.mkdir(parents=True)

            q1 = "a" * 24
            q2 = "b" * 24
            fp_a_reg = compute_huella("Regular", "PlayerA", "111")
            fp_a_szn = compute_huella("PvpSeason", "PlayerA", "111")
            fp_b_reg = compute_huella("Regular", "FriendB", "222")

            (s1 / "2026.12.10_10-00-00 application_000.log").write_text(
                "\n".join(
                    [
                        "2026-12-10 10:00:00.000|Info|application|Session mode: Regular",
                        "2026-12-10 10:00:05.000|Info|application|ProfileId: PlayerA AccountId: 111",
                        "2026-12-10 11:00:00.000|Info|application|Session mode: PvpSeason",
                        "2026-12-10 11:00:05.000|Info|application|ProfileId: PlayerA AccountId: 111",
                    ]
                ),
                encoding="utf-8",
            )
            (s1 / "2026.12.10_10-00-00 push-notifications_000.log").write_text(
                f'2026-12-10 10:15:00.000|Info|push-notifications|Got notification | ChatMessageReceived {{"message":{{"type":12,"templateId":"{q1}"}}}}\n',
                encoding="utf-8",
            )

            (s2 / "2026.12.11_15-00-00 application_000.log").write_text(
                "\n".join(
                    [
                        "2026-12-11 15:00:00.000|Info|application|Session mode: Regular",
                        "2026-12-11 15:00:05.000|Info|application|ProfileId: FriendB AccountId: 222",
                    ]
                ),
                encoding="utf-8",
            )
            (s2 / "2026.12.11_15-00-00 push-notifications_000.log").write_text(
                f'2026-12-11 15:10:00.000|Info|push-notifications|Got notification | ChatMessageReceived {{"message":{{"type":12,"templateId":"{q2}"}}}}\n',
                encoding="utf-8",
            )

            disc = scan_eft_logs(logs_dir, allowed_profiles=None)
            self.assertEqual(len(disc.accounts_summary), 2)

            # 3. Brand-new empty Sheet on shared PC -> MUST fail closed (`selection_required`, 0 events appended!)
            sheet_rows: list = []
            perfil_rows: list = []

            def fake_api(url: str, access_token: str = "", method: str = "GET", body=None):
                u = urllib.parse.unquote(url)
                if "fields=sheets.properties.title" in u:
                    return {"sheets": [{"properties": {"title": t}} for t in ("T2_Eventos", "T2_VistaIA", "T2_Perfil")]}
                if "T2_Eventos!A2:J" in u and method == "GET":
                    return {"values": list(sheet_rows)}
                if "T2_Eventos!A1:append" in u and method == "POST":
                    sheet_rows.extend((body or {}).get("values") or [])
                    return {"updates": {"updatedRows": len((body or {}).get("values") or [])}}
                if "T2_VistaIA" in u:
                    return {"updatedRows": 1}
                if "T2_Perfil!A1:C5" in u and method == "PUT":
                    perfil_rows.clear()
                    perfil_rows.extend((body or {}).get("values") or [])
                    return {"updatedRows": len(perfil_rows)}
                if "T2_Perfil!A2:C20" in u and method == "GET":
                    return {"values": perfil_rows[1:] if len(perfil_rows) > 1 else []}
                return {"files": []}

            def fake_upload(url, access_token, method, content_type, body_bytes):
                return {"id": "md1", "name": "TARKOIDE_Estado_IA.md"}

            res_paused = sync_local_logs_directly_to_sheets(
                access_token="tok",
                spreadsheet_id="sheet_shared",
                logs_root=logs_dir,
                app_dir=troot / "app1",
                api_fn=fake_api,
                upload_fn=fake_upload,
            )
            self.assertTrue(res_paused["account_guard"]["needs_selection"])
            self.assertEqual(res_paused["account_guard"]["status"], "selection_required")
            self.assertEqual(res_paused["events_appended"], 0)
            self.assertEqual(res_paused["account_guard"]["blocked_events_count"], 2)
            self.assertEqual(len(sheet_rows), 0)

            # 4. After user authorizes ONLY Account A -> imports Account A and keeps FriendB blocked!
            res_auth = sync_local_logs_directly_to_sheets(
                access_token="tok",
                spreadsheet_id="sheet_shared",
                logs_root=logs_dir,
                app_dir=troot / "app1",
                api_fn=fake_api,
                upload_fn=fake_upload,
                trusted_profiles={fp_a_reg: "Regular", fp_a_szn: "PvpSeason"},
            )
            self.assertFalse(res_auth["account_guard"]["needs_selection"])
            self.assertEqual(res_auth["account_guard"]["status"], "foreign_detected")
            self.assertEqual(res_auth["events_appended"], 1)
            self.assertEqual(res_auth["account_guard"]["blocked_events_count"], 1)
            self.assertEqual(sheet_rows[0][1], fp_a_reg)
            self.assertEqual(sheet_rows[0][3], q1)

            # 5. Ignoring FriendB silences the unacknowledged count while STILL blocking FriendB!
            guard_ign = evaluate_profile_guard(
                local_accounts=disc.accounts_summary,
                cloud_profiles={fp_a_reg: "Regular"},
                ignored_profiles=[fp_b_reg],
            )
            self.assertEqual(guard_ign["unacknowledged_foreign_count"], 0)
            self.assertNotIn(fp_b_reg, guard_ign["effective_allowed_profiles"])
            # Same-account sibling mode (PvpSeason of PlayerA) is auto-allowed!
            self.assertIn(fp_a_szn, guard_ign["effective_allowed_profiles"])

            # 6. Portable PMC Profile cloud round-trip (T2_Perfil)
            write_account_profile_to_sheet(
                access_token="tok",
                spreadsheet_id="sheet_shared",
                name="ThomasOscurov",
                level=26,
                prestige=0,
                faction="BEAR",
                api_fn=fake_api,
            )
            restored = read_account_profile_from_sheet(
                access_token="tok",
                spreadsheet_id="sheet_shared",
                api_fn=fake_api,
            )
            self.assertEqual(restored["name"], "ThomasOscurov")
            self.assertEqual(restored["level"], 26)
            self.assertEqual(restored["faction"], "BEAR")

    def test_items_fir_deduplication_faction_scopes_and_pre_raid_checklist(self) -> None:
        q_act = "a" * 24  # Active in self.snapshot PvpSeason
        q_done = "d" * 24  # Completed in self.snapshot PvpSeason
        q_bear = "7" * 24  # Future BEAR variant
        q_usec = "8" * 24  # Future USEC variant
        rich = {
            q_act: {
                "id": q_act,
                "name": "General Wares",
                "trader": {"name": "Therapist"},
                "map": {"name": "Customs"},
                "factionName": "Any",
                "kappaRequired": True,
                "objectives": [
                    # Classic EFT pair: findItem 15 + giveItem 15 MUST count as 15 (NOT 30!)
                    {"type": "findItem", "description": "Find 15 Tushonka", "count": 15, "foundInRaid": True, "maps": [], "items": [{"id": "t1", "name": "Can of beef stew (Small)"}]},
                    {"type": "giveItem", "description": "Hand over 15 Tushonka", "count": 15, "foundInRaid": True, "maps": [], "items": [{"id": "t1", "name": "Can of beef stew (Small)"}]},
                    # Pre-Raid tactical objectives on Customs
                    {
                        "type": "mark",
                        "description": "Mark tanker 1",
                        "count": 2,
                        "foundInRaid": False,
                        "maps": [{"name": "Customs"}],
                        "items": [],
                        "markerItem": {"id": "m1", "name": "MS2000 Marker"},
                        "requiredKeys": [[{"id": "k1", "name": "Dorm room 303 key"}]],
                        "wearing": ["Ushanka ear flap hat"],
                        "timeFromHour": 22,
                        "timeUntilHour": 5,
                    },
                    # Bogus 00:00-00:00 must NOT create a fake Horario requirement
                    {
                        "type": "shoot",
                        "description": "Eliminate Scavs",
                        "count": 5,
                        "maps": [{"name": "Customs"}],
                        "items": [],
                        "timeFromHour": 0,
                        "timeUntilHour": 0,
                    },
                ],
            },
            q_done: {
                "id": q_done,
                "name": "Shortage",
                "trader": {"name": "Therapist"},
                "factionName": "Any",
                "kappaRequired": True,
                "objectives": [
                    {"type": "findItem", "count": 3, "foundInRaid": True, "maps": [], "items": [{"id": "s1", "name": "Salewa first aid kit"}]},
                    {"type": "giveItem", "count": 3, "foundInRaid": True, "maps": [], "items": [{"id": "s1", "name": "Salewa first aid kit"}]},
                ],
            },
            q_bear: {
                "id": q_bear,
                "name": "Textile - Part 2",
                "trader": {"name": "Ragman"},
                "factionName": "BEAR",
                "objectives": [
                    {"type": "findItem", "count": 10, "foundInRaid": True, "maps": [], "items": [{"id": "c1", "name": "Cordura polyamide fabric"}]},
                    {"type": "giveItem", "count": 10, "foundInRaid": True, "maps": [], "items": [{"id": "c1", "name": "Cordura polyamide fabric"}]},
                ],
            },
            q_usec: {
                "id": q_usec,
                "name": "Textile - Part 2",
                "trader": {"name": "Ragman"},
                "factionName": "USEC",
                "objectives": [
                    {"type": "findItem", "count": 10, "foundInRaid": True, "maps": [], "items": [{"id": "c1", "name": "Cordura polyamide fabric"}]},
                    {"type": "giveItem", "count": 10, "foundInRaid": True, "maps": [], "items": [{"id": "c1", "name": "Cordura polyamide fabric"}]},
                ],
            },
        }
        c = TarkoideConsolidator(self.snapshot, rich_catalog=rich)

        # 1. Active FIR: Tushonka MUST be 15 (not 30!)
        res_act = c.items_to_keep("PvpSeason", fir_only=True, scope="active", faction="BEAR")
        self.assertEqual(len(res_act["items"]), 1)
        self.assertEqual(res_act["items"][0]["remaining_count"], 15)
        self.assertEqual(res_act["items"][0]["total_count"], 15)

        # 2. All FIR with faction=BEAR: Cordura MUST be 10 (not 40!), Salewa MUST be all_completed=True (crossed out!)
        res_all = c.items_to_keep("PvpSeason", fir_only=True, scope="all", faction="BEAR")
        by_nm = {x["item_name"]: x for x in res_all["items"]}
        self.assertEqual(by_nm["Can of beef stew (Small)"]["remaining_count"], 15)
        self.assertEqual(by_nm["Cordura polyamide fabric"]["remaining_count"], 10)
        self.assertEqual(by_nm["Salewa first aid kit"]["completed_count"], 3)
        self.assertEqual(by_nm["Salewa first aid kit"]["remaining_count"], 0)
        self.assertTrue(by_nm["Salewa first aid kit"]["all_completed"])

        # 3. Completed scope returns ONLY Salewa
        res_done = c.items_to_keep("PvpSeason", fir_only=True, scope="completed", faction="BEAR")
        self.assertEqual([x["item_name"] for x in res_done["items"]], ["Salewa first aid kit"])

        # 4. Pre-Raid Checklist on Customs extracts keys, markers, wearing & real night window (and skips 00:00-00:00)
        rp = c.plan_raid("PvpSeason", map_name="Customs")
        self.assertEqual(len(rp["maps_ranked"]), 1)
        cl = rp["maps_ranked"][0]["pre_raid_checklist"]
        self.assertEqual([k["key_name"] for k in cl["keys_needed"]], ["Dorm room 303 key"])
        self.assertEqual(cl["items_to_bring"][0]["item_name"], "MS2000 Marker")
        self.assertEqual(cl["items_to_bring"][0]["count"], 2)
        self.assertEqual(len(cl["gear_requirements"]), 1)
        self.assertIn("22:00–05:00", cl["gear_requirements"][0]["requirement"])
        self.assertIn("Ushanka", cl["gear_requirements"][0]["requirement"])

    def test_autonomous_local_mode_logs_ocr_guard_and_backup_roundtrip(self) -> None:
        # 1. Brand-new config defaults to autonomous local mode (zero Google dependency)
        fresh_cfg = TarkoideConfig()
        self.assertEqual(fresh_cfg.sync_backend, "local")

        with tempfile.TemporaryDirectory() as td:
            app_dir = Path(td) / "app_data"
            app_dir.mkdir(parents=True, exist_ok=True)
            logs_root = Path(td) / "EFT_Logs"

            # Fresh consolidator on brand-new PC MUST succeed with 0 events (never FileNotFoundError!)
            c_empty = TarkoideConsolidator.from_sync_folder(
                sync_folder=None, allow_network_catalog=False, app_dir=app_dir
            )
            self.assertEqual(c_empty.snapshot.source_type, "local_db")
            self.assertEqual(c_empty.snapshot.total_events, 0)

            # Create synthetic EFT session with 1 catalog quest + 1 operational quest
            sess1 = logs_root / "log_2026.12.15_10-00-00_1.0.0"
            sess1.mkdir(parents=True, exist_ok=True)
            q_cat = "a" * 24
            q_op = "f" * 24
            (sess1 / "2026.12.15_10-00-00 application_000.log").write_text(
                "\n".join(
                    [
                        "2026-12-15 10:00:00.000|Info|application|Session mode: Regular",
                        "2026-12-15 10:00:05.000|Info|application|ProfileId: PlayerLocal AccountId: 111",
                    ]
                ),
                encoding="utf-8",
            )
            (sess1 / "2026.12.15_10-00-00 push-notifications_000.log").write_text(
                f'2026-12-15 10:01:00.000|Info|push-notifications|Got notification | ChatMessageReceived {{"message":{{"type":10,"templateId":"{q_cat}"}}}}\n'
                f'2026-12-15 10:02:00.000|Info|push-notifications|Got notification | ChatMessageReceived {{"message":{{"type":10,"templateId":"{q_op}"}}}}\n',
                encoding="utf-8",
            )

            # 2. Sync local logs -> local_db.json (operational quest skipped cleanly!)
            res1 = sync_local_logs_to_local_db(
                logs_root=logs_root,
                app_dir=app_dir,
                valid_quest_ids={q_cat},
                dry_run=False,
            )
            self.assertEqual(res1["events_appended"], 1)
            self.assertEqual(res1["operational_skipped"], 1)
            self.assertEqual(res1["total_events_after"], 1)

            # Repeat sync is strictly idempotent (0 duplicates)
            res2 = sync_local_logs_to_local_db(
                logs_root=logs_root,
                app_dir=app_dir,
                valid_quest_ids={q_cat},
                dry_run=False,
            )
            self.assertEqual(res2["events_appended"], 0)
            self.assertEqual(res2["duplicates_skipped"], 1)

            # 3. OCR / TarkovTracker additive reconciliation into local_db.json
            q_ocr = "b" * 24
            ocr1 = apply_ocr_reconciliation_to_local_db(
                mode="Regular",
                updates=[{"quest_id": q_ocr, "target_status": "Completada"}],
                app_dir=app_dir,
                dry_run=False,
            )
            self.assertEqual(ocr1["applied_count"], 1)
            self.assertEqual(ocr1["total_events_after"], 2)

            # Idempotent re-apply
            ocr2 = apply_ocr_reconciliation_to_local_db(
                mode="Regular",
                updates=[{"quest_id": q_ocr, "target_status": "Completada"}],
                app_dir=app_dir,
                dry_run=False,
            )
            self.assertEqual(ocr2["applied_count"], 0)
            self.assertEqual(ocr2["skipped_count"], 1)

            # 4. Shared-PC fail-closed guard on a brand-new PC with 2 different EFT accounts
            sess2 = logs_root / "log_2026.12.15_11-00-00_1.0.0"
            sess2.mkdir(parents=True, exist_ok=True)
            (sess2 / "2026.12.15_11-00-00 application_000.log").write_text(
                "\n".join(
                    [
                        "2026-12-15 11:00:00.000|Info|application|Session mode: Regular",
                        "2026-12-15 11:00:05.000|Info|application|ProfileId: FriendLocal AccountId: 222",
                    ]
                ),
                encoding="utf-8",
            )
            (sess2 / "2026.12.15_11-00-00 push-notifications_000.log").write_text(
                f'2026-12-15 11:01:00.000|Info|push-notifications|Got notification | ChatMessageReceived {{"message":{{"type":12,"templateId":"{q_cat}"}}}}\n',
                encoding="utf-8",
            )
            shared_dir = Path(td) / "shared_pc_app"
            shared_dir.mkdir(parents=True, exist_ok=True)
            res_shared = sync_local_logs_to_local_db(
                logs_root=logs_root,
                app_dir=shared_dir,
                valid_quest_ids={q_cat},
                dry_run=False,
            )
            self.assertTrue(res_shared["account_guard"]["needs_selection"])
            self.assertEqual(res_shared["events_appended"], 0)

            # 5. Export portable JSON backup -> Import into a second PC (0 duplicates on re-import)
            backup_doc = export_local_db_backup(
                app_dir=app_dir,
                profile={"name": "TestPMC", "level": 33, "prestige": 1, "faction": "USEC"},
            )
            self.assertEqual(backup_doc["TotalEventos"], 2)

            pc2_dir = Path(td) / "pc2_app"
            pc2_dir.mkdir(parents=True, exist_ok=True)
            imp1 = import_local_db_backup(backup_doc, app_dir=pc2_dir)
            self.assertEqual(imp1["imported_count"], 2)
            self.assertEqual(imp1["total_events_after"], 2)
            self.assertEqual(imp1["restored_profile"]["name"], "TestPMC")

            imp2 = import_local_db_backup(backup_doc, app_dir=pc2_dir)
            self.assertEqual(imp2["imported_count"], 0)
            self.assertEqual(imp2["duplicates_skipped"], 2)

            snap_pc2 = load_local_db_snapshot(pc2_dir)
            self.assertIsNotNone(snap_pc2)
            self.assertEqual(snap_pc2.total_events, 2)

    def test_http_autonomous_local_mode_end_to_end(self) -> None:
        import os

        with tempfile.TemporaryDirectory() as td:
            app_dir = Path(td) / "fresh_app"
            app_dir.mkdir(parents=True, exist_ok=True)
            cache_dir = Path(td) / "cache"
            cache_dir.mkdir(parents=True, exist_ok=True)
            logs_root = Path(td) / "EFT_Logs"
            sess = logs_root / "log_2026.12.15_12-00-00_1.0.0"
            sess.mkdir(parents=True, exist_ok=True)
            q_a = "1" * 24
            q_b = "2" * 24
            (sess / "2026.12.15_12-00-00 application_000.log").write_text(
                "\n".join(
                    [
                        "2026-12-15 12:00:00.000|Info|application|Session mode: Regular",
                        "2026-12-15 12:00:05.000|Info|application|ProfileId: FreshUser AccountId: 999",
                    ]
                ),
                encoding="utf-8",
            )
            (sess / "2026.12.15_12-00-00 push-notifications_000.log").write_text(
                f'2026-12-15 12:05:00.000|Info|push-notifications|Got notification | ChatMessageReceived {{"message":{{"type":10,"templateId":"{q_a}"}}}}\n',
                encoding="utf-8",
            )
            # Minimal cached catalog so no network calls are needed and q_a is recognized
            (cache_dir / "tarkovdev_tasks_regular.json").write_text(
                json.dumps({"schemaVersion": CATALOG_SCHEMA_VERSION, "tasks": {q_a: {"id": q_a, "name": "Debut", "trader": {"name": "Prapor"}}, q_b: {"id": q_b, "name": "Shortage", "trader": {"name": "Therapist"}}}}),
                encoding="utf-8",
            )
            (cache_dir / "tarkovdev_tasks_pvp-season.json").write_text(
                json.dumps({"schemaVersion": CATALOG_SCHEMA_VERSION, "tasks": {}}),
                encoding="utf-8",
            )

            prev_env = os.environ.get("TARKOIDE_APP_DATA")
            os.environ["TARKOIDE_APP_DATA"] = str(app_dir)
            server = create_http_server(
                host="127.0.0.1",
                port=0,
                logs_dir=str(logs_root),
                cache_dir=cache_dir,
            )
            port = server.server_address[1]
            t = threading.Thread(target=server.serve_forever, daemon=True)
            t.start()
            try:
                base = f"http://127.0.0.1:{port}"

                def _get(p: str) -> dict:
                    with urllib.request.urlopen(base + p, timeout=5) as r:
                        return json.loads(r.read().decode("utf-8"))

                def _post(p: str, payload: dict) -> dict:
                    req = urllib.request.Request(
                        base + p,
                        data=json.dumps(payload).encode("utf-8"),
                        headers={"Content-Type": "application/json"},
                        method="POST",
                    )
                    with urllib.request.urlopen(req, timeout=5) as r:
                        return json.loads(r.read().decode("utf-8"))

                # 1. Onboarding works out of the box without Google!
                onb = _get("/api/onboarding")
                self.assertEqual(onb["storage_mode"], "local")
                self.assertTrue(onb["storage_ready"])
                self.assertTrue(onb["eft_detected"])
                self.assertTrue(onb["all_ready"])

                # 2. Sync status detects 1 unsynced local event
                st0 = _get("/api/sync-status")
                self.assertEqual(st0["storage_mode"], "local")
                self.assertEqual(st0["unsynced_local_events"], 1)

                # 3. POST /api/actions/sync writes to local_db.json with 0 Google calls
                st1 = _post("/api/actions/sync", {"publish": True})
                self.assertEqual(st1["storage_mode"], "local")
                self.assertEqual(st1["cloud_total_events"], 1)
                self.assertEqual(st1["unsynced_local_events"], 0)

                # 4. GET /api/summary reads directly from local_db.json
                summ = _get("/api/summary")
                self.assertEqual(summ["source_type"], "local_db")
                self.assertEqual(summ["total_events"], 1)

                # 5. POST /api/actions/ocr-apply applies directly to local_db.json
                ocr_res = _post(
                    "/api/actions/ocr-apply",
                    {"mode": "Regular", "updates": [{"quest_id": q_b, "target_status": "Completada"}]},
                )
                self.assertEqual(ocr_res["backend"], "local")
                self.assertEqual(ocr_res["applied_count"], 1)
                self.assertEqual(ocr_res["total_events_after"], 2)

                # 6. Export + Import portable backup via HTTP (0 duplicates!)
                bak = _get("/api/backup/export")
                self.assertEqual(bak["TotalEventos"], 2)
                imp = _post("/api/backup/import", {"backup": bak})
                self.assertEqual(imp["imported_count"], 0)
                self.assertEqual(imp["duplicates_skipped"], 2)
                self.assertEqual(imp["total_events_after"], 2)
            finally:
                server.shutdown()
                server.server_close()
                if prev_env is None:
                    os.environ.pop("TARKOIDE_APP_DATA", None)
                else:
                    os.environ["TARKOIDE_APP_DATA"] = prev_env

    def test_quest_catalog_audit_fixes_maps_keys_descriptions_and_multi_plant(self) -> None:
        # 1. Canonical map normalization collapses duplicate sub-queues
        self.assertEqual(normalize_map_name("Night Factory"), "Factory")
        self.assertEqual(normalize_map_name("Ground Zero 21+"), "Ground Zero")
        self.assertEqual(normalize_map_name("Ground Zero Tutorial"), "Ground Zero")
        self.assertEqual(normalize_map_name("The Lab (Dark)"), "The Lab")
        self.assertEqual(normalize_map_name("Customs"), "Customs")

        # 2. Verified EFT 1.0 upstream patches are present
        self.assertEqual(EFT_1_0_OBJECTIVE_PATCHES["5b478f6886f774464201225a"]["requiredKeys"], [])
        self.assertEqual(
            EFT_1_0_OBJECTIVE_PATCHES["5979ef7986f77431307dc514"]["requiredKeys"],
            [["593aa4be86f77457f56379f8"]],
        )
        self.assertEqual(EFT_1_0_OBJECTIVE_PATCHES["5979fc2686f77426d702a0f2"]["requiredKeys"], [])

        # 3. Vague handover descriptions enriched with item name + quantity
        self.assertEqual(
            enrich_objective_description("giveItem", "Hand over the items", [{"name": "Respirator"}], 4),
            "Hand over: Respirator (x4)",
        )
        self.assertEqual(
            enrich_objective_description("giveItem", "Hand over USD", [{"name": "Dollars"}], 5000),
            "Hand over: Dollars (x5,000)",
        )
        self.assertEqual(
            enrich_objective_description("findItem", "Find the item in raid: Respirator", [{"name": "Respirator"}], 4),
            "Find the item in raid: Respirator (x4)",
        )

        # 4. Pre-Raid Checklist: filters out handovers & optional foreign maps, includes multi-option plantItem & Setup gear
        q_vit = "a" * 24  # active in self.snapshot (PvpSeason)
        q_brk = "b" * 24  # active in self.snapshot (PvpSeason)
        rich = {
            q_vit: {
                "id": q_vit,
                "name": "Vitamins",
                "trader": {"name": "Skier"},
                "map": None,
                "objectives": [
                    {
                        "id": "o1",
                        "type": "findQuestItem",
                        "description": "Locate and obtain the chemical container on Factory",
                        "optional": False,
                        "count": 1,
                        "maps": [{"name": "Factory"}, {"name": "Night Factory"}],
                        "requiredKeys": [],
                        "items": [],
                    },
                    {
                        "id": "o_opt_foreign",
                        "type": "visit",
                        "description": "Optional side visit on Reserve",
                        "optional": True,
                        "maps": [{"name": "Reserve"}],
                        "requiredKeys": [],
                        "items": [],
                    },
                    {
                        "id": "o2",
                        "type": "giveItem",
                        "description": "Hand over the items",
                        "optional": False,
                        "count": 4,
                        "foundInRaid": True,
                        "maps": [],
                        "items": [{"id": "r1", "name": "Respirator"}],
                    },
                ],
            },
            q_brk: {
                "id": q_brk,
                "name": "Break & Setup",
                "trader": {"name": "Skier"},
                "map": {"name": "Customs"},
                "objectives": [
                    {
                        "id": "p1",
                        "type": "plantItem",
                        "description": "Stash any Gunpowder in the designated spot",
                        "optional": False,
                        "count": 3,
                        "maps": [{"name": "Customs"}],
                        "items": [
                            {"id": "g1", "name": 'Gunpowder "Kite"'},
                            {"id": "g2", "name": 'Gunpowder "Hawk"'},
                            {"id": "g3", "name": 'Gunpowder "Eagle"'},
                        ],
                    },
                    {
                        "id": "s1",
                        "type": "shoot",
                        "description": "Eliminate PMCs wearing Ushanka + Scav vest",
                        "optional": False,
                        "count": 8,
                        "maps": [{"name": "Customs"}],
                        "wearing": ["Ushanka ear flap hat", "Scav Vest"],
                        "wearingGroups": [
                            ["Ushanka ear flap hat", "Scav Vest"],
                            ["Ushanka ear flap hat", "Tac-Kek JayPC"],
                            ["Domontovich ushanka hat", "Scav Vest"],
                            ["Domontovich ushanka hat", "Tac-Kek JayPC"],
                        ],
                    },
                ],
            },
        }
        c = TarkoideConsolidator(self.snapshot, rich_catalog=rich)
        rp = c.plan_raid("PvpSeason")
        by_map = {m["map"]: m for m in rp["maps_ranked"]}

        # Night Factory collapsed into Factory; optional Reserve objective did NOT create a Reserve tab!
        self.assertIn("Factory", by_map)
        self.assertNotIn("Night Factory", by_map)
        self.assertNotIn("Reserve", by_map)
        # Vitamins on Factory contains ONLY the Factory raid objective (no giveItem handover clutter!)
        vit_objs = by_map["Factory"]["quests"][0]["objectives"]
        self.assertEqual(len(vit_objs), 1)
        self.assertIn("Factory", vit_objs[0]["description"])
        self.assertEqual(by_map["Factory"]["pre_raid_checklist"]["keys_needed"], [])

        # Customs includes multi-option Gunpowder x3 in items_to_bring & clean Cartesian wearing text!
        c_cl = by_map["Customs"]["pre_raid_checklist"]
        self.assertEqual(c_cl["items_to_bring"][0]["item_name"], "Gunpowder (cualquier tipo)")
        self.assertEqual(c_cl["items_to_bring"][0]["count"], 3)
        self.assertEqual(
            c_cl["gear_requirements"][0]["requirement"],
            "Vestir: Ushanka ear flap hat (+1) + Scav Vest (+1)",
        )

    def test_transit_carry_over_flares_and_wiki_verified_keys(self) -> None:
        # Verify Special Comms (Transit Woods -> Reserve) carries Bulbex cable cutter onto Woods,
        # and Airmail / Price of Independence detect red & yellow signal flares automatically!
        q_sc = "a" * 24  # active in self.snapshot (PvpSeason)
        q_fl = "b" * 24  # active in self.snapshot (PvpSeason)
        rich = {
            q_sc: {
                "id": q_sc,
                "name": "Special Comms",
                "trader": {"name": "Prapor"},
                "map": None,
                "objectives": [
                    {
                        "id": "sc1",
                        "type": "plantItem",
                        "description": "Stash a Military cable at the boulder next to RUAF gate on Woods",
                        "optional": False,
                        "count": 1,
                        "maps": [{"name": "Woods"}],
                        "items": [{"id": "mc1", "name": "Military cable"}],
                    },
                    {
                        "id": "sc2",
                        "type": "extract",
                        "description": "Use the transit from Woods to Reserve",
                        "optional": False,
                        "count": 1,
                        "maps": [{"name": "Woods"}],
                        "items": [],
                    },
                    {
                        "id": "sc3",
                        "type": "plantItem",
                        "description": "Stash a Bulbex cable cutter at the sandbags next to LAV III on Reserve",
                        "optional": False,
                        "count": 1,
                        "maps": [{"name": "Reserve"}],
                        "items": [{"id": "bx1", "name": "Bulbex cable cutter"}],
                    },
                ],
            },
            q_fl: {
                "id": q_fl,
                "name": "Price of Independence Mini",
                "trader": {"name": "Prapor"},
                "map": None,
                "objectives": [
                    {
                        "id": "fl1",
                        "type": "extract",
                        "description": "Use the transit from Customs to Lighthouse",
                        "optional": False,
                        "count": 1,
                        "maps": [{"name": "Customs"}],
                        "items": [],
                    },
                    {
                        "id": "fl2",
                        "type": "useItem",
                        "description": "Launch a yellow signal flare at the pier on Lighthouse",
                        "optional": False,
                        "count": 1,
                        "maps": [{"name": "Lighthouse"}],
                        "items": [],
                    },
                    {
                        "id": "fl3",
                        "type": "extract",
                        "description": "Survive and extract from Customs through Railroad Passage (Flare)",
                        "optional": False,
                        "count": 1,
                        "maps": [{"name": "Customs"}],
                        "items": [],
                    },
                ],
            },
        }
        c = TarkoideConsolidator(self.snapshot, rich_catalog=rich)
        rp = c.plan_raid("PvpSeason")
        by_map = {m["map"]: m for m in rp["maps_ranked"]}

        # Woods MUST include BOTH Military cable AND Bulbex cable cutter (carried over via Transit -> Reserve)!
        woods_bring = {b["item_name"]: b for b in by_map["Woods"]["pre_raid_checklist"]["items_to_bring"]}
        self.assertIn("Military cable", woods_bring)
        self.assertIn("Bulbex cable cutter", woods_bring)
        self.assertTrue(any("tras transit" in q for q in woods_bring["Bulbex cable cutter"]["quests"]))
        sc_objs = by_map["Woods"]["quests"][0]["objectives"]
        self.assertTrue(any(o.get("transit_to") == "Reserve" and "Bulbex" in o["description"] for o in sc_objs))

        # Customs MUST include BOTH Green flare (direct extract) AND Yellow flare (carried over via Transit -> Lighthouse)!
        cust_bring = {b["item_name"]: b for b in by_map["Customs"]["pre_raid_checklist"]["items_to_bring"]}
        self.assertIn("RSP-30 reactive signal cartridge (Green)", cust_bring)
        self.assertIn("RSP-30 reactive signal cartridge (Yellow)", cust_bring)
        self.assertEqual(cust_bring["RSP-30 reactive signal cartridge (Yellow)"]["kind"], "Bengala")

    def test_update_checker_expanded_mcp_clients_and_manual_quest_status(self) -> None:
        import os

        # 1. SemVer comparison & GitHub Releases update checker (fully offline via mock fetch)
        self.assertTrue(is_newer_version("1.0.0-beta.2.3", "1.0.0-beta.2.2"))
        self.assertTrue(is_newer_version("1.0.0", "1.0.0-beta.2.9"))
        self.assertFalse(is_newer_version("1.0.0-beta.2.2", "1.0.0-beta.2.2"))
        self.assertFalse(is_newer_version("1.0.0-beta.2.1", "1.0.0-beta.2.2"))

        fake_rels = [
            {"tag_name": "v1.0.0-beta.2.9", "draft": True, "prerelease": True},
            {
                "tag_name": "v1.0.0-beta.2.3",
                "draft": False,
                "prerelease": True,
                "html_url": "https://github.com/rctomykogami/Tarkoide/releases/tag/v1.0.0-beta.2.3",
                "assets": [{"name": "Tarkoide-v1.0.0-beta.2.3-win64-portable.zip", "browser_download_url": "https://example.invalid/zip"}],
            },
            {"tag_name": "v1.0.0-beta.2.2", "draft": False, "prerelease": True, "assets": []},
        ]
        upd = check_latest_github_release(current_version="1.0.0-beta.2.2", fetch_fn=lambda: fake_rels)
        self.assertTrue(upd["checked"])
        self.assertTrue(upd["update_available"])
        self.assertEqual(upd["latest_version"], "1.0.0-beta.2.3")
        self.assertEqual(upd["download_url"], "https://example.invalid/zip")

        # Offline / network failure degrades silently without raising
        def _boom():
            raise OSError("offline")

        upd_off = check_latest_github_release(current_version="1.0.0-beta.2.2", fetch_fn=_boom)
        self.assertFalse(upd_off["checked"])
        self.assertFalse(upd_off["update_available"])

        # 2. Expanded MCP connectors (VS Code uses 'servers' + type=stdio, Windsurf & LM Studio use 'mcpServers')
        with tempfile.TemporaryDirectory() as td:
            home = Path(td) / "home"
            appdata = Path(td) / "appdata"
            (appdata / "Code" / "User").mkdir(parents=True, exist_ok=True)
            (home / ".codeium" / "windsurf").mkdir(parents=True, exist_ok=True)
            (home / ".lmstudio").mkdir(parents=True, exist_ok=True)

            # Existing VS Code sibling server MUST be preserved
            vsc_cfg = appdata / "Code" / "User" / "mcp.json"
            vsc_cfg.write_text(json.dumps({"servers": {"other": {"type": "stdio", "command": "npx"}}}), encoding="utf-8")
            connect_ai_client("vscode", home_dir=home, appdata_dir=appdata)
            connect_ai_client("windsurf", home_dir=home, appdata_dir=appdata)
            connect_ai_client("lmstudio", home_dir=home, appdata_dir=appdata)

            vsc_saved = json.loads(vsc_cfg.read_text(encoding="utf-8"))
            self.assertIn("other", vsc_saved["servers"])
            self.assertIn("tarkoide", vsc_saved["servers"])
            self.assertEqual(vsc_saved["servers"]["tarkoide"]["type"], "stdio")

            detected = {c["id"]: c for c in detect_ai_clients(home_dir=home, appdata_dir=appdata)}
            self.assertTrue(detected["vscode"]["connected"])
            self.assertTrue(detected["windsurf"]["connected"])
            self.assertTrue(detected["lmstudio"]["connected"])

            disconnect_ai_client("vscode", home_dir=home, appdata_dir=appdata)
            vsc_after = json.loads(vsc_cfg.read_text(encoding="utf-8"))
            self.assertIn("other", vsc_after["servers"])
            self.assertNotIn("tarkoide", vsc_after["servers"])

            # 3. POST /api/quests/set-status applies manual status cleanly & idempotently
            app_dir = Path(td) / "manual_app"
            app_dir.mkdir(parents=True, exist_ok=True)
            c_dir = Path(td) / "manual_cache"
            c_dir.mkdir(parents=True, exist_ok=True)
            q_man = "c" * 24
            (c_dir / "tarkovdev_tasks_regular.json").write_text(
                json.dumps({"schemaVersion": CATALOG_SCHEMA_VERSION, "tasks": {q_man: {"id": q_man, "name": "Thrifty", "trader": {"name": "Jaeger"}}}}),
                encoding="utf-8",
            )
            (c_dir / "tarkovdev_tasks_pvp-season.json").write_text(
                json.dumps({"schemaVersion": CATALOG_SCHEMA_VERSION, "tasks": {}}),
                encoding="utf-8",
            )
            prev_env = os.environ.get("TARKOIDE_APP_DATA")
            os.environ["TARKOIDE_APP_DATA"] = str(app_dir)
            server = create_http_server(host="127.0.0.1", port=0, cache_dir=c_dir)
            port = server.server_address[1]
            threading.Thread(target=server.serve_forever, daemon=True).start()
            try:
                base = f"http://127.0.0.1:{port}"
                req1 = urllib.request.Request(
                    base + "/api/quests/set-status",
                    data=json.dumps({"mode": "Regular", "quest_id": q_man, "target_status": "Completada"}).encode("utf-8"),
                    headers={"Content-Type": "application/json"},
                    method="POST",
                )
                with urllib.request.urlopen(req1, timeout=5) as r:
                    res1 = json.loads(r.read().decode("utf-8"))
                self.assertEqual(res1["applied_count"], 1)
                self.assertEqual(res1["backend"], "local")

                # Second identical call is idempotent (0 duplicates)
                req2 = urllib.request.Request(
                    base + "/api/quests/set-status",
                    data=json.dumps({"mode": "Regular", "quest_id": q_man, "target_status": "Completada"}).encode("utf-8"),
                    headers={"Content-Type": "application/json"},
                    method="POST",
                )
                with urllib.request.urlopen(req2, timeout=5) as r:
                    res2 = json.loads(r.read().decode("utf-8"))
                self.assertEqual(res2["applied_count"], 0)
            finally:
                server.shutdown()
                server.server_close()
                if prev_env is None:
                    os.environ.pop("TARKOIDE_APP_DATA", None)
                else:
                    os.environ["TARKOIDE_APP_DATA"] = prev_env

    def test_ocr_cropped_sidebars_horizontal_merge_beige_skip_win32_dialogs_and_oauth_invalid_grant(
        self,
    ) -> None:
        import sys
        from unittest.mock import patch

        # 1. Cropped vertical EFT sidebar WITH NO HEADER TEXT (pure mid-list scroll) -> MUST accept as eft_traders_tasks!
        crop_no_header = {
            "file": "crop_midlist.png",
            "ok": True,
            "width": 572,
            "height": 697,
            "lines": [
                {"text": "Nostalgia", "x": 54, "y": 29, "width": 76, "height": 15, "row_bg_rgb": [33, 23, 9], "lock_red_px": 0, "row_green_px": 0},
                {"text": "Dragnet", "x": 54, "y": 236, "width": 67, "height": 15, "row_bg_rgb": [12, 23, 29], "lock_red_px": 0, "row_green_px": 0},
                {"text": "p Every Hunter Knows This", "x": 21, "y": 300, "width": 242, "height": 18, "row_bg_rgb": [15, 26, 31], "lock_red_px": 0, "row_green_px": 0},
            ],
        }
        # 2. Cropped sidebar with ESSENTIAL TASKS + split em-dash fragments + beige selected row + build watermark
        crop_split = {
            "file": "crop_jaeger.png",
            "ok": True,
            "width": 576,
            "height": 710,
            "lines": [
                {"text": "ESSENTIAL TASKS", "x": 54, "y": 35, "width": 157, "height": 14, "row_bg_rgb": [2, 3, 2], "lock_red_px": 0, "row_green_px": 0},
                {"text": "v @ The Tarkov Shooter", "x": 54, "y": 87, "width": 199, "height": 18, "row_bg_rgb": [32, 23, 10], "lock_red_px": 0, "row_green_px": 0},
                {"text": "- Part 3", "x": 258, "y": 93, "width": 68, "height": 15, "row_bg_rgb": [32, 23, 10], "lock_red_px": 0, "row_green_px": 0},
                {"text": "The Survivalist Path - Thrifty", "x": 87, "y": 231, "width": 246, "height": 18, "row_bg_rgb": [159, 157, 144], "lock_red_px": 0, "row_green_px": 0},
                {"text": "The Survivalist Path", "x": 87, "y": 438, "width": 169, "height": 18, "row_bg_rgb": [15, 26, 32], "lock_red_px": 0, "row_green_px": 0},
                {"text": "- Wounded Beast", "x": 262, "y": 438, "width": 147, "height": 18, "row_bg_rgb": [14, 25, 31], "lock_red_px": 0, "row_green_px": 0},
                {"text": "The Survivalist Path", "x": 87, "y": 576, "width": 169, "height": 18, "row_bg_rgb": [37, 12, 12], "lock_red_px": 15, "row_green_px": 0},
                {"text": "- Cold Blooded", "x": 262, "y": 576, "width": 121, "height": 18, "row_bg_rgb": [37, 12, 12], "lock_red_px": 15, "row_green_px": 0},
                {"text": "1.3.5_1 ag322", "x": 12, "y": 695, "width": 101, "height": 12, "row_bg_rgb": [43, 36, 25], "lock_red_px": 0, "row_green_px": 0},
            ],
        }
        # 3. Non-EFT narrow screenshot without EFT colored rows -> MUST still be rejected!
        non_eft_crop = {
            "file": "discord_chat.png",
            "ok": True,
            "width": 500,
            "height": 700,
            "lines": [
                {"text": "General voice channel", "x": 20, "y": 40, "width": 180, "height": 16, "row_bg_rgb": [49, 51, 56], "lock_red_px": 0, "row_green_px": 0},
                {"text": "Hey ready for raid?", "x": 20, "y": 120, "width": 150, "height": 16, "row_bg_rgb": [49, 51, 56], "lock_red_px": 0, "row_green_px": 0},
            ],
        }

        obs, files = extract_eft_structured_observations(
            {"images": [crop_no_header, crop_split, non_eft_crop]}
        )
        self.assertTrue(files[0]["accepted"])
        self.assertEqual(files[0]["screen_type"], "eft_traders_tasks")
        self.assertTrue(files[1]["accepted"])
        self.assertEqual(files[1]["screen_type"], "eft_traders_tasks")
        self.assertEqual(files[1]["skipped_selected"], ["The Survivalist Path - Thrifty"])
        self.assertFalse(files[2]["accepted"])
        self.assertEqual(files[2]["screen_type"], "non_eft_other")

        q_nos, q_drg, q_eh, q_ts3, q_thr, q_wb, q_cb = [f"{i}" * 24 for i in range(1, 8)]
        mini_cat = {
            q_nos: {"id": q_nos, "name": "Nostalgia", "trader": {"name": "Jaeger"}, "map": {"name": "Shoreline"}, "taskRequirements": []},
            q_drg: {"id": q_drg, "name": "Dragnet", "trader": {"name": "Jaeger"}, "map": {"name": "Factory"}, "taskRequirements": []},
            q_eh: {"id": q_eh, "name": "Every Hunter Knows This", "trader": {"name": "Jaeger"}, "map": {"name": "Woods"}, "taskRequirements": []},
            q_ts3: {"id": q_ts3, "name": "The Tarkov Shooter - Part 3", "trader": {"name": "Jaeger"}, "map": {"name": "Any"}, "taskRequirements": []},
            q_thr: {"id": q_thr, "name": "The Survivalist Path - Thrifty", "trader": {"name": "Jaeger"}, "map": {"name": "Woods"}, "taskRequirements": []},
            q_wb: {"id": q_wb, "name": "The Survivalist Path - Wounded Beast", "trader": {"name": "Jaeger"}, "map": {"name": "Any"}, "taskRequirements": [{"task_id": q_thr, "status": ["complete"]}]},
            q_cb: {"id": q_cb, "name": "The Survivalist Path - Cold Blooded", "trader": {"name": "Jaeger"}, "map": {"name": "Any"}, "taskRequirements": []},
        }
        rep = match_ocr_lines_to_catalog(obs, mini_cat)
        self.assertEqual(
            {q["name"] for q in rep["detected_active"]},
            {"Nostalgia", "The Tarkov Shooter - Part 3"},
        )
        self.assertEqual(
            {q["name"] for q in rep["detected_completed"]},
            {"Dragnet", "Every Hunter Knows This", "The Survivalist Path - Wounded Beast"},
        )
        self.assertEqual(
            {q["name"] for q in rep["detected_locked"]},
            {"The Survivalist Path - Cold Blooded"},
        )
        # Selected beige Thrifty MUST NOT be marked Aceptada — instead inferred Completed via Wounded Beast!
        self.assertEqual(
            [q["name"] for q in rep["inferred_completed"]],
            ["The Survivalist Path - Thrifty"],
        )

        # Diff rules: stale active screenshot MUST NOT downgrade an already-Completed quest,
        # and inferred_completed catches missing (Sin registro) prerequisites cleanly!
        diffs_crop = compare_ocr_with_current_progress(
            rep,
            [
                {"quest_id": q_nos, "status": "Completada"},  # already done -> must NOT downgrade to Aceptada!
                {"quest_id": q_drg, "status": "Completada"},
                {"quest_id": q_eh, "status": "Completada"},
                {"quest_id": q_wb, "status": "Completada"},
                {"quest_id": q_ts3, "status": "Activa"},
            ],
        )
        diff_names = {d["name"]: d for d in diffs_crop}
        self.assertNotIn("Nostalgia", diff_names)
        self.assertIn("The Survivalist Path - Thrifty", diff_names)
        self.assertEqual(diff_names["The Survivalist Path - Thrifty"]["target_status"], "Completada")
        self.assertEqual(diff_names["The Survivalist Path - Thrifty"]["kind"], "missing_in_tarkoide")

        # 4. Native Windows IFileOpenDialog COM setup + filter spec formatting
        self.assertEqual(
            _format_filter_specs([("Capturas (*.png, *.jpg)", "*.png *.jpg *.jpeg")]),
            [("Capturas (*.png, *.jpg)", "*.png;*.jpg;*.jpeg")],
        )
        if sys.platform == "win32":
            self.assertEqual(
                _run_win32_ifile_dialog(
                    "Test File",
                    Path.home(),
                    pick_folder=False,
                    filetypes=[("PNG", "*.png *.jpg")],
                    dry_run_setup_only=True,
                ),
                "__SETUP_OK__",
            )
            self.assertEqual(
                _run_win32_ifile_dialog(
                    "Test Folder",
                    Path.home(),
                    pick_folder=True,
                    dry_run_setup_only=True,
                ),
                "__SETUP_OK__",
            )

        # 5. Google OAuth invalid_grant auto-clears expired token & raises friendly Spanish error
        with tempfile.TemporaryDirectory() as td:
            adir = Path(td)
            save_tokens(
                {
                    "access_token": "expired_tok",
                    "refresh_token": "dead_refresh",
                    "expires_at": 1,
                },
                app_dir=adir,
            )
            with patch(
                "tarkoide_ai.google_cloud._token_post",
                side_effect=GoogleAuthError(
                    'Error OAuth token (400): {"error": "invalid_grant", "error_description": "Token has been expired or revoked."}'
                ),
            ):
                with self.assertRaises(GoogleAuthError) as ctx:
                    get_valid_access_token(
                        client_id="12345.apps.googleusercontent.com",
                        client_secret="sec",
                        app_dir=adir,
                    )
            self.assertIn("vencio o fue revocada", str(ctx.exception))
            self.assertIsNone(load_saved_tokens(app_dir=adir))

    def test_v1_desktop_basics_route_objectives_open_url_guard_port_fallback_and_ui(
        self,
    ) -> None:
        import os
        import socket
        from unittest.mock import patch

        # 1. quest_unlock_route() includes formatted objectives of the target quest itself
        q_target = "a" * 24
        rich = {
            q_target: {
                "id": q_target,
                "name": "Special Comms",
                "trader": {"name": "Prapor"},
                "traderLevel": 2,
                "map": {"name": "Woods"},
                "wikiLink": "https://escapefromtarkov.fandom.com/wiki/Special_Comms",
                "taskRequirements": [],
                "objectives": [
                    {
                        "type": "plantItem",
                        "description": "Stash a Military cable on Woods",
                        "optional": False,
                        "count": 1,
                        "foundInRaid": False,
                        "maps": [{"name": "Woods"}],
                        "items": [{"name": "Military cable"}],
                        "requiredKeys": [[{"name": "ZB-014 key"}]],
                    },
                    {
                        "type": "useItem",
                        "description": "Launch a yellow signal flare on Lighthouse",
                        "optional": True,
                        "count": 1,
                        "maps": [{"name": "Lighthouse"}],
                        "items": [],
                    },
                ],
            }
        }
        c = TarkoideConsolidator(self.snapshot, rich_catalog=rich)
        rt = c.quest_unlock_route(q_target, mode="PvpSeason")
        self.assertEqual(len(rt["objectives"]), 2)
        self.assertEqual(rt["objectives"][0]["plant_items"], ["Military cable"])
        self.assertEqual(rt["objectives"][0]["keys"], ["ZB-014 key"])
        self.assertEqual(rt["objectives"][0]["maps"], ["Woods"])
        self.assertTrue(rt["objectives"][1]["optional"])
        self.assertIn("Yellow", rt["objectives"][1]["flare"])

        # 2. Port fallback when preferred port is already occupied + rotating log setup
        with tempfile.TemporaryDirectory() as td:
            adir = Path(td) / "app"
            cdir = Path(td) / "cache"
            adir.mkdir()
            cdir.mkdir()
            (cdir / "tarkovdev_tasks_regular.json").write_text(
                json.dumps({"schemaVersion": CATALOG_SCHEMA_VERSION, "fetchedAt": "2026-12-25T10:00:00Z", "tasks": {q_target: rich[q_target]}}),
                encoding="utf-8",
            )
            cat_st = get_catalog_cache_status(cache_dir=cdir)
            self.assertEqual(cat_st["modes"]["regular"]["count"], 1)
            self.assertEqual(cat_st["latest_fetched_at"], "2026-12-25T10:00:00Z")

            log_p = setup_diagnostic_logging(app_dir=adir)
            self.assertEqual(log_p, adir / "tarkoide.log")

            blocker = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
            blocker.bind(("127.0.0.1", 0))
            blocker.listen(1)
            busy_port = blocker.getsockname()[1]
            try:
                srv_fb, actual_port = _bind_http_server_with_fallback(
                    preferred_port=busy_port,
                    sync_dir=None,
                    logs_dir=None,
                    on_window_closed=None,
                    on_window_active=None,
                )
                try:
                    self.assertNotEqual(actual_port, busy_port)
                    self.assertTrue(actual_port > 0)
                finally:
                    srv_fb.server_close()
            finally:
                blocker.close()

            # 3. HTTP endpoints: /api/live-state, /api/catalog/status, /api/app/log,
            #    POST /api/config (minimize_to_tray), POST /api/app/open-url (security guard!) & UI assertions
            prev_env = os.environ.get("TARKOIDE_APP_DATA")
            os.environ["TARKOIDE_APP_DATA"] = str(adir)
            server = create_http_server(host="127.0.0.1", port=0, cache_dir=cdir)
            port = server.server_address[1]
            threading.Thread(target=server.serve_forever, daemon=True).start()
            try:
                base = f"http://127.0.0.1:{port}"
                html = urllib.request.urlopen(base + "/", timeout=5).read().decode("utf-8")
                self.assertIn(".btnShowRoute", html)
                self.assertNotIn(".btn-route", html)
                for marker in (
                    'id="prioTraderSelect"',
                    'id="btnGoogleLogout"',
                    'id="btnPickLogsDir"',
                    'id="chkMinimizeToTray"',
                    'id="btnRefreshCatalog"',
                    'id="btnOpenDataDir"',
                    'id="btnOpenLog"',
                    "openExternalUrl",
                    "pollLiveState",
                ):
                    self.assertIn(marker, html)

                ls = json.loads(urllib.request.urlopen(base + "/api/live-state", timeout=5).read().decode("utf-8"))
                self.assertIn("snapshot_sha256", ls)
                cs = json.loads(urllib.request.urlopen(base + "/api/catalog/status", timeout=5).read().decode("utf-8"))
                self.assertEqual(cs["modes"]["regular"]["count"], 1)
                lg = json.loads(urllib.request.urlopen(base + "/api/app/log", timeout=5).read().decode("utf-8"))
                self.assertIn("lines", lg)

                # Persist minimize_to_tray via POST /api/config
                req_cfg = urllib.request.Request(
                    base + "/api/config",
                    data=json.dumps({"minimize_to_tray": True}).encode("utf-8"),
                    headers={"Content-Type": "application/json"},
                    method="POST",
                )
                cfg_out = json.loads(urllib.request.urlopen(req_cfg, timeout=5).read().decode("utf-8"))
                self.assertTrue(cfg_out["minimize_to_tray"])

                # /api/app/open-url rejects file:// and javascript: with HTTP 400
                for bad_url in ("file:///C:/Windows/win.ini", "javascript:alert(1)", "not-a-url"):
                    req_bad = urllib.request.Request(
                        base + "/api/app/open-url",
                        data=json.dumps({"url": bad_url}).encode("utf-8"),
                        headers={"Content-Type": "application/json"},
                        method="POST",
                    )
                    with self.assertRaises(urllib.error.HTTPError) as herr:
                        urllib.request.urlopen(req_bad, timeout=5)
                    self.assertEqual(herr.exception.code, 400)
                    herr.exception.close()

                # Valid https:// opens via default browser handler (mocked!)
                target_hook = "os.startfile" if os.name == "nt" else "webbrowser.open"
                with patch(target_hook) as m_open:
                    req_ok = urllib.request.Request(
                        base + "/api/app/open-url",
                        data=json.dumps({"url": "https://escapefromtarkov.fandom.com/wiki/Debut"}).encode("utf-8"),
                        headers={"Content-Type": "application/json"},
                        method="POST",
                    )
                    ok_res = json.loads(urllib.request.urlopen(req_ok, timeout=5).read().decode("utf-8"))
                    self.assertTrue(ok_res["opened"])
                    m_open.assert_called_once_with("https://escapefromtarkov.fandom.com/wiki/Debut")
            finally:
                import logging

                dlog = logging.getLogger("tarkoide.desktop")
                for h in list(dlog.handlers):
                    h.close()
                    dlog.removeHandler(h)
                server.shutdown()
                server.server_close()
                if prev_env is None:
                    os.environ.pop("TARKOIDE_APP_DATA", None)
                else:
                    os.environ["TARKOIDE_APP_DATA"] = prev_env


    def test_wipe_prestige_cycles_strict_mode_isolation_ocr_post_wipe_and_single_instance(
        self,
    ) -> None:
        import os

        with tempfile.TemporaryDirectory() as td:
            adir = Path(td) / "wipe_app"
            cdir = Path(td) / "wipe_cache"
            adir.mkdir()
            cdir.mkdir()

            q_reg = "1" * 24
            q_szn = "2" * 24
            (cdir / "tarkovdev_tasks_regular.json").write_text(
                json.dumps({"schemaVersion": CATALOG_SCHEMA_VERSION, "tasks": {q_reg: {"id": q_reg, "name": "Debut", "trader": {"name": "Prapor"}}}}),
                encoding="utf-8",
            )
            (cdir / "tarkovdev_tasks_pvp-season.json").write_text(
                json.dumps({"schemaVersion": CATALOG_SCHEMA_VERSION, "tasks": {q_szn: {"id": q_szn, "name": "Shortage", "trader": {"name": "Therapist"}}}}),
                encoding="utf-8",
            )

            # Seed 1 completed quest in Regular and 1 completed quest in PvpSeason (timestamped in the past)
            apply_ocr_reconciliation_to_local_db(
                mode="Regular",
                updates=[{"quest_id": q_reg, "target_status": "Completada"}],
                app_dir=adir,
                timestamp_local="2026-12-01 10:00:00.000",
            )
            apply_ocr_reconciliation_to_local_db(
                mode="PvpSeason",
                updates=[{"quest_id": q_szn, "target_status": "Completada"}],
                app_dir=adir,
                timestamp_local="2026-12-01 10:00:00.000",
            )
            save_config(
                TarkoideConfig(account_name="ThomasOscurov", account_level=30, account_prestige=0),
                app_dir=adir,
            )

            # Single-instance runtime state file round-trip
            _write_runtime_instance(port=8749, url="http://127.0.0.1:8749", app_dir=adir)
            inst = _read_runtime_instance(app_dir=adir)
            self.assertEqual(inst["port"], 8749)
            _clear_runtime_instance(app_dir=adir)
            self.assertIsNone(_read_runtime_instance(app_dir=adir))

            prev_env = os.environ.get("TARKOIDE_APP_DATA")
            os.environ["TARKOIDE_APP_DATA"] = str(adir)
            server = create_http_server(host="127.0.0.1", port=0, cache_dir=cdir)
            port = server.server_address[1]
            threading.Thread(target=server.serve_forever, daemon=True).start()
            try:
                base = f"http://127.0.0.1:{port}"

                def _get(p: str) -> dict:
                    with urllib.request.urlopen(base + p, timeout=5) as r:
                        return json.loads(r.read().decode("utf-8"))

                def _post(p: str, payload: dict) -> dict:
                    req = urllib.request.Request(
                        base + p,
                        data=json.dumps(payload).encode("utf-8"),
                        headers={"Content-Type": "application/json"},
                        method="POST",
                    )
                    with urllib.request.urlopen(req, timeout=5) as r:
                        return json.loads(r.read().decode("utf-8"))

                # UI includes OCR mode guard & Wipe/Prestige buttons
                html = urllib.request.urlopen(base + "/", timeout=5).read().decode("utf-8")
                for marker in (
                    'id="ocrModeSelect"',
                    'id="btnResetWipeSeasonal"',
                    'id="btnResetPrestigeRegular"',
                    'id="btnUndoPvpSeason"',
                    'id="btnUndoRegular"',
                    "_lastOcrMode",
                ):
                    self.assertIn(marker, html)

                # 1. Wipe Seasonal (PvpSeason ONLY!)
                w_res = _post(
                    "/api/cycles/reset",
                    {"mode": "PvpSeason", "reason": "wipe", "cutoff": "2026-12-20 00:00:00.000"},
                )
                self.assertTrue(w_res["ok"])
                self.assertTrue(Path(w_res["backup_path"]).is_file())

                cyc1 = _get("/api/cycles/status")
                # PvpSeason cleanly reset (0 completed, 1 archived); Regular 100% UNTOUCHED (1 completed, 0 archived)!
                self.assertEqual(cyc1["modes"]["PvpSeason"]["completed_quests"], 0)
                self.assertEqual(cyc1["modes"]["PvpSeason"]["archived_events"], 1)
                self.assertEqual(cyc1["modes"]["Regular"]["completed_quests"], 1)
                self.assertEqual(cyc1["modes"]["Regular"]["archived_events"], 0)

                # 2. Re-applying the SAME quest (q_szn) in PvpSeason AFTER wipe MUST succeed (no EventoID collision!)
                post_wipe_ocr = _post(
                    "/api/actions/ocr-apply",
                    {"mode": "PvpSeason", "updates": [{"quest_id": q_szn, "target_status": "Completada"}]},
                )
                self.assertEqual(post_wipe_ocr["applied_count"], 1)
                cyc2 = _get("/api/cycles/status")
                self.assertEqual(cyc2["modes"]["PvpSeason"]["completed_quests"], 1)

                # 3. Prestige Permanente (Regular ONLY!) bumps prestige 0->1, level->1, keeps PvpSeason untouched!
                p_res = _post(
                    "/api/cycles/reset",
                    {
                        "mode": "Regular",
                        "reason": "prestige",
                        "cutoff": "2026-12-25 00:00:00.000",
                        "increment_prestige": True,
                        "reset_level": True,
                    },
                )
                self.assertEqual(p_res["account_prestige"], 1)
                self.assertEqual(p_res["account_level"], 1)
                cyc3 = _get("/api/cycles/status")
                self.assertEqual(cyc3["modes"]["Regular"]["completed_quests"], 0)
                self.assertEqual(cyc3["modes"]["Regular"]["archived_events"], 1)
                self.assertEqual(cyc3["modes"]["PvpSeason"]["completed_quests"], 1)

                # 4. Undo Regular prestige reset restores 100% of Regular quests immediately!
                u_res = _post("/api/cycles/undo", {"mode": "Regular"})
                self.assertTrue(u_res["ok"])
                cyc4 = _get("/api/cycles/status")
                self.assertEqual(cyc4["modes"]["Regular"]["completed_quests"], 1)
                self.assertEqual(cyc4["modes"]["Regular"]["archived_events"], 0)

                # 5. Export backup preserves ModeResetAt & T2_Perfil sheet round-trips mode_reset_at!
                bak = _get("/api/backup/export")
                self.assertEqual(bak["ModeResetAt"].get("PvpSeason"), "2026-12-20 00:00:00.000")

                perfil_rows: list = []

                def fake_sheet_api(url: str, access_token: str = "", method: str = "GET", body=None):
                    u = urllib.parse.unquote(url)
                    if "fields=sheets.properties.title" in u:
                        return {"sheets": [{"properties": {"title": "T2_Perfil"}}]}
                    if "T2_Perfil!A1:C" in u and method == "PUT":
                        perfil_rows.clear()
                        perfil_rows.extend((body or {}).get("values") or [])
                        return {"updatedRows": len(perfil_rows)}
                    if "T2_Perfil!A2:C20" in u and method == "GET":
                        return {"values": perfil_rows[1:] if len(perfil_rows) > 1 else []}
                    return {}

                write_account_profile_to_sheet(
                    access_token="tok",
                    spreadsheet_id="sid",
                    name="ThomasOscurov",
                    level=1,
                    prestige=1,
                    faction="USEC",
                    api_fn=fake_sheet_api,
                    mode_reset_at={"PvpSeason": "2026-12-20 00:00:00.000"},
                )
                rprof = read_account_profile_from_sheet(
                    access_token="tok", spreadsheet_id="sid", api_fn=fake_sheet_api
                )
                self.assertEqual(
                    rprof.get("mode_reset_at"),
                    {"PvpSeason": "2026-12-20 00:00:00.000"},
                )
            finally:
                server.shutdown()
                server.server_close()
                if prev_env is None:
                    os.environ.pop("TARKOIDE_APP_DATA", None)
                else:
                    os.environ["TARKOIDE_APP_DATA"] = prev_env


    def test_short_crop_ocr_preraid_log_anchor_and_config_tab(self) -> None:
        import os

        # 1. Short cropped EFT sidebar (569x212) must NOT be misclassified as full-screen landscape!
        short_crop = {
            "file": "short_burning_rubber.png",
            "ok": True,
            "width": 569,
            "height": 212,
            "text": "p Burning Rubber\nESSENTIAL TASKS\nA Familiar Face...",
            "lines": [
                {"text": "p Burning Rubber", "x": 21, "y": 27, "w": 164, "h": 22, "row_bg_rgb": [33, 24, 11], "lock_red_px": 0},
                {"text": "ESSENTIAL TASKS", "x": 54, "y": 99, "w": 157, "h": 19, "row_bg_rgb": [1, 2, 2], "lock_red_px": 0},
                {"text": "A Familiar Face...", "x": 88, "y": 157, "w": 136, "h": 21, "row_bg_rgb": [38, 12, 12], "lock_red_px": 16},
            ],
        }
        scr_type, _ = classify_screenshot_screen(short_crop)
        self.assertEqual(scr_type, "eft_traders_tasks")
        obs, scanned_files = extract_eft_structured_observations({"images": [short_crop]})
        self.assertEqual(len(scanned_files), 1)
        self.assertTrue(scanned_files[0]["accepted"])
        self.assertEqual(scanned_files[0]["skipped_selected"], [])
        obs_by_text = {txt: st for (_f, txt, st) in obs}
        self.assertEqual(obs_by_text.get("Burning Rubber"), "Aceptada")
        self.assertEqual(obs_by_text.get("A Familiar Face..."), "Bloqueada")

        # 2. Pre-raid trader quests accepted AFTER Session mode but BEFORE first raid ProfileId MUST be captured!
        with tempfile.TemporaryDirectory() as tmp:
            troot = Path(tmp)
            logs_root = troot / "Logs"
            sess_dir = logs_root / "log_2026.12.26_12-44-32_1.4.0.0.49581"
            sess_dir.mkdir(parents=True)
            app_log = (
                "2026-12-26 12:45:09.100 -03:00|1.4.0.0.49581|Info|application|Session mode: PvpSeason|\n"
                "2026-12-26 13:03:00.500 -03:00|1.4.0.0.49581|Info|application|ProfileId:6a7c80660000000000000001 AccountId:14578537|\n"
            )
            push_log = (
                '2026-12-26 12:50:15.250 -03:00|1.4.0.0.49581|Info|push-notifications|Got notification | {"type":"ChatMessageReceived","message":{"type":10,"templateId":"657315e270bb0b8dba00cc48 startedMessageText"}}\n'
            )
            (sess_dir / "2026.12.26_12-44-32_1.4.0.0.49581 application_000.log").write_text(
                app_log, encoding="utf-8"
            )
            (sess_dir / "2026.12.26_12-44-32_1.4.0.0.49581 push-notifications_000.log").write_text(
                push_log, encoding="utf-8"
            )
            scan = scan_eft_logs(logs_root)
            self.assertEqual(scan.sessions_ok, 1)
            self.assertEqual(len(scan.events), 1)
            self.assertEqual(scan.events[0].modo, "PvpSeason")
            self.assertEqual(scan.events[0].mision_id, "657315e270bb0b8dba00cc48")
            self.assertEqual(scan.events[0].evento, "Aceptada")

            # 3. Dedicated Configuración tab & new settings persistence via POST /api/config
            adir = troot / "appdata"
            cdir = troot / "cache"
            adir.mkdir()
            cdir.mkdir()
            prev_env = os.environ.get("TARKOIDE_APP_DATA")
            os.environ["TARKOIDE_APP_DATA"] = str(adir)
            server = create_http_server(host="127.0.0.1", port=0, cache_dir=cdir)
            port = server.server_address[1]
            threading.Thread(target=server.serve_forever, daemon=True).start()
            try:
                base = f"http://127.0.0.1:{port}"
                html = urllib.request.urlopen(base + "/", timeout=5).read().decode("utf-8")
                for marker in (
                    'data-tab="config"',
                    'id="tab-config"',
                    'id="cfgDefaultMode"',
                    'id="chkAutoPublishSync"',
                    'id="cfgWatchInterval"',
                    'id="cfgOcrLang"',
                    'id="cutoffPvpSeason"',
                    'id="cutoffRegular"',
                    'id="btnCheckUpdatesNow"',
                ):
                    self.assertIn(marker, html)

                req = urllib.request.Request(
                    base + "/api/config",
                    data=json.dumps(
                        {
                            "default_mode": "PvpSeason",
                            "watch_interval_seconds": 60,
                            "ocr_language": "es",
                            "auto_publish_sync": False,
                        }
                    ).encode("utf-8"),
                    headers={"Content-Type": "application/json"},
                    method="POST",
                )
                with urllib.request.urlopen(req, timeout=5) as r:
                    saved = json.loads(r.read().decode("utf-8"))
                self.assertEqual(saved["default_mode"], "PvpSeason")
                self.assertEqual(saved["watch_interval_seconds"], 60)
                self.assertEqual(saved["ocr_language"], "es")
                self.assertFalse(saved["auto_publish_sync"])
                reloaded = load_config(app_dir=adir)
                self.assertEqual(reloaded.watch_interval_seconds, 60)
                self.assertEqual(reloaded.ocr_language, "es")
            finally:
                server.shutdown()
                server.server_close()
                if prev_env is None:
                    os.environ.pop("TARKOIDE_APP_DATA", None)
                else:
                    os.environ["TARKOIDE_APP_DATA"] = prev_env


    def test_per_mode_tracker_profiles_startup_mode_unfiltered_goals_and_inraid_traders(self) -> None:
        import os
        from tarkoide_ai.config import (
            get_mode_account_profile,
            get_mode_tt_auto_push,
            set_mode_account_profile,
            set_mode_tt_auto_push,
        )
        from tarkoide_ai.tarkov_tracker import load_all_tracker_tokens

        with tempfile.TemporaryDirectory() as tmp:
            adir = Path(tmp) / "appdata"
            cdir = Path(tmp) / "cache"
            adir.mkdir()
            cdir.mkdir()

            # 1. Per-mode TarkovTracker tokens (including transparent v1 migration)
            (adir / "tarkovtracker_token.json").write_text(
                json.dumps({"token": "PVP_reg_legacy", "host": "tarkovtracker.org", "permissions": ["GP", "WP"], "game_mode": "pvp"}),
                encoding="utf-8",
            )
            all_t1 = load_all_tracker_tokens(app_dir=adir)
            self.assertEqual(all_t1["Regular"]["token"], "PVP_reg_legacy")
            self.assertIsNone(all_t1["PvpSeason"])

            # Saving PvpSeason token keeps Regular token 100% intact!
            save_tracker_token(
                "PVP_szn_token",
                host="tarkovtracker.org",
                permissions=["GP", "WP"],
                game_mode="pvp",
                mode="PvpSeason",
                note="SeasonalCuenta",
                app_dir=adir,
            )
            self.assertEqual(load_tracker_token(app_dir=adir, mode="Regular")["token"], "PVP_reg_legacy")
            szn_tok = load_tracker_token(app_dir=adir, mode="PvpSeason")
            self.assertEqual(szn_tok["token"], "PVP_szn_token")
            self.assertEqual(szn_tok["note"], "SeasonalCuenta")

            # Disconnecting PvpSeason leaves Regular untouched!
            clear_tracker_token(app_dir=adir, mode="PvpSeason")
            self.assertIsNone(load_tracker_token(app_dir=adir, mode="PvpSeason"))
            self.assertEqual(load_tracker_token(app_dir=adir, mode="Regular")["token"], "PVP_reg_legacy")

            # 2. In-raid traders (BTR Driver / Lightkeeper) active quests surfaced opt-in from TarkovTracker
            btr_qid = "673f2cd5d3346c2167020484"
            lk_qid = "63966faeea19ac7ed845db2c"
            prap_qid = "5936d90786f7742b1420ba5b"
            mini_cat = {
                btr_qid: {"id": btr_qid, "name": "Shipping Delay - Part 2", "trader": {"name": "BTR Driver"}},
                lk_qid: {"id": lk_qid, "name": "Information Source", "trader": {"name": "Lightkeeper"}},
                prap_qid: {"id": prap_qid, "name": "Debut", "trader": {"name": "Prapor"}},
            }
            tt_diffs = compare_tracker_with_current_progress(
                {"completed_task_ids": [], "active_task_ids": [btr_qid, lk_qid, prap_qid]},
                current_quests=[],
                catalog=mini_cat,
            )
            # Only BTR Driver & Lightkeeper surfaced from active_task_ids (NOT regular menu trader Prapor!)
            self.assertEqual({d["quest_id"] for d in tt_diffs}, {btr_qid, lk_qid})
            self.assertTrue(all(d["target_status"] == "Aceptada" and d["default_checked"] is False for d in tt_diffs))

            # 3. Per-mode PMC profiles & auto-push flags completely isolated
            cfg = TarkoideConfig(default_mode="PvpSeason")
            set_mode_account_profile(cfg, "Regular", name="PermPMC", level=31, prestige=1, faction="USEC")
            set_mode_account_profile(cfg, "PvpSeason", name="SeasonPMC", level=18, faction="BEAR")
            set_mode_tt_auto_push(cfg, "Regular", True)
            set_mode_tt_auto_push(cfg, "PvpSeason", False)
            save_config(cfg, app_dir=adir)
            reloaded = load_config(app_dir=adir)
            self.assertEqual(get_mode_account_profile(reloaded, "Regular")["name"], "PermPMC")
            self.assertEqual(get_mode_account_profile(reloaded, "Regular")["level"], 31)
            self.assertEqual(get_mode_account_profile(reloaded, "PvpSeason")["name"], "SeasonPMC")
            self.assertEqual(get_mode_account_profile(reloaded, "PvpSeason")["level"], 18)
            self.assertEqual(get_mode_account_profile(reloaded, "PvpSeason")["faction"], "BEAR")
            self.assertTrue(get_mode_tt_auto_push(reloaded, "Regular"))
            self.assertFalse(get_mode_tt_auto_push(reloaded, "PvpSeason"))

            # T2_Perfil Google Sheet round-trip preserves BOTH Regular & PvpSeason profiles!
            perfil_rows: list = []

            def fake_sheet_api(url: str, access_token: str = "", method: str = "GET", body=None):
                u = urllib.parse.unquote(url)
                if "fields=sheets.properties.title" in u:
                    return {"sheets": [{"properties": {"title": "T2_Perfil"}}]}
                if "T2_Perfil!A1:C" in u and method == "PUT":
                    perfil_rows.clear()
                    perfil_rows.extend((body or {}).get("values") or [])
                    return {"updatedRows": len(perfil_rows)}
                if "T2_Perfil!A2:C20" in u and method == "GET":
                    return {"values": perfil_rows[1:] if len(perfil_rows) > 1 else []}
                return {}

            write_account_profile_to_sheet(
                access_token="tok",
                spreadsheet_id="sid",
                name="PermPMC",
                level=31,
                prestige=1,
                faction="USEC",
                api_fn=fake_sheet_api,
                mode_profiles={
                    "Regular": get_mode_account_profile(reloaded, "Regular"),
                    "PvpSeason": get_mode_account_profile(reloaded, "PvpSeason"),
                },
            )
            rprof = read_account_profile_from_sheet(access_token="tok", spreadsheet_id="sid", api_fn=fake_sheet_api)
            self.assertEqual(rprof["profiles"]["Regular"]["name"], "PermPMC")
            self.assertEqual(rprof["profiles"]["PvpSeason"]["name"], "SeasonPMC")
            self.assertEqual(rprof["profiles"]["PvpSeason"]["level"], 18)
            self.assertEqual(rprof["profiles"]["PvpSeason"]["faction"], "BEAR")

            # 4. Unfiltered prioritize_quests (goal="all") surfaces future goal unlocks directly!
            q_start = "a1" * 12
            q_end = "b2" * 12
            rich_chain = {
                q_start: {
                    "id": q_start,
                    "name": "Starter Quest",
                    "trader": {"name": "Peacekeeper"},
                    "traderLevel": 1,
                    "map": {"name": "Customs"},
                    "kappaRequired": False,
                    "taskRequirements": [],
                    "offerUnlocks": [],
                    "craftUnlocks": [],
                    "rewardItems": [],
                },
                q_end: {
                    "id": q_end,
                    "name": "Ammo Unlock Quest",
                    "trader": {"name": "Peacekeeper"},
                    "traderLevel": 3,
                    "map": {"name": "Shoreline"},
                    "kappaRequired": True,
                    "taskRequirements": [{"task_id": q_start}],
                    "offerUnlocks": [{"name": "5.56x45mm M855A1", "trader": "Peacekeeper", "level": 4}],
                    "craftUnlocks": [],
                    "rewardItems": [{"name": "T H I C C item case", "count": 1}],
                },
            }
            apply_ocr_reconciliation_to_local_db(
                mode="PvpSeason",
                updates=[{"quest_id": q_start, "target_status": "Aceptada"}],
                app_dir=adir,
            )
            snap_chain = load_local_db_snapshot(adir)
            c_chain = TarkoideConsolidator(
                snap_chain, rich_catalogs_by_mode={"pvp-season": rich_chain}
            )
            unfiltered = c_chain.prioritize_quests(mode="PvpSeason", scope="active", goal="all")
            top_q = unfiltered["prioritized"][0]
            self.assertEqual(top_q["quest_id"], q_start)
            badges_txt = [b["badge"] for b in top_q["goal_badges"]]
            self.assertTrue(any("THICC Item Case (+1)" in b for b in badges_txt), badges_txt)
            self.assertTrue(any("M855A1" in b and "(+1)" in b for b in badges_txt), badges_txt)

            # 5. Server-rendered zero-flash startup mode & PMC slot + per-mode HTTP API endpoints
            prev_env = os.environ.get("TARKOIDE_APP_DATA")
            os.environ["TARKOIDE_APP_DATA"] = str(adir)
            server = create_http_server(host="127.0.0.1", port=0, cache_dir=cdir)
            port = server.server_address[1]
            threading.Thread(target=server.serve_forever, daemon=True).start()
            try:
                base = f"http://127.0.0.1:{port}"
                html = urllib.request.urlopen(base + "/", timeout=5).read().decode("utf-8")
                # Frame-0 HTML starts straight in PvpSeason with SeasonPMC & SZN badge (zero flash!)
                self.assertIn("const INITIAL_DEFAULT_MODE = ('PvpSeason' === 'PvpSeason')", html)
                self.assertIn('<option value="PvpSeason" selected>PvpSeason (Seasonal)</option>', html)
                self.assertIn('<b id="accSlotName">SeasonPMC</b>', html)
                self.assertIn('<span class="account-prestige" id="accSlotPrestige">SZN</span>', html)
                self.assertIn('<span class="account-lvl" id="accSlotLevel">Nivel 18</span>', html)
                for marker in ('id="ttModeSelect"', 'id="accModeBadge"', 'id="inRaidTradersBar"', "openRouteIds", "routeCache"):
                    self.assertIn(marker, html)

                acc_reg = json.loads(urllib.request.urlopen(base + "/api/account?mode=Regular", timeout=5).read().decode("utf-8"))
                acc_szn = json.loads(urllib.request.urlopen(base + "/api/account?mode=PvpSeason", timeout=5).read().decode("utf-8"))
                self.assertEqual(acc_reg["name"], "PermPMC")
                self.assertEqual(acc_szn["name"], "SeasonPMC")
                self.assertEqual(acc_szn["faction"], "BEAR")

                tt_st = json.loads(urllib.request.urlopen(base + "/api/apps/tarkovtracker/status?mode=PvpSeason", timeout=5).read().decode("utf-8"))
                self.assertFalse(tt_st["modes"]["PvpSeason"]["connected"])
                self.assertTrue(tt_st["modes"]["Regular"]["connected"])
            finally:
                server.shutdown()
                server.server_close()
                if prev_env is None:
                    os.environ.pop("TARKOIDE_APP_DATA", None)
                else:
                    os.environ["TARKOIDE_APP_DATA"] = prev_env


if __name__ == "__main__":
    unittest.main()
