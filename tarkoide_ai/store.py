"""Read-only data store for TARKOIDE evidence, name catalogs, and tarkov.dev metadata.

Strict safety guarantees:
- NEVER modifies TarkoideSync, TarkoideCorePreview, or game logs.
- Verifies SHA-256 hashes of TarkoideSync snapshot and name catalog files (fail-closed).
- Works fully offline using TarkoideSync JSON files; optionally enriches from tarkov.dev public API.
"""

from __future__ import annotations

import hashlib
import json
import os
import re
import string
import time
import urllib.error
import urllib.request
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

SNAPSHOT_RE = re.compile(r"^tarkoide2-seguimiento-([0-9a-f]{64})\.json$")
NAMES_RE = re.compile(
    r"^tarkoide2-nombres-(regular|pvp-season|pve)-(\d{8}T\d{9}Z)-([0-9a-f]{64})\.json$"
)
RECEIPT_RE = re.compile(r"^tarkoide2-recibo-([0-9a-f]{64})\.json$")

TARKOV_DEV_JSON_BASE = "https://json.tarkov.dev"
CATALOG_SCHEMA_VERSION = 3

# Canonical map aliases: collapse duplicate EFT sub-queues into their main map
MAP_CANONICAL_ALIASES: Dict[str, str] = {
    "Night Factory": "Factory",
    "Ground Zero 21+": "Ground Zero",
    "Ground Zero Tutorial": "Ground Zero",
    "The Lab (Dark)": "The Lab",
}

# Verified EFT 1.0 upstream data patches audited directly against the official EFT Wiki:
# - Vitamins (5b478f68...): chemical container moved to Factory (unlocked), upstream still attached Shoreline W112 key.
# - Golden Swag (5979ef79...): stash regular Zibbo moved to Dorm room 303, upstream still attached Trailer park cabin key.
# - Chemical - Part 1 (5979fc26...): folder is in the unlocked blue train car; Dorm 220 key is handed over in Pt 1 and opens door in Pt 2.
# - Work Smarter (675c1cf4...): secret exfil is on Customs only; upstream attached bogus The Labyrinth map.
# - Counteraction (61a61c08...): description includes Reserve; upstream omitted Reserve map ID.
# - Belka and Strelka (675c3507...): missing Customs map on flare extract objective.
# - Missing required keys verified in EFT Wiki Initial Equipment / Related Quest Items tables:
#   Between Two Fires, Debtor, Following the Bread Crumbs, Health Care Privacy - Part 6,
#   Hidden Layer, Offensive Reconnaissance, Hypotheses Testing, Saving the Mole,
#   Beneath The Streets, Quality Standard.
EFT_1_0_OBJECTIVE_PATCHES: Dict[str, Dict[str, Any]] = {
    "5b478f6886f774464201225a": {
        "maps": ["55f2d3fd4bdc2d5f408b4567"],  # Factory only
        "requiredKeys": [],
    },
    "5979ef7986f77431307dc514": {
        "requiredKeys": [["593aa4be86f77457f56379f8"]],  # Dorm room 303 key
    },
    "5979fc2686f77426d702a0f2": {
        "requiredKeys": [],  # Unlocked train car on Customs
    },
    "675c1cf4a757ddd00404f0a6": {
        "maps": ["56f40101d2720b2a4d8b45d6"],  # Customs only
    },
    "61a61c085d06a344766f3a29": {
        "add_maps": ["5704e5fad2720bc05b8b4567"],  # Add missing Reserve
    },
    "675c3507a06634b5110e3c1a": {
        "maps": ["56f40101d2720b2a4d8b45d6"],  # Belka and Strelka: Customs (Railroad Passage Flare)
    },
    "6658eb28849643547f210708": {
        "requiredKeys": [["664d4b0103ef2c61246afb56"]],  # Between Two Fires: Dorm overseer key
    },
    "6a5a9710671cbfe928bbfde2": {
        "requiredKeys": [["63a39fc0af870e651d58e6ae"]],  # Debtor: Chekannaya 15 apartment key
    },
    "639ae49a5e3c9b787264d675": {
        "requiredKeys": [["5c1e2a1e86f77431ea0ea84c"]],  # Following the Bread Crumbs: Labs manager's office room key
    },
    "6a6070549ba7daf0a3ca7ae9": {
        "requiredKeys": [["5efde6b4f5448336730dbd61"]],  # Health Care Privacy - Part 6: Keycard with a blue marking
    },
    "67dbdd4d6a2e4b8e002b647d": {
        "requiredKeys": [["679b9716597ba2ed120c3d3f"]],  # Hidden Layer: Knossos LLC facility key
    },
    "67dbe0f532ff08bfa13237a8": {
        "maps": ["5704e554d2720bac5b8b456e", "6733700029c367a3d40b02af"],  # Offensive Reconnaissance: Shoreline -> Labyrinth
        "requiredKeys": [
            ["679b9716597ba2ed120c3d3f"],  # Knossos LLC facility key
            ["679b9819a2f2dd4da9023512"],  # Labrys access keycard
        ],
    },
    "67dbe16ece16a02860ed9d33": {
        "requiredKeys": [["679b9819a2f2dd4da9023512"]],  # Hypotheses Testing: Labrys access keycard
    },
    "6575a64d3fc09bdfb38b713d": {
        "requiredKeys": [["658199aa38c79576a2569e13"]],  # Saving the Mole: TerraGroup science office key
    },
    "66aba85403e0ee310104287a": {
        "requiredKeys": [["5c94bbff86f7747ee735c08f"]],  # Beneath The Streets: TerraGroup Labs access keycard
    },
    "6672e47f25ab92726912c3e5": {
        "requiredKeys": [["5c94bbff86f7747ee735c08f"]],  # Quality Standard: TerraGroup Labs access keycard
    },
}

