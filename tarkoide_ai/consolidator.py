"""AI-agnostic quest progress consolidation, raid planning, and item tracking engine."""

from __future__ import annotations

from collections import defaultdict
from dataclasses import dataclass, field
from datetime import datetime, timedelta
from pathlib import Path
import re
from typing import Any, Dict, List, Optional, Tuple

from .config import default_app_data_dir, get_mode_account_profile, load_config
from .local_db import empty_local_snapshot, load_local_db_snapshot
from .store import (
    LoadedSnapshot,
    NameCatalog,
    enrich_objective_description,
    fetch_tarkov_dev_catalog,
    find_sync_folder,
    load_cloud_cache_snapshot,
    load_latest_snapshot,
    load_name_catalogs,
    load_rich_catalog_cached_only,
    normalize_map_name,
)

EVENT_TYPE_TO_STATUS = {
    10: "Activa",
    11: "Fallida",
    12: "Completada",
}

MODE_TO_CATALOG_KEY = {
    "Regular": "regular",
    "PvpSeason": "pvp-season",
    "PvE": "pve",
}


def parse_log_datetime(raw: str) -> Optional[datetime]:
    """Parse TARKOIDE FechaLog strings cleanly (e.g. '2026-05-23 19:23:59.394')."""
    if not raw or not isinstance(raw, str):
        return None
    cleaned = raw.strip().replace("T", " ").rstrip("Z")
    # Strip timezone offset if present for naive local comparison
    if len(cleaned) > 19 and cleaned[19] in "+-":
        cleaned = cleaned[:19]
    for fmt in (
        "%Y-%m-%d %H:%M:%S.%f",
        "%Y-%m-%d %H:%M:%S",
        "%Y.%m.%d %H:%M:%S.%f",
        "%Y.%m.%d %H:%M:%S",
    ):
        try:
            return datetime.strptime(cleaned[:26], fmt)
        except ValueError:
            continue
    return None


def _normalize_text(value: str) -> str:
    return value.strip().lower().replace("_", " ").replace("-", " ")


@dataclass
class ConsolidatedQuest:
    mode: str
    quest_id: str
    name: str
    name_source: str
    status: str  # Activa | Completada | Fallida
    trader: str
    primary_map: str
    maps: List[str]
    min_level: Optional[int]
    kappa_required: Optional[bool]
    wiki_link: str
    first_seen: str
    last_event_time: str
    last_event_type: int
    event_count: int
    profiles: List[str]
    route_categories: List[str]
    objectives: List[Dict[str, Any]] = field(default_factory=list)
    events: List[Dict[str, Any]] = field(default_factory=list)

    def to_compact_dict(self, include_objectives: bool = False) -> Dict[str, Any]:
        data: Dict[str, Any] = {
            "mode": self.mode,
            "quest_id": self.quest_id,
            "name": self.name,
            "status": self.status,
            "trader": self.trader,
            "primary_map": self.primary_map,
            "maps": self.maps,
            "min_level": self.min_level,
            "kappa_required": self.kappa_required,
            "last_event_time": self.last_event_time,
            "event_count": self.event_count,
            "wiki_link": self.wiki_link,
        }
        if include_objectives:
            data["objectives"] = self.objectives
        return data


