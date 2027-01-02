"""Optional bidirectional TarkovTracker API v2.5 integration (api.tarkovtracker.org).

TARKOIDE remains 100% independent of TarkovTracker; this module offers an optional
connector under "Vincular Apps" to:
- Read PMC display name, level (`playerLevel`), faction, and tasks progress (`GP`).
- Push TARKOIDE's verified quest states (`completed`, `active`, `failed`) and player
  level back to TarkovTracker in batch (`POST /progress/tasks`, `POST /progress/level/{level}`)
  when the user connects a write-enabled token (`WP`) and opts in.
- Detect possible Prestige / Wipe resets safely without deleting historical progress.

Zero external dependencies (pure Python 3 stdlib).
"""

from __future__ import annotations

import json
import urllib.error
import urllib.request
from pathlib import Path
from typing import Any, Dict, List, Optional, Sequence, Set

from .config import default_app_data_dir

ALLOWED_HOSTS = {
    "tarkovtracker.org": "https://api.tarkovtracker.org",
    "tarkovtracker.io": "https://tarkovtracker.io/api/v2",
}

TRACKER_MODE_TO_TARKOIDE = {
    "pvp": "Regular",
    "regular": "Regular",
    "seasonal": "PvpSeason",
    "szn": "PvpSeason",
    "pvp-season": "PvpSeason",
}

TARKOIDE_STATUS_TO_TRACKER = {
    "Completada": "completed",
    "Activa": "active",
    "Fallida": "failed",
}


class TarkovTrackerError(RuntimeError):
    """Raised when TarkovTracker API rejects a token or fails."""


def token_file_path(app_dir: Optional[Path] = None) -> Path:
    return (app_dir or default_app_data_dir()) / "tarkovtracker_token.json"


def _normalize_tt_entry(raw: Any) -> Optional[Dict[str, Any]]:
    if not isinstance(raw, dict):
        return None
    tok = str(raw.get("token") or "").strip()
    if not tok:
        return None
    host = str(raw.get("host") or "tarkovtracker.org").strip()
    if host not in ALLOWED_HOSTS:
        host = "tarkovtracker.org"
    out: Dict[str, Any] = {
        "token": tok,
        "host": host,
        "permissions": list(raw.get("permissions") or []),
        "game_mode": str(raw.get("game_mode") or ""),
    }
    note_val = str(raw.get("note") or "").strip()
    if note_val:
        out["note"] = note_val
    return out


def _normalize_tt_mode_slot(mode: Optional[str]) -> str:
    low = str(mode or "").strip().lower()
    if low in ("pvpseason", "pvp-season", "seasonal", "szn"):
        return "PvpSeason"
    return "Regular"


def load_all_tracker_tokens(
    app_dir: Optional[Path] = None,
) -> Dict[str, Optional[Dict[str, Any]]]:
    """Load per-mode TarkovTracker tokens (`Regular` and `PvpSeason`), migrating v1 flat files transparently."""
    out: Dict[str, Optional[Dict[str, Any]]] = {"Regular": None, "PvpSeason": None}
    path = token_file_path(app_dir)
    if not path.is_file():
        return out
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
        if not isinstance(data, dict):
            return out
        modes_raw = data.get("modes")
        if isinstance(modes_raw, dict):
            for mk in ("Regular", "PvpSeason"):
                out[mk] = _normalize_tt_entry(modes_raw.get(mk))
            return out
        # Legacy v1 flat token file
        legacy = _normalize_tt_entry(data)
        if legacy is not None:
            mapped = TRACKER_MODE_TO_TARKOIDE.get(legacy["game_mode"].lower(), "Regular")
            slot = "PvpSeason" if mapped == "PvpSeason" else "Regular"
            out[slot] = legacy
        return out
    except (OSError, json.JSONDecodeError, TypeError):
        return out


def save_tracker_token(
    token: str,
    host: str = "tarkovtracker.org",
    permissions: Optional[List[str]] = None,
    game_mode: str = "",
    app_dir: Optional[Path] = None,
    mode: Optional[str] = None,
    note: str = "",
) -> Path:
    clean_host = host if host in ALLOWED_HOSTS else "tarkovtracker.org"
    slot = _normalize_tt_mode_slot(mode or TRACKER_MODE_TO_TARKOIDE.get(str(game_mode or "").lower(), "Regular"))
    existing = load_all_tracker_tokens(app_dir)
    entry: Dict[str, Any] = {
        "token": token.strip(),
        "host": clean_host,
        "permissions": list(permissions) if permissions is not None else [],
        "game_mode": str(game_mode or "").lower(),
        "note": str(note or ""),
    }
    existing[slot] = entry
    modes_clean = {k: v for k, v in existing.items() if v is not None}
    path = token_file_path(app_dir)
    path.parent.mkdir(parents=True, exist_ok=True)
    payload: Dict[str, Any] = {"schema_version": 2, "modes": modes_clean}
    tmp = path.with_suffix(".tmp")
    tmp.write_text(json.dumps(payload, indent=2), encoding="utf-8")
    tmp.replace(path)
    return path