_GENERIC_HANDOVER_DESCS = {
    "hand over the items",
    "hand over the item",
    "hand over the found in raid items",
    "hand over the found in raid item",
    "hand over the fabrics",
    "hand over the flash drives",
    "hand over usd",
    "hand over eur",
    "hand over rub",
    "find the items in raid",
    "find the item in raid",
    "locate and obtain any item that could help with the investigation",
}


def normalize_map_name(name: str) -> str:
    cleaned = str(name or "").strip()
    return MAP_CANONICAL_ALIASES.get(cleaned, cleaned)


def enrich_objective_description(
    otype: str,
    desc: str,
    items: List[Dict[str, Any]],
    count: Any = None,
) -> str:
    """Turn generic EFT objective texts ('Hand over the items') into clear item + quantity lines."""
    text = str(desc or "").strip()
    qty = 0
    try:
        qty = int(count or 0)
    except (TypeError, ValueError):
        qty = 0

    unique_names: List[str] = []
    for it in items or []:
        nm = str(it.get("name") or "").strip() if isinstance(it, dict) else str(it).strip()
        if nm and nm not in unique_names:
            unique_names.append(nm)

    if otype in ("giveItem", "findItem") and unique_names:
        low = text.lower().rstrip(".")
        is_generic = low in _GENERIC_HANDOVER_DESCS or (
            len(unique_names) == 1
            and len(text) < 32
            and low.startswith(("hand over ", "find "))
            and unique_names[0].lower()[:5] not in low
        )
        if is_generic:
            if len(unique_names) == 1:
                item_lbl = unique_names[0]
            elif len(unique_names) <= 3:
                item_lbl = " / ".join(unique_names)
            else:
                item_lbl = f"{unique_names[0]} (+{len(unique_names) - 1} opciones)"
            prefix = "Hand over" if otype == "giveItem" else "Find in raid"
            if qty > 1:
                qty_str = f"{qty:,}" if qty >= 1000 else str(qty)
                return f"{prefix}: {item_lbl} (x{qty_str})"
            return f"{prefix}: {item_lbl}"

    # Append quantity when count > 1 and the text doesn't already contain that number
    if qty > 1 and otype in ("giveItem", "findItem", "plantItem", "shoot"):
        qty_plain = str(qty)
        qty_comma = f"{qty:,}"
        if qty_plain not in text and qty_comma not in text:
            return f"{text} (x{qty_comma if qty >= 1000 else qty_plain})"
    return text

# Official EFT 1.0 trader loyalty-tier quest completion counters (`otherRequirements.globalVariable`)
EFT_GLOBAL_VAR_LL: Dict[str, Tuple[str, int]] = {
    # Prapor
    "6a20540cf1b67a977cc5a088": ("Prapor", 1),
    "6a2688488bba18e0b0187a04": ("Prapor", 2),
    "6a32651a811905ed0cac0973": ("Prapor", 3),
    "6a326525789ae12ecb0b2807": ("Prapor", 4),
    # Therapist
    "6a4e4ab3ecd1145894d00990": ("Therapist", 1),
    "6a4e4aed3ded7a18126603f6": ("Therapist", 2),
    "6a4e4b28629dc64c4001967c": ("Therapist", 3),
    "6a56925b1c30ba5a77c7c518": ("Therapist", 4),
    # Skier
    "6a59f3ba06c8949abad30871": ("Skier", 1),
    "6a5a111de1f417ac80a163e5": ("Skier", 2),
    "6a5a115181116e807b55f258": ("Skier", 3),
    "6a5a1192efde11cc7105b18f": ("Skier", 4),
    # Peacekeeper
    "6a5ba40fe5c4eaef5610f232": ("Peacekeeper", 1),
    "6a5ba450a7851e16ce0bde44": ("Peacekeeper", 2),
    "6a5ba48b8cfd0bddb3d4d2e1": ("Peacekeeper", 3),
    "6a5ba4c57cbb93b629051591": ("Peacekeeper", 4),
    # Mechanic
    "6a3171c927ca9591bf4db1c4": ("Mechanic", 1),
    "6a3c0fefbea2d2ad581c090b": ("Mechanic", 2),
    "6a3cf95c6b35530c4a4f532e": ("Mechanic", 3),
    "6a3d1c0990e9ffe15463e961": ("Mechanic", 4),
    # Ragman
    "6a4b339f18db62e03b4f7ded": ("Ragman", 1),
    "6a4b4e6a30dac4b01af220aa": ("Ragman", 2),
    "6a4b9c9a60b56d421cceea18": ("Ragman", 3),
    # Jaeger
    "6a43a01ccc83aceedd35f09c": ("Jaeger", 1),
    "6a43a095bfef0cd74c298963": ("Jaeger", 2),
    "6a43a13633c97d216dfc85de": ("Jaeger", 3),
    "6a43a16dde81644a7951f31b": ("Jaeger", 4),
}


