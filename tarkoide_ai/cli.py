"""Command-line interface for TARKOIDE AI-agnostic progress queries and exports."""

from __future__ import annotations

import argparse
import json
import sys
from dataclasses import asdict
from pathlib import Path
from typing import List, Optional

from .consolidator import TarkoideConsolidator
from .http_api import run_http_server
from .hydrator import hydrate_from_sync_folder
from .merger import run_merge_from_sync_folder
from .multi_pc import default_ai_exports_dir, run_multi_pc_cycle, watch_multi_pc
from .ocr_scanner import scan_screenshots_to_quests
from .store import fetch_tarkov_dev_catalog


def _build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="tarkoide_ai",
        description="TARKOIDE — Motor agnostico de progreso, planificacion de raids y exporte IA",
    )
    parser.add_argument(
        "--sync-dir",
        default=None,
        help="Ruta opcional a TarkoideSync (por defecto se detecta automaticamente en Google Drive).",
    )
    parser.add_argument(
        "--with-catalog",
        action="store_true",
        help="Permitir descargar/actualizar el catalogo publico de tarkov.dev si no esta en cache.",
    )

    sub = parser.add_subparsers(dest="command", required=True)

    sub.add_parser("summary", help="Mostrar resumen general consolidado.")

    p_pending = sub.add_parser("pending", help="Listar misiones activas o filtradas.")
    p_pending.add_argument("--mode", choices=["Regular", "PvpSeason"], default=None)
    p_pending.add_argument(
        "--status", choices=["Activa", "Completada", "Fallida"], default="Activa"
    )
    p_pending.add_argument("--map", dest="map_name", default=None)
    p_pending.add_argument("--trader", default=None)
    p_pending.add_argument("--kappa", action="store_true")
    p_pending.add_argument("--search", default=None)
    p_pending.add_argument("--limit", type=int, default=50)

    p_raid = sub.add_parser("raid-plan", help="Agrupar misiones activas por mapa.")
    p_raid.add_argument("--mode", choices=["Regular", "PvpSeason"], default="PvpSeason")
    p_raid.add_argument("--map", dest="map_name", default=None)

    p_items = sub.add_parser("items", help="Listar objetos a conservar (FIR / misiones).")
    p_items.add_argument("--mode", choices=["Regular", "PvpSeason"], default="PvpSeason")
    p_items.add_argument("--upcoming", action="store_true")
    p_items.add_argument("--fir-only", action="store_true")
    p_items.add_argument("--kappa", action="store_true")

    p_week = sub.add_parser("weekly", help="Resumen de progreso en los ultimos N dias.")
    p_week.add_argument("--days", type=int, default=7)
    p_week.add_argument("--mode", choices=["Regular", "PvpSeason"], default=None)

    p_quest = sub.add_parser("quest", help="Detalle e historial completo de una mision.")
    p_quest.add_argument("query", help="Nombre parcial o ID de la mision.")
    p_quest.add_argument("--mode", choices=["Regular", "PvpSeason"], default=None)

    p_prio = sub.add_parser("prioritize", help="Priorizar misiones activas por cadena de desbloqueos y Kappa.")
    p_prio.add_argument("--mode", choices=["Regular", "PvpSeason"], default="PvpSeason")
    p_prio.add_argument("--trader", default=None)
    p_prio.add_argument("--limit", type=int, default=15)

    p_md = sub.add_parser("export-md", help="Exportar resumen compacto en Markdown para cualquier IA.")
    p_md.add_argument("--mode", choices=["Regular", "PvpSeason"], default=None)
    p_md.add_argument("--out", default=None, help="Archivo destino opcional.")

    p_json = sub.add_parser("export-json", help="Exportar estado consolidado completo en JSON.")
    p_json.add_argument("--mode", choices=["Regular", "PvpSeason"], default="PvpSeason")
    p_json.add_argument("--out", default=None, help="Archivo destino opcional.")

    p_cat = sub.add_parser("refresh-catalog", help="Descargar/actualizar cache publico de json.tarkov.dev.")
    p_cat.add_argument("--game-mode", choices=["all", "regular", "pvp-season", "pve"], default="all")

    p_hyd = sub.add_parser(
        "hydrate",
        help="Reconstruir Core local + ciclos verificados en una PC nueva desde TarkoideSync (solo lectura en Drive).",
    )
    p_hyd.add_argument("--core-dir", required=True, help="Carpeta destino para evidencia-v1.json y ciclos-v1.json.")
    p_hyd.add_argument("--backups-dir", required=True, help="Carpeta destino para el respaldo base prewipe.")
    p_hyd.add_argument("--force", action="store_true", help="Permitir sobrescribir un Core existente sin marcador.")

    p_merge = sub.add_parser(
        "merge-logs",
        help="Fusionar eventos locales de esta PC con el snapshot de TarkoideSync (dry-run por defecto).",
    )
    p_merge.add_argument("--logs-dir", required=True, help="Ruta a la carpeta Logs de Escape from Tarkov.")
    p_merge.add_argument(
        "--out-dir",
        default=None,
        help="Carpeta opcional para guardar el snapshot fusionado (en ensayo o publicacion).",
    )
    p_merge.add_argument(
        "--publish",
        action="store_true",
        help="Escribir el snapshot fusionado verificado (en --out-dir o en TarkoideSync si se omite).",
    )

    p_ocr = sub.add_parser(
        "scan-tasks",
        help="Escanear capturas de la pantalla Tasks con Windows OCR local + inferencia de prerequisitos.",
    )
    p_ocr.add_argument("--image", action="append", default=[], help="Ruta a imagen PNG/JPG (se puede repetir).")
    p_ocr.add_argument("--folder", default=None, help="Carpeta con multiples capturas PNG/JPG.")
    p_ocr.add_argument("--game-mode", choices=["regular", "pvp-season", "pve"], default="regular")
    p_ocr.add_argument("--lang", default="en", help="Idioma OCR de Windows (ej. en, es).")
    p_ocr.add_argument("--out", default=None, help="Archivo JSON destino opcional.")

    p_mpc = sub.add_parser(
        "multi-pc",
        help="Ejecutar ciclo o watcher autonomo multi-PC (autodetecta EFT + TarkoideSync + exportes IA).",
    )
    p_mpc.add_argument("--logs-dir", default=None, help="Ruta opcional a Logs de EFT (si se omite, se autodetecta).")
    p_mpc.add_argument("--publish", action="store_true", help="Publicar snapshot validado si hay eventos nuevos.")
    p_mpc.add_argument("--hydrate", action="store_true", help="Actualizar Core local hidratado en LOCALAPPDATA\\TarkoideHydratedPreview.")
    p_mpc.add_argument("--export-ai", action="store_true", help="Generar exportes universales (MD, JSON, CSV) para cualquier IA.")
    p_mpc.add_argument("--export-dir", default=None, help="Carpeta destino opcional para exportes IA.")
    p_mpc.add_argument("--watch", action="store_true", help="Quedar vigilando en bucle continuo.")
    p_mpc.add_argument("--interval", type=int, default=60, help="Segundos entre lecturas en modo --watch.")

    p_srv = sub.add_parser(
        "serve-api",
        help="Iniciar Gateway Universal de IA en localhost (REST + OpenAPI 3.1 + MCP Streamable HTTP).",
    )
    p_srv.add_argument("--port", type=int, default=8742, help="Puerto local en 127.0.0.1 (default: 8742).")
    p_srv.add_argument("--logs-dir", default=None, help="Ruta opcional a Logs de EFT.")

    return parser


