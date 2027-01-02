"""Unified per-user configuration store for TARKOIDE Desktop v2."""

from __future__ import annotations

import json
import os
import sys
from dataclasses import asdict, dataclass, field
from pathlib import Path
from typing import Any, Dict, List, Optional


def _portable_anchor_dir() -> Path:
    if getattr(sys, "frozen", False):
        exe_dir = Path(sys.executable).resolve().parent
        if exe_dir.name == "_internal":
            return exe_dir.parent
        return exe_dir
    return Path(__file__).resolve().parent.parent


def is_portable_mode(anchor_dir: Optional[Path] = None) -> bool:
    """Return True when TARKOIDE is running in self-contained Portable Mode."""
    if os.environ.get("TARKOIDE_PORTABLE", "").strip().lower() in ("1", "true", "yes"):
        return True
    base = anchor_dir or _portable_anchor_dir()
    return (base / "portable.flag").is_file() or (base / "TarkoideData").is_dir()


def default_app_data_dir(anchor_dir: Optional[Path] = None) -> Path:
    env_dir = os.environ.get("TARKOIDE_APP_DATA")
    if env_dir:
        return Path(env_dir)
    base = anchor_dir or _portable_anchor_dir()
    if is_portable_mode(base):
        return base / "TarkoideData"
    local_app = os.environ.get("LOCALAPPDATA")
    if local_app:
        return Path(local_app) / "TarkoideDesktop"
    return Path.home() / ".config" / "tarkoide_desktop"


@dataclass
class TarkoideConfig:
    schema_version: int = 1
    default_mode: str = "Regular"  # Regular | PvpSeason
    logs_dir: str = ""  # Empty = auto-detect Steam/BSG
    sync_backend: str = "local"  # "local" | "google_oauth" | "tarkoide_sync"
    sync_dir: str = ""  # Empty = auto-detect TarkoideSync in Drive
    spreadsheet_id: str = ""
    spreadsheet_title: str = "Tarkoide"
    google_client_id: str = ""
    google_client_secret: str = ""
    watch_interval_seconds: int = 60
    auto_publish_sync: bool = True
    sync_on_startup: bool = True
    api_port: int = 8742
    ocr_language: str = "en"
    account_name: str = ""
    account_level: int = 0
    account_prestige: int = 0
    account_faction: str = ""
    account_profiles: Dict[str, Dict[str, Any]] = field(default_factory=dict)  # {"Regular": {...}, "PvpSeason": {...}}
    tarkovtracker_host: str = "tarkovtracker.org"
    tarkovtracker_auto_push: bool = False
    tarkovtracker_auto_push_by_mode: Dict[str, bool] = field(default_factory=dict)
    trusted_profiles: Dict[str, str] = field(default_factory=dict)  # {huella: mode} authorized by user
    ignored_profiles: List[str] = field(default_factory=list)  # foreign huellas acknowledged & silenced
    mode_reset_at: Dict[str, str] = field(default_factory=dict)  # {"Regular": "YYYY-MM-DD HH:MM:SS", "PvpSeason": ...}
    mode_reset_history: List[Dict[str, str]] = field(default_factory=list)  # non-destructive undo/audit trail
    minimize_to_tray: bool = False  # False while developing (closing X exits cleanly); user-configurable in UI


def normalize_tarkoide_mode(mode: Optional[str]) -> str:
    """Normalize mode string to canonical 'Regular' or 'PvpSeason'."""
    low = str(mode or "").strip().lower()
    if low in ("pvpseason", "pvp-season", "seasonal", "szn"):
        return "PvpSeason"
    return "Regular"