class IntegrityError(ValueError):
    """Raised when a TARKOIDE snapshot or catalog fails SHA-256 or schema checks."""


@dataclass
class LoadedSnapshot:
    source_type: str  # "sync_snapshot" | "local_core"
    source_path: str
    snapshot_sha256: str
    core_sha256: str
    registro_sha256: str
    total_events: int
    cycles: List[Dict[str, Any]]
    events: List[Dict[str, Any]]
    receipt: Optional[Dict[str, Any]] = None


@dataclass
class NameCatalog:
    mode: str  # "regular" | "pvp-season" | "pve"
    captured_utc: str
    sha256: str
    names: Dict[str, str] = field(default_factory=dict)


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest().lower()


def sha256_file(path: Path) -> Tuple[str, bytes]:
    raw = path.read_bytes()
    return sha256_bytes(raw), raw


def _windows_drive_candidates(subpath: str) -> List[Path]:
    found: List[Path] = []
    for letter in string.ascii_uppercase:
        root = Path(f"{letter}:\\")
        if not root.exists():
            continue
        for drive_dir in ("Mi unidad", "My Drive"):
            candidate = root / drive_dir / subpath
            if candidate.is_dir():
                found.append(candidate)
    return found


def find_sync_folder(explicit_path: Optional[str] = None) -> Optional[Path]:
    """Locate the read-only TarkoideSync folder."""
    if explicit_path:
        p = Path(explicit_path)
        return p if p.is_dir() else None

    env_dir = os.environ.get("TARKOIDE_SYNC_DIR")
    if env_dir:
        p = Path(env_dir)
        if p.is_dir():
            return p

    candidates = _windows_drive_candidates("TarkoideSync")
    return candidates[0] if candidates else None


def find_core_folder(explicit_path: Optional[str] = None) -> Optional[Path]:
    """Locate local TarkoideCorePreview folder if present."""
    if explicit_path:
        p = Path(explicit_path)
        return p if p.is_dir() else None

    env_dir = os.environ.get("TARKOIDE_CORE_DIR")
    if env_dir:
        p = Path(env_dir)
        if p.is_dir():
            return p

    local_app = os.environ.get("LOCALAPPDATA")
    if local_app:
        p = Path(local_app) / "TarkoideCorePreview"
        if p.is_dir():
            return p
    return None


def default_cache_dir() -> Path:
    env_cache = os.environ.get("TARKOIDE_AI_CACHE_DIR")
    if env_cache:
        return Path(env_cache)
    local_app = os.environ.get("LOCALAPPDATA")
    if local_app:
        return Path(local_app) / "TarkoideAI" / "catalog_cache"
    return Path.home() / ".cache" / "tarkoide_ai"


def _validate_snapshot_doc(doc: Dict[str, Any]) -> None:
    if not isinstance(doc, dict):
        raise IntegrityError("Snapshot JSON debe ser un objeto.")
    if doc.get("Esquema") != 1:
        raise IntegrityError(f"Esquema de snapshot no soportado: {doc.get('Esquema')!r}")
    events = doc.get("Eventos")
    if not isinstance(events, list):
        raise IntegrityError("Snapshot sin lista de Eventos.")
    total = doc.get("TotalEventos")
    if total != len(events):
        raise IntegrityError(
            f"Conteo TotalEventos ({total}) no coincide con Eventos ({len(events)})."
        )


def load_snapshot_file(path: Path, sync_folder: Optional[Path] = None) -> LoadedSnapshot:
    """Load and SHA-256 verify a single tarkoide2-seguimiento-<sha256>.json file."""
    match = SNAPSHOT_RE.match(path.name)
    digest, raw = sha256_file(path)
    if match:
        expected_hash = match.group(1)
        if digest != expected_hash:
            raise IntegrityError(
                f"SHA-256 invalido para {path.name}: esperado {expected_hash}, calculado {digest}"
            )
    doc = json.loads(raw.decode("utf-8-sig"))
    _validate_snapshot_doc(doc)

    receipt: Optional[Dict[str, Any]] = None
    folder = sync_folder or path.parent
    receipt_path = folder / f"tarkoide2-recibo-{digest}.json"
    if receipt_path.is_file():
        try:
            r_doc = json.loads(receipt_path.read_text(encoding="utf-8-sig"))
            if r_doc.get("SnapshotSHA256") == digest:
                receipt = r_doc
        except (OSError, json.JSONDecodeError):
            receipt = None

    return LoadedSnapshot(
        source_type="sync_snapshot",
        source_path=str(path),
        snapshot_sha256=digest,
        core_sha256=str(doc.get("CoreSHA256", "")),
        registro_sha256=str(doc.get("RegistroSHA256", "")),
        total_events=int(doc["TotalEventos"]),
        cycles=list(doc.get("Ciclos", [])),
        events=list(doc["Eventos"]),
        receipt=receipt,
    )