def main(argv: Optional[List[str]] = None) -> int:
    # Ensure UTF-8 output on Windows consoles
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8")

    parser = _build_parser()
    args = parser.parse_args(argv)

    if args.command == "multi-pc":
        import os

        hydrate_root = None
        if args.hydrate:
            local_app = os.environ.get("LOCALAPPDATA") or str(Path.home())
            hydrate_root = Path(local_app) / "TarkoideHydratedPreview"
        export_dir = (
            Path(args.export_dir)
            if args.export_dir
            else (default_ai_exports_dir() if args.export_ai else None)
        )
        if args.watch:
            watch_multi_pc(
                interval_seconds=args.interval,
                logs_dir=args.logs_dir,
                sync_dir=args.sync_dir,
                publish=args.publish,
                hydrate_root=hydrate_root,
                export_dir=export_dir,
            )
            return 0
        st = run_multi_pc_cycle(
            logs_dir=args.logs_dir,
            sync_dir=args.sync_dir,
            publish=args.publish,
            hydrate_root=hydrate_root,
            export_dir=export_dir,
        )
        print(json.dumps(asdict(st), ensure_ascii=False, indent=2))
        return 0

    if args.command == "serve-api":
        run_http_server(
            host="127.0.0.1",
            port=args.port,
            sync_dir=args.sync_dir,
            logs_dir=args.logs_dir,
        )
        return 0

    if args.command == "scan-tasks":
        if not args.image and not args.folder:
            parser.error("Debes pasar al menos --image o --folder.")
        report = scan_screenshots_to_quests(
            image_paths=[Path(p) for p in args.image] if args.image else None,
            folder=Path(args.folder) if args.folder else None,
            game_mode=args.game_mode,
            language=args.lang,
            allow_network_catalog=args.with_catalog,
        )
        txt = json.dumps(report, ensure_ascii=False, indent=2)
        if args.out:
            Path(args.out).write_text(txt, encoding="utf-8")
            print(f"Reporte OCR guardado en: {args.out}")
            return 0
        print(txt)
        return 0

    if args.command == "merge-logs":
        dry_run = not args.publish
        out_dir = Path(args.out_dir) if args.out_dir else None
        report, _ = run_merge_from_sync_folder(
            logs_root=Path(args.logs_dir),
            sync_dir=args.sync_dir,
            output_dir=out_dir,
            dry_run=dry_run,
        )
        # Enrich sample event names from existing catalog if available
        try:
            c_names = TarkoideConsolidator.from_sync_folder(
                sync_folder=args.sync_dir, allow_network_catalog=False
            )
            for ev in report.sample_new_events:
                qname, _ = c_names._resolve_name(ev["Modo"], ev["MisionID"])
                ev["QuestName"] = qname
        except Exception:  # noqa: BLE001
            pass
        print(json.dumps(asdict(report), ensure_ascii=False, indent=2))
        return 0

    if args.command == "hydrate":
        result = hydrate_from_sync_folder(
            core_dir=Path(args.core_dir),
            backups_dir=Path(args.backups_dir),
            sync_dir=args.sync_dir,
            force=args.force,
        )
        print(json.dumps(result, ensure_ascii=False, indent=2))
        return 0

    if args.command == "refresh-catalog":
        modes = ["regular", "pvp-season"] if args.game_mode == "all" else [args.game_mode]
        counts = {}
        for m in modes:
            tasks = fetch_tarkov_dev_catalog(game_mode=m, refresh=True)
            counts[m] = len(tasks)
        print(json.dumps({"tasks_cached": counts}, ensure_ascii=False, indent=2))
        return 0 if any(v > 0 for v in counts.values()) else 1

    c = TarkoideConsolidator.from_sync_folder(
        sync_folder=args.sync_dir,
        allow_network_catalog=args.with_catalog,
    )

    if args.command == "summary":
        output = json.dumps(c.get_summary(), ensure_ascii=False, indent=2)
    elif args.command == "pending":
        data = c.list_quests(
            mode=args.mode,
            status=args.status,
            map_name=args.map_name,
            trader=args.trader,
            kappa_only=args.kappa,
            search=args.search,
            limit=args.limit,
        )
        output = json.dumps(data, ensure_ascii=False, indent=2)
    elif args.command == "raid-plan":
        output = json.dumps(
            c.plan_raid(mode=args.mode, map_name=args.map_name),
            ensure_ascii=False,
            indent=2,
        )
    elif args.command == "items":
        output = json.dumps(
            c.items_to_keep(
                mode=args.mode,
                include_upcoming=args.upcoming,
                fir_only=args.fir_only,
                kappa_only=args.kappa,
            ),
            ensure_ascii=False,
            indent=2,
        )
    elif args.command == "weekly":
        output = json.dumps(
            c.recent_progress(days=args.days, mode=args.mode),
            ensure_ascii=False,
            indent=2,
        )
    elif args.command == "quest":
        output = json.dumps(
            c.quest_detail(query=args.query, mode=args.mode),
            ensure_ascii=False,
            indent=2,
        )
    elif args.command == "prioritize":
        output = json.dumps(
            c.prioritize_quests(mode=args.mode, trader=args.trader, limit=args.limit),
            ensure_ascii=False,
            indent=2,
        )
    elif args.command == "export-md":
        output = c.export_brief_markdown(mode=args.mode)
        if args.out:
            Path(args.out).write_text(output, encoding="utf-8")
            print(f"Exportado Markdown en: {args.out}")
            return 0
    elif args.command == "export-json":
        payload = {
            "summary": c.get_summary(),
            "raid_plan": c.plan_raid(mode=args.mode),
            "active_quests": c.list_quests(
                mode=args.mode, status="Activa", include_objectives=True, limit=500
            ),
            "items_to_keep": c.items_to_keep(mode=args.mode, include_upcoming=False),
            "recent_progress_7d": c.recent_progress(days=7, mode=args.mode),
        }
        output = json.dumps(payload, ensure_ascii=False, indent=2)
        if args.out:
            Path(args.out).write_text(output, encoding="utf-8")
            print(f"Exportado JSON en: {args.out}")
            return 0
    else:
        parser.error(f"Comando no soportado: {args.command}")
        return 2

    print(output)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
