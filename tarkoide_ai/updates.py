"""Lightweight GitHub Releases update checker for TARKOIDE (strictly read-only, offline-safe)."""

from __future__ import annotations

import json
import re
import urllib.error
import urllib.request
from typing import Any, Callable, Dict, Optional, Tuple

from . import __version__

GITHUB_RELEASES_API = "https://api.github.com/repos/rctomykogami/Tarkoide/releases?per_page=8"
_SEMVER_RE = re.compile(r"^v?(\d+)\.(\d+)\.(\d+)(?:-([0-9A-Za-z.-]+))?$")


def parse_version_key(version_str: str) -> Optional[Tuple[int, int, int, int, Tuple[Tuple[int, Any], ...]]]:
    """Parse SemVer string into a sortable tuple where final releases beat prereleases.

    Example order:
      1.0.0-beta.2.2 < 1.0.0-beta.2.3 < 1.0.0-rc.1 < 1.0.0 < 1.0.1
    """
    m = _SEMVER_RE.match(str(version_str or "").strip())
    if not m:
        return None
    major, minor, patch = int(m.group(1)), int(m.group(2)), int(m.group(3))
    pre_raw = m.group(4)
    if not pre_raw:
        return (major, minor, patch, 1, ())
    pre_parts = []
    for tok in pre_raw.split("."):
        if tok.isdigit():
            pre_parts.append((0, int(tok)))
        else:
            pre_parts.append((1, tok.lower()))
    return (major, minor, patch, 0, tuple(pre_parts))


def is_newer_version(candidate: str, current: str) -> bool:
    c_key = parse_version_key(candidate)
    cur_key = parse_version_key(current)
    if c_key is None or cur_key is None:
        return False
    return c_key > cur_key


def _default_fetch_releases(timeout_seconds: float = 4.0) -> Any:
    req = urllib.request.Request(
        GITHUB_RELEASES_API,
        headers={
            "Accept": "application/vnd.github+json",
            "User-Agent": f"TARKOIDE/{__version__}",
        },
        method="GET",
    )
    with urllib.request.urlopen(req, timeout=timeout_seconds) as resp:
        return json.loads(resp.read().decode("utf-8"))


def check_latest_github_release(
    current_version: Optional[str] = None,
    fetch_fn: Optional[Callable[[], Any]] = None,
) -> Dict[str, Any]:
    """Check GitHub Releases for a newer TARKOIDE build (never raises on offline/errors)."""
    cur = str(current_version or __version__).strip().lstrip("v")
    try:
        raw = fetch_fn() if fetch_fn is not None else _default_fetch_releases()
        if not isinstance(raw, list):
            return {
                "checked": False,
                "current_version": cur,
                "update_available": False,
            }

        best_key = None
        best_rel: Optional[Dict[str, Any]] = None
        for rel in raw:
            if not isinstance(rel, dict) or rel.get("draft"):
                continue
            tag = str(rel.get("tag_name") or "").strip()
            vkey = parse_version_key(tag)
            if vkey is None:
                continue
            if best_key is None or vkey > best_key:
                best_key = vkey
                best_rel = rel

        if best_rel is None:
            return {
                "checked": True,
                "current_version": cur,
                "latest_version": cur,
                "update_available": False,
            }

        latest_tag = str(best_rel.get("tag_name") or "").strip()
        latest_clean = latest_tag.lstrip("v")
        zip_url = ""
        for asset in best_rel.get("assets") or []:
            if isinstance(asset, dict) and str(asset.get("name") or "").lower().endswith(".zip"):
                zip_url = str(asset.get("browser_download_url") or "")
                break

        return {
            "checked": True,
            "current_version": cur,
            "latest_version": latest_clean,
            "latest_tag": latest_tag,
            "prerelease": bool(best_rel.get("prerelease", False)),
            "update_available": is_newer_version(latest_clean, cur),
            "release_url": str(
                best_rel.get("html_url")
                or f"https://github.com/rctomykogami/Tarkoide/releases/tag/{latest_tag}"
            ),
            "download_url": zip_url,
            "published_at": str(best_rel.get("published_at") or ""),
        }
    except (urllib.error.URLError, TimeoutError, json.JSONDecodeError, OSError, ValueError):
        return {
            "checked": False,
            "current_version": cur,
            "update_available": False,
        }