def load_latest_snapshot(sync_folder: Path) -> LoadedSnapshot:
    """Find and load the latest verified snapshot in TarkoideSync."""
    candidates: List[Tuple[int, float, LoadedSnapshot]] = []
    errors: List[str] = []

    for entry in sorted(sync_folder.iterdir()):
        if not entry.is_file() or not SNAPSHOT_RE.match(entry.name):
            continue
        try:
            snap = load_snapshot_file(entry, sync_folder=sync_folder)
            candidates.append((snap.total_events, entry.stat().st_mtime, snap))
        except Exception as exc:  # noqa: BLE001
            errors.append(f"{entry.name}: {exc}")

    if not candidates:
        detail = "; ".join(errors) if errors else "sin archivos tarkoide2-seguimiento-*.json"
        raise FileNotFoundError(
            f"No se encontro ningun snapshot valido en {sync_folder} ({detail})"
        )

    candidates.sort(key=lambda item: (item[0], item[1]), reverse=True)
    return candidates[0][2]


def load_name_catalogs(sync_folder: Path) -> Dict[str, NameCatalog]:
    """Load latest verified tarkoide2-nombres-*.json per mode (parity with Sync2 v16)."""
    latest: Dict[str, Tuple[str, str, Path]] = {}
    for entry in sync_folder.iterdir():
        if not entry.is_file():
            continue
        m = NAMES_RE.match(entry.name)
        if not m:
            continue
        mode, utc_stamp, expected_hash = m.group(1), m.group(2), m.group(3)
        prev = latest.get(mode)
        if prev is None or utc_stamp > prev[0]:
            latest[mode] = (utc_stamp, expected_hash, entry)

    catalogs: Dict[str, NameCatalog] = {}
    for mode, (_, expected_hash, path) in latest.items():
        digest, raw = sha256_file(path)
        if digest != expected_hash:
            raise IntegrityError(
                f"SHA-256 invalido en catalogo {path.name}: esperado {expected_hash}, calculado {digest}"
            )
        doc = json.loads(raw.decode("utf-8-sig"))
        names: Dict[str, str] = {}
        for q in doc.get("Misiones", []):
            qid = q.get("Id")
            qname = q.get("Nombre")
            if isinstance(qid, str) and isinstance(qname, str):
                names[qid] = qname
        catalogs[mode] = NameCatalog(
            mode=mode,
            captured_utc=str(doc.get("CapturadoUTC", "")),
            sha256=digest,
            names=names,
        )
    return catalogs


def _http_get_json(url: str, timeout_seconds: int = 20) -> Any:
    req = urllib.request.Request(
        url,
        headers={
            "Accept": "application/json",
            "User-Agent": "TARKOIDE-AI/0.1 (local progress assistant)",
        },
        method="GET",
    )
    with urllib.request.urlopen(req, timeout=timeout_seconds) as resp:
        return json.loads(resp.read().decode("utf-8"))


def _extract_dict_map(doc: Any) -> Dict[str, str]:
    if not isinstance(doc, dict):
        return {}
    for candidate in (doc.get("data"), doc.get("translations"), doc):
        if isinstance(candidate, dict):
            result = {k: v for k, v in candidate.items() if isinstance(v, str)}
            if result:
                return result
    return {}


def _extract_collection(doc: Any, key: str) -> List[Dict[str, Any]]:
    if isinstance(doc, list):
        return [x for x in doc if isinstance(x, dict)]
    if not isinstance(doc, dict):
        return []
    for candidate in (
        (doc.get("data") or {}).get(key) if isinstance(doc.get("data"), dict) else None,
        doc.get(key),
        doc.get("data"),
    ):
        if isinstance(candidate, list):
            return [x for x in candidate if isinstance(x, dict)]
        if isinstance(candidate, dict):
            vals = [v for v in candidate.values() if isinstance(v, dict)]
            if vals and all(isinstance(v.get("id"), str) for v in vals[:5]):
                return vals
    return []


def _resolve_text(raw: Any, obj_id: str, translations: Dict[str, str], fallback: str = "") -> str:
    key = str(raw or "")
    if key and key in translations and translations[key]:
        return translations[key]
    for alt in (f"{obj_id} name", f"{obj_id} Name", obj_id):
        if alt in translations and translations[alt]:
            return translations[alt]
    if key and not re.match(r"^[0-9a-f]{24}(\s.*)?$", key) and key != obj_id:
        return key
    return fallback or obj_id


def _ref_id(val: Any) -> str:
    if isinstance(val, str):
        return val
    if isinstance(val, dict) and isinstance(val.get("id"), str):
        return val["id"]
    return ""


