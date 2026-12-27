"""Read-only Escape from Tarkov log reader with Agent2 v16 segment parity.

Safety guarantees:
- Strictly READ-ONLY against Escape from Tarkov log folders.
- Never inspects game memory, network traffic, or non-log game files.
- Reconstructs time-bounded (Mode, ProfileId, AccountId) segments from
  `application` logs and matches `push-notifications` quest events (10/11/12)
  to their active segment (fail-closed on ambiguous transitions).
"""

from __future__ import annotations

import hashlib
import json
import re
from dataclasses import dataclass, field
from datetime import datetime, timedelta
from pathlib import Path
from typing import Dict, List, Optional, Tuple

PREFIX_RE = re.compile(r"(?m)(?=^\d{4}[-.]\d{2}[-.]\d{2}\s+\d{2}:\d{2}:\d{2})")
TIME_RE = re.compile(
    r"^(?P<day>\d{4}[-.]\d{2}[-.]\d{2})\s+(?P<clock>\d{2}:\d{2}:\d{2})"
    r"(?P<frac>[.,]\d{1,7})?(?P<zone>\s*(?:[+-]\d{2}:\d{2}|Z))?(?=\s|\||$)"
)
MARKER_RE = re.compile(
    r"Session mode:\s*(?P<mode>[^\s|]+)|ProfileId:\s*(?P<profile>\w+)\s+AccountId:\s*(?P<account>\d+)"
)
SESSION_RE = re.compile(r"^log_(\d{4}\.\d{2}\.\d{2}_\d{1,2}-\d{2}-\d{2})_")
QUEST_ID_RE = re.compile(r"^[0-9a-fA-F]{24}$")

EVENT_TYPE_TO_NAME = {
    10: "Aceptada",
    11: "Fallida",
    12: "Completada",
}


@dataclass
class ParsedTime:
    dt: datetime
    zone_kind: str  # "Local" | "UTC"
    raw_text: str


@dataclass
class SessionSegment:
    mode: str
    huella: str
    start: datetime
    end: Optional[datetime] = None
    account_hash: str = ""


@dataclass
class ParsedLogEvent:
    session: str
    archivo: str
    orden: int
    perfil: str
    modo: str
    mision_id: str
    tipo: int
    evento: str
    fecha_log: str
    base_temporal: str
    clave_origen: str
    evento_id: str


@dataclass
class LogScanResult:
    logs_root: str
    sessions_total: int
    sessions_ok: int
    sessions_deferred: int
    deferred_details: List[str] = field(default_factory=list)
    events: List[ParsedLogEvent] = field(default_factory=list)
    profiles_by_mode: Dict[str, List[str]] = field(default_factory=dict)
    accounts_summary: List[Dict[str, object]] = field(default_factory=list)
    blocked_events_count: int = 0
    blocked_profiles: Dict[str, str] = field(default_factory=dict)


def compute_huella(modo: str, profile_id: str, account_id: str) -> str:
    payload = f"tarkoide-profile-v1|{modo.lower()}|{account_id}|{profile_id.lower()}"
    return hashlib.sha256(payload.encode("utf-8")).hexdigest().lower()


def compute_account_hash(account_id: str) -> str:
    """Anonymized hash of the EFT AccountId to link Regular + PvpSeason of the same player."""
    payload = f"tarkoide-account-v1|{account_id.strip()}"
    return hashlib.sha256(payload.encode("utf-8")).hexdigest().lower()


def compute_evento_id(clave_origen: str) -> str:
    return hashlib.sha256(clave_origen.encode("utf-8")).hexdigest().lower()


def parse_block_time(block: str) -> ParsedTime:
    m = TIME_RE.match(block)
    if not m:
        raise ValueError("Fecha no interpretable en marcador o notificacion.")
    day = m.group("day").replace(".", "-")
    clock = m.group("clock")
    frac = (m.group("frac") or "").replace(",", ".")
    zone = (m.group("zone") or "").strip()

    # Normalize fractional seconds to up to 6 digits for Python datetime
    norm_frac = ""
    if frac:
        digits = frac[1:]
        norm_frac = "." + digits[:6].ljust(6, "0")
    dt_str = f"{day} {clock}{norm_frac}"
    fmt = "%Y-%m-%d %H:%M:%S.%f" if norm_frac else "%Y-%m-%d %H:%M:%S"
    dt = datetime.strptime(dt_str, fmt)

    raw_clean = f"{day} {clock}{frac}" + (f" {zone}" if zone else "")
    zone_kind = "UTC" if zone else "Local"
    return ParsedTime(dt=dt, zone_kind=zone_kind, raw_text=raw_clean)