def load_tracker_token(
    app_dir: Optional[Path] = None,
    mode: Optional[str] = None,
) -> Optional[Dict[str, Any]]:
    all_toks = load_all_tracker_tokens(app_dir)
    if mode is not None:
        return all_toks.get(_normalize_tt_mode_slot(mode))
    return all_toks.get("Regular") or all_toks.get("PvpSeason")


def clear_tracker_token(
    app_dir: Optional[Path] = None,
    mode: Optional[str] = None,
) -> None:
    path = token_file_path(app_dir)
    if mode is None:
        if path.exists():
            path.unlink(missing_ok=True)
        return
    slot = _normalize_tt_mode_slot(mode)
    existing = load_all_tracker_tokens(app_dir)
    existing[slot] = None
    remaining = {k: v for k, v in existing.items() if v is not None}
    if not remaining:
        if path.exists():
            path.unlink(missing_ok=True)
        return
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(".tmp")
    tmp.write_text(
        json.dumps({"schema_version": 2, "modes": remaining}, indent=2),
        encoding="utf-8",
    )
    tmp.replace(path)


def _tracker_request(
    endpoint: str,
    token: str,
    host: str = "tarkovtracker.org",
    method: str = "GET",
    body: Any = None,
    timeout: int = 20,
) -> Dict[str, Any]:
    base = ALLOWED_HOSTS.get(host, ALLOWED_HOSTS["tarkovtracker.org"])
    url = f"{base}/{endpoint.lstrip('/')}"
    headers = {
        "Authorization": f"Bearer {token.strip()}",
        "Accept": "application/json",
        "User-Agent": "TarkoideDesktop/2.0",
    }
    data_bytes = None
    if body is not None:
        data_bytes = json.dumps(body, ensure_ascii=False).encode("utf-8")
        headers["Content-Type"] = "application/json"

    req = urllib.request.Request(url, data=data_bytes, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            raw = resp.read().decode("utf-8")
            return json.loads(raw) if raw.strip() else {}
    except urllib.error.HTTPError as exc:
        detail = exc.read().decode("utf-8", errors="ignore")
        if exc.code in (401, 403):
            raise TarkovTrackerError(
                f"Token rechazado ({exc.code}). Verificá que sea válido y tenga el permiso necesario en {host}."
            ) from exc
        raise TarkovTrackerError(
            f"Error de TarkovTracker ({exc.code}): {detail[:260]}"
        ) from exc
    except urllib.error.URLError as exc:
        raise TarkovTrackerError(
            f"No se pudo conectar con {host}: {exc.reason}"
        ) from exc


def parse_tracker_progress_payload(payload: Dict[str, Any]) -> Dict[str, Any]:
    """Normalize TarkovTracker API v2/v2.5 `/progress` responses."""
    data = payload.get("data") if isinstance(payload.get("data"), dict) else payload
    if not isinstance(data, dict):
        data = {}

    display_name = str(
        data.get("displayName")
        or data.get("display_name")
        or data.get("username")
        or ""
    ).strip()

    def _safe_int(val: Any, default: int = 0) -> int:
        try:
            return int(val)
        except (TypeError, ValueError):
            return default

    player_level = _safe_int(
        data.get("playerLevel", data.get("player_level", data.get("level", 0))), 0
    )
    prestige = _safe_int(
        data.get("prestige", data.get("prestigeLevel", data.get("prestige_level", 0))),
        0,
    )
    faction = str(
        data.get("pmcFaction") or data.get("pmc_faction") or data.get("faction") or ""
    ).strip()
    game_edition = str(data.get("gameEdition") or data.get("game_edition") or "").strip()

    tasks_raw = data.get("tasksProgress") or data.get("tasks_progress") or []
    completed_ids: List[str] = []
    active_ids: List[str] = []
    failed_ids: List[str] = []

    if isinstance(tasks_raw, list):
        for entry in tasks_raw:
            if not isinstance(entry, dict):
                continue
            tid = str(entry.get("id") or entry.get("taskId") or "").strip().lower()
            if not tid:
                continue
            if entry.get("complete") is True or entry.get("completed") is True:
                completed_ids.append(tid)
            elif entry.get("failed") is True:
                failed_ids.append(tid)
            elif entry.get("active") is True:
                active_ids.append(tid)
    elif isinstance(tasks_raw, dict):
        for tid, entry in tasks_raw.items():
            clean_id = str(tid).strip().lower()
            if not clean_id:
                continue
            if isinstance(entry, dict):
                if entry.get("complete") is True or entry.get("completed") is True:
                    completed_ids.append(clean_id)
                elif entry.get("failed") is True:
                    failed_ids.append(clean_id)
                elif entry.get("active") is True:
                    active_ids.append(clean_id)
            elif entry is True:
                completed_ids.append(clean_id)

    completed_unique = list(dict.fromkeys(completed_ids))
    active_unique = list(dict.fromkeys(active_ids))
    failed_unique = list(dict.fromkeys(failed_ids))

    return {
        "display_name": display_name,
        "player_level": max(0, player_level),
        "prestige": max(0, prestige),
        "faction": faction,
        "game_edition": game_edition,
        "completed_task_ids": completed_unique,
        "active_task_ids": active_unique,
        "failed_task_ids": failed_unique,
        "completed_count": len(completed_unique),
        "active_count": len(active_unique),
        "failed_count": len(failed_unique),
    }


def detect_prestige_change(
    local_prestige: int,
    remote_prestige: int,
    local_level: int = 0,
    remote_level: int = 0,
) -> Dict[str, Any]:
    """Detect whether TarkovTracker reports a Prestige increase or sharp level reset."""
    loc_p = max(0, int(local_prestige or 0))
    rem_p = max(0, int(remote_prestige or 0))
    loc_l = max(0, int(local_level or 0))
    rem_l = max(0, int(remote_level or 0))

    if rem_p > loc_p:
        return {
            "prestige_increased": True,
            "previous_prestige": loc_p,
            "new_prestige": rem_p,
            "reason": "prestige_field",
            "message": (
                f"TarkovTracker reporta Prestigio {rem_p} (en TARKOIDE figuraba Prestigio {loc_p}). "
                "Si ya prestigiaste en el juego, conviene archivar tu historial actual antes de reiniciar misiones."
            ),
        }
    if loc_l >= 20 and 1 <= rem_l <= 3:
        return {
            "prestige_increased": True,
            "previous_prestige": loc_p,
            "new_prestige": loc_p + 1,
            "reason": "level_reset",
            "message": (
                f"Tu nivel en TarkovTracker bajó de {loc_l} a {rem_l}. "
                "Esto suele indicar un Prestigio o wipe de cuenta: revisá antes de mezclar misiones."
            ),
        }
    return {
        "prestige_increased": False,
        "previous_prestige": loc_p,
        "new_prestige": rem_p,
        "reason": "",
        "message": "",
    }


def fetch_tracker_account_and_progress(
    token: str,
    host: str = "tarkovtracker.org",
    api_fn: Any = None,
) -> Dict[str, Any]:
    """Verify token and fetch normalized player progress from TarkovTracker API."""
    requester = api_fn or _tracker_request
    token_info = requester("token", token, host)
    progress_raw = requester("progress", token, host)
    parsed = parse_tracker_progress_payload(progress_raw)
    perms = list((token_info or {}).get("permissions") or []) if isinstance(token_info, dict) else []
    gmode = str((token_info or {}).get("gameMode") or "").lower() if isinstance(token_info, dict) else ""
    parsed["host"] = host
    parsed["token_permissions"] = perms
    parsed["can_write"] = "WP" in perms
    parsed["token_game_mode"] = gmode
    parsed["mapped_tarkoide_mode"] = TRACKER_MODE_TO_TARKOIDE.get(gmode, "")
    parsed["token_note"] = str((token_info or {}).get("note") or "") if isinstance(token_info, dict) else ""
    return parsed


IN_RAID_DIALOGUE_TRADERS = {"btr driver", "lightkeeper"}


def compare_tracker_with_current_progress(
    tracker_progress: Dict[str, Any],
    current_quests: Sequence[Dict[str, Any]],
    catalog: Optional[Dict[str, Dict[str, Any]]] = None,
) -> List[Dict[str, Any]]:
    """Compare TarkovTracker completed quests (and in-raid BTR/Lightkeeper active quests) -> TARKOIDE."""
    by_id = {str(q.get("quest_id") or "").lower(): str(q.get("status") or "") for q in current_quests}
    cat = catalog or {}
    diffs: List[Dict[str, Any]] = []
    seen: Set[str] = set()

    for qid in tracker_progress.get("completed_task_ids") or []:
        cid = str(qid).lower()
        seen.add(cid)
        curr = by_id.get(cid)
        if curr == "Completada":
            continue
        task = cat.get(cid) or {}
        name = str(task.get("name") or cid)
        trader = str((task.get("trader") or {}).get("name") or "Desconocido")
        diffs.append(
            {
                "quest_id": cid,
                "name": name,
                "trader": trader,
                "source_status": "Completada (TarkovTracker)",
                "tarkoide_status": curr or "Sin registro",
                "target_status": "Completada",
                "kind": "conflict" if curr is not None else "missing_in_tarkoide",
                "default_checked": True,
            }
        )

    # EFT does not write push-notification logs for in-raid NPCs (BTR Driver / Lightkeeper).
    # Surface them as optional opt-in candidates when TarkovTracker marks them active!
    for qid in tracker_progress.get("active_task_ids") or []:
        cid = str(qid).lower()
        if cid in seen:
            continue
        curr = by_id.get(cid)
        if curr in ("Activa", "Completada"):
            continue
        task = cat.get(cid) or {}
        trader = str((task.get("trader") or {}).get("name") or "")
        if trader.strip().lower() not in IN_RAID_DIALOGUE_TRADERS:
            continue
        seen.add(cid)
        name = str(task.get("name") or cid)
        diffs.append(
            {
                "quest_id": cid,
                "name": name,
                "trader": trader,
                "source_status": f"In-raid ({trader} · TarkovTracker)",
                "tarkoide_status": curr or "Sin registro",
                "target_status": "Aceptada",
                "kind": "in_raid_active",
                "default_checked": False,
            }
        )

    kind_order = {"conflict": 0, "missing_in_tarkoide": 1, "in_raid_active": 2}
    diffs.sort(key=lambda d: (kind_order.get(d["kind"], 9), d["trader"], d["name"]))
    return diffs


def compute_push_plan_to_tracker(
    tarkoide_quests: Sequence[Dict[str, Any]],
    tracker_progress: Dict[str, Any],
    valid_catalog_ids: Optional[Set[str]] = None,
) -> List[Dict[str, Any]]:
    """Compute TARKOIDE -> TarkovTracker task updates (only verified catalog quests needing sync)."""
    tt_completed = {str(x).lower() for x in (tracker_progress.get("completed_task_ids") or [])}
    tt_active = {str(x).lower() for x in (tracker_progress.get("active_task_ids") or [])}
    tt_failed = {str(x).lower() for x in (tracker_progress.get("failed_task_ids") or [])}

    plan: List[Dict[str, Any]] = []
    for q in tarkoide_quests:
        qid = str(q.get("quest_id") or "").lower()
        status = str(q.get("status") or "")
        if not qid or status not in TARKOIDE_STATUS_TO_TRACKER:
            continue
        # Never push unknown / operational daily quest IDs that aren't in the official quest catalog
        if valid_catalog_ids is not None and qid not in valid_catalog_ids:
            continue

        desired = TARKOIDE_STATUS_TO_TRACKER[status]
        tt_state = (
            "completed"
            if qid in tt_completed
            else ("failed" if qid in tt_failed else ("active" if qid in tt_active else "uncompleted"))
        )
        # Never downgrade a completed quest in TarkovTracker back to active automatically
        if tt_state == "completed" and desired == "active":
            continue
        if tt_state == desired:
            continue

        plan.append(
            {
                "id": qid,
                "quest_id": qid,
                "name": str(q.get("name") or qid),
                "trader": str(q.get("trader") or "Desconocido"),
                "tarkoide_status": status,
                "tracker_status": tt_state,
                "state": desired,
            }
        )

    plan.sort(key=lambda x: (0 if x["state"] == "completed" else 1, x["trader"], x["name"]))
    return plan


def push_tasks_to_tracker(
    token: str,
    updates: Sequence[Dict[str, Any]],
    host: str = "tarkovtracker.org",
    api_fn: Any = None,
) -> Dict[str, Any]:
    """Batch-push task states (`completed`, `active`, `failed`, `uncompleted`) to TarkovTracker."""
    requester = api_fn or _tracker_request
    valid_states = {"active", "completed", "uncompleted", "failed"}
    batch = []
    for u in updates:
        tid = str(u.get("id") or u.get("quest_id") or "").strip().lower()
        st = str(u.get("state") or "").strip().lower()
        if tid and st in valid_states:
            batch.append({"id": tid, "state": st})
    if not batch:
        return {"pushed_count": 0, "response": {}}

    # Chunk in batches of 200 to stay comfortably under API limits
    last_resp: Dict[str, Any] = {}
    for i in range(0, len(batch), 200):
        chunk = batch[i : i + 200]
        last_resp = requester(
            "progress/tasks", token, host, method="POST", body=chunk
        )
    return {"pushed_count": len(batch), "response": last_resp}


def push_level_to_tracker(
    token: str,
    level: int,
    host: str = "tarkovtracker.org",
    api_fn: Any = None,
) -> Dict[str, Any]:
    """Push PMC level (1..79) to TarkovTracker (`POST /progress/level/{level}`)."""
    lvl = int(level)
    if lvl < 1 or lvl > 79:
        raise ValueError("El nivel debe estar entre 1 y 79.")
    requester = api_fn or _tracker_request
    resp = requester(f"progress/level/{lvl}", token, host, method="POST")
    return {"level": lvl, "response": resp}