def propagate_same_trader_ll(tasks_by_id: Dict[str, Dict[str, Any]]) -> None:
    """Propagate minimum trader Loyalty Level across same-trader prerequisite chains.

    In EFT, Part 2/4/6 of a quest chain rarely repeats the trader's LL requirement
    because completing Part 1/3/5 already required reaching that LL.
    """
    def _trader_key(task: Dict[str, Any]) -> str:
        tr = task.get("trader") or {}
        if isinstance(tr, dict):
            return str(tr.get("id") or tr.get("name") or "").strip().lower()
        return str(tr or "").strip().lower()

    def _effective_ll_for(qid: str, target_trader: str, seen: set[str]) -> int:
        if qid in seen:
            return 1
        seen.add(qid)
        task = tasks_by_id.get(qid)
        if not task:
            return 1
        best = int(task.get("traderLevel") or 1) if _trader_key(task) == target_trader else 1
        for req in task.get("taskRequirements") or []:
            pid = str(req.get("task_id") or "")
            if pid and pid in tasks_by_id:
                anc = _effective_ll_for(pid, target_trader, seen)
                if anc > best:
                    best = anc
        return best

    computed: Dict[str, int] = {}
    for qid, task in tasks_by_id.items():
        tk = _trader_key(task)
        if not tk:
            continue
        computed[qid] = _effective_ll_for(qid, tk, set())

    for qid, eff_ll in computed.items():
        if eff_ll > int(tasks_by_id[qid].get("traderLevel") or 1):
            tasks_by_id[qid]["traderLevel"] = eff_ll


