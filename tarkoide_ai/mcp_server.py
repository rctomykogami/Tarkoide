"""Standard Model Context Protocol (MCP) server for TARKOIDE over stdio.

Compatible with any MCP client: Antigravity, Claude Desktop/Code, ChatGPT MCP,
Cursor, Windsurf, Cline, or local LLM bridges (Ollama / Open WebUI).

Pure Python 3 standard library implementation (JSON-RPC 2.0 over stdio).
All operations are strictly READ-ONLY against TarkoideSync / local evidence.
"""

from __future__ import annotations

import json
import sys
from dataclasses import asdict
from pathlib import Path
from typing import Any, Callable, Dict, List, Optional

from . import __version__
from .consolidator import TarkoideConsolidator
from .multi_pc import run_multi_pc_cycle
from .ocr_scanner import scan_screenshots_to_quests

SUPPORTED_PROTOCOL_VERSION = "2024-11-05"


class TarkoideMCPServer:
    """In-process MCP JSON-RPC handler for TARKOIDE."""

    def __init__(
        self,
        consolidator_factory: Optional[Callable[[], TarkoideConsolidator]] = None,
        sync_dir: Optional[str] = None,
        logs_dir: Optional[str] = None,
        allow_network_catalog: bool = False,
        cache_dir: Optional[Path] = None,
    ) -> None:
        self._factory = consolidator_factory
        self._sync_dir = sync_dir
        self._logs_dir = logs_dir
        self._allow_network_catalog = allow_network_catalog
        self._cache_dir = cache_dir

    def _load(self, refresh_catalog: bool = False) -> TarkoideConsolidator:
        if self._factory is not None:
            return self._factory()
        return TarkoideConsolidator.from_sync_folder(
            sync_folder=self._sync_dir,
            allow_network_catalog=self._allow_network_catalog or refresh_catalog,
            refresh_catalog=refresh_catalog,
            cache_dir=self._cache_dir,
        )

    def list_tools(self) -> List[Dict[str, Any]]:
        return [
            {
                "name": "tarkoide_summary",
                "description": (
                    "Devuelve el estado general real del jugador en Escape from Tarkov "
                    "(modos Regular y PvpSeason, eventos registrados, misiones activas/completadas/fallidas, "
                    "ciclos, recibo de Google Sheets e integridad SHA-256)."
                ),
                "inputSchema": {
                    "type": "object",
                    "properties": {},
                    "additionalProperties": False,
                },
            },
            {
                "name": "tarkoide_list_quests",
                "description": (
                    "Lista misiones observadas en el progreso real de TARKOIDE filtrando por modo "
                    "(Regular o PvpSeason), estado (Activa, Completada, Fallida), mapa, comerciante, "
                    "Kappa o búsqueda por nombre/ID."
                ),
                "inputSchema": {
                    "type": "object",
                    "properties": {
                        "mode": {
                            "type": "string",
                            "enum": ["Regular", "PvpSeason"],
                            "description": "Modo de juego (opcional; si se omite devuelve ambos).",
                        },
                        "status": {
                            "type": "string",
                            "enum": ["Activa", "Completada", "Fallida"],
                            "description": "Estado consolidado actual de la misión.",
                        },
                        "map": {
                            "type": "string",
                            "description": "Nombre del mapa (ej. Customs, Woods, Shoreline, Streets).",
                        },
                        "trader": {
                            "type": "string",
                            "description": "Nombre del comerciante (ej. Prapor, Therapist, Skier, Mechanic).",
                        },
                        "kappa_only": {
                            "type": "boolean",
                            "description": "Solo misiones requeridas para Kappa.",
                        },
                        "search": {
                            "type": "string",
                            "description": "Filtro por nombre o ID de misión.",
                        },
                        "include_objectives": {
                            "type": "boolean",
                            "description": "Incluir lista de objetivos del catálogo.",
                        },
                        "limit": {
                            "type": "integer",
                            "minimum": 1,
                            "maximum": 500,
                            "default": 50,
                        },
                    },
                    "additionalProperties": False,
                },
            },
            {
                "name": "tarkoide_plan_raid",
                "description": (
                    "Agrupa las misiones ACTIVAS del jugador por mapa y las ordena de mayor a menor "
                    "cantidad para decidir qué mapa jugar en la próxima raid y qué misiones completar juntas."
                ),
                "inputSchema": {
                    "type": "object",
                    "properties": {
                        "mode": {
                            "type": "string",
                            "enum": ["Regular", "PvpSeason"],
                            "default": "PvpSeason",
                        },
                        "map": {
                            "type": "string",
                            "description": "Opcional: limitar el plan a un mapa específico.",
                        },
                    },
                    "additionalProperties": False,
                },
            },
            {
                "name": "tarkoide_items_to_keep",
                "description": (
                    "Lista los objetos que conviene conservar en el stash para misiones activas "
                    "(y opcionalmente futuras/Kappa), indicando si requieren Found in Raid (FIR) y cantidad."
                ),
                "inputSchema": {
                    "type": "object",
                    "properties": {
                        "mode": {
                            "type": "string",
                            "enum": ["Regular", "PvpSeason"],
                            "default": "PvpSeason",
                        },
                        "include_upcoming": {
                            "type": "boolean",
                            "default": False,
                            "description": "Incluir también misiones futuras del catálogo no completadas aún.",
                        },
                        "fir_only": {
                            "type": "boolean",
                            "default": False,
                            "description": "Mostrar solo objetos Found in Raid.",
                        },
                        "kappa_only": {
                            "type": "boolean",
                            "default": False,
                            "description": "Limitar a misiones requeridas para Kappa.",
                        },
                    },
                    "additionalProperties": False,
                },
            },
            {
                "name": "tarkoide_recent_progress",
                "description": (
                    "Devuelve el progreso reciente del jugador en los últimos N días "
                    "(misiones aceptadas, completadas y fallidas con fechas exactas)."
                ),
                "inputSchema": {
                    "type": "object",
                    "properties": {
                        "days": {
                            "type": "integer",
                            "minimum": 1,
                            "maximum": 365,
                            "default": 7,
                        },
                        "mode": {
                            "type": "string",
                            "enum": ["Regular", "PvpSeason"],
                        },
                    },
                    "additionalProperties": False,
                },
            },
            {
                "name": "tarkoide_quest_detail",
                "description": (
                    "Muestra el historial completo de eventos, estado actual, objetivos y link Wiki "
                    "de una misión específica buscada por nombre o ID."
                ),
                "inputSchema": {
                    "type": "object",
                    "properties": {
                        "query": {
                            "type": "string",
                            "description": "Nombre parcial o ID de 24 hex de la misión.",
                        },
                        "mode": {
                            "type": "string",
                            "enum": ["Regular", "PvpSeason"],
                        },
                    },
                    "required": ["query"],
                    "additionalProperties": False,
                },
            },
            {
                "name": "tarkoide_prioritize",
                "description": (
                    "Prioriza las misiones ACTIVAS del jugador según cuántas misiones futuras "
                    "desbloquean en cadena, si desbloquean comerciantes, reputación y requisito Kappa."
                ),
                "inputSchema": {
                    "type": "object",
                    "properties": {
                        "mode": {
                            "type": "string",
                            "enum": ["Regular", "PvpSeason"],
                            "default": "PvpSeason",
                        },
                        "trader": {
                            "type": "string",
                            "description": "Opcional: filtrar por comerciante (ej. Jaeger, Mechanic, Therapist).",
                        },
                        "limit": {
                            "type": "integer",
                            "minimum": 1,
                            "maximum": 100,
                            "default": 15,
                        },
                    },
                    "additionalProperties": False,
                },
            },
            {
                "name": "tarkoide_scan_screenshots",
                "description": (
                    "Escanea una o más capturas locales de la pantalla Tasks de Escape from Tarkov "
                    "usando Windows OCR local gratuito (offline), cruza contra el catálogo de misiones "
                    "e infiere automáticamente misiones completadas por árbol de prerequisitos."
                ),
                "inputSchema": {
                    "type": "object",
                    "properties": {
                        "images": {
                            "type": "array",
                            "items": {"type": "string"},
                            "description": "Lista de rutas locales a imágenes PNG/JPG.",
                        },
                        "folder": {
                            "type": "string",
                            "description": "Carpeta local con capturas PNG/JPG.",
                        },
                        "game_mode": {
                            "type": "string",
                            "enum": ["regular", "pvp-season", "pve"],
                            "default": "regular",
                        },
                        "language": {
                            "type": "string",
                            "default": "en",
                        },
                    },
                    "additionalProperties": False,
                },
            },
            {
                "name": "tarkoide_sync_status",
                "description": (
                    "Verifica en modo solo lectura el estado multi-PC actual: si hay eventos nuevos "
                    "locales en los logs de esta PC pendientes de subir, ruta detectada de Escape from Tarkov, "
                    "total sincronizado en la nube y verificación del recibo de Google Sheets."
                ),
                "inputSchema": {
                    "type": "object",
                    "properties": {},
                    "additionalProperties": False,
                },
            },
            {
                "name": "tarkoide_export_brief",
                "description": (
                    "Genera un resumen compacto en Markdown del progreso real del jugador "
                    "(útil para compartir o pegar en cualquier asistente IA)."
                ),
                "inputSchema": {
                    "type": "object",
                    "properties": {
                        "mode": {
                            "type": "string",
                            "enum": ["Regular", "PvpSeason"],
                        }
                    },
                    "additionalProperties": False,
                },
            },
        ]

    def call_tool(self, name: str, arguments: Dict[str, Any]) -> Dict[str, Any]:
        args = arguments or {}
        c = self._load()

        if name == "tarkoide_summary":
            result: Any = c.get_summary()
        elif name == "tarkoide_list_quests":
            result = {
                "quests": c.list_quests(
                    mode=args.get("mode"),
                    status=args.get("status"),
                    map_name=args.get("map"),
                    trader=args.get("trader"),
                    kappa_only=bool(args.get("kappa_only", False)),
                    search=args.get("search"),
                    include_objectives=bool(args.get("include_objectives", False)),
                    limit=int(args.get("limit", 50)),
                )
            }
        elif name == "tarkoide_plan_raid":
            result = c.plan_raid(
                mode=str(args.get("mode", "PvpSeason")),
                map_name=args.get("map"),
            )
        elif name == "tarkoide_items_to_keep":
            result = c.items_to_keep(
                mode=str(args.get("mode", "PvpSeason")),
                include_upcoming=bool(args.get("include_upcoming", False)),
                fir_only=bool(args.get("fir_only", False)),
                kappa_only=bool(args.get("kappa_only", False)),
            )
        elif name == "tarkoide_recent_progress":
            result = c.recent_progress(
                days=int(args.get("days", 7)),
                mode=args.get("mode"),
            )
        elif name == "tarkoide_quest_detail":
            query = str(args.get("query", "")).strip()
            if not query:
                return {
                    "isError": True,
                    "content": [{"type": "text", "text": "El parámetro 'query' es obligatorio."}],
                }
            result = c.quest_detail(query=query, mode=args.get("mode"))
        elif name == "tarkoide_prioritize":
            result = c.prioritize_quests(
                mode=str(args.get("mode", "PvpSeason")),
                trader=args.get("trader"),
                limit=int(args.get("limit", 15)),
            )
        elif name == "tarkoide_scan_screenshots":
            imgs = args.get("images") or []
            folder = args.get("folder")
            if not imgs and not folder:
                return {
                    "isError": True,
                    "content": [{"type": "text", "text": "Debes indicar 'images' o 'folder'."}],
                }
            result = scan_screenshots_to_quests(
                image_paths=[Path(p) for p in imgs] if imgs else None,
                folder=Path(folder) if folder else None,
                game_mode=str(args.get("game_mode", "regular")),
                language=str(args.get("language", "en")),
                allow_network_catalog=self._allow_network_catalog,
                cache_dir=self._cache_dir,
            )
        elif name == "tarkoide_sync_status":
            st = run_multi_pc_cycle(
                logs_dir=self._logs_dir,
                sync_dir=self._sync_dir,
                publish=False,
                write_status=False,
            )
            result = asdict(st)
        elif name == "tarkoide_export_brief":
            md = c.export_brief_markdown(mode=args.get("mode"))
            return {"content": [{"type": "text", "text": md}]}
        else:
            return {
                "isError": True,
                "content": [{"type": "text", "text": f"Herramienta desconocida: {name}"}],
            }

        return {
            "content": [
                {
                    "type": "text",
                    "text": json.dumps(result, ensure_ascii=False, indent=2),
                }
            ]
        }

    def list_resources(self) -> List[Dict[str, Any]]:
        return [
            {
                "uri": "tarkoide://summary",
                "name": "Resumen TARKOIDE",
                "description": "Resumen consolidado en JSON del estado actual de TARKOIDE.",
                "mimeType": "application/json",
            },
            {
                "uri": "tarkoide://brief",
                "name": "Brief Markdown TARKOIDE",
                "description": "Resumen compacto en Markdown listo para contexto IA.",
                "mimeType": "text/markdown",
            },
            {
                "uri": "tarkoide://raid-plan/PvpSeason",
                "name": "Plan de Raids (PvpSeason)",
                "description": "Misiones activas de PvpSeason agrupadas por mapa.",
                "mimeType": "application/json",
            },
            {
                "uri": "tarkoide://raid-plan/Regular",
                "name": "Plan de Raids (Regular)",
                "description": "Misiones activas de Regular agrupadas por mapa.",
                "mimeType": "application/json",
            },
        ]

    def read_resource(self, uri: str) -> Dict[str, Any]:
        c = self._load()
        if uri == "tarkoide://summary":
            return {
                "contents": [
                    {
                        "uri": uri,
                        "mimeType": "application/json",
                        "text": json.dumps(c.get_summary(), ensure_ascii=False, indent=2),
                    }
                ]
            }
        if uri == "tarkoide://brief":
            return {
                "contents": [
                    {
                        "uri": uri,
                        "mimeType": "text/markdown",
                        "text": c.export_brief_markdown(),
                    }
                ]
            }
        if uri == "tarkoide://raid-plan/PvpSeason":
            return {
                "contents": [
                    {
                        "uri": uri,
                        "mimeType": "application/json",
                        "text": json.dumps(c.plan_raid("PvpSeason"), ensure_ascii=False, indent=2),
                    }
                ]
            }
        if uri == "tarkoide://raid-plan/Regular":
            return {
                "contents": [
                    {
                        "uri": uri,
                        "mimeType": "application/json",
                        "text": json.dumps(c.plan_raid("Regular"), ensure_ascii=False, indent=2),
                    }
                ]
            }
        raise KeyError(f"Recurso desconocido: {uri}")

    def list_prompts(self) -> List[Dict[str, Any]]:
        return [
            {
                "name": "planificar-proxima-raid",
                "description": "Sugiere el mejor mapa y ruta combinando las misiones activas del jugador.",
                "arguments": [
                    {
                        "name": "mode",
                        "description": "Modo de juego: PvpSeason o Regular",
                        "required": False,
                    }
                ],
            },
            {
                "name": "revisar-items-stash",
                "description": "Indica qué objetos Found in Raid conservar para misiones activas y próximas.",
                "arguments": [
                    {
                        "name": "mode",
                        "description": "Modo de juego: PvpSeason o Regular",
                        "required": False,
                    }
                ],
            },
        ]

    def get_prompt(self, name: str, arguments: Dict[str, Any]) -> Dict[str, Any]:
        mode = str((arguments or {}).get("mode") or "PvpSeason")
        if name == "planificar-proxima-raid":
            return {
                "description": "Planificación inteligente de la próxima raid",
                "messages": [
                    {
                        "role": "user",
                        "content": {
                            "type": "text",
                            "text": (
                                f"Consultá `tarkoide_plan_raid` para el modo {mode} y proponeme "
                                "los mejores 2 mapas para mi próxima raid priorizando superposición "
                                "de misiones activas, comerciante y requisitos Kappa."
                            ),
                        },
                    }
                ],
            }
        if name == "revisar-items-stash":
            return {
                "description": "Revisión de objetos a conservar en stash",
                "messages": [
                    {
                        "role": "user",
                        "content": {
                            "type": "text",
                            "text": (
                                f"Consultá `tarkoide_items_to_keep` para el modo {mode} "
                                "(priorizando Found in Raid) y armame una lista corta de qué "
                                "objetos NO vender todavía."
                            ),
                        },
                    }
                ],
            }
        raise KeyError(f"Prompt desconocido: {name}")

    def handle_request(self, request: Dict[str, Any]) -> Optional[Dict[str, Any]]:
        """Process one JSON-RPC 2.0 request and return a response dict (or None for notifications)."""
        req_id = request.get("id")
        method = request.get("method")
        params = request.get("params") or {}

        # Notifications have no id and require no response
        if req_id is None and isinstance(method, str) and method.startswith("notifications/"):
            return None

        try:
            if method == "initialize":
                client_ver = params.get("protocolVersion") or SUPPORTED_PROTOCOL_VERSION
                result: Any = {
                    "protocolVersion": client_ver,
                    "capabilities": {
                        "tools": {"listChanged": False},
                        "resources": {"subscribe": False, "listChanged": False},
                        "prompts": {"listChanged": False},
                    },
                    "serverInfo": {
                        "name": "tarkoide-mcp",
                        "version": __version__,
                    },
                }
            elif method == "ping":
                result = {}
            elif method == "tools/list":
                result = {"tools": self.list_tools()}
            elif method == "tools/call":
                result = self.call_tool(
                    name=str(params.get("name", "")),
                    arguments=params.get("arguments") or {},
                )
            elif method == "resources/list":
                result = {"resources": self.list_resources()}
            elif method == "resources/read":
                result = self.read_resource(str(params.get("uri", "")))
            elif method == "prompts/list":
                result = {"prompts": self.list_prompts()}
            elif method == "prompts/get":
                result = self.get_prompt(
                    name=str(params.get("name", "")),
                    arguments=params.get("arguments") or {},
                )
            else:
                return {
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "error": {"code": -32601, "message": f"Method not found: {method}"},
                }

            return {"jsonrpc": "2.0", "id": req_id, "result": result}
        except Exception as exc:  # noqa: BLE001
            return {
                "jsonrpc": "2.0",
                "id": req_id,
                "error": {"code": -32000, "message": str(exc)},
            }


def run_stdio_server(
    sync_dir: Optional[str] = None, allow_network_catalog: bool = False
) -> None:
    """Run MCP server over stdin/stdout using newline-delimited JSON-RPC 2.0."""
    server = TarkoideMCPServer(
        sync_dir=sync_dir, allow_network_catalog=allow_network_catalog
    )
    for raw_line in sys.stdin:
        line = raw_line.strip()
        if not line:
            continue
        try:
            request = json.loads(line)
        except json.JSONDecodeError as exc:
            err = {
                "jsonrpc": "2.0",
                "id": None,
                "error": {"code": -32700, "message": f"Parse error: {exc}"},
            }
            sys.stdout.write(json.dumps(err, ensure_ascii=False) + "\n")
            sys.stdout.flush()
            continue

        response = server.handle_request(request)
        if response is not None:
            sys.stdout.write(json.dumps(response, ensure_ascii=False) + "\n")
            sys.stdout.flush()


if __name__ == "__main__":
    run_stdio_server()