def get_mode_account_profile(
    cfg: TarkoideConfig, mode: Optional[str] = None
) -> Dict[str, Any]:
    """Return isolated PMC profile (name, level, prestige, faction) for Regular or PvpSeason."""
    mk = normalize_tarkoide_mode(mode or cfg.default_mode)
    stored = (cfg.account_profiles or {}).get(mk)
    if isinstance(stored, dict):
        name = str(stored.get("name") or "").strip()
        try:
            level = max(0, min(79, int(stored.get("level") or 0)))
        except (TypeError, ValueError):
            level = 0
        try:
            prestige = max(0, min(20, int(stored.get("prestige") or 0)))
        except (TypeError, ValueError):
            prestige = 0
        faction = str(stored.get("faction") or "").strip()
        return {
            "mode": mk,
            "name": name,
            "level": level,
            "prestige": prestige,
            "faction": faction,
        }
    if mk == "Regular":
        return {
            "mode": "Regular",
            "name": str(cfg.account_name or "").strip(),
            "level": max(0, min(79, int(cfg.account_level or 0))),
            "prestige": max(0, min(20, int(cfg.account_prestige or 0))),
            "faction": str(cfg.account_faction or "").strip(),
        }
    # PvpSeason starts cleanly empty — never inherits Regular's profile!
    return {"mode": "PvpSeason", "name": "", "level": 0, "prestige": 0, "faction": ""}


def set_mode_account_profile(
    cfg: TarkoideConfig,
    mode: Optional[str],
    *,
    name: Optional[str] = None,
    level: Optional[int] = None,
    prestige: Optional[int] = None,
    faction: Optional[str] = None,
) -> Dict[str, Any]:
    """Update a single mode's PMC profile without affecting the other mode."""
    mk = normalize_tarkoide_mode(mode or cfg.default_mode)
    cur = get_mode_account_profile(cfg, mk)
    if name is not None:
        cur["name"] = str(name or "").strip()[:32]
    if faction is not None:
        cur["faction"] = str(faction or "").strip()[:16]
    if level is not None:
        try:
            cur["level"] = max(0, min(79, int(level or 0)))
        except (TypeError, ValueError):
            pass
    if prestige is not None:
        try:
            cur["prestige"] = max(0, min(20, int(prestige or 0)))
        except (TypeError, ValueError):
            pass

    profiles = dict(cfg.account_profiles or {})
    profiles[mk] = {
        "name": cur["name"],
        "level": cur["level"],
        "prestige": cur["prestige"],
        "faction": cur["faction"],
    }
    cfg.account_profiles = profiles
    # Mirror Regular into legacy top-level fields for 100% backward compatibility
    if mk == "Regular":
        cfg.account_name = cur["name"]
        cfg.account_level = cur["level"]
        cfg.account_prestige = cur["prestige"]
        cfg.account_faction = cur["faction"]
    return cur


def get_mode_tt_auto_push(cfg: TarkoideConfig, mode: Optional[str] = None) -> bool:
    mk = normalize_tarkoide_mode(mode or cfg.default_mode)
    by_mode = cfg.tarkovtracker_auto_push_by_mode or {}
    if mk in by_mode:
        return bool(by_mode[mk])
    if mk == "Regular":
        return bool(cfg.tarkovtracker_auto_push)
    return False


def set_mode_tt_auto_push(
    cfg: TarkoideConfig, mode: Optional[str], enabled: bool
) -> bool:
    mk = normalize_tarkoide_mode(mode or cfg.default_mode)
    by_mode = dict(cfg.tarkovtracker_auto_push_by_mode or {})
    by_mode[mk] = bool(enabled)
    cfg.tarkovtracker_auto_push_by_mode = by_mode
    if mk == "Regular":
        cfg.tarkovtracker_auto_push = bool(enabled)
    return bool(enabled)


def config_file_path(app_dir: Optional[Path] = None) -> Path:
    return (app_dir or default_app_data_dir()) / "config.json"


def load_config(app_dir: Optional[Path] = None) -> TarkoideConfig:
    path = config_file_path(app_dir)
    if not path.is_file():
        return TarkoideConfig()
    try:
        raw = json.loads(path.read_text(encoding="utf-8"))
        if not isinstance(raw, dict):
            return TarkoideConfig()
        valid_fields = {f for f in TarkoideConfig.__dataclass_fields__}
        filtered = {k: v for k, v in raw.items() if k in valid_fields}
        return TarkoideConfig(**filtered)
    except (OSError, json.JSONDecodeError, TypeError):
        return TarkoideConfig()


def save_config(cfg: TarkoideConfig, app_dir: Optional[Path] = None) -> Path:
    path = config_file_path(app_dir)
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(".tmp")
    tmp.write_text(
        json.dumps(asdict(cfg), ensure_ascii=False, indent=2),
        encoding="utf-8",
    )
    tmp.replace(path)
    return path