def fetch_tarkov_dev_catalog(
    game_mode: str = "regular",
    cache_dir: Optional[Path] = None,
    refresh: bool = False,
    ttl_seconds: int = 86400,
    timeout_seconds: int = 25,
) -> Dict[str, Dict[str, Any]]:
    """Fetch and cache public quest metadata from https://json.tarkov.dev/<mode>/.

    Exact parity with Agent2 v16 modes: 'regular', 'pvp-season', 'pve'.
    Returns a normalized mapping `{task_id: task_dict}` or `{}` if offline and no cache exists.
    """
    norm_mode = game_mode.lower()
    if norm_mode not in ("regular", "pvp-season", "pve"):
        norm_mode = "pvp-season" if "season" in norm_mode else ("pve" if "pve" in norm_mode else "regular")

    cdir = cache_dir or default_cache_dir()
    cache_file = cdir / f"tarkovdev_tasks_{norm_mode}.json"

    if not refresh and cache_file.is_file():
        age = time.time() - cache_file.stat().st_mtime
        if age < ttl_seconds:
            try:
                cached = json.loads(cache_file.read_text(encoding="utf-8"))
                if (
                    isinstance(cached, dict)
                    and cached.get("schemaVersion") == CATALOG_SCHEMA_VERSION
                    and isinstance(cached.get("tasks"), dict)
                ):
                    return cached["tasks"]
            except (OSError, json.JSONDecodeError):
                pass

    try:
        base = f"{TARKOV_DEV_JSON_BASE}/{norm_mode}"
        tasks_doc = _http_get_json(f"{base}/tasks", timeout_seconds)
        tasks_en = _extract_dict_map(_http_get_json(f"{base}/tasks_en", timeout_seconds))
        traders_doc = _http_get_json(f"{base}/traders", timeout_seconds)
        traders_en = _extract_dict_map(_http_get_json(f"{base}/traders_en", timeout_seconds))
        maps_doc = _http_get_json(f"{base}/maps", timeout_seconds)
        maps_en = _extract_dict_map(_http_get_json(f"{base}/maps_en", timeout_seconds))
        try:
            items_en = _extract_dict_map(_http_get_json(f"{base}/items_en", timeout_seconds))
        except Exception:  # noqa: BLE001
            items_en = {}

        traders: Dict[str, str] = {}
        for tr in _extract_collection(traders_doc, "traders"):
            tid = str(tr.get("id", ""))
            if tid:
                traders[tid] = _resolve_text(tr.get("name"), tid, traders_en, str(tr.get("normalizedName", "")))

        maps: Dict[str, str] = {}
        key_lock_maps: Dict[str, set] = {}
        for mp in _extract_collection(maps_doc, "maps"):
            mid = str(mp.get("id", ""))
            if mid:
                mname = normalize_map_name(
                    _resolve_text(mp.get("name"), mid, maps_en, str(mp.get("normalizedName", "")))
                )
                maps[mid] = mname
                for lock in mp.get("locks") or []:
                    if isinstance(lock, dict):
                        kid = _ref_id(lock.get("key"))
                        if kid:
                            key_lock_maps.setdefault(kid, set()).add(mname)

        tasks_by_id: Dict[str, Dict[str, Any]] = {}
        for t in _extract_collection(tasks_doc, "tasks"):
            qid = str(t.get("id", ""))
            if not qid:
                continue
            tr_id = _ref_id(t.get("trader"))
            map_id = _ref_id(t.get("map"))
            norm_objs: List[Dict[str, Any]] = []
            for o in t.get("objectives") or []:
                if not isinstance(o, dict):
                    continue
                oid = str(o.get("id", ""))
                patch = EFT_1_0_OBJECTIVE_PATCHES.get(oid) or {}
                desc = _resolve_text(o.get("description"), oid, tasks_en, "")

                if "maps" in patch:
                    raw_map_refs = list(patch["maps"])
                else:
                    raw_map_refs = (
                        list(o.get("maps") or [])
                        + [z.get("map") for z in (o.get("zones") or []) if isinstance(z, dict)]
                        + [pl.get("map") for pl in (o.get("possibleLocations") or []) if isinstance(pl, dict)]
                        + list(patch.get("add_maps") or [])
                    )

                obj_maps: List[Dict[str, str]] = []
                seen_map_names: set = set()
                for ref in raw_map_refs:
                    mid = _ref_id(ref)
                    if not mid:
                        continue
                    cname = normalize_map_name(maps.get(mid, mid))
                    if cname and cname not in seen_map_names:
                        seen_map_names.add(cname)
                        obj_maps.append({"id": mid, "name": cname})

                norm_items: List[Dict[str, Any]] = []
                seen_item_ids: set = set()
                for it_ref in o.get("items") or []:
                    iid = _ref_id(it_ref)
                    if iid and iid not in seen_item_ids:
                        seen_item_ids.add(iid)
                        iname = _resolve_text(f"{iid} Name", iid, items_en, iid)
                        ishort = items_en.get(f"{iid} ShortName", iname)
                        norm_items.append({"id": iid, "name": iname, "shortName": ishort})

                otype = str(o.get("type", ""))
                desc = enrich_objective_description(otype, desc, norm_items, o.get("count"))

                marker_item: Optional[Dict[str, str]] = None
                m_iid = _ref_id(o.get("markerItem"))
                if m_iid:
                    m_name = _resolve_text(f"{m_iid} Name", m_iid, items_en, m_iid)
                    marker_item = {
                        "id": m_iid,
                        "name": m_name,
                        "shortName": items_en.get(f"{m_iid} ShortName", m_name),
                    }

                raw_req_keys = patch["requiredKeys"] if "requiredKeys" in patch else (o.get("requiredKeys") or [])
                req_key_groups: List[List[Dict[str, str]]] = []
                eff_obj_maps = set(seen_map_names)
                if not eff_obj_maps and map_id and map_id in maps:
                    eff_obj_maps = {maps[map_id]}
                for grp in raw_req_keys:
                    if not isinstance(grp, list):
                        grp = [grp]
                    resolved_grp: List[Dict[str, str]] = []
                    for kref in grp:
                        kid = _ref_id(kref)
                        if not kid:
                            continue
                        # Cross-map key guard: never attach a key whose door locks exist ONLY on another map
                        lock_maps = key_lock_maps.get(kid)
                        if lock_maps and eff_obj_maps and not (lock_maps & eff_obj_maps):
                            continue
                        kname = _resolve_text(f"{kid} Name", kid, items_en, kid)
                        resolved_grp.append(
                            {
                                "id": kid,
                                "name": kname,
                                "shortName": items_en.get(f"{kid} ShortName", kname),
                            }
                        )
                    if resolved_grp:
                        req_key_groups.append(resolved_grp)

                wearing_items: List[str] = []
                wearing_groups: List[List[str]] = []
                for wgrp in o.get("wearing") or []:
                    wlist = wgrp if isinstance(wgrp, list) else [wgrp]
                    g_names: List[str] = []
                    for wref in wlist:
                        wid = _ref_id(wref)
                        wname = (
                            str(wref.get("name") or "")
                            if isinstance(wref, dict) and wref.get("name")
                            else (_resolve_text(f"{wid} Name", wid, items_en, "") if wid else "")
                        )
                        if wname:
                            if wname not in g_names:
                                g_names.append(wname)
                            if wname not in wearing_items:
                                wearing_items.append(wname)
                    if g_names:
                        wearing_groups.append(g_names)

                weapon_items: List[str] = []
                for wref in o.get("usingWeapon") or []:
                    wid = _ref_id(wref)
                    if wid:
                        wname = items_en.get(f"{wid} ShortName") or _resolve_text(
                            f"{wid} Name", wid, items_en, ""
                        )
                        if wname and wname not in weapon_items:
                            weapon_items.append(wname)

                norm_objs.append(
                    {
                        "id": oid,
                        "type": otype,
                        "description": desc,
                        "optional": bool(o.get("optional", False)),
                        "count": o.get("count"),
                        "foundInRaid": o.get("foundInRaid"),
                        "maps": obj_maps,
                        "items": norm_items,
                        "markerItem": marker_item,
                        "requiredKeys": req_key_groups,
                        "wearing": wearing_items[:12],
                        "wearingGroups": wearing_groups[:12],
                        "usingWeapon": weapon_items[:12],
                        "usingWeaponCount": len(weapon_items),
                        "timeFromHour": o.get("timeFromHour"),
                        "timeUntilHour": o.get("timeUntilHour"),
                    }
                )

            req_tasks: List[Dict[str, Any]] = []
            for req in t.get("taskRequirements") or []:
                if not isinstance(req, dict):
                    continue
                req_id = _ref_id(req.get("task"))
                if req_id:
                    req_tasks.append(
                        {
                            "task_id": req_id,
                            "status": list(req.get("status") or []),
                        }
                    )

            finish_rewards = t.get("finishRewards") or {}
            trader_standing_rewards: List[Dict[str, Any]] = []
            for st in finish_rewards.get("traderStanding") or []:
                if isinstance(st, dict):
                    stid = _ref_id(st.get("trader"))
                    trader_standing_rewards.append(
                        {
                            "trader": traders.get(stid, stid),
                            "standing": st.get("standing", 0),
                        }
                    )
            trader_unlocks = [
                traders.get(_ref_id(u), _ref_id(u))
                for u in (finish_rewards.get("traderUnlock") or [])
                if _ref_id(u)
            ]

            # Required trader loyalty level (LL1..LL4) + human-readable unlock requirements
            trader_level = 1
            extra_requirements: List[str] = []
            for treq in t.get("traderRequirements") or []:
                if not isinstance(treq, dict):
                    continue
                rtype = str(treq.get("requirementType") or "").lower()
                req_tr_id = _ref_id(treq.get("trader"))
                req_tr_name = traders.get(req_tr_id, req_tr_id)
                if rtype == "level":
                    val = int(treq.get("value") or 1)
                    if not tr_id or not req_tr_id or req_tr_id == tr_id:
                        trader_level = max(trader_level, val)
                    else:
                        extra_requirements.append(f"{req_tr_name} LL{val}")
                elif rtype == "reputation":
                    cmp_op = str(treq.get("compareMethod") or ">=")
                    extra_requirements.append(f"Reputación {req_tr_name} {cmp_op} {treq.get('value')}")

            for oreq in t.get("otherRequirements") or []:
                if not isinstance(oreq, dict):
                    continue
                otype = str(oreq.get("type") or "")
                if otype == "globalVariable":
                    vid = str(oreq.get("variableId") or "")
                    val = int(oreq.get("value") or 1)
                    mapped = EFT_GLOBAL_VAR_LL.get(vid)
                    if mapped:
                        m_trader, m_ll = mapped
                        if not tr_id or traders.get(tr_id, tr_id) == m_trader:
                            trader_level = max(trader_level, m_ll)
                        plural = "misión" if val == 1 else "misiones"
                        extra_requirements.append(
                            f"Completar {val} {plural} LL{m_ll} de {m_trader}"
                        )
                elif otype == "dialogue":
                    d_traders = [traders.get(str(x), str(x)) for x in (oreq.get("traders") or [])]
                    if d_traders:
                        extra_requirements.append(f"Diálogo con {', '.join(d_traders)}")

            if t.get("requiredPrestige"):
                extra_requirements.append(f"Prestigio {t.get('requiredPrestige')}")

            reward_items: List[Dict[str, Any]] = []
            for rit in finish_rewards.get("items") or []:
                if not isinstance(rit, dict):
                    continue
                iid = _ref_id(rit.get("item"))
                if iid:
                    iname = _resolve_text(f"{iid} Name", iid, items_en, iid)
                    reward_items.append({"id": iid, "name": iname, "count": rit.get("count", 1)})

            offer_unlocks: List[Dict[str, Any]] = []
            for ou in finish_rewards.get("offerUnlock") or []:
                if not isinstance(ou, dict):
                    continue
                iid = _ref_id(ou.get("item"))
                if iid:
                    iname = _resolve_text(f"{iid} Name", iid, items_en, iid)
                    ou_tr = _ref_id(ou.get("trader"))
                    offer_unlocks.append(
                        {
                            "id": iid,
                            "name": iname,
                            "level": int(ou.get("level") or 1),
                            "trader": traders.get(ou_tr, ou_tr),
                        }
                    )

            craft_unlocks: List[Dict[str, Any]] = []
            for cu in finish_rewards.get("craftUnlock") or []:
                if not isinstance(cu, dict):
                    continue
                iid = _ref_id(cu.get("item"))
                if iid:
                    iname = _resolve_text(f"{iid} Name", iid, items_en, iid)
                    craft_unlocks.append(
                        {
                            "id": iid,
                            "name": iname,
                            "level": int(cu.get("level") or 1),
                            "count": int(cu.get("count") or 1),
                        }
                    )

            tasks_by_id[qid] = {
                "id": qid,
                "name": _resolve_text(t.get("name"), qid, tasks_en, str(t.get("normalizedName", ""))),
                "normalizedName": str(t.get("normalizedName", "")),
                "factionName": str(t.get("factionName") or "Any"),
                "minPlayerLevel": t.get("minPlayerLevel"),
                "traderLevel": trader_level,
                "extraRequirements": extra_requirements,
                "experience": t.get("experience"),
                "kappaRequired": t.get("kappaRequired"),
                "lightkeeperRequired": t.get("lightkeeperRequired"),
                "wikiLink": str(t.get("wikiLink") or ""),
                "trader": {"id": tr_id, "name": traders.get(tr_id, tr_id or "Desconocido")},
                "map": {"id": map_id, "name": maps.get(map_id, map_id)} if map_id else None,
                "taskRequirements": req_tasks,
                "traderStandingRewards": trader_standing_rewards,
                "traderUnlocks": trader_unlocks,
                "rewardItems": reward_items,
                "offerUnlocks": offer_unlocks,
                "craftUnlocks": craft_unlocks,
                "objectives": norm_objs,
            }

        if tasks_by_id:
            propagate_same_trader_ll(tasks_by_id)
            try:
                cdir.mkdir(parents=True, exist_ok=True)
                cache_file.write_text(
                    json.dumps(
                        {
                            "schemaVersion": CATALOG_SCHEMA_VERSION,
                            "source": TARKOV_DEV_JSON_BASE,
                            "gameMode": norm_mode,
                            "fetchedAt": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
                            "count": len(tasks_by_id),
                            "tasks": tasks_by_id,
                        },
                        ensure_ascii=False,
                    ),
                    encoding="utf-8",
                )
            except OSError:
                pass
            return tasks_by_id
    except (urllib.error.URLError, TimeoutError, json.JSONDecodeError, OSError):
        if cache_file.is_file():
            try:
                cached = json.loads(cache_file.read_text(encoding="utf-8"))
                if isinstance(cached, dict) and isinstance(cached.get("tasks"), dict):
                    return cached["tasks"]
            except (OSError, json.JSONDecodeError):
                pass

    return {}