def _extract_segments(app_texts: List[str]) -> List[SessionSegment]:
    markers: List[Tuple[datetime, int, str, str, str, str, str]] = []
    order = 0
    for body in app_texts:
        for blk in PREFIX_RE.split(body):
            order += 1
            found = list(MARKER_RE.finditer(blk))
            if not found:
                continue
            pt = parse_block_time(blk)
            for fm in found:
                if fm.group("mode"):
                    markers.append((pt.dt, order, "Modo", fm.group("mode"), "", "", ""))
                else:
                    prof = fm.group("profile")
                    acc = fm.group("account")
                    markers.append(
                        (
                            pt.dt,
                            order,
                            "Identidad",
                            "",
                            compute_huella("Regular", prof, acc),
                            compute_huella("PvpSeason", prof, acc),
                            compute_account_hash(acc),
                        )
                    )

    markers.sort(key=lambda x: (x[0], x[1]))
    segments: List[SessionSegment] = []
    mode = ""
    mode_started_at: Optional[datetime] = None
    current: Optional[SessionSegment] = None

    for dt, _, kind, mode_val, reg_fp, pvp_fp, acc_hash in markers:
        if kind == "Modo":
            if current is not None:
                current.end = dt
            current = None
            mode = mode_val
            mode_started_at = dt
        elif kind == "Identidad":
            if mode not in ("Regular", "PvpSeason"):
                continue
            fp = reg_fp if mode == "Regular" else pvp_fp
            if current is not None and current.mode == mode and current.huella == fp:
                continue
            if current is not None:
                current.end = dt
                seg_start = dt
            else:
                # Anchor the first identity observed after `Session mode:` back to when that mode began,
                # so quests accepted in the Traders menu BEFORE entering the first raid are never dropped!
                seg_start = mode_started_at if mode_started_at is not None else dt
            current = SessionSegment(mode=mode, huella=fp, start=seg_start, end=None, account_hash=acc_hash)
            segments.append(current)

    return segments


def _resolve_segment(
    segments: List[SessionSegment], ev_dt: datetime, margin_seconds: int = 10
) -> Optional[SessionSegment]:
    margin = timedelta(seconds=margin_seconds)
    matches: List[SessionSegment] = []
    for seg in segments:
        if ev_dt < seg.start - margin:
            continue
        if seg.end is not None and ev_dt > seg.end + margin:
            continue
        matches.append(seg)
    if len(matches) == 1:
        return matches[0]
    # Exact strict match if margin caused overlap at boundary
    strict = [
        seg
        for seg in matches
        if seg.start <= ev_dt and (seg.end is None or ev_dt < seg.end)
    ]
    if len(strict) == 1:
        return strict[0]
    return None


def _ordered_log_parts(session_dir: Path, kind: str) -> List[Path]:
    parts = sorted(
        [
            p
            for p in session_dir.iterdir()
            if p.is_file() and kind in p.name and p.suffix.lower() == ".log"
        ],
        key=lambda p: p.name,
    )
    return parts