class TarkoideConsolidator:
    """Consolidates append-only TARKOIDE events with public Tarkov catalogs."""

    def __init__(
        self,
        snapshot: LoadedSnapshot,
        name_catalogs: Optional[Dict[str, NameCatalog]] = None,
        rich_catalog: Optional[Dict[str, Dict[str, Any]]] = None,
        rich_catalogs_by_mode: Optional[Dict[str, Dict[str, Dict[str, Any]]]] = None,
        mode_reset_at: Optional[Dict[str, str]] = None,
    ) -> None:
        self.snapshot = snapshot
        self.name_catalogs = name_catalogs or {}
        self.mode_reset_at: Dict[str, str] = {
            str(k): str(v).strip()
            for k, v in (mode_reset_at or {}).items()
            if k and str(v or "").strip()
        }
        self._mode_cutoff_dt: Dict[str, datetime] = {}
        for m_k, ts_s in self.mode_reset_at.items():
            dt_cut = parse_log_datetime(ts_s)
            if dt_cut is not None:
                self._mode_cutoff_dt[m_k.lower()] = dt_cut
        self.rich_catalogs_by_mode: Dict[str, Dict[str, Dict[str, Any]]] = (
            rich_catalogs_by_mode or {}
        )
        if rich_catalog:
            self.rich_catalog = rich_catalog
        else:
            merged: Dict[str, Dict[str, Any]] = {}
            for cat in self.rich_catalogs_by_mode.values():
                merged.update(cat)
            self.rich_catalog = merged
        self._quests: List[ConsolidatedQuest] = self._build_consolidated_quests()
        self._by_mode_and_id: Dict[Tuple[str, str], ConsolidatedQuest] = {
            (q.mode, q.quest_id): q for q in self._quests
        }

    def _event_in_active_cycle(self, ev: Dict[str, Any]) -> bool:
        """Return True if an event belongs to the active (post-wipe/prestige) cycle of its mode."""
        mode_l = str(ev.get("Modo") or "").strip().lower()
        cutoff_dt = self._mode_cutoff_dt.get(mode_l)
        if cutoff_dt is None:
            return True
        ev_dt = parse_log_datetime(str(ev.get("FechaLog") or ""))
        if ev_dt is None:
            return False
        return ev_dt >= cutoff_dt

    @classmethod
    def from_sync_folder(
        cls,
        sync_folder: Optional[str] = None,
        allow_network_catalog: bool = False,
        refresh_catalog: bool = False,
        cache_dir: Optional[Path] = None,
        app_dir: Optional[Path] = None,
    ) -> "TarkoideConsolidator":
        resolved_reset_at: Dict[str, str] = {}
        if sync_folder is not None:
            folder = find_sync_folder(sync_folder)
            if folder is None:
                raise FileNotFoundError(f"Carpeta TarkoideSync no encontrada: {sync_folder}")
            snapshot = load_latest_snapshot(folder)
            name_catalogs = load_name_catalogs(folder)
        else:
            resolved_app_dir = app_dir or default_app_data_dir()
            backend = "local"
            cfg_sync_dir = None
            try:
                cfg = load_config(resolved_app_dir)
                backend = str(cfg.sync_backend or "local").strip() or "local"
                cfg_sync_dir = cfg.sync_dir or None
                resolved_reset_at = dict(cfg.mode_reset_at or {})
            except Exception:  # noqa: BLE001
                backend = "local"
                cfg_sync_dir = None

            folder = find_sync_folder(cfg_sync_dir)
            cache_path = resolved_app_dir / "cloud_cache.json"
            cache_snap = load_cloud_cache_snapshot(cache_path) if cache_path.is_file() else None
            local_snap = load_local_db_snapshot(resolved_app_dir)

            snapshot: Optional[LoadedSnapshot] = None
            name_catalogs = {}

            if backend == "google_oauth":
                if cache_snap is not None:
                    snapshot = cache_snap
                    name_catalogs = load_name_catalogs(folder) if folder is not None else {}
                elif local_snap is not None:
                    snapshot = local_snap
                elif folder is not None:
                    snapshot = load_latest_snapshot(folder)
                    name_catalogs = load_name_catalogs(folder)
            elif backend == "tarkoide_sync":
                if folder is not None:
                    snapshot = load_latest_snapshot(folder)
                    name_catalogs = load_name_catalogs(folder)
                elif cache_snap is not None:
                    snapshot = cache_snap
                elif local_snap is not None:
                    snapshot = local_snap
            else:
                # Autonomous local mode (default for new installs): never requires Google or Drive!
                if local_snap is not None:
                    snapshot = local_snap
                else:
                    snapshot = empty_local_snapshot(resolved_app_dir)

            if snapshot is None:
                snapshot = empty_local_snapshot(resolved_app_dir)
        rich_by_mode: Dict[str, Dict[str, Dict[str, Any]]] = {}
        for cat_mode in ("regular", "pvp-season"):
            if allow_network_catalog or refresh_catalog:
                try:
                    rich_by_mode[cat_mode] = fetch_tarkov_dev_catalog(
                        game_mode=cat_mode, cache_dir=cache_dir, refresh=refresh_catalog
                    )
                except Exception:  # noqa: BLE001
                    rich_by_mode[cat_mode] = load_rich_catalog_cached_only(
                        game_mode=cat_mode, cache_dir=cache_dir
                    )
            else:
                rich_by_mode[cat_mode] = load_rich_catalog_cached_only(
                    game_mode=cat_mode, cache_dir=cache_dir
                )
        return cls(
            snapshot=snapshot,
            name_catalogs=name_catalogs,
            rich_catalogs_by_mode=rich_by_mode,
            mode_reset_at=resolved_reset_at,
        )

    def _get_rich_task(self, mode: str, quest_id: str) -> Optional[Dict[str, Any]]:
        own_key = MODE_TO_CATALOG_KEY.get(mode, "regular")
        own_cat = self.rich_catalogs_by_mode.get(own_key)
        if own_cat and quest_id in own_cat:
            return own_cat[quest_id]
        return self.rich_catalog.get(quest_id)

    def _resolve_name(self, mode: str, quest_id: str) -> Tuple[str, str]:
        own_key = MODE_TO_CATALOG_KEY.get(mode, "regular")
        own_cat = self.name_catalogs.get(own_key)
        if own_cat and quest_id in own_cat.names:
            return own_cat.names[quest_id], f"Catalogo propio ({own_key})"

        rich_task = self.rich_catalog.get(quest_id)
        if rich_task and rich_task.get("name"):
            return str(rich_task["name"]), "tarkov.dev"

        refs: List[Tuple[str, str]] = []
        for k, cat in sorted(self.name_catalogs.items()):
            if k != own_key and quest_id in cat.names:
                refs.append((k, cat.names[quest_id]))
        if refs:
            first_name = refs[0][1]
            if all(n == first_name for _, n in refs):
                return first_name, f"Referencia otro modo ({'/'.join(k for k, _ in refs)})"
            return f"Conflicto ({quest_id})", "Referencias en conflicto"

        return f"Sin catalogo ({quest_id})", "Sin catalogo"

    def _extract_catalog_meta(
        self, mode: str, quest_id: str
    ) -> Tuple[str, str, List[str], Optional[int], Optional[bool], str, List[Dict[str, Any]]]:
        task = self._get_rich_task(mode, quest_id)
        if not task:
            return ("Desconocido", "Sin mapa", [], None, None, "", [])

        trader_obj = task.get("trader") or {}
        trader = str(trader_obj.get("name") or "Desconocido")

        map_obj = task.get("map") or {}
        primary_map = normalize_map_name(str(map_obj.get("name") or "")) or "Sin mapa unico"

        req_maps_set: List[str] = []

        objectives: List[Dict[str, Any]] = []
        for obj in task.get("objectives") or []:
            if not isinstance(obj, dict):
                continue
            obj_maps: List[str] = []
            for m in obj.get("maps") or []:
                raw_mn = str(m.get("name") or "") if isinstance(m, dict) else str(m or "")
                cname = normalize_map_name(raw_mn)
                if cname and cname not in obj_maps:
                    obj_maps.append(cname)
            is_opt = bool(obj.get("optional", False))
            if not is_opt:
                for mname in obj_maps:
                    if mname not in req_maps_set:
                        req_maps_set.append(mname)

            items_list: List[Dict[str, Any]] = []
            for it in obj.get("items") or []:
                if isinstance(it, dict) and it.get("name"):
                    items_list.append(
                        {
                            "id": str(it.get("id", "")),
                            "name": str(it.get("name")),
                            "short_name": str(it.get("shortName") or it.get("name")),
                        }
                    )
            if isinstance(obj.get("questItem"), dict) and obj["questItem"].get("name"):
                qi = obj["questItem"]
                items_list.append(
                    {
                        "id": str(qi.get("id", "")),
                        "name": str(qi.get("name")),
                        "short_name": str(qi.get("shortName") or qi.get("name")),
                        "is_quest_item": True,
                    }
                )
            if isinstance(obj.get("markerItem"), dict) and obj["markerItem"].get("name"):
                mi = obj["markerItem"]
                items_list.append(
                    {
                        "id": str(mi.get("id", "")),
                        "name": str(mi.get("name")),
                        "short_name": str(mi.get("shortName") or mi.get("name")),
                        "is_marker_item": True,
                    }
                )

            otype = str(obj.get("type", ""))
            desc = enrich_objective_description(
                otype, str(obj.get("description", "")), items_list, obj.get("count")
            )
            objectives.append(
                {
                    "id": str(obj.get("id", "")),
                    "type": otype,
                    "description": desc,
                    "optional": is_opt,
                    "maps": obj_maps,
                    "count": obj.get("count"),
                    "found_in_raid": obj.get("foundInRaid"),
                    "items": items_list,
                }
            )

        maps_set: List[str] = list(req_maps_set)
        if not maps_set and primary_map not in ("Sin mapa unico", "Sin mapa", ""):
            maps_set.append(primary_map)
        if primary_map == "Sin mapa unico" and len(maps_set) == 1:
            primary_map = maps_set[0]

        min_level = task.get("minPlayerLevel")
        kappa = task.get("kappaRequired")
        wiki = str(task.get("wikiLink") or "")
        return (trader, primary_map, maps_set, min_level, kappa, wiki, objectives)

    def _build_consolidated_quests(self) -> List[ConsolidatedQuest]:
        grouped: Dict[Tuple[str, str], List[Dict[str, Any]]] = defaultdict(list)
        for ev in self.snapshot.events:
            mode = str(ev.get("Modo", ""))
            qid = str(ev.get("MisionID", ""))
            if not mode or not qid:
                continue
            if not self._event_in_active_cycle(ev):
                continue
            grouped[(mode, qid)].append(ev)

        quests: List[ConsolidatedQuest] = []
        for (mode, qid), evs in grouped.items():
            # Sort strictly chronologically by FechaLog (fallback to EventoID for determinism)
            sorted_evs = sorted(
                evs,
                key=lambda e: (
                    parse_log_datetime(str(e.get("FechaLog", ""))) or datetime.min,
                    str(e.get("FechaLog", "")),
                    str(e.get("EventoID", "")),
                ),
            )
            last_ev = sorted_evs[-1]
            last_type = int(last_ev.get("Tipo", 0))
            status = EVENT_TYPE_TO_STATUS.get(last_type, str(last_ev.get("Evento", "Desconocida")))

            name, name_source = self._resolve_name(mode, qid)
            trader, primary_map, maps, min_level, kappa, wiki, objectives = (
                self._extract_catalog_meta(mode, qid)
            )

            profiles = sorted({str(e.get("Perfil", "")) for e in sorted_evs if e.get("Perfil")})
            routes = sorted(
                {
                    str(e.get("CategoriaRuta", ""))
                    for e in sorted_evs
                    if e.get("CategoriaRuta")
                }
            )

            quests.append(
                ConsolidatedQuest(
                    mode=mode,
                    quest_id=qid,
                    name=name,
                    name_source=name_source,
                    status=status,
                    trader=trader,
                    primary_map=primary_map,
                    maps=maps,
                    min_level=min_level,
                    kappa_required=kappa,
                    wiki_link=wiki,
                    first_seen=str(sorted_evs[0].get("FechaLog", "")),
                    last_event_time=str(last_ev.get("FechaLog", "")),
                    last_event_type=last_type,
                    event_count=len(sorted_evs),
                    profiles=profiles,
                    route_categories=routes,
                    objectives=objectives,
                    events=sorted_evs,
                )
            )

        quests.sort(key=lambda q: (q.mode, q.last_event_time), reverse=True)
        return quests

    def get_summary(self) -> Dict[str, Any]:
        by_mode: Dict[str, Dict[str, Any]] = {}
        modes = sorted(
            {str(e.get("Modo", "")) for e in self.snapshot.events if e.get("Modo")}
            | set(self.mode_reset_at.keys())
        )
        for mode in modes:
            all_mode_events = [e for e in self.snapshot.events if e.get("Modo") == mode]
            mode_events = [e for e in all_mode_events if self._event_in_active_cycle(e)]
            archived_events = len(all_mode_events) - len(mode_events)
            mode_quests = [q for q in self._quests if q.mode == mode]
            status_counts: Dict[str, int] = defaultdict(int)
            catalog_status_counts: Dict[str, int] = defaultdict(int)
            operational_status_counts: Dict[str, int] = defaultdict(int)
            for q in mode_quests:
                status_counts[q.status] += 1
                if q.name_source == "Sin catalogo":
                    operational_status_counts[q.status] += 1
                else:
                    catalog_status_counts[q.status] += 1
            dates = [
                str(e.get("FechaLog", ""))
                for e in mode_events
                if e.get("FechaLog")
            ]
            by_mode[mode] = {
                "events": len(mode_events),
                "archived_events": archived_events,
                "active_cycle_cutoff": self.mode_reset_at.get(mode),
                "distinct_quests_observed": len(mode_quests),
                "catalog_quests_observed": sum(catalog_status_counts.values()),
                "operational_quests_observed": sum(operational_status_counts.values()),
                "status_counts": dict(status_counts),
                "catalog_status_counts": dict(catalog_status_counts),
                "operational_status_counts": dict(operational_status_counts),
                "profiles": sorted(
                    {str(e.get("Perfil", "")) for e in mode_events if e.get("Perfil")}
                ),
                "first_event": min(dates) if dates else None,
                "last_event": max(dates) if dates else None,
            }

        unassigned_events = sum(
            1 for e in self.snapshot.events if not e.get("BaseProvisionalID")
        )
        return {
            "source_type": self.snapshot.source_type,
            "source_path": self.snapshot.source_path,
            "snapshot_sha256": self.snapshot.snapshot_sha256,
            "core_sha256": self.snapshot.core_sha256,
            "total_events": self.snapshot.total_events,
            "unassigned_base_events": unassigned_events,
            "sheets_receipt_verified": self.snapshot.receipt is not None,
            "sheets_imported_utc": (
                self.snapshot.receipt.get("ImportadoUTC")
                if self.snapshot.receipt
                else None
            ),
            "rich_catalog_loaded": len(self.rich_catalog) > 0,
            "rich_catalog_tasks": len(self.rich_catalog),
            "name_catalogs_loaded": sorted(self.name_catalogs.keys()),
            "cycles": self.snapshot.cycles,
            "modes": by_mode,
        }

    def list_quests(
        self,
        mode: Optional[str] = None,
        status: Optional[str] = None,
        map_name: Optional[str] = None,
        trader: Optional[str] = None,
        kappa_only: bool = False,
        search: Optional[str] = None,
        include_objectives: bool = False,
        limit: int = 100,
    ) -> List[Dict[str, Any]]:
        results: List[Dict[str, Any]] = []
        norm_map = _normalize_text(map_name) if map_name else None
        norm_trader = _normalize_text(trader) if trader else None
        norm_search = _normalize_text(search) if search else None

        for q in self._quests:
            if mode and q.mode.lower() != mode.lower():
                continue
            if status and q.status.lower() != status.lower():
                continue
            if kappa_only and not q.kappa_required:
                continue
            if norm_trader and norm_trader not in _normalize_text(q.trader):
                continue
            if norm_map:
                all_maps = [_normalize_text(m) for m in ([q.primary_map] + q.maps)]
                if not any(norm_map in m for m in all_maps):
                    continue
            if norm_search:
                if (
                    norm_search not in _normalize_text(q.name)
                    and norm_search not in q.quest_id.lower()
                ):
                    continue
            results.append(q.to_compact_dict(include_objectives=include_objectives))
            if len(results) >= limit:
                break
        return results

    def plan_raid(
        self,
        mode: str = "PvpSeason",
        map_name: Optional[str] = None,
    ) -> Dict[str, Any]:
        """Group active quests by map and compute a tactical Pre-Raid Checklist per map."""
        active = [
            q
            for q in self._quests
            if q.mode.lower() == mode.lower() and q.status == "Activa"
        ]
        by_map: Dict[str, List[Dict[str, Any]]] = defaultdict(list)
        any_map: List[Dict[str, Any]] = []

        # Per-map Pre-Raid tactical aggregators
        map_keys: Dict[str, Dict[str, Dict[str, Any]]] = defaultdict(dict)
        map_bring: Dict[str, Dict[str, Dict[str, Any]]] = defaultdict(dict)
        map_gear: Dict[str, List[Dict[str, Any]]] = defaultdict(list)

        NON_MAP_RAID_TYPES = {"giveItem", "giveQuestItem", "traderLevel", "skill", "buildWeapon"}

        def _format_plant_item_label(pitems: List[Dict[str, Any]], desc_text: str) -> str:
            names: List[str] = []
            for it in pitems:
                if isinstance(it, dict) and it.get("name"):
                    nm = str(it["name"]).strip()
                    if nm and nm not in names:
                        names.append(nm)
            if not names:
                return ""
            if len(names) == 1:
                return names[0]
            low_all = [n.lower() for n in names]
            if all("gunpowder" in n for n in low_all):
                return "Gunpowder (cualquier tipo)"
            if all("obdolbos" in n for n in low_all):
                return "Obdolbos cocktail injector (1 o 2)"
            if all("elcan specterdr" in n for n in low_all):
                return "ELCAN SpecterDR 1x/4x scope (cualq. color)"
            if all("grenade" in n for n in low_all):
                return "Granada de mano (cualquier tipo)"
            if all("7.62x51" in n for n in low_all):
                return "Caja de munición 7.62x51mm (cualquier tipo)"
            if "russian armor-piercing" in desc_text.lower():
                return "Caja de munición AP rusa (cualquier tipo)"
            if len(names) <= 3:
                return " / ".join(names)
            return f"{names[0]} (+{len(names) - 1} variantes)"

        def _format_wearing_text(raw_obj: Dict[str, Any]) -> str:
            wgroups = raw_obj.get("wearingGroups") or []
            if isinstance(wgroups, list) and wgroups and isinstance(wgroups[0], list):
                shared = [
                    it
                    for it in wgroups[0]
                    if all(it in grp for grp in wgroups[1:])
                ]
                if shared and len(wgroups) > 1:
                    alts: List[str] = []
                    for grp in wgroups:
                        rem = [x for x in grp if x not in shared]
                        if rem:
                            lbl = " + ".join(rem)
                            if lbl not in alts:
                                alts.append(lbl)
                    alt_txt = ""
                    if alts:
                        shown = alts[:2]
                        extra = f" (+{len(alts) - 2})" if len(alts) > 2 else ""
                        alt_txt = f" + ({' / '.join(shown)}{extra})"
                    return f"Vestir: {' + '.join(shared)}{alt_txt}"
                if len(wgroups) == 1:
                    return f"Vestir: {' + '.join(wgroups[0])}"
                # Handle Cartesian gear combinations (e.g. Setup: any Ushanka + any Scav/JayPC vest)
                if len(wgroups) > 1 and all(len(g) == 2 for g in wgroups):
                    slot0 = list(dict.fromkeys(g[0] for g in wgroups))
                    slot1 = list(dict.fromkeys(g[1] for g in wgroups))
                    s0 = f"{slot0[0]} (+{len(slot0) - 1})" if len(slot0) > 1 else slot0[0]
                    s1 = f"{slot1[0]} (+{len(slot1) - 1})" if len(slot1) > 1 else slot1[0]
                    return f"Vestir: {s0} + {s1}"
            wearing = [str(w) for w in (raw_obj.get("wearing") or []) if w]
            if not wearing:
                return ""
            shown_w = wearing[:3]
            extra_w = f" (+{len(wearing) - 3})" if len(wearing) > 3 else ""
            return f"Vestir: {', '.join(shown_w)}{extra_w}"

        TRANSIT_RE = re.compile(
            r"transit\s+from\s+(.+?)\s+to\s+(.+?)(?:\s*\(|$)", re.IGNORECASE
        )

        def _detect_flare_item(otype_s: str, desc_s: str) -> Optional[str]:
            dl = desc_s.lower()
            if otype_s == "useItem" and "flare" in dl:
                if "red" in dl:
                    return "RSP-30 reactive signal cartridge (Red)"
                if "yellow" in dl:
                    return "RSP-30 reactive signal cartridge (Yellow)"
                if "green" in dl:
                    return "RSP-30 reactive signal cartridge (Green)"
                return "Signal flare cartridge"
            if otype_s == "extract" and "(flare)" in dl:
                return "RSP-30 reactive signal cartridge (Green)"
            return None

        def _parse_transit_edges(objs_list: List[Dict[str, Any]]) -> Dict[str, List[str]]:
            edges: Dict[str, List[str]] = defaultdict(list)
            for ob in objs_list:
                if not isinstance(ob, dict) or ob.get("optional"):
                    continue
                dtxt = str(ob.get("description") or "")
                m_tr = TRANSIT_RE.search(dtxt)
                if not m_tr:
                    continue
                src_m = normalize_map_name(m_tr.group(1).strip(" ."))
                dst_m = normalize_map_name(m_tr.group(2).strip(" ."))
                if src_m and dst_m and src_m != dst_m and dst_m not in edges[src_m]:
                    edges[src_m].append(dst_m)
            return edges

        def _downstream_transit_maps(edges: Dict[str, List[str]], start_m: str) -> List[str]:
            ordered: List[str] = []
            seen = {start_m}
            queue = list(edges.get(start_m) or [])
            while queue:
                nxt = queue.pop(0)
                if nxt in seen:
                    continue
                seen.add(nxt)
                ordered.append(nxt)
                for hop in edges.get(nxt) or []:
                    if hop not in seen:
                        queue.append(hop)
            return ordered

        def _obj_has_tactical_prep(raw_obj: Dict[str, Any]) -> bool:
            if not isinstance(raw_obj, dict) or raw_obj.get("optional"):
                return False
            otype_s = str(raw_obj.get("type") or "")
            desc_s = str(raw_obj.get("description") or "")
            if raw_obj.get("requiredKeys"):
                return True
            if isinstance(raw_obj.get("markerItem"), dict) and raw_obj["markerItem"].get("name"):
                return True
            if otype_s == "plantItem" and (raw_obj.get("items") or []):
                return True
            if _detect_flare_item(otype_s, desc_s):
                return True
            if raw_obj.get("wearing") or raw_obj.get("wearingGroups") or raw_obj.get("usingWeapon"):
                return True
            tf, tu = raw_obj.get("timeFromHour"), raw_obj.get("timeUntilHour")
            if tf is not None and tu is not None and int(tf) != int(tu):
                return True
            return False

        def _extract_obj_tactical(
            raw_obj: Dict[str, Any],
            target_m: str,
            q_name: str,
            q_trader: str,
            q_label_override: Optional[str] = None,
            transit_to: str = "",
        ) -> Dict[str, Any]:
            otype = str(raw_obj.get("type") or "")
            raw_items = raw_obj.get("items") or []
            opt = bool(raw_obj.get("optional", False))
            cnt = int(raw_obj.get("count") or 1) if raw_obj.get("count") is not None else None
            desc = enrich_objective_description(
                otype, str(raw_obj.get("description") or ""), raw_items, cnt
            )
            fir = bool(raw_obj.get("foundInRaid", raw_obj.get("found_in_raid", False)))
            obj_maps: List[str] = []
            for mp in raw_obj.get("maps") or []:
                raw_mn = str(mp.get("name") or "") if isinstance(mp, dict) else str(mp or "")
                cname = normalize_map_name(raw_mn)
                if cname and cname not in obj_maps:
                    obj_maps.append(cname)

            q_tag = q_label_override or q_name
            obj_keys_labels: List[str] = []
            obj_marker_label = ""
            obj_plant_labels: List[str] = []
            obj_flare_label = ""

            if not opt and target_m:
                # 1. Required keys
                for grp in raw_obj.get("requiredKeys") or []:
                    if not isinstance(grp, list):
                        grp = [grp]
                    knames = [
                        str(k.get("name") or k.get("shortName") or "")
                        for k in grp
                        if isinstance(k, dict) and (k.get("name") or k.get("shortName"))
                    ]
                    if knames:
                        klabel = " / ".join(dict.fromkeys(knames))
                        if klabel not in obj_keys_labels:
                            obj_keys_labels.append(klabel)
                        slot = map_keys[target_m].setdefault(
                            klabel, {"key_name": klabel, "quests": []}
                        )
                        if q_tag not in slot["quests"]:
                            slot["quests"].append(q_tag)

                # 2. Marker items (MS2000 Marker, Signal Jammer, Wi-Fi Camera)
                mk = raw_obj.get("markerItem")
                if isinstance(mk, dict) and mk.get("name"):
                    mname = str(mk["name"])
                    mqty = int(raw_obj.get("count") or 1)
                    obj_marker_label = f"{mname} x{mqty}" if mqty > 1 else mname
                    bslot = map_bring[target_m].setdefault(
                        mname, {"item_name": mname, "count": 0, "kind": "Marcador", "quests": []}
                    )
                    bslot["count"] += mqty
                    if q_tag not in bslot["quests"]:
                        bslot["quests"].append(q_tag)

                # 3. Plant items (both exact items and multi-variant choices like Gunpowder / Obdolbos)
                if otype == "plantItem":
                    pitems = raw_obj.get("items") or []
                    pqty = int(raw_obj.get("count") or 1)
                    pname = _format_plant_item_label(pitems, desc)
                    if pname:
                        obj_plant_labels.append(f"{pname} x{pqty}" if pqty > 1 else pname)
                        bslot = map_bring[target_m].setdefault(
                            pname, {"item_name": pname, "count": 0, "kind": "Plantar", "quests": []}
                        )
                        bslot["count"] += pqty
                        if q_tag not in bslot["quests"]:
                            bslot["quests"].append(q_tag)

                # 4. Signal Flares (`useItem` flare objectives and `(Flare)` extracts)
                flare_name = _detect_flare_item(otype, desc)
                if flare_name:
                    fqty = int(raw_obj.get("count") or 1)
                    obj_flare_label = f"{flare_name} x{fqty}" if fqty > 1 else flare_name
                    bslot = map_bring[target_m].setdefault(
                        flare_name, {"item_name": flare_name, "count": 0, "kind": "Bengala", "quests": []}
                    )
                    bslot["count"] += fqty
                    if q_tag not in bslot["quests"]:
                        bslot["quests"].append(q_tag)

                # 5. Gear, Weapon & Time-of-day requirements
                weapons = [str(w) for w in (raw_obj.get("usingWeapon") or []) if w]
                w_total = int(raw_obj.get("usingWeaponCount") or len(weapons))
                t_from = raw_obj.get("timeFromHour")
                t_until = raw_obj.get("timeUntilHour")
                gear_parts: List[str] = []
                wear_txt = _format_wearing_text(raw_obj)
                if wear_txt:
                    gear_parts.append(wear_txt)
                if weapons:
                    shown_g = weapons[:3]
                    extra_g = f" (+{w_total - 3} armas)" if w_total > 3 else ""
                    gear_parts.append(f"Arma: {', '.join(shown_g)}{extra_g}")
                if t_from is not None and t_until is not None and int(t_from) != int(t_until):
                    gear_parts.append(f"Horario: {int(t_from):02d}:00–{int(t_until):02d}:00")
                if gear_parts:
                    req_txt = " · ".join(gear_parts)
                    rec = {"quest_name": q_tag, "trader": q_trader, "requirement": req_txt}
                    if rec not in map_gear[target_m]:
                        map_gear[target_m].append(rec)

            return {
                "description": desc,
                "type": otype,
                "maps": obj_maps,
                "count": cnt,
                "found_in_raid": fir,
                "optional": opt,
                "keys": obj_keys_labels,
                "marker": obj_marker_label,
                "plant_items": obj_plant_labels,
                "flare": obj_flare_label,
                "transit_to": transit_to,
            }

        for q in active:
            target_maps = list(
                dict.fromkeys(
                    normalize_map_name(m)
                    for m in q.maps
                    if m and m not in ("Sin mapa unico", "Sin mapa")
                )
            )
            if not target_maps and q.primary_map not in ("Sin mapa", "Sin mapa unico", ""):
                target_maps = [normalize_map_name(q.primary_map)]

            rich_task = self._get_rich_task(mode, q.quest_id)
            raw_objs = (rich_task.get("objectives") if rich_task else None) or q.objectives
            transit_edges = _parse_transit_edges(raw_objs)

            if not target_maps:
                any_objs = [
                    _extract_obj_tactical(o, "", q.name, q.trader)
                    for o in raw_objs
                    if isinstance(o, dict)
                ]
                any_map.append(
                    {
                        "quest_id": q.quest_id,
                        "name": q.name,
                        "trader": q.trader,
                        "trader_level": int((rich_task or {}).get("traderLevel") or 1),
                        "kappa_required": q.kappa_required,
                        "accepted_or_last_seen": q.last_event_time,
                        "objectives": any_objs,
                        "wiki_link": q.wiki_link,
                    }
                )
            else:
                for m in sorted(set(target_maps)):
                    strict_m_objs: List[Dict[str, Any]] = []
                    fallback_unmapped_objs: List[Dict[str, Any]] = []
                    for o in raw_objs:
                        if not isinstance(o, dict) or o.get("optional"):
                            continue
                        otype = str(o.get("type", ""))
                        o_maps = [
                            normalize_map_name(str(mp.get("name") or "") if isinstance(mp, dict) else str(mp or ""))
                            for mp in (o.get("maps") or [])
                            if (mp.get("name") if isinstance(mp, dict) else mp)
                        ]
                        if m in o_maps:
                            strict_m_objs.append(o)
                        elif not o_maps and otype not in NON_MAP_RAID_TYPES and otype != "findItem":
                            fallback_unmapped_objs.append(o)

                    chosen_raw = strict_m_objs if strict_m_objs else fallback_unmapped_objs
                    if not chosen_raw:
                        continue
                    map_objs = [_extract_obj_tactical(o, m, q.name, q.trader) for o in chosen_raw]

                    # Transit Carry-Over: when quest transits from `m` to downstream map(s) without returning to stash,
                    # carry over every key / marker / plant item / flare / gear needed on the destination map(s)!
                    for dst_m in _downstream_transit_maps(transit_edges, m):
                        for o in raw_objs:
                            if not _obj_has_tactical_prep(o):
                                continue
                            o_maps = [
                                normalize_map_name(str(mp.get("name") or "") if isinstance(mp, dict) else str(mp or ""))
                                for mp in (o.get("maps") or [])
                                if (mp.get("name") if isinstance(mp, dict) else mp)
                            ]
                            if dst_m in o_maps and m not in o_maps:
                                map_objs.append(
                                    _extract_obj_tactical(
                                        o,
                                        m,
                                        q.name,
                                        q.trader,
                                        q_label_override=f"{q.name} (tras transit → {dst_m})",
                                        transit_to=dst_m,
                                    )
                                )

                    by_map[m].append(
                        {
                            "quest_id": q.quest_id,
                            "name": q.name,
                            "trader": q.trader,
                            "trader_level": int((rich_task or {}).get("traderLevel") or 1),
                            "kappa_required": q.kappa_required,
                            "accepted_or_last_seen": q.last_event_time,
                            "objectives": map_objs,
                            "wiki_link": q.wiki_link,
                        }
                    )

        if map_name:
            norm = _normalize_text(map_name)
            by_map = {
                m: qs for m, qs in by_map.items() if norm in _normalize_text(m)
            }

        ranked_maps = sorted(
            (
                {
                    "map": m,
                    "active_quest_count": len(qs),
                    "quests": qs,
                    "pre_raid_checklist": {
                        "keys_needed": sorted(
                            map_keys.get(m, {}).values(),
                            key=lambda x: x["key_name"],
                        ),
                        "items_to_bring": sorted(
                            map_bring.get(m, {}).values(),
                            key=lambda x: (-x["count"], x["item_name"]),
                        ),
                        "gear_requirements": map_gear.get(m, []),
                    },
                }
                for m, qs in by_map.items()
            ),
            key=lambda item: (-item["active_quest_count"], item["map"]),
        )

        return {
            "mode": mode,
            "rich_catalog_loaded": len(self.rich_catalog) > 0,
            "total_active_quests": len(active),
            "maps_ranked": ranked_maps,
            "any_map_or_unmapped_quests": any_map,
        }

    def _effective_user_faction(
        self, explicit_faction: Optional[str] = None, mode: Optional[str] = None
    ) -> str:
        raw = (explicit_faction or "").strip().upper()
        if raw in ("BEAR", "USEC"):
            return raw
        try:
            prof = get_mode_account_profile(load_config(), mode)
            cfg_f = (prof.get("faction") or "").strip().upper()
            if cfg_f in ("BEAR", "USEC"):
                return cfg_f
        except Exception:  # noqa: BLE001
            pass
        return ""

    @staticmethod
    def _task_allowed_for_faction(task: Dict[str, Any], user_faction: str) -> bool:
        tf = str(task.get("factionName") or "Any").strip().upper()
        if not tf or tf == "ANY":
            return True
        if user_faction in ("BEAR", "USEC"):
            return tf == user_faction
        return True

    def items_to_keep(
        self,
        mode: str = "PvpSeason",
        include_upcoming: bool = False,
        fir_only: bool = False,
        kappa_only: bool = False,
        scope: Optional[str] = None,
        faction: Optional[str] = None,
    ) -> Dict[str, Any]:
        """Aggregate stash items required by quests with accurate deduplicated quantities.

        Fixes EFT double-counting (`findItem` + `giveItem` on the same quest) and
        faction-variant quadruple-counting (BEAR vs USEC duplicates).
        Supports `scope`: 'active' | 'completed' | 'all' (plus legacy `include_upcoming`).
        """
        if not self.rich_catalog:
            return {
                "mode": mode,
                "rich_catalog_loaded": False,
                "warning": (
                    "Catalogo enriquecido de tarkov.dev no cargado aun. "
                    "Ejecuta `python -m tarkoide_ai.cli refresh-catalog` para descargar items y objetivos."
                ),
                "items": [],
            }

        user_faction = self._effective_user_faction(faction, mode=mode)
        scope_norm = (scope or "").strip().lower()
        if scope_norm not in ("active", "completed", "all"):
            scope_norm = "active_and_upcoming" if include_upcoming else "active"

        completed_ids = {
            q.quest_id
            for q in self._quests
            if q.mode.lower() == mode.lower() and q.status == "Completada"
        }
        active_ids = {
            q.quest_id
            for q in self._quests
            if q.mode.lower() == mode.lower() and q.status == "Activa"
        }

        aggregated: Dict[Tuple[str, bool], Dict[str, Any]] = {}
        choice_objectives: List[Dict[str, Any]] = []
        seen_faction_names: set = set()

        def _collect_task(task_id: str, q_status: str) -> None:
            task = self._get_rich_task(mode, task_id)
            if not task:
                return
            if kappa_only and not task.get("kappaRequired"):
                return
            # Filter out opposite-faction tasks for non-observed future quests
            tf = str(task.get("factionName") or "Any").strip().upper()
            task_name = str(task.get("name") or task_id)
            if q_status == "Futura" and tf in ("BEAR", "USEC"):
                if user_faction in ("BEAR", "USEC"):
                    if tf != user_faction:
                        return
                else:
                    # Without explicit faction, avoid double-counting identical BEAR/USEC quest pairs
                    norm_fn = _normalize_text(task_name)
                    if norm_fn in seen_faction_names:
                        return
                    seen_faction_names.add(norm_fn)

            trader_name = str((task.get("trader") or {}).get("name") or "Desconocido")

            # Per-task item consolidation:
            # - `giveItem` & `findItem` for the same item on the same quest are NOT additive -> take max!
            # - `plantItem` / `mark` are only included when `fir_only=False` (they are additive per spot).
            per_task_handover: Dict[Tuple[str, bool], Dict[str, Any]] = {}
            per_task_plant: Dict[Tuple[str, bool], Dict[str, Any]] = {}
            seen_choice_keys: set = set()

            for obj in task.get("objectives") or []:
                if not isinstance(obj, dict) or obj.get("optional"):
                    continue
                otype = str(obj.get("type") or "")
                items = obj.get("items") or []
                if not items:
                    continue
                is_fir = bool(obj.get("foundInRaid", False))
                if fir_only and not is_fir:
                    continue
                if fir_only and otype in ("plantItem", "mark"):
                    continue
                qty = int(obj.get("count") or 1)

                if len(items) > 1:
                    sample_names = [
                        str(it.get("name"))
                        for it in items[:6]
                        if isinstance(it, dict) and it.get("name")
                    ]
                    # Deduplicate paired findItem + giveItem multi-choice objectives regardless of item order
                    ckey = (len(items), tuple(sorted(sample_names)), is_fir, qty)
                    if otype in ("findItem", "giveItem") and ckey in seen_choice_keys:
                        continue
                    seen_choice_keys.add(ckey)
                    choice_objectives.append(
                        {
                            "quest_id": task_id,
                            "quest_name": task_name,
                            "trader": trader_name,
                            "scope": q_status,
                            "status": q_status,
                            "description": str(obj.get("description") or ""),
                            "count": qty,
                            "found_in_raid": is_fir,
                            "eligible_item_count": len(items),
                            "sample_items": sample_names,
                        }
                    )
                    continue

                it = items[0]
                if not isinstance(it, dict) or not it.get("name"):
                    continue
                item_name = str(it["name"])
                short_name = str(it.get("shortName") or item_name)
                ikey = (item_name, is_fir)

                if otype in ("plantItem", "mark"):
                    slot = per_task_plant.setdefault(
                        ikey, {"short_name": short_name, "qty": 0}
                    )
                    slot["qty"] += qty
                else:
                    # giveItem / findItem / sellItem / legacy synthetic objective without type
                    slot = per_task_handover.get(ikey)
                    if slot is None:
                        per_task_handover[ikey] = {
                            "short_name": short_name,
                            "give_qty": qty if otype == "giveItem" else 0,
                            "find_qty": qty if otype == "findItem" else 0,
                            "other_qty": qty if otype not in ("giveItem", "findItem") else 0,
                        }
                    else:
                        if otype == "giveItem":
                            slot["give_qty"] += qty
                        elif otype == "findItem":
                            slot["find_qty"] += qty
                        else:
                            slot["other_qty"] += qty

            # Merge per-task deduplicated totals into global aggregation
            all_task_keys = set(per_task_handover.keys()) | set(per_task_plant.keys())
            for ikey in all_task_keys:
                item_name, is_fir = ikey
                h = per_task_handover.get(ikey)
                p = per_task_plant.get(ikey)
                handover_qty = (
                    (h["give_qty"] if h["give_qty"] > 0 else max(h["find_qty"], h["other_qty"]))
                    if h
                    else 0
                )
                plant_qty = p["qty"] if p else 0
                final_qty = handover_qty + plant_qty
                if final_qty <= 0:
                    continue
                short_nm = (h or p)["short_name"]

                if ikey not in aggregated:
                    aggregated[ikey] = {
                        "item_name": item_name,
                        "short_name": short_nm,
                        "found_in_raid": is_fir,
                        "total_count": 0,
                        "remaining_count": 0,
                        "active_count": 0,
                        "upcoming_count": 0,
                        "completed_count": 0,
                        "all_completed": False,
                        "quests": [],
                    }
                agg = aggregated[ikey]
                agg["total_count"] += final_qty
                if q_status == "Completada":
                    agg["completed_count"] += final_qty
                elif q_status == "Activa":
                    agg["active_count"] += final_qty
                    agg["remaining_count"] += final_qty
                else:
                    agg["upcoming_count"] += final_qty
                    agg["remaining_count"] += final_qty

                agg["quests"].append(
                    {
                        "quest_id": task_id,
                        "quest_name": task_name,
                        "trader": trader_name,
                        "scope": q_status,
                        "status": q_status,
                        "count": final_qty,
                        "kappa_required": bool(task.get("kappaRequired")),
                    }
                )

        own_key = MODE_TO_CATALOG_KEY.get(mode, "regular")
        cat_source = self.rich_catalogs_by_mode.get(own_key) or self.rich_catalog

        if scope_norm == "active":
            for qid in sorted(active_ids):
                _collect_task(qid, "Activa")
        elif scope_norm == "completed":
            for qid in sorted(completed_ids):
                _collect_task(qid, "Completada")
        elif scope_norm == "active_and_upcoming":
            for qid in sorted(active_ids):
                _collect_task(qid, "Activa")
            for qid in sorted(cat_source.keys()):
                if qid not in completed_ids and qid not in active_ids:
                    _collect_task(qid, "Futura")
        else:  # "all" -> Activa + Futura + Completada
            for qid in sorted(active_ids):
                _collect_task(qid, "Activa")
            for qid in sorted(completed_ids):
                if qid not in active_ids:
                    _collect_task(qid, "Completada")
            for qid in sorted(cat_source.keys()):
                if qid not in completed_ids and qid not in active_ids:
                    _collect_task(qid, "Futura")

        q_order = {"Activa": 0, "Futura": 1, "Completada": 2}
        for agg in aggregated.values():
            agg["all_completed"] = agg["remaining_count"] == 0 and agg["completed_count"] > 0
            agg["quests"].sort(key=lambda x: (q_order.get(x["status"], 9), x["quest_name"]))

        items_sorted = sorted(
            aggregated.values(),
            key=lambda x: (
                x["all_completed"],
                not x["found_in_raid"],
                -x["active_count"],
                -x["remaining_count"],
                -x["total_count"],
                x["item_name"],
            ),
        )
        rem_unique = sum(1 for x in items_sorted if not x["all_completed"])
        done_unique = sum(1 for x in items_sorted if x["all_completed"])
        return {
            "mode": mode,
            "scope": scope_norm,
            "faction_applied": user_faction or "Any",
            "rich_catalog_loaded": True,
            "include_upcoming": scope_norm in ("active_and_upcoming", "all"),
            "fir_only": fir_only,
            "kappa_only": kappa_only,
            "total_unique_items": len(items_sorted),
            "remaining_unique_items": rem_unique,
            "completed_unique_items": done_unique,
            "items": items_sorted,
            "choice_objectives_count": len(choice_objectives),
            "choice_objectives": choice_objectives,
        }

    def prioritize_quests(
        self,
        mode: str = "PvpSeason",
        trader: Optional[str] = None,
        limit: int = 20,
        goal: str = "all",
        scope: str = "active",
    ) -> Dict[str, Any]:
        """Rank active or all catalog quests by chain unlock impact, Kappa, or a chosen unlock goal."""
        from collections import deque

        own_key = MODE_TO_CATALOG_KEY.get(mode, "regular")
        cat_source = self.rich_catalogs_by_mode.get(own_key) or self.rich_catalog
        goal_norm = (goal or "all").strip().lower()
        scope_norm = (scope or "active").strip().lower()
        if scope_norm not in ("active", "completed", "all"):
            scope_norm = "active"

        # Build reverse dependency graph: quest_id -> list of downstream quest IDs
        dependents: Dict[str, List[str]] = defaultdict(list)
        for tid, task in cat_source.items():
            for req in task.get("taskRequirements") or []:
                req_id = req.get("task_id") if isinstance(req, dict) else None
                if not req_id and isinstance(req, dict) and isinstance(req.get("task"), dict):
                    req_id = req["task"].get("id")
                if req_id:
                    dependents[str(req_id)].append(tid)

        def _downstream_bfs(start_id: str) -> Tuple[Dict[str, int], List[str]]:
            """Return {task_id: step_distance} for start_id (0) and all reachable downstream tasks."""
            dist: Dict[str, int] = {start_id: 0}
            direct_names = [
                str((cat_source.get(d) or {}).get("name") or d)
                for d in dependents.get(start_id, [])
            ]
            dq: deque = deque([(start_id, 0)])
            while dq:
                curr, d = dq.popleft()
                for nxt in dependents.get(curr, []):
                    if nxt not in dist:
                        dist[nxt] = d + 1
                        dq.append((nxt, d + 1))
            return dist, direct_names

        # Curated high-signal reward matchers derived directly from tarkov.dev task data
        CONTAINER_KEYWORDS = (
            ("epsilon", "Epsilon"),
            ("t h i c c item", "THICC Item Case"),
            ("thicc item", "THICC Item Case"),
            ("t h i c c weapon", "THICC Weapon Case"),
            ("thicc weapon", "THICC Weapon Case"),
            ("s i c c", "SICC Pouch"),
            ("sicc", "SICC Pouch"),
            ("injector case", "Injector Case"),
            ("weapon case", "Weapon Case"),
            ("items case", "Items Case"),
            ("magazine case", "Magazine Case"),
            ("docs case", "Docs Case"),
            ("key tool", "Keytool"),
        )
        META_AMMO_KEYWORDS = (
            # Tier 4+ (penetration >= 40) + 12/70 Flechette & AP-20
            ("m80a1", "7.62x51 M80A1 (T5)"),
            ("m995", "5.56 M995 (T5)"),
            ("m61", "7.62x51 M61 (T6)"),
            ("7.62x54mm r bt", "7.62x54R BT (T5)"),
            ("ap sx", "4.6 AP SX (T5)"),
            ("5.45x39mm bs", "5.45 BS (T5)"),
            ("7n39", "5.45 Igolnik (T6)"),
            ("sp-6", "9x39 SP-6 (T4+)"),
            (".300 blackout ap", ".300 AP (T4+)"),
            (".300 blackout cbj", ".300 CBJ (T4)"),
            ("7.62x39mm bp", "7.62x39 BP (T4+)"),
            ("sig hybrid", "6.8 SIG Hybrid (T4+)"),
            ("5.45x39mm bp", "5.45 BP (T4+)"),
            ("7.62x54mm r ps", "7.62x54R PS (T4)"),
            ("m855a1", "5.56 M855A1 (T4)"),
            ("7.62x51mm m80", "7.62x51 M80 (T4)"),
            ("pab-9", "9x39 PAB-9 (T4)"),
            ("7n40", "5.45 7N40 (T4)"),
            ("ap-m", ".366 AP-M (T4)"),
            ("fmj sx", "4.6 FMJ SX (T4)"),
            ("9.3x64mm fmj", "9.3x64 FMJ (T4)"),
            ("ps12b", "12.7x55 PS12B (T4)"),
            (".338 lapua magnum ap", ".338 Lapua AP (T6)"),
            (".338 lapua magnum fmj", ".338 Lapua FMJ (T4+)"),
            ("pbp", "9x19 PBP (T4)"),
            ("ss190", "5.7 SS190 (T4)"),
            ("flechette", "12/70 Flechette"),
            ("ap-20", "12/70 AP-20"),
        )
        ARMOR_PLATES_KEYWORDS = (
            # Tier 4+ ballistic plates, body armors & armored rigs (class >= 4)
            ("cult locust", "Placa Cult Locust (T5)"),
            ("granit 4 ballistic plate", "Placa Granit 4 (T5)"),
            ("granit br4", "Placa Granit Br4 (T5)"),
            ("korund-vm ballistic plates", "Placa Korund-VM (T5)"),
            ("sapi level iii+", "Placa SAPI III+ (T5)"),
            ("slaap plate", "Placa SLAAP Casco (T5)"),
            ("kiba arms titan", "Placa Titan (T4)"),
            ("iotv gen4 body armor (assault", "IOTV Gen4 Assault (T5)"),
            ("iotv gen4 body armor (high mobility", "IOTV Gen4 HMK (T5)"),
            ("fort redut-m", "FORT Redut-M (T5)"),
            ("tactec", "TacTec (T5)"),
            ("osprey mk4a plate carrier (assault", "Osprey MK4A Assault (T4)"),
            ("strandhogg", "Strandhogg (T4)"),
            ("skanda", "A18 Skanda (T4)"),
            ("6b13 assault armor", "6B13 Flora (T4)"),
            ("6b23-2 body armor", "6B23-2 (T4)"),
        )
        HELMETS_KEYWORDS = (
            ("altyn assault helmet", "Altyn (T5)"),
            ("rys-t assault helmet", "Rys-T (T5)"),
            ("slaap plate", "Placa SLAAP Casco (T5)"),
            ("ops-core fast mt super high cut", "Ops-Core FAST MT (T4)"),
            ("ops-core fast multi-hit ballistic face shield", "FAST Face Shield (T3)"),
            ("team wendy exfil ballistic helmet", "Team Wendy EXFIL (T4)"),
            ("crye precision airframe helmet", "Crye AirFrame (T4)"),
            ("devtac ronin respirator", "DevTac Ronin (T4)"),
            ("atomic defense cqcm ballistic mask", "Máscara CQCM (T3)"),
            ("galvion caiman hybrid helmet", "Galvion Caiman (T3)"),
        )
        INJECTORS_KEYWORDS = (
            ("propital regenerative stimulant injector", "Propital"),
            ("m.u.l.e. stimulant injector", "M.U.L.E."),
            ("etg-change regenerative stimulant injector", "eTG-change"),
            ("xtg-12 antidote injector", "xTG-12"),
            ("adrenaline injector", "Adrenaline"),
            ("morphine injector", "Morphine"),
        )
        WEAPONS_KEYWORDS = (
            ("sig mcx-spear 6.8x51 assault rifle", "SIG MCX-SPEAR 6.8"),
            ("sword international mk-18 .338", "Mk-18 .338 LM"),
            ("accuracy international axmc .338", "AXMC .338 LM"),
            ("sako trg m10 .338", "Sako TRG M10 .338"),
            ("desert tech mdr 7.62x51 assault rifle", "MDR 7.62x51"),
            ("cmmg mk47 mutant 7.62x39 assault rifle", "Mk47 Mutant"),
            ("hk g28 7.62x51 marksman rifle", "HK G28"),
            ("remington r11 rsass 7.62x51 marksman rifle", "RSASS 7.62x51"),
            ("as val mod.4 9x39", "AS VAL MOD.4"),
            ("sr-3m 9x39 compact assault rifle", "SR-3M 9x39"),
            ("sr-2m veresk 9x21 submachine gun", "SR-2M Veresk"),
            ("kalashnikov ak-308 7.62x51 assault rifle", "AK-308"),
            ("kalashnikov ak-12 5.45x39 assault rifle", "AK-12 Silenced"),
            ("hk 416a5 5.56x45 assault rifle", "HK 416A5"),
            ("fn scar-l 5.56x45 assault rifle", "FN SCAR-L"),
            ("colt m4a1 5.56x45 assault rifle", "Colt M4A1"),
            ("lone star tx-15 dml 5.56x45 carbine", "TX-15 DML"),
            ("tokarev avt-40 7.62x54r automatic rifle", "AVT-40"),
            ("ash-12 12.7x55 assault rifle", "ASh-12"),
            ("aklys defense velociraptor .300", "Velociraptor .300"),
            ("tdi kriss vector gen.2 .45 acp", "KRISS Vector .45"),
            ("tdi kriss vector gen.2 9x19", "KRISS Vector 9x19"),
            ("sig mpx 9x19 submachine gun", "SIG MPX Silenced"),
            ("mps auto assault-12 gen 2", "AA-12 Gen 2"),
            ("mps auto assault-12 gen 1", "AA-12 Gen 1"),
            ("saiga-12k 12ga automatic shotgun", "Saiga-12K"),
            ("benelli m3 super 90", "Benelli M3"),
            ("lobaev arms dvl-10", "DVL-10 Urbana"),
            ("remington model 700 7.62x51", "Remington M700"),
            ("orsis t-5000m 7.62x51", "ORSIS T-5000M"),
            ("sv-98 7.62x54r bolt-action sniper rifle", "SV-98"),
            ("tkpd 9.3x64 carbine", "TKPD 9.3x64"),
            ("kalashnikov pkm 7.62x54r machine gun", "PKM 7.62x54R"),
            ("fn40gl mk2 40mm grenade launcher", "FN40GL 40mm"),
            ("rshg-2 72.5mm rocket launcher", "RShG-2 Lanzacohetes"),
            ("ak-50 .50 bmg 24 inch barrel", "AK-50 .50 BMG"),
            ("fn five-seven mk2 5.7x28 pistol", "Five-seveN MK2"),
        )
        GEAR_CRAFT_KEYWORDS = (
            ("reap-ir", "REAP-IR Térmica"),
            ("flir", "FLIR Térmica"),
            ("zeus-pro", "Zeus-Pro Térmica"),
            ("vortex razor", "Vortex Razor 1-6x"),
            ("6sh118 raid backpack", "Mochila 6Sh118 Raid"),
            ("blackjack 50 backpack", "Mochila Blackjack 50"),
            ("cens proflex dx5", "Auriculares CENS DX5"),
            ("afak tactical", "AFAK"),
            ("surv12 field surgical kit", "Surv12"),
            ("dorm room 314 marked key", "Llave Dorms 314 Marked"),
            ("terragroup labs keycard (black)", "Labs Keycard Black"),
            ("far-forward gps signal amplifier", "GPSA (Hideout)"),
            ("advanced current converter", "MCC (Hideout)"),
            ("microcontroller board", "Microcontroller (Hideout)"),
            ("6-sten-140-m military battery", "Batería Militar"),
        )

        def _task_reward_hits(task_dict: Dict[str, Any], kw_table: Tuple[Tuple[str, str], ...], sources: Tuple[str, ...]) -> List[str]:
            hits: List[str] = []
            candidates: List[Tuple[str, str]] = []
            if "items" in sources:
                for it in task_dict.get("rewardItems") or []:
                    candidates.append(("Recompensa", str(it.get("name") or "")))
            if "offers" in sources:
                for ou in task_dict.get("offerUnlocks") or []:
                    candidates.append((f"LL{ou.get('level', 1)}", str(ou.get("name") or "")))
            if "crafts" in sources:
                for cu in task_dict.get("craftUnlocks") or []:
                    candidates.append(("Craft", str(cu.get("name") or "")))
            for src_tag, raw_name in candidates:
                low = raw_name.lower()
                for needle, label in kw_table:
                    if needle in low:
                        tag = f"{label} ({src_tag})" if src_tag == "Craft" and not label.startswith("Craft") else label
                        if tag not in hits:
                            hits.append(tag)
                        break
            return hits

        def _evaluate_goal(
            qid: str,
            kappa_req: Optional[bool],
            task_dict: Dict[str, Any],
            dist_map: Dict[str, int],
            target_goal: str,
            direct_only: bool = False,
        ) -> Optional[Dict[str, Any]]:
            search_items = [(qid, 0)] if direct_only else list(dist_map.items())

            if target_goal == "kappa":
                if kappa_req:
                    return {"badge": "Kappa", "detail": "Misión requerida directamente para Contenedor Kappa", "steps": 0, "bonus": 60}
                if direct_only:
                    return None
                kappa_down = [
                    (d, str((cat_source.get(tid) or {}).get("name") or tid))
                    for tid, d in dist_map.items()
                    if d > 0 and (cat_source.get(tid) or {}).get("kappaRequired")
                ]
                if kappa_down:
                    kappa_down.sort(key=lambda x: (x[0], x[1]))
                    min_d, first_nm = kappa_down[0]
                    return {
                        "badge": f"→ Kappa (+{min_d} paso{'s' if min_d != 1 else ''})",
                        "detail": f"Desbloquea {len(kappa_down)} misión(es) Kappa (próxima: {first_nm})",
                        "steps": min_d,
                        "bonus": max(15, 50 - min_d * 5),
                    }
                return None

            if target_goal == "containers":
                best: List[Tuple[int, str, str]] = []
                for tid, d in search_items:
                    td = cat_source.get(tid) or (task_dict if tid == qid else {})
                    for lbl in _task_reward_hits(td, CONTAINER_KEYWORDS, ("items", "offers")):
                        best.append((d, lbl, str(td.get("name") or tid)))
                if best:
                    best.sort(key=lambda x: (x[0], x[1]))
                    d0, lbl0, qnm0 = best[0]
                    badge = lbl0 if d0 == 0 else f"→ {lbl0} (+{d0})"
                    detail = f"Recompensa directa: {lbl0}" if d0 == 0 else f"Ruta a {lbl0} vía {qnm0} ({d0} paso{'s' if d0 != 1 else ''})"
                    return {"badge": badge, "detail": detail, "steps": d0, "bonus": max(20, 75 - d0 * 8)}
                return None

            GOAL_KW_MAP = {
                "meta_ammo": (META_AMMO_KEYWORDS, ("offers", "crafts"), 75),
                "armor_plates": (ARMOR_PLATES_KEYWORDS, ("offers", "crafts"), 75),
                "helmets": (HELMETS_KEYWORDS, ("offers", "crafts"), 72),
                "injectors": (INJECTORS_KEYWORDS, ("offers", "crafts"), 72),
                "weapons": (WEAPONS_KEYWORDS, ("offers", "crafts"), 72),
                "gear_crafts": (GEAR_CRAFT_KEYWORDS, ("offers", "crafts"), 70),
            }
            if target_goal in GOAL_KW_MAP:
                kw_tbl, srcs, base_bonus = GOAL_KW_MAP[target_goal]
                best = []
                for tid, d in search_items:
                    td = cat_source.get(tid) or (task_dict if tid == qid else {})
                    for lbl in _task_reward_hits(td, kw_tbl, srcs):
                        best.append((d, lbl, str(td.get("name") or tid)))
                if best:
                    best.sort(key=lambda x: (x[0], x[1]))
                    d0, lbl0, qnm0 = best[0]
                    if d0 == 0:
                        direct_lbls: List[str] = []
                        for d_i, lbl_i, _ in best:
                            if d_i == 0 and lbl_i not in direct_lbls:
                                direct_lbls.append(lbl_i)
                        badge = " · ".join(direct_lbls[:2])
                        detail = f"Desbloquea directamente: {', '.join(direct_lbls)}"
                    else:
                        badge = f"→ {lbl0} (+{d0})"
                        detail = f"Ruta a {lbl0} vía {qnm0} ({d0} paso{'s' if d0 != 1 else ''})"
                    return {"badge": badge, "detail": detail, "steps": d0, "bonus": max(20, base_bonus - d0 * 8)}
                return None

            return None

        GOAL_DEFS = [
            ("all", "Todas"),
            ("kappa", "Kappa"),
            ("containers", "Contenedores"),
            ("meta_ammo", "Municiones"),
            ("armor_plates", "Armaduras y placas"),
            ("helmets", "Cascos y visores"),
            ("injectors", "Inyectores"),
            ("weapons", "Armas"),
            ("gear_crafts", "Equipo y crafts"),
        ]
        goal_counts: Dict[str, int] = {gid: 0 for gid, _ in GOAL_DEFS}

        # Build status lookup for current mode
        status_by_id: Dict[str, str] = {}
        observed_by_id: Dict[str, ConsolidatedQuest] = {}
        for q in self._quests:
            if q.mode.lower() == mode.lower():
                status_by_id[q.quest_id] = q.status
                observed_by_id[q.quest_id] = q

        # Build candidate items based on scope ("active", "completed", or "all")
        candidates: List[Tuple[str, str, str, str, List[str], Optional[bool], Optional[int], str, str, Dict[str, Any]]] = []
        if scope_norm == "active":
            for q in self._quests:
                if q.mode.lower() != mode.lower() or q.status != "Activa":
                    continue
                task = self._get_rich_task(mode, q.quest_id) or {}
                candidates.append(
                    (
                        q.quest_id,
                        q.name,
                        q.trader,
                        q.primary_map,
                        q.maps,
                        q.kappa_required,
                        q.min_level,
                        q.wiki_link,
                        "Activa",
                        task,
                    )
                )
        elif scope_norm == "completed":
            for q in self._quests:
                if q.mode.lower() != mode.lower() or q.status != "Completada" or q.name_source == "Sin catalogo":
                    continue
                task = self._get_rich_task(mode, q.quest_id) or {}
                candidates.append(
                    (
                        q.quest_id,
                        q.name,
                        q.trader,
                        q.primary_map,
                        q.maps,
                        q.kappa_required,
                        q.min_level,
                        q.wiki_link,
                        "Completada",
                        task,
                    )
                )
        else:
            user_faction = self._effective_user_faction(mode=mode)
            seen_ids: set = set()
            for tid, task in cat_source.items():
                seen_ids.add(tid)
                st = status_by_id.get(tid, "Futura")
                if st == "Futura" and not self._task_allowed_for_faction(task, user_faction):
                    continue
                q_obs = observed_by_id.get(tid)
                t_name = str(task.get("name") or (q_obs.name if q_obs else tid))
                trader_nm, pmap, mlist, min_lvl, kappa_r, wlink, _ = self._extract_catalog_meta(mode, tid)
                candidates.append(
                    (
                        tid,
                        t_name,
                        trader_nm,
                        pmap,
                        mlist,
                        kappa_r,
                        min_lvl,
                        wlink,
                        st,
                        task,
                    )
                )
            for q in self._quests:
                if q.mode.lower() == mode.lower() and q.quest_id not in seen_ids and q.name_source != "Sin catalogo":
                    candidates.append(
                        (
                            q.quest_id,
                            q.name,
                            q.trader,
                            q.primary_map,
                            q.maps,
                            q.kappa_required,
                            q.min_level,
                            q.wiki_link,
                            q.status,
                            {},
                        )
                    )

        direct_only = scope_norm in ("all", "completed")
        norm_trader = _normalize_text(trader) if trader else None
        status_rank = {"Activa": 0, "Futura": 1, "Fallida": 2, "Completada": 3}
        ranked: List[Dict[str, Any]] = []

        for qid, qname, qtrader, qpmap, qmaps, qkappa, qminlvl, qwiki, qstatus, task in candidates:
            if norm_trader and norm_trader not in _normalize_text(qtrader):
                continue
            dist_map, direct_unlocks = _downstream_bfs(qid)
            total_unlocks = max(0, len(dist_map) - 1)
            trader_unlocks = list(task.get("traderUnlocks") or [])
            standing_rewards = list(task.get("traderStandingRewards") or [])
            trader_level = int(task.get("traderLevel") or 1)
            has_prereqs = bool(task.get("taskRequirements"))

            goal_counts["all"] += 1
            eval_by_goal: Dict[str, Dict[str, Any]] = {}
            for gid, _ in GOAL_DEFS:
                if gid == "all":
                    continue
                ev_g = _evaluate_goal(qid, qkappa, task, dist_map, gid, direct_only=direct_only)
                if ev_g is not None:
                    goal_counts[gid] += 1
                    eval_by_goal[gid] = ev_g

            goal_eval: Optional[Dict[str, Any]] = None
            goal_badges_list: List[Dict[str, Any]] = []
            if goal_norm != "all":
                goal_eval = eval_by_goal.get(goal_norm)
                if goal_eval is None:
                    continue
                goal_badges_list.append(
                    {
                        "goal_id": goal_norm,
                        "badge": goal_eval["badge"],
                        "detail": goal_eval["detail"],
                        "steps": goal_eval["steps"],
                    }
                )
            else:
                # Surface BOTH direct unlocks and closest upcoming future goal unlocks even when unfiltered!
                # Order: direct Trader/Kappa/item unlocks first, then upcoming unlocks by fewest steps.
                cat_priority = {
                    "containers": 1,
                    "meta_ammo": 2,
                    "armor_plates": 3,
                    "helmets": 4,
                    "weapons": 5,
                    "injectors": 6,
                    "gear_crafts": 7,
                    "kappa": 8,
                }
                highlights: List[Tuple[int, int, int, Dict[str, Any]]] = []
                if trader_unlocks:
                    tr_lbl = f"Trader: {', '.join(trader_unlocks)}"
                    highlights.append(
                        (
                            0,
                            0,
                            0,
                            {
                                "goal_id": "trader",
                                "badge": tr_lbl,
                                "detail": f"Desbloquea comerciante {', '.join(trader_unlocks)}",
                                "steps": 0,
                            },
                        )
                    )
                if qkappa:
                    highlights.append(
                        (
                            0,
                            0,
                            1,
                            {
                                "goal_id": "kappa",
                                "badge": "Kappa",
                                "detail": "Requerida para Contenedor Kappa",
                                "steps": 0,
                            },
                        )
                    )
                for gid, ev_g in eval_by_goal.items():
                    if gid == "kappa" and qkappa:
                        continue
                    st_val = int(ev_g.get("steps") or 0)
                    tier = 0 if st_val == 0 else 1
                    cprio = cat_priority.get(gid, 9)
                    # Direct item unlocks sort right after Kappa; future unlocks sort by fewest steps then category
                    highlights.append(
                        (
                            tier,
                            st_val,
                            cprio + (2 if tier == 0 else 0),
                            {
                                "goal_id": gid,
                                "badge": ev_g["badge"],
                                "detail": ev_g["detail"],
                                "steps": st_val,
                            },
                        )
                    )
                highlights.sort(key=lambda x: (x[0], x[1], x[2], x[3]["badge"]))
                seen_b: set = set()
                for _, _, _, h_obj in highlights:
                    b_txt = str(h_obj["badge"])
                    if b_txt in seen_b:
                        continue
                    seen_b.add(b_txt)
                    goal_badges_list.append(h_obj)

                if goal_badges_list:
                    first_h = goal_badges_list[0]
                    all_details = " · ".join(
                        str(h["detail"]) for h in goal_badges_list if h.get("detail")
                    )
                    goal_eval = {
                        "badge": first_h["badge"],
                        "detail": all_details or first_h["detail"],
                        "steps": first_h["steps"],
                        "bonus": 0,
                    }

            base_score = (
                (50 if trader_unlocks else 0)
                + (20 if qkappa else 0)
                + (total_unlocks * 3)
                + (len(direct_unlocks) * 5)
            )
            score = base_score + (int(goal_eval["bonus"]) if (goal_norm != "all" and goal_eval) else 0)
            ranked.append(
                {
                    "priority_score": score,
                    "quest_id": qid,
                    "name": qname,
                    "status": qstatus,
                    "trader": qtrader,
                    "trader_level": trader_level,
                    "min_level": qminlvl,
                    "primary_map": qpmap,
                    "maps": qmaps,
                    "kappa_required": qkappa,
                    "experience": task.get("experience"),
                    "direct_unlocks": direct_unlocks,
                    "total_chain_unlocks": total_unlocks,
                    "has_prereqs": has_prereqs,
                    "trader_unlocks": trader_unlocks,
                    "trader_standing_rewards": standing_rewards,
                    "goal_badge": goal_eval["badge"] if goal_eval else "",
                    "goal_detail": goal_eval["detail"] if goal_eval else "",
                    "goal_steps": goal_eval["steps"] if goal_eval else None,
                    "goal_badges": goal_badges_list[:4],
                    "goal_extra_count": max(0, len(goal_badges_list) - 2),
                    "wiki_link": qwiki,
                }
            )

        if scope_norm == "all":
            ranked.sort(
                key=lambda x: (
                    status_rank.get(x["status"], 9),
                    -x["priority_score"],
                    -x["total_chain_unlocks"],
                    x["name"],
                )
            )
        elif goal_norm != "all":
            ranked.sort(
                key=lambda x: (
                    x["goal_steps"] if x["goal_steps"] is not None else 99,
                    -x["priority_score"],
                    -x["total_chain_unlocks"],
                    x["name"],
                )
            )
        else:
            ranked.sort(
                key=lambda x: (
                    -x["priority_score"],
                    -x["total_chain_unlocks"],
                    x["name"],
                )
            )

        return {
            "mode": mode,
            "scope": scope_norm,
            "goal": goal_norm,
            "available_goals": [
                {"id": gid, "label": glabel, "count": goal_counts[gid]}
                for gid, glabel in GOAL_DEFS
            ],
            "rich_catalog_loaded": len(cat_source) > 0,
            "total_active_considered": len(ranked),
            "prioritized": ranked[:limit],
        }

    def quest_unlock_route(
        self,
        quest_id: str,
        mode: str = "Regular",
        player_level: Optional[int] = None,
        player_prestige: Optional[int] = None,
    ) -> Dict[str, Any]:
        """Compute prerequisite chain AND downstream unlocks/rewards for a target quest."""
        from collections import deque

        own_key = MODE_TO_CATALOG_KEY.get(mode, "regular")
        cat_source = self.rich_catalogs_by_mode.get(own_key) or self.rich_catalog
        target = cat_source.get(quest_id)
        if not target:
            raise KeyError(f"Mision no encontrada en catalogo {mode}: {quest_id}")

        status_by_id = {
            q.quest_id: q.status
            for q in self._quests
            if q.mode.lower() == mode.lower()
        }

        if player_level is None or player_prestige is None:
            try:
                cfg_acc = load_config()
                prof_acc = get_mode_account_profile(cfg_acc, mode)
                if player_level is None:
                    player_level = int(prof_acc.get("level") or 0)
                if player_prestige is None:
                    player_prestige = int(prof_acc.get("prestige") or 0)
            except Exception:  # noqa: BLE001
                player_level = int(player_level or 0)
                player_prestige = int(player_prestige or 0)
        eff_level = int(player_level or 0)
        eff_prestige = int(player_prestige or 0)

        # 1. Backward prerequisites (topological order from earliest prereq to target)
        visited: set = set()
        ordered_ids: List[str] = []

        def _dfs(tid: str) -> None:
            if tid in visited:
                return
            visited.add(tid)
            t = cat_source.get(tid) or {}
            for req in t.get("taskRequirements") or []:
                if not isinstance(req, dict):
                    continue
                req_id = req.get("task_id")
                if not req_id and isinstance(req.get("task"), dict):
                    req_id = req["task"].get("id")
                if req_id and str(req_id) in cat_source:
                    _dfs(str(req_id))
            ordered_ids.append(tid)

        _dfs(quest_id)

        steps: List[Dict[str, Any]] = []
        remaining = 0
        prereq_remaining = 0
        for tid in ordered_ids:
            t = cat_source.get(tid) or {}
            st = status_by_id.get(tid, "Futura")
            is_target = tid == quest_id
            if st != "Completada":
                remaining += 1
                if not is_target:
                    prereq_remaining += 1
            steps.append(
                {
                    "quest_id": tid,
                    "name": str(t.get("name") or tid),
                    "trader": str((t.get("trader") or {}).get("name") or "Desconocido"),
                    "trader_level": int(t.get("traderLevel") or 1),
                    "min_level": t.get("minPlayerLevel"),
                    "primary_map": str((t.get("map") or {}).get("name") or "Sin mapa unico"),
                    "status": st,
                    "is_target": is_target,
                    "wiki_link": str(t.get("wikiLink") or ""),
                }
            )

        # 2. Forward downstream chain (what completing this quest unlocks!)
        dependents: Dict[str, List[str]] = defaultdict(list)
        for tid, t in cat_source.items():
            for req in t.get("taskRequirements") or []:
                if not isinstance(req, dict):
                    continue
                req_id = req.get("task_id")
                if not req_id and isinstance(req.get("task"), dict):
                    req_id = req["task"].get("id")
                if req_id:
                    dependents[str(req_id)].append(tid)

        down_dist: Dict[str, int] = {}
        dq: deque = deque([(quest_id, 0)])
        seen_down = {quest_id}
        while dq:
            curr, d = dq.popleft()
            for nxt in dependents.get(curr, []):
                if nxt not in seen_down:
                    seen_down.add(nxt)
                    down_dist[nxt] = d + 1
                    dq.append((nxt, d + 1))

        downstream_steps: List[Dict[str, Any]] = []
        for tid, dist_val in sorted(
            down_dist.items(),
            key=lambda kv: (kv[1], str((cat_source.get(kv[0]) or {}).get("name") or kv[0])),
        ):
            t = cat_source.get(tid) or {}
            downstream_steps.append(
                {
                    "quest_id": tid,
                    "name": str(t.get("name") or tid),
                    "trader": str((t.get("trader") or {}).get("name") or "Desconocido"),
                    "trader_level": int(t.get("traderLevel") or 1),
                    "primary_map": str((t.get("map") or {}).get("name") or "Sin mapa unico"),
                    "status": status_by_id.get(tid, "Futura"),
                    "steps_away": dist_val,
                    "kappa_required": bool(t.get("kappaRequired")),
                }
            )

        # 3. Direct unlocks/rewards on this quest itself (offers, crafts, non-currency items, trader unlocks)
        direct_rewards: List[str] = []
        for tr_u in target.get("traderUnlocks") or []:
            direct_rewards.append(f"Comerciante: {tr_u}")
        for ou in target.get("offerUnlocks") or []:
            nm = str(ou.get("name") or "")
            if nm:
                tr_nm = str(ou.get("trader") or "")
                lvl = int(ou.get("level") or 1)
                tag = f"Compra ({tr_nm} LL{lvl}): {nm}" if tr_nm else f"Compra (LL{lvl}): {nm}"
                if tag not in direct_rewards:
                    direct_rewards.append(tag)
        for cu in target.get("craftUnlocks") or []:
            nm = str(cu.get("name") or "")
            if nm:
                tag = f"Craft (Nv.{int(cu.get('level') or 1)}): {nm}"
                if tag not in direct_rewards:
                    direct_rewards.append(tag)
        for rit in target.get("rewardItems") or []:
            nm = str(rit.get("name") or "")
            if nm and nm.lower() not in ("roubles", "dollars", "euros"):
                cnt = int(rit.get("count") or 1)
                tag = f"Recompensa: {nm}" + (f" x{cnt}" if cnt > 1 else "")
                if tag not in direct_rewards:
                    direct_rewards.append(tag)

        # Build explicit unlock conditions + evaluate whether each requirement is already met!
        target_status = status_by_id.get(quest_id, "Futura")
        target_already_unlocked = target_status in ("Activa", "Completada", "Fallida")

        max_unlocked_ll: Dict[str, int] = defaultdict(lambda: 1)
        completed_by_trader_ll: Dict[Tuple[str, int], int] = defaultdict(int)
        for tid, t in cat_source.items():
            st_t = status_by_id.get(tid)
            if st_t not in ("Activa", "Completada", "Fallida"):
                continue
            tr_nm = str((t.get("trader") or {}).get("name") or "").strip().lower()
            tr_lv = int(t.get("traderLevel") or 1)
            if tr_nm:
                if tr_lv > max_unlocked_ll[tr_nm]:
                    max_unlocked_ll[tr_nm] = tr_lv
                if st_t == "Completada":
                    for lv in range(1, tr_lv + 1):
                        completed_by_trader_ll[(tr_nm, lv)] += 1

        ll_count_re = re.compile(
            r"^Completar\s+(\d+)\s+misi[oó]n(?:es)?\s+LL(\d+)\s+de\s+(.+)$",
            re.IGNORECASE,
        )
        prestige_re = re.compile(r"^Prestigio\s+(\d+)$", re.IGNORECASE)

        unlock_conditions: List[str] = []
        unlock_condition_items: List[Dict[str, Any]] = []
        tr_name_t = str((target.get("trader") or {}).get("name") or "")
        tr_ll_t = int(target.get("traderLevel") or 1)
        if tr_ll_t > 1 and tr_name_t:
            lbl = f"{tr_name_t} LL{tr_ll_t}"
            unlock_conditions.append(lbl)
            unlock_condition_items.append(
                {
                    "label": lbl,
                    "met": bool(
                        target_already_unlocked
                        or max_unlocked_ll.get(tr_name_t.strip().lower(), 1) >= tr_ll_t
                    ),
                }
            )
        min_pl = target.get("minPlayerLevel")
        if min_pl and int(min_pl) > 0:
            lbl = f"Nivel PMC ≥ {int(min_pl)}"
            unlock_conditions.append(lbl)
            unlock_condition_items.append(
                {
                    "label": lbl,
                    "met": bool(target_already_unlocked or eff_level >= int(min_pl)),
                }
            )
        for ex in target.get("extraRequirements") or []:
            ex_s = str(ex).strip()
            if not ex_s or ex_s in unlock_conditions:
                continue
            unlock_conditions.append(ex_s)
            is_met = target_already_unlocked
            if not is_met:
                m_ll = ll_count_re.match(ex_s)
                if m_ll:
                    req_cnt = int(m_ll.group(1))
                    req_ll = int(m_ll.group(2))
                    req_tr = m_ll.group(3).strip().lower()
                    is_met = completed_by_trader_ll.get((req_tr, req_ll), 0) >= req_cnt
                else:
                    m_pr = prestige_re.match(ex_s)
                    if m_pr:
                        is_met = eff_prestige >= int(m_pr.group(1))
            unlock_condition_items.append({"label": ex_s, "met": bool(is_met)})

        # 4. Formatted objectives of this target quest itself (for quick reference inside "Ver ruta")
        route_objectives: List[Dict[str, Any]] = []
        for o in target.get("objectives") or []:
            if not isinstance(o, dict):
                continue
            otype = str(o.get("type") or "")
            desc_o = str(o.get("description") or otype).strip()
            if not desc_o:
                continue
            o_maps: List[str] = []
            for mp in o.get("maps") or []:
                m_raw = str(mp.get("name") or "") if isinstance(mp, dict) else str(mp or "")
                m_norm = normalize_map_name(m_raw)
                if m_norm and m_norm not in o_maps:
                    o_maps.append(m_norm)
            o_keys: List[str] = []
            for kgrp in o.get("requiredKeys") or []:
                glist = kgrp if isinstance(kgrp, list) else [kgrp]
                for kitem in glist:
                    kn = str(kitem.get("name") or "") if isinstance(kitem, dict) else str(kitem or "")
                    if kn and kn not in o_keys:
                        o_keys.append(kn)
            marker_obj = o.get("markerItem")
            marker_nm = (
                str(marker_obj.get("name") or "")
                if isinstance(marker_obj, dict)
                else ""
            )
            plant_items: List[str] = []
            if otype == "plantItem":
                pitems = [it for it in (o.get("items") or []) if isinstance(it, dict) and it.get("name")]
                if len(pitems) == 1:
                    plant_items.append(str(pitems[0]["name"]))
                elif len(pitems) > 1:
                    names_p = [str(it["name"]) for it in pitems]
                    first_word = names_p[0].split()[0] if names_p[0].split() else ""
                    if first_word and all(n.lower().startswith(first_word.lower()) for n in names_p):
                        plant_items.append(f"{first_word} (cualquier tipo)")
                    else:
                        plant_items.append(" / ".join(names_p[:2]) + (f" (+{len(names_p) - 2})" if len(names_p) > 2 else ""))
            flare_nm = ""
            dlow = desc_o.lower()
            if otype == "useItem" and "flare" in dlow:
                if "red" in dlow:
                    flare_nm = "RSP-30 reactive signal cartridge (Red)"
                elif "yellow" in dlow:
                    flare_nm = "RSP-30 reactive signal cartridge (Yellow)"
                elif "green" in dlow:
                    flare_nm = "RSP-30 reactive signal cartridge (Green)"
                else:
                    flare_nm = "Signal flare cartridge"
            elif otype == "extract" and "(flare)" in dlow:
                flare_nm = "RSP-30 reactive signal cartridge (Green)"
            route_objectives.append(
                {
                    "type": otype,
                    "description": desc_o,
                    "optional": bool(o.get("optional", False)),
                    "found_in_raid": bool(o.get("foundInRaid", False)),
                    "count": int(o.get("count") or 1),
                    "maps": o_maps,
                    "keys": o_keys,
                    "marker": marker_nm,
                    "plant_items": plant_items,
                    "flare": flare_nm,
                }
            )

        prereq_total = max(0, len(steps) - 1)
        return {
            "mode": mode,
            "target_quest_id": quest_id,
            "target_name": str(target.get("name") or quest_id),
            "target_status": target_status,
            "trader": tr_name_t,
            "trader_level": tr_ll_t,
            "primary_map": str((target.get("map") or {}).get("name") or "Sin mapa unico"),
            "wiki_link": str(target.get("wikiLink") or ""),
            "min_level": min_pl,
            "unlock_conditions": unlock_conditions,
            "unlock_condition_items": unlock_condition_items,
            "objectives": route_objectives,
            "has_prereqs": prereq_total > 0,
            "prereq_total": prereq_total,
            "prereq_remaining": prereq_remaining,
            "total_steps": len(steps),
            "remaining_steps": remaining,
            "steps": steps,
            "downstream_count": len(downstream_steps),
            "downstream_steps": downstream_steps[:25],
            "direct_rewards": direct_rewards[:12],
        }

    def recent_progress(
        self,
        days: int = 7,
        mode: Optional[str] = None,
        reference_date: Optional[str] = None,
    ) -> Dict[str, Any]:
        """Summarize events within the last `days` relative to latest event or reference_date."""
        parsed_events: List[Tuple[datetime, Dict[str, Any]]] = []
        for ev in self.snapshot.events:
            if mode and str(ev.get("Modo", "")).lower() != mode.lower():
                continue
            if not self._event_in_active_cycle(ev):
                continue
            dt = parse_log_datetime(str(ev.get("FechaLog", "")))
            if dt is not None:
                parsed_events.append((dt, ev))

        if not parsed_events:
            return {
                "mode": mode or "ALL",
                "days": days,
                "window_start": None,
                "window_end": None,
                "counts": {"Aceptada": 0, "Completada": 0, "Fallida": 0},
                "events": [],
            }

        if reference_date:
            ref_dt = parse_log_datetime(reference_date) or max(dt for dt, _ in parsed_events)
        else:
            ref_dt = max(dt for dt, _ in parsed_events)

        cutoff = ref_dt - timedelta(days=days)
        in_window = [
            (dt, ev) for dt, ev in parsed_events if cutoff <= dt <= ref_dt
        ]
        in_window.sort(key=lambda item: item[0], reverse=True)

        counts = {"Aceptada": 0, "Completada": 0, "Fallida": 0}
        timeline: List[Dict[str, Any]] = []
        for dt, ev in in_window:
            ev_mode = str(ev.get("Modo", ""))
            qid = str(ev.get("MisionID", ""))
            ev_name = str(ev.get("Evento", ""))
            qname, qname_src = self._resolve_name(ev_mode, qid)
            # Ignore non-catalog operational (daily/weekly) quests in recent activity
            if self.rich_catalog and qname_src == "Sin catalogo":
                continue
            if ev_name in counts:
                counts[ev_name] += 1
            q_obj = self._by_mode_and_id.get((ev_mode, qid))
            timeline.append(
                {
                    "fecha": str(ev.get("FechaLog", "")),
                    "mode": ev_mode,
                    "evento": ev_name,
                    "quest_id": qid,
                    "quest_name": qname,
                    "trader": q_obj.trader if q_obj else "Desconocido",
                    "primary_map": q_obj.primary_map if q_obj else "Sin mapa",
                }
            )

        return {
            "mode": mode or "ALL",
            "days": days,
            "window_start": cutoff.strftime("%Y-%m-%d %H:%M:%S"),
            "window_end": ref_dt.strftime("%Y-%m-%d %H:%M:%S"),
            "total_events_in_window": len(timeline),
            "counts": counts,
            "events": timeline,
        }

    def quest_detail(
        self, query: str, mode: Optional[str] = None
    ) -> Dict[str, Any]:
        """Lookup a quest by exact ID or case-insensitive name substring."""
        norm = _normalize_text(query)
        matches: List[ConsolidatedQuest] = []
        for q in self._quests:
            if mode and q.mode.lower() != mode.lower():
                continue
            if q.quest_id.lower() == query.strip().lower() or norm in _normalize_text(q.name):
                matches.append(q)

        if not matches:
            return {"query": query, "found": False, "matches": []}

        detailed = []
        for q in matches[:10]:
            d = q.to_compact_dict(include_objectives=True)
            d["name_source"] = q.name_source
            d["first_seen"] = q.first_seen
            d["profiles"] = q.profiles
            d["route_categories"] = q.route_categories
            d["event_history"] = [
                {
                    "fecha": e.get("FechaLog"),
                    "tipo": e.get("Tipo"),
                    "evento": e.get("Evento"),
                    "categoria_ruta": e.get("CategoriaRuta"),
                }
                for e in q.events
            ]
            detailed.append(d)

        return {"query": query, "found": True, "count": len(matches), "matches": detailed}

    def export_brief_markdown(self, mode: Optional[str] = None) -> str:
        """Render a compact, portable Markdown brief usable by ANY AI chat."""
        summary = self.get_summary()
        lines: List[str] = [
            "# TARKOIDE — Estado Consolidado del Jugador",
            "",
            f"- **Snapshot SHA-256:** `{summary['snapshot_sha256'][:16]}...`",
            f"- **Eventos históricos totales:** `{summary['total_events']}`",
            f"- **Recibo Sheets verificado:** `{'Sí' if summary['sheets_receipt_verified'] else 'No'}`"
            + (
                f" (`{summary['sheets_imported_utc']}`)"
                if summary["sheets_imported_utc"]
                else ""
            ),
            f"- **Catálogo enriquecido tarkov.dev:** `{'Cargado (' + str(summary['rich_catalog_tasks']) + ' misiones)' if summary['rich_catalog_loaded'] else 'Solo nombres locales'}`",
            "",
        ]

        target_modes = [mode] if mode else sorted(summary["modes"].keys())
        for m in target_modes:
            minfo = summary["modes"].get(m)
            if not minfo:
                continue
            sc = minfo["status_counts"]
            lines.extend(
                [
                    f"## Modo: {m}",
                    f"- Eventos: **{minfo['events']}** | Misiones observadas: **{minfo['distinct_quests_observed']}**",
                    f"- Activas: **{sc.get('Activa', 0)}** | Completadas: **{sc.get('Completada', 0)}** | Fallidas: **{sc.get('Fallida', 0)}**",
                    f"- Rango de logs: `{minfo['first_event']}` → `{minfo['last_event']}`",
                    "",
                ]
            )
            plan = self.plan_raid(mode=m)
            if plan["maps_ranked"]:
                lines.append("### Misiones activas agrupadas por mapa")
                for mgroup in plan["maps_ranked"]:
                    qnames = ", ".join(q["name"] for q in mgroup["quests"])
                    lines.append(
                        f"- **{mgroup['map']} ({mgroup['active_quest_count']}):** {qnames}"
                    )
                lines.append("")
            if plan["any_map_or_unmapped_quests"]:
                qnames = ", ".join(q["name"] for q in plan["any_map_or_unmapped_quests"])
                lines.append(
                    f"- **Sin mapa específico ({len(plan['any_map_or_unmapped_quests'])}):** {qnames}"
                )
                lines.append("")

        return "\n".join(lines).strip() + "\n"