def load_cloud_cache_snapshot(cache_path: Path) -> Optional[LoadedSnapshot]:
    """Load read-through cloud_cache.json written by direct Google Sheets API v4 sync."""
    if not cache_path.is_file():
        return None
    try:
        raw = cache_path.read_bytes()
        doc = json.loads(raw.decode("utf-8-sig"))
        events = doc.get("Eventos")
        if not isinstance(events, list):
            return None
        digest = sha256_bytes(raw)
        return LoadedSnapshot(
            source_type="google_sheets_cache",
            source_path=str(doc.get("SourcePath") or cache_path),
            snapshot_sha256=digest,
            core_sha256=str(doc.get("CoreSHA256") or digest),
            registro_sha256=str(doc.get("RegistroSHA256") or digest),
            total_events=len(events),
            cycles=list(doc.get("Ciclos") or []),
            events=events,
            receipt=doc.get("Receipt"),
        )
    except (OSError, json.JSONDecodeError):
        return None


def load_rich_catalog_cached_only(
    game_mode: str = "regular",
    cache_dir: Optional[Path] = None,
) -> Dict[str, Dict[str, Any]]:
    """Load cached json.tarkov.dev catalog without making network requests."""
    norm_mode = game_mode.lower()
    if norm_mode not in ("regular", "pvp-season", "pve"):
        norm_mode = "pvp-season" if "season" in norm_mode else ("pve" if "pve" in norm_mode else "regular")
    cdir = cache_dir or default_cache_dir()
    cache_file = cdir / f"tarkovdev_tasks_{norm_mode}.json"
    if cache_file.is_file():
        try:
            cached = json.loads(cache_file.read_text(encoding="utf-8"))
            if isinstance(cached, dict) and isinstance(cached.get("tasks"), dict):
                return cached["tasks"]
        except (OSError, json.JSONDecodeError):
            pass
    return {}