def scan_eft_logs(
    logs_root: Path,
    allowed_profiles: Optional[Dict[str, str]] = None,
    margin_seconds: int = 10,
) -> LogScanResult:
    """Scan all `log_*` sessions under `logs_root` in read-only mode."""
    logs_root = Path(logs_root)
    if not logs_root.is_dir():
        raise FileNotFoundError(f"Carpeta de logs no encontrada: {logs_root}")

    session_dirs = sorted(
        [d for d in logs_root.iterdir() if d.is_dir() and SESSION_RE.match(d.name)],
        key=lambda d: d.name,
    )

    result = LogScanResult(
        logs_root=str(logs_root),
        sessions_total=len(session_dirs),
        sessions_ok=0,
        sessions_deferred=0,
    )
    profiles_seen: Dict[str, set] = {"Regular": set(), "PvpSeason": set()}
    accounts_meta: Dict[str, Dict[str, object]] = {}

    for sdir in session_dirs:
        try:
            app_parts = _ordered_log_parts(sdir, "application")
            push_parts = _ordered_log_parts(sdir, "push-notifications")
            if not app_parts or not push_parts:
                result.sessions_deferred += 1
                result.deferred_details.append(f"{sdir.name}: faltan logs application/push")
                continue

            app_texts = [p.read_text(encoding="utf-8", errors="ignore") for p in app_parts]
            segments = _extract_segments(app_texts)
            session_accounts_seen: set = set()
            for seg in segments:
                if seg.mode in profiles_seen:
                    profiles_seen[seg.mode].add(seg.huella)
                ah = seg.account_hash or seg.huella
                am = accounts_meta.get(ah)
                ts_str = seg.start.strftime("%Y-%m-%d %H:%M:%S")
                if am is None:
                    am = {
                        "account_hash": ah,
                        "short_id": f"EFT-{ah[:6].upper()}",
                        "profiles": {},
                        "modes": set(),
                        "sessions_count": 0,
                        "events_count": 0,
                        "first_seen": ts_str,
                        "last_seen": ts_str,
                    }
                    accounts_meta[ah] = am
                am["profiles"][seg.huella] = seg.mode  # type: ignore[index]
                am["modes"].add(seg.mode)  # type: ignore[union-attr]
                if ts_str < str(am["first_seen"]):
                    am["first_seen"] = ts_str
                if ts_str > str(am["last_seen"]):
                    am["last_seen"] = ts_str
                if ah not in session_accounts_seen:
                    session_accounts_seen.add(ah)
                    am["sessions_count"] = int(am["sessions_count"]) + 1  # type: ignore[arg-type]

            for pf in push_parts:
                body = pf.read_text(encoding="utf-8", errors="ignore")
                block_order = 0
                for blk in PREFIX_RE.split(body):
                    block_order += 1
                    if "Got notification" not in blk or "ChatMessageReceived" not in blk:
                        continue
                    start = blk.find("{")
                    end = blk.rfind("}")
                    if start < 0 or end <= start:
                        continue
                    data = json.loads(blk[start : end + 1])
                    msg = data.get("message") or {}
                    ev_type = msg.get("type")
                    if ev_type not in (10, 11, 12):
                        continue
                    template_id = str(msg.get("templateId") or "").split()[0].lower()
                    if not QUEST_ID_RE.match(template_id):
                        continue
                    pt = parse_block_time(blk)
                    seg = _resolve_segment(segments, pt.dt, margin_seconds=margin_seconds)
                    if seg is None:
                        continue
                    ah = seg.account_hash or seg.huella
                    if ah in accounts_meta:
                        accounts_meta[ah]["events_count"] = int(accounts_meta[ah]["events_count"]) + 1  # type: ignore[arg-type]
                        ev_ts = pt.raw_text[:19]
                        if ev_ts > str(accounts_meta[ah]["last_seen"]):
                            accounts_meta[ah]["last_seen"] = ev_ts

                    if allowed_profiles is not None and (
                        seg.huella not in allowed_profiles
                        or allowed_profiles[seg.huella] != seg.mode
                    ):
                        result.blocked_events_count += 1
                        result.blocked_profiles[seg.huella] = seg.mode
                        continue

                    clave = f"{seg.huella}|{sdir.name}|{pf.name}|{block_order}|{int(ev_type)}|{template_id}"
                    ev_id = compute_evento_id(clave)
                    result.events.append(
                        ParsedLogEvent(
                            session=sdir.name,
                            archivo=pf.name,
                            orden=block_order,
                            perfil=seg.huella,
                            modo=seg.mode,
                            mision_id=template_id,
                            tipo=int(ev_type),
                            evento=EVENT_TYPE_TO_NAME[int(ev_type)],
                            fecha_log=pt.raw_text,
                            base_temporal=pt.zone_kind,
                            clave_origen=clave,
                            evento_id=ev_id,
                        )
                    )
            result.sessions_ok += 1
        except Exception as exc:  # noqa: BLE001
            result.sessions_deferred += 1
            result.deferred_details.append(f"{sdir.name}: {exc}")

    result.profiles_by_mode = {m: sorted(s) for m, s in profiles_seen.items()}
    summaries: List[Dict[str, object]] = []
    for am in sorted(accounts_meta.values(), key=lambda x: str(x["last_seen"]), reverse=True):
        summaries.append(
            {
                "account_hash": am["account_hash"],
                "short_id": am["short_id"],
                "profiles": dict(am["profiles"]),  # type: ignore[arg-type]
                "modes": sorted(am["modes"]),  # type: ignore[arg-type]
                "sessions_count": am["sessions_count"],
                "events_count": am["events_count"],
                "first_seen": am["first_seen"],
                "last_seen": am["last_seen"],
            }
        )
    result.accounts_summary = summaries
    return result


