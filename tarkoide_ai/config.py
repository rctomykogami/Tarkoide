"""Unified per-user configuration store for TARKOIDE Desktop v2."""

from __future__ import annotations

import json
import os
import sys
from dataclasses import asdict, dataclass, field
from pathlib import Path
from typing import Dict, List, Optional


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
    tarkovtracker_host: str = "tarkovtracker.org"
    tarkovtracker_auto_push: bool = False
    trusted_profiles: Dict[str, str] = field(default_factory=dict)  # {huella: mode} authorized by user
    ignored_profiles: List[str] = field(default_factory=list)  # foreign huellas acknowledged & silenced
    mode_reset_at: Dict[str, str] = field(default_factory=dict)  # {"Regular": "YYYY-MM-DD HH:MM:SS", "PvpSeason": ...}
    mode_reset_history: List[Dict[str, str]] = field(default_factory=list)  # non-destructive undo/audit trail
    minimize_to_tray: bool = False  # False while developing (closing X exits cleanly); user-configurable in UI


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