def get_catalog_cache_status(cache_dir: Optional[Path] = None) -> Dict[str, Any]:
    """Read local catalog cache metadata (task counts & last fetch timestamp) without network."""
    cdir = cache_dir or default_cache_dir()
    modes: Dict[str, Dict[str, Any]] = {}
    latest_ts = ""
    for gm in ("regular", "pvp-season"):
        cache_file = cdir / f"tarkovdev_tasks_{gm}.json"
        info: Dict[str, Any] = {
            "exists": False,
            "count": 0,
            "fetched_at": None,
            "schema_version": None,
        }
        if cache_file.is_file():
            try:
                doc = json.loads(cache_file.read_text(encoding="utf-8"))
                if isinstance(doc, dict):
                    tasks = doc.get("tasks")
                    fetched = str(doc.get("fetchedAt") or "")
                    info = {
                        "exists": True,
                        "count": len(tasks) if isinstance(tasks, dict) else int(doc.get("count") or 0),
                        "fetched_at": fetched or None,
                        "schema_version": doc.get("schemaVersion"),
                    }
                    if fetched and fetched > latest_ts:
                        latest_ts = fetched
            except (OSError, json.JSONDecodeError):
                pass
        modes[gm] = info
    return {
        "cache_dir": str(cdir),
        "schema_version": CATALOG_SCHEMA_VERSION,
        "latest_fetched_at": latest_ts or None,
        "modes": modes,
    }