def evaluate_profile_guard(
    local_accounts: List[Dict[str, object]],
    cloud_profiles: Dict[str, str],
    trusted_profiles: Optional[Dict[str, str]] = None,
    ignored_profiles: Optional[List[str]] = None,
) -> Dict[str, object]:
    """Fail-closed Multi-PC & Shared-PC profile protection engine.

    Rules:
    - Authorized pool = `cloud_profiles` ∪ `trusted_profiles`.
    - If authorized pool is non-empty (returning user / existing Sheet):
        - Any local account whose profiles overlap the authorized pool is AUTO-AUTHORIZED
          (including its sibling Regular/PvpSeason profile on the same EFT AccountId!).
        - Any other local account is QUARANTINED (`foreign` or `ignored`) and NEVER mixed.
    - If authorized pool is empty (brand-new user with empty Sheet):
        - <= 1 local EFT account -> auto-allowed (zero friction).
        - >= 2 distinct local EFT accounts -> `selection_required` (fail-closed: 0 events imported
          until the user explicitly picks their EFT account!).
    """
    authorized: Dict[str, str] = {}
    for fp, md in (cloud_profiles or {}).items():
        if fp and md:
            authorized[str(fp)] = str(md)
    for fp, md in (trusted_profiles or {}).items():
        if fp and md:
            authorized[str(fp)] = str(md)

    ignored_set = {str(x) for x in (ignored_profiles or []) if x}
    effective_allowed: Optional[Dict[str, str]] = None
    classified: List[Dict[str, object]] = []
    matched_count = 0
    foreign_count = 0
    unacked_foreign_count = 0

    if not local_accounts:
        return {
            "status": "no_logs",
            "needs_selection": False,
            "effective_allowed_profiles": authorized if authorized else None,
            "authorized_profiles": authorized,
            "local_accounts": [],
            "matched_accounts_count": 0,
            "foreign_accounts_count": 0,
            "unacknowledged_foreign_count": 0,
            "message": "No se detectaron sesiones de Escape from Tarkov en esta PC todavía.",
        }

    if not authorized:
        if len(local_accounts) == 1:
            acc = local_accounts[0]
            profs = dict(acc.get("profiles") or {})  # type: ignore[arg-type]
            effective_allowed = profs
            entry = dict(acc)
            entry["guard_status"] = "authorized"
            entry["guard_label"] = "Cuenta única detectada (lista)"
            classified.append(entry)
            return {
                "status": "ok",
                "needs_selection": False,
                "effective_allowed_profiles": effective_allowed,
                "authorized_profiles": profs,
                "local_accounts": classified,
                "matched_accounts_count": 1,
                "foreign_accounts_count": 0,
                "unacknowledged_foreign_count": 0,
                "message": "Cuenta única de Escape from Tarkov verificada en esta PC.",
            }
        # Brand-new empty Sheet on a shared PC with 2+ EFT accounts -> FAIL CLOSED!
        for acc in local_accounts:
            entry = dict(acc)
            entry["guard_status"] = "pending_selection"
            entry["guard_label"] = "Requiere selección"
            classified.append(entry)
        return {
            "status": "selection_required",
            "needs_selection": True,
            "effective_allowed_profiles": {},  # empty dict -> blocks all events until user picks!
            "authorized_profiles": {},
            "local_accounts": classified,
            "matched_accounts_count": 0,
            "foreign_accounts_count": len(local_accounts),
            "unacknowledged_foreign_count": len(local_accounts),
            "message": (
                f"Se detectaron {len(local_accounts)} cuentas distintas de Escape from Tarkov en esta PC. "
                "Elegí cuál es la tuya antes de importar para no mezclar progreso."
            ),
        }

    # Returning user / authorized pool exists
    effective_allowed = dict(authorized)
    for acc in local_accounts:
        profs: Dict[str, str] = dict(acc.get("profiles") or {})  # type: ignore[arg-type]
        entry = dict(acc)
        overlaps_auth = any(fp in authorized for fp in profs)
        all_ignored = bool(profs) and all(fp in ignored_set for fp in profs)
        if overlaps_auth:
            matched_count += 1
            # Also auto-allow the sibling mode (Regular <-> PvpSeason) of the SAME EFT AccountId!
            for fp, md in profs.items():
                effective_allowed[fp] = md
            entry["guard_status"] = "authorized"
            entry["guard_label"] = "Tu cuenta (verificada)"
        elif all_ignored:
            foreign_count += 1
            entry["guard_status"] = "ignored"
            entry["guard_label"] = "Otra cuenta (ignorada)"
        else:
            foreign_count += 1
            unacked_foreign_count += 1
            entry["guard_status"] = "foreign"
            entry["guard_label"] = "Bloqueada (otra cuenta EFT)"
        classified.append(entry)

    if matched_count == 0 and foreign_count > 0:
        status = "foreign_only"
        msg = (
            "Los logs locales de esta PC pertenecen a otra cuenta de Escape from Tarkov distinta a tu nube. "
            "No se mezcló ningún evento. Jugá con tu cuenta en esta PC o autorizá el perfil si cambiaste de cuenta."
        )
    elif foreign_count > 0:
        status = "foreign_detected"
        msg = (
            f"Tu cuenta está sincronizada y protegida. Se bloqueó automáticamente "
            f"{foreign_count} otra cuenta de EFT detectada en esta PC para evitar mezclar misiones."
        )
    else:
        status = "ok"
        msg = "Protegido: los logs de esta PC coinciden 100 % con tu cuenta en la nube."

    return {
        "status": status,
        "needs_selection": False,
        "effective_allowed_profiles": effective_allowed,
        "authorized_profiles": authorized,
        "local_accounts": classified,
        "matched_accounts_count": matched_count,
        "foreign_accounts_count": foreign_count,
        "unacknowledged_foreign_count": unacked_foreign_count,
        "message": msg,
    }
