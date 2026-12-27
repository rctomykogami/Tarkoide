"""Zero-cost local OCR quest matcher + EFT visual status + prerequisite tree engine.

Allows a player (on a new PC or auditing existing progress) to scan 1 or more
screenshots of Escape from Tarkov's Tasks screen using Windows built-in
`Windows.Media.Ocr` (100% free, offline, no paid AI).

Pipeline:
1. Extract text lines + bounding boxes + row pixel colors via `scripts/ocr-extract.ps1`.
2. Classify each screenshot and automatically ignore non-EFT screenshots (e.g.
   TARKOIDE's own window, browser tabs, desktop captures).
3. For Escape from Tarkov `Traders -> TASKS` and `Character -> TASKS` screens,
   parse ONLY the quest list column (ignoring descriptions/objectives and
   Operational Tasks) and classify each row's exact state:
     - `Completada` (teal/blue row or selected header `completed` / `Rewards (received)`)
     - `Aceptada` / `Aceptada (Lista para entregar)` (warm brown/amber or green row)
     - `No aceptada` (neutral dark-gray row or selected `ACCEPT` / `available`)
     - `Bloqueada` (dark-red row or red lock icon or selected `locked`)
4. Match quest titles against the official `json.tarkov.dev` catalog (handling
   EFT's leading icon OCR artifacts like `p Scout` -> `Scout`).
5. Walk `taskRequirements` backwards from `Aceptada`, `Completada`, and
   `No aceptada` quests (NEVER from `Bloqueada`) to infer prerequisite quests
   that must already be completed.
"""

from __future__ import annotations

import json
import re
import subprocess
import sys
from collections import defaultdict
from dataclasses import dataclass, field
from difflib import SequenceMatcher
from pathlib import Path
from typing import Any, Dict, List, Optional, Sequence, Tuple

from .store import fetch_tarkov_dev_catalog, load_rich_catalog_cached_only

# Common UI noise words on the EFT Tasks screen that should never match short quest titles alone
UI_STOPWORDS = {
    "tasks",
    "task",
    "active",
    "ready",
    "complete",
    "completed",
    "failed",
    "locked",
    "started",
    "available",
    "any location",
    "any",
    "all",
    "type",
    "status",
    "location",
    "trader",
    "traders",
    "accept",
    "hand over",
    "turn in",
    "receive",
    "progress",
    "reward",
    "rewards",
    "objectives",
    "description",
    "essential tasks",
    "operational tasks",
    "show completed",
    "show locked",
    "main menu",
    "hideout",
    "flea market",
    "handbook",
    "messenger",
    "character",
    "trading",
    "services",
    "customs",
    "woods",
    "shoreline",
    "interchange",
    "reserve",
    "lighthouse",
    "factory",
    "streets of tarkov",
    "ground zero",
    "the lab",
    "labs",
    "prapor",
    "therapist",
    "fence",
    "skier",
    "peacekeeper",
    "mechanic",
    "ragman",
    "jaeger",
    "lightkeeper",
    "ref",
    "loyalty level",
    "loyalty level 1",
    "loyalty level 2",
    "loyalty level 3",
    "loyalty level 4",
}

STATUS_HINT_RE = re.compile(
    r"\b(active[l!\|1]?|ready(?:\s+to\s+complete)?|complete[d]?|failed|locked|available)\b",
    re.IGNORECASE,
)
LEADING_ICON_NOISE_RE = re.compile(
    r"^(?:[a-z0-9@°•·»>\-\*\+\|&~_]|_[a-z0-9]\.?|ii|oo)\s+(?=[A-Z@°•·»>\-\*\+\|&~_a-z0-9])"
)
VERSION_WATERMARK_RE = re.compile(r"^\d+\.\d+[\._]\d+")
NON_ALNUM_RE = re.compile(r"[^a-z0-9\s]+")
MULTISPACE_RE = re.compile(r"\s+")

TARKOIDE_UI_MARKERS = (
    "tarkoide",
    "escaner ocr",
    "escáner ocr",
    "activas detectadas",
    "completadas inferidas",
    "desktop 2.0",
    "plan de raids",
    "conectar ia",
    "asistente rápido de vinculación",
    "asistente rapido de vinculacion",
    "windows.media.ocr",
)

EFT_TRADERS_MARKERS = (
    "show completed",
    "show locked",
    "essential tasks",
    "operational tasks",
    "loyalty level 1",
    "loyalty level 2",
    "loyalty level 3",
    "loyalty level 4",
    "current attitude",
    "next loyalty level",
    "reward in next tasks",
    "trading",
    "services",
    "flea market",
    "hideout",
    "main menu",
)

EFT_CHARACTER_TASKS_MARKERS = (
    "tasks",
    "location",
    "status",
    "trader",
    "hideout",
    "flea market",
    "handbook",
    "character",
    "active",
    "ready",
)


def strip_leading_icon_noise(raw_line: str) -> str:
    """Remove leading OCR icon artifacts produced by EFT quest icons (e.g. 'v @ Scout', '_a. Drip-Out')."""
    s = raw_line.strip()
    for _ in range(3):
        m = LEADING_ICON_NOISE_RE.match(s)
        if not m:
            break
        first_tok = s[: m.end()].strip()
        # Preserve valid English articles ("A Helping Hand", "A Shooter Born in Heaven")
        if first_tok in ("A", "I"):
            break
        candidate = s[m.end() :].strip()
        if len(candidate) < 4:
            break
        if candidate[0].isupper() or LEADING_ICON_NOISE_RE.match(candidate):
            s = candidate
        else:
            break
    return s


def normalize_quest_text(text: str) -> str:
    """Normalize quest title / OCR line for resilient matching."""
    s = text.lower().strip()
    s = s.replace("—", " ").replace("–", " ").replace("-", " ").replace("_", " ")
    s = s.replace("pt.", "part ").replace("pt ", "part ")
    s = NON_ALNUM_RE.sub(" ", s)
    s = MULTISPACE_RE.sub(" ", s).strip()
    return s


def strip_ui_suffixes(norm_line: str) -> str:
    """Strip trailing EFT table columns (map name / status badge / trader) from an OCR row."""
    tokens = norm_line.split()
    trailing_noise = {
        "active",
        "ready",
        "complete",
        "completed",
        "failed",
        "locked",
        "started",
        "available",
        "any",
        "location",
        "customs",
        "woods",
        "shoreline",
        "interchange",
        "reserve",
        "lighthouse",
        "factory",
        "labs",
        "lab",
        "ground",
        "zero",
        "streets",
        "tarkov",
        "prapor",
        "therapist",
        "skier",
        "peacekeeper",
        "mechanic",
        "ragman",
        "jaeger",
        "fence",
        "lightkeeper",
        "ref",
    }
    trimmed = list(tokens)
    while len(trimmed) > 1 and trimmed[-1] in trailing_noise:
        trimmed.pop()
    return " ".join(trimmed)


def detect_status_hint(raw_line: str) -> Optional[str]:
    m = STATUS_HINT_RE.search(raw_line)
    if not m:
        return None
    val = m.group(1).lower()
    if "ready" in val:
        return "Aceptada (Lista para entregar)"
    if "complete" in val:
        return "Completada"
    if "fail" in val:
        return "Fallida"
    if "lock" in val:
        return "Bloqueada"
    if "avail" in val:
        return "No aceptada"
    return "Aceptada"


def canonical_bucket(status_hint: Optional[str]) -> str:
    """Map any status label into one of 4 canonical OCR buckets."""
    s = (status_hint or "").lower()
    if "complet" in s:
        return "completed"
    if "bloquea" in s or "lock" in s:
        return "locked"
    if "no acept" in s or "dispon" in s or "avail" in s:
        return "available"
    return "active"


def classify_eft_row_visual_status(
    row_bg_rgb: Optional[Sequence[int]],
    lock_red_px: int = 0,
    row_green_px: int = 0,
    selected_status: Optional[str] = None,
) -> Optional[str]:
    """Classify an EFT Traders->TASKS left-sidebar row from its real background RGB & icons.

    Calibrated on real Escape from Tarkov 1.0+ UI screenshots:
      - Selected row: bright beige/sand (~159, 157, 144) -> resolved via right-panel header
      - Locked: dark red (~37, 12, 12) and/or red lock icon pixels >= 6
      - Completed: teal/dark blue (~13, 24, 30) -> B > G > R, B - R >= 9
      - Ready to complete: green tint or bright green icon pixels >= 8
      - Active (Accepted): warm brown/amber (~32, 23, 9) -> R > G > B, R - B >= 12
      - Available (Not accepted): neutral dark gray/charcoal (max-min <= 8, avg 14..75)
    """
    if not row_bg_rgb or len(row_bg_rgb) < 3:
        return None
    r, g, b = int(row_bg_rgb[0]), int(row_bg_rgb[1]), int(row_bg_rgb[2])

    # 1. Currently selected row (bright beige highlight)
    # Only trust it if right-panel header told us its true status; on cropped sidebars without right panel, return None (unknown)
    if min(r, g, b) >= 115:
        return selected_status

    # 2. Locked row (red lock icon OR dark-red background)
    if lock_red_px >= 6 or ((r - g) >= 13 and (r - b) >= 13 and abs(g - b) <= 8):
        return "Bloqueada"

    # 3. Completed row (teal / blue background)
    if b > g > r and (b - r) >= 9 and (g - r) >= 5:
        return "Completada"

    # 4. Ready to complete (green background or bright green completion icon)
    if row_green_px >= 8 or ((g - r) >= 8 and (g - b) >= 8):
        return "Aceptada (Lista para entregar)"

    # 5. Active / Accepted row (warm brown / amber background)
    if r > g > b and (r - b) >= 12 and (g - b) >= 6:
        return "Aceptada"

    # 6. Available / Not yet accepted row (neutral dark gray/charcoal, no red/blue/brown tint)
    avg = (r + g + b) / 3.0
    if (max(r, g, b) - min(r, g, b)) <= 8 and 14 <= avg <= 80:
        return "No aceptada"

    return None


def _is_selected_beige_rgb(row_bg_rgb: Optional[Sequence[int]]) -> bool:
    if not row_bg_rgb or len(row_bg_rgb) < 3:
        return False
    return min(int(row_bg_rgb[0]), int(row_bg_rgb[1]), int(row_bg_rgb[2])) >= 115


def _count_eft_colored_sidebar_rows(
    lines: Sequence[Dict[str, Any]], width: int, height: int
) -> int:
    """Count distinct Y-rows exhibiting EFT Traders->Tasks colored quest-card RGBs."""
    is_landscape = (width >= 960 and width >= int(height * 1.15)) if (width and height) else True
    max_x = (
        int(width * 0.30)
        if (is_landscape and width)
        else (int(width * 0.85) if width else 10_000)
    )
    row_band = max(28, int(height * 0.035)) if height else 28
    distinct_ys: List[int] = []
    for ln in lines:
        bg = ln.get("row_bg_rgb")
        if not bg:
            continue
        lx = int(ln.get("x") or 0)
        ly = int(ln.get("y") or 0)
        if lx >= max_x:
            continue
        st = classify_eft_row_visual_status(
            bg,
            lock_red_px=int(ln.get("lock_red_px") or 0),
            row_green_px=int(ln.get("row_green_px") or 0),
        )
        if st in ("Completada", "Aceptada", "Bloqueada", "Aceptada (Lista para entregar)"):
            if not any(abs(ly - prev_y) < row_band for prev_y in distinct_ys):
                distinct_ys.append(ly)
    return len(distinct_ys)


def _merge_horizontal_sidebar_rows(
    sidebar_lines: Sequence[Dict[str, Any]], height: int
) -> List[Dict[str, Any]]:
    """Merge horizontally split OCR fragments belonging to the same EFT sidebar quest row.

    Windows.Media.Ocr frequently splits long em-dash quest names across two lines at the
    same Y coordinate (e.g. `The Survivalist Path` + `- Wounded Beast`, delta-Y <= 8px),
    while distinct EFT quest rows sit ~65-70px apart.
    """
    if not sidebar_lines:
        return []
    row_tol = max(12, int(height * 0.015))
    ordered = sorted(
        sidebar_lines, key=lambda item: (int(item.get("y") or 0), int(item.get("x") or 0))
    )
    bands: List[List[Dict[str, Any]]] = []
    for ln in ordered:
        ly = int(ln.get("y") or 0)
        if not bands or abs(ly - int(bands[-1][0].get("y") or 0)) > row_tol:
            bands.append([ln])
        else:
            bands[-1].append(ln)

    merged: List[Dict[str, Any]] = []
    for band in bands:
        band.sort(key=lambda item: int(item.get("x") or 0))
        parts = [str(it.get("text") or "").strip() for it in band if str(it.get("text") or "").strip()]
        if not parts:
            continue
        row_bg = None
        for it in reversed(band):
            if it.get("row_bg_rgb") is not None:
                row_bg = it.get("row_bg_rgb")
                break
        merged.append(
            {
                "text": " ".join(parts),
                "x": int(band[0].get("x") or 0),
                "y": int(band[0].get("y") or 0),
                "row_bg_rgb": row_bg,
                "lock_red_px": max(int(it.get("lock_red_px") or 0) for it in band),
                "row_green_px": max(int(it.get("row_green_px") or 0) for it in band),
            }
        )
    return merged


def classify_screenshot_screen(img_doc: Dict[str, Any]) -> Tuple[str, str]:
    """Identify whether an OCR image is an EFT Tasks screen or a non-EFT screenshot."""
    lines = img_doc.get("lines") or []
    joined = "\n".join(str(ln.get("text") or "").lower() for ln in lines)

    # Reject TARKOIDE's own UI immediately
    tarkoide_hits = sum(1 for m in TARKOIDE_UI_MARKERS if m in joined)
    if tarkoide_hits >= 2:
        return (
            "non_eft_tarkoide",
            "Ignorada: es una captura de TARKOIDE, no de Escape from Tarkov.",
        )

    traders_hits = sum(1 for m in EFT_TRADERS_MARKERS if m in joined)
    if traders_hits >= 2:
        return ("eft_traders_tasks", "Escape from Tarkov (Traders -> Tasks)")

    width = int(img_doc.get("width") or 0)
    height = int(img_doc.get("height") or 0)
    is_narrow_crop = (width > 0 and height > 0) and (
        width < 960 and (width < int(height * 1.15) or width <= 820)
    )
    colored_rows = _count_eft_colored_sidebar_rows(lines, width, height)
    if is_narrow_crop and (
        (traders_hits >= 1 and colored_rows >= 1) or colored_rows >= 3
    ):
        return (
            "eft_traders_tasks",
            "Escape from Tarkov (Traders -> Tasks · recorte)",
        )

    char_hits = sum(1 for m in EFT_CHARACTER_TASKS_MARKERS if m in joined)
    if char_hits >= 3 and ("tasks" in joined or "location" in joined or "status" in joined):
        return ("eft_character_tasks", "Escape from Tarkov (Character -> Tasks)")

    # Compact/cropped screenshot: allow only if it has EFT/Tasks keywords and no terminal/IDE noise
    if width < 640 or height < 400:
        compact_eft_keywords = (
            "tasks",
            "essential tasks",
            "show completed",
            "show locked",
            "loyalty level",
            "active",
            "ready",
            "completed",
            "locked",
            "available",
            "customs",
            "woods",
            "shoreline",
            "interchange",
            "reserve",
            "lighthouse",
            "factory",
            "streets",
            "ground zero",
            "prapor",
            "therapist",
            "skier",
            "peacekeeper",
            "mechanic",
            "ragman",
            "jaeger",
        )
        if sum(1 for k in compact_eft_keywords if k in joined) >= 2:
            return ("generic_tasks", "Captura recortada de Tasks de Tarkov")
        return (
            "non_eft_other",
            "Ignorada: recorte sin interfaz de Tasks de Escape from Tarkov.",
        )

    # Full-size screenshot with zero EFT chrome markers -> skip safely
    return (
        "non_eft_other",
        "Ignorada: no se detecto la interfaz de Tasks de Escape from Tarkov.",
    )


def _resolve_traders_selected_status(lines: List[Dict[str, Any]], w: int, h: int) -> Tuple[Optional[str], Optional[str]]:
    """Read the currently selected quest's title and explicit status from the right-hand header."""
    selected_title: Optional[str] = None
    selected_status: Optional[str] = None
    has_accept_btn = False
    has_rewards_received = False

    for ln in lines:
        txt = str(ln.get("text") or "").strip()
        low = txt.lower()
        x = int(ln.get("x") or 0)
        y = int(ln.get("y") or 0)

        if "rewards (received)" in low or "(received)" in low:
            has_rewards_received = True

        # Top action bar sits around y = 17%..26% of image height
        if int(h * 0.16) <= y <= int(h * 0.27):
            if x < int(w * 0.30):
                if low == "accept" or low.startswith("accept "):
                    has_accept_btn = True
            elif x >= int(w * 0.72):
                hint = detect_status_hint(txt)
                if hint:
                    selected_status = hint
            elif int(w * 0.28) <= x < int(w * 0.65):
                # Selected quest title sits right after the COMPLETE/ACCEPT button
                clean = strip_leading_icon_noise(txt)
                if len(normalize_quest_text(clean)) >= 4 and normalize_quest_text(clean) not in UI_STOPWORDS:
                    if selected_title is None:
                        selected_title = clean

    if selected_status is None:
        if has_rewards_received:
            selected_status = "Completada"
        elif has_accept_btn:
            selected_status = "No aceptada"

    return selected_title, selected_status


def extract_eft_structured_observations(
    ocr_data: Dict[str, Any],
) -> Tuple[List[Tuple[str, str, Optional[str]]], List[Dict[str, Any]]]:
    """Convert raw `ocr-extract.ps1` output into `(file, text, forced_status)` observations."""
    observations: List[Tuple[str, str, Optional[str]]] = []
    scanned_files: List[Dict[str, Any]] = []

    for img in ocr_data.get("images") or []:
        fname = Path(str(img.get("file", ""))).name
        if not img.get("ok"):
            scanned_files.append(
                {
                    "file": fname,
                    "screen_type": "error",
                    "accepted": False,
                    "reason": str(img.get("error") or "Error al leer imagen"),
                    "rows_analyzed": 0,
                }
            )
            continue

        screen_type, reason = classify_screenshot_screen(img)
        if screen_type.startswith("non_eft_"):
            scanned_files.append(
                {
                    "file": fname,
                    "screen_type": screen_type,
                    "accepted": False,
                    "reason": reason,
                    "rows_analyzed": 0,
                }
            )
            continue

        w = int(img.get("width") or 1920)
        h = int(img.get("height") or 1080)
        lines = img.get("lines") or []
        rows_added = 0
        file_skipped_selected: List[str] = []

        if screen_type == "eft_traders_tasks":
            # Only treat as full-screen landscape EFT capture when width >= 960px;
            # shorter sidebar crops (e.g. 569x212 with 2 quest rows) must NEVER lose top rows to a 28% header cutoff!
            is_landscape = (w >= 960) and (w >= int(h * 1.15))
            _, selected_status = (
                _resolve_traders_selected_status(lines, w, h)
                if is_landscape
                else (None, None)
            )
            max_x = int(w * 0.30) if is_landscape else int(w * 0.85)

            # Determine top cutoff (below Show completed/Show locked checkboxes if present)
            min_y = int(h * 0.28) if is_landscape else 0
            for ln in lines:
                txt_low = str(ln.get("text") or "").lower()
                lx = int(ln.get("x") or 0)
                ly = int(ln.get("y") or 0)
                if lx < max_x and ("show completed" in txt_low or "show locked" in txt_low):
                    min_y = max(min_y, ly + int(ln.get("height") or 16))

            # Find y-coordinate of OPERATIONAL TASKS / MAIN MENU footer so we ignore daily/weekly tasks below it
            op_y = h
            for ln in lines:
                txt_low = str(ln.get("text") or "").lower()
                lx = int(ln.get("x") or 0)
                ly = int(ln.get("y") or 0)
                if lx < max_x and ("operational tasks" in txt_low or "main menu" in txt_low or "hideout" in txt_low):
                    op_y = min(op_y, ly)

            # Collect sidebar candidate lines and merge horizontally split em-dash fragments
            sidebar_candidates: List[Dict[str, Any]] = []
            for ln in lines:
                raw_txt = str(ln.get("text") or "").strip()
                if not raw_txt or VERSION_WATERMARK_RE.match(raw_txt):
                    continue
                lx = int(ln.get("x") or 0)
                ly = int(ln.get("y") or 0)
                if lx >= max_x:
                    continue
                if ly < min_y or ly >= op_y or ly >= int(h * 0.96):
                    continue
                sidebar_candidates.append(ln)

            for ln in _merge_horizontal_sidebar_rows(sidebar_candidates, h):
                raw_txt = str(ln.get("text") or "").strip()
                if not raw_txt or VERSION_WATERMARK_RE.match(raw_txt):
                    continue

                cleaned = strip_leading_icon_noise(raw_txt)
                norm = normalize_quest_text(cleaned)
                if len(norm) < 4 or norm in UI_STOPWORDS:
                    continue
                if (
                    "show completed" in norm
                    or "show locked" in norm
                    or "essential tasks" in norm
                    or norm.startswith("loyalty level")
                ):
                    continue

                row_bg = ln.get("row_bg_rgb")
                visual_status = classify_eft_row_visual_status(
                    row_bg,
                    lock_red_px=int(ln.get("lock_red_px") or 0),
                    row_green_px=int(ln.get("row_green_px") or 0),
                    selected_status=selected_status,
                )
                # On real EFT Traders->Tasks screenshots, skip rows whose visual status is indeterminate
                # (e.g., selected beige row in a cropped sidebar with no right-panel header!)
                if visual_status is None and row_bg is not None:
                    if _is_selected_beige_rgb(row_bg):
                        file_skipped_selected.append(cleaned)
                    continue
                observations.append((fname, cleaned, visual_status))
                rows_added += 1

        elif screen_type == "eft_character_tasks":
            # Group lines on the same horizontal row so quest title pairs with right-hand status text
            band_tol = max(14, int(h * 0.018))
            sorted_lines = sorted(lines, key=lambda item: (int(item.get("y") or 0), int(item.get("x") or 0)))
            bands: List[List[Dict[str, Any]]] = []
            for ln in sorted_lines:
                ly = int(ln.get("y") or 0)
                if ly < int(h * 0.12) or ly > int(h * 0.94):
                    continue
                if not bands or abs(ly - int(bands[-1][0].get("y") or 0)) > band_tol:
                    bands.append([ln])
                else:
                    bands[-1].append(ln)

            for band in bands:
                band_sorted = sorted(band, key=lambda item: int(item.get("x") or 0))
                band_status: Optional[str] = None
                for item in band_sorted:
                    st = detect_status_hint(str(item.get("text") or ""))
                    if st:
                        band_status = st
                # Use leftmost substantive text as quest title candidate
                for item in band_sorted:
                    if int(item.get("x") or 0) > int(w * 0.50):
                        continue
                    cleaned = strip_leading_icon_noise(str(item.get("text") or "").strip())
                    norm = normalize_quest_text(cleaned)
                    if len(norm) < 4 or norm in UI_STOPWORDS:
                        continue
                    observations.append((fname, cleaned, band_status))
                    rows_added += 1
                    break

        else:
            # Generic/synthetic compact screenshot — STILL honor row_bg_rgb when available
            # so cropped EFT rows NEVER default blue/red/beige rows to "Aceptada"!
            has_rgb = any(ln.get("row_bg_rgb") is not None for ln in lines)
            iter_lines = _merge_horizontal_sidebar_rows(lines, h) if has_rgb else lines
            for ln in iter_lines:
                raw_txt = str(ln.get("text") or "").strip()
                if not raw_txt or VERSION_WATERMARK_RE.match(raw_txt):
                    continue
                cleaned = strip_leading_icon_noise(raw_txt)
                norm = normalize_quest_text(cleaned)
                if len(norm) < 4 or norm in UI_STOPWORDS:
                    continue
                row_bg = ln.get("row_bg_rgb")
                if row_bg is not None:
                    visual_status = classify_eft_row_visual_status(
                        row_bg,
                        lock_red_px=int(ln.get("lock_red_px") or 0),
                        row_green_px=int(ln.get("row_green_px") or 0),
                    )
                    if visual_status is None:
                        if _is_selected_beige_rgb(row_bg):
                            file_skipped_selected.append(cleaned)
                        continue
                    observations.append((fname, cleaned, visual_status))
                else:
                    observations.append((fname, cleaned, detect_status_hint(raw_txt)))
                rows_added += 1

        scanned_files.append(
            {
                "file": fname,
                "screen_type": screen_type,
                "accepted": True,
                "reason": reason,
                "rows_analyzed": rows_added,
                "skipped_selected": file_skipped_selected,
            }
        )

    return observations, scanned_files


@dataclass
class MatchedQuest:
    quest_id: str
    name: str
    trader: str
    primary_map: str
    kappa_required: Optional[bool]
    confidence: float
    match_kind: str  # "exact" | "substring" | "fuzzy"
    status_hint: str
    bucket: str  # "active" | "completed" | "available" | "locked"
    source_line: str
    source_file: str


@dataclass
class InferredQuest:
    quest_id: str
    name: str
    trader: str
    primary_map: str
    kappa_required: Optional[bool]
    required_by: List[str] = field(default_factory=list)


def _serialize_matched(q: MatchedQuest) -> Dict[str, Any]:
    return {
        "quest_id": q.quest_id,
        "name": q.name,
        "trader": q.trader,
        "primary_map": q.primary_map,
        "kappa_required": q.kappa_required,
        "confidence": q.confidence,
        "match_kind": q.match_kind,
        "status_hint": q.status_hint,
        "bucket": q.bucket,
        "source_line": q.source_line,
        "source_file": q.source_file,
    }


def match_ocr_lines_to_catalog(
    ocr_lines: Sequence[Tuple[Any, ...]],
    catalog: Dict[str, Dict[str, Any]],
    min_accept_score: float = 0.88,
    min_review_score: float = 0.78,
) -> Dict[str, Any]:
    """Match `(source_file, raw_line[, forced_status])` tuples against a `json.tarkov.dev` catalog."""
    exact_index: Dict[str, List[Dict[str, Any]]] = defaultdict(list)
    catalog_entries: List[Tuple[str, Dict[str, Any]]] = []

    for _, task in catalog.items():
        qname = str(task.get("name") or "").strip()
        if not qname:
            continue
        norm = normalize_quest_text(qname)
        if not norm or norm in UI_STOPWORDS:
            continue
        exact_index[norm].append(task)
        catalog_entries.append((norm, task))

    catalog_entries.sort(key=lambda item: len(item[0]), reverse=True)

    # Priority if the same quest appears across multiple screenshots:
    # completed > active > available > locked
    bucket_rank = {"locked": 0, "available": 1, "active": 2, "completed": 3}
    best_accepted: Dict[str, MatchedQuest] = {}
    best_review: Dict[str, MatchedQuest] = {}
    ignored_lines: List[str] = []

    for item in ocr_lines:
        src_file = str(item[0])
        raw_line = str(item[1])
        forced_status: Optional[str] = str(item[2]) if len(item) >= 3 and item[2] else None

        clean_raw = strip_leading_icon_noise(raw_line.strip())
        norm_full = normalize_quest_text(clean_raw)
        if len(norm_full) < 4 or norm_full in UI_STOPWORDS:
            continue

        norm_trimmed = strip_ui_suffixes(norm_full)
        hint = forced_status or detect_status_hint(raw_line) or "Aceptada"
        bucket = canonical_bucket(hint)

        matched_task: Optional[Dict[str, Any]] = None
        score = 0.0
        kind = ""

        # 1. Exact match on full or trimmed OCR line (works for short names like "Scout" too!)
        for candidate_text in (norm_full, norm_trimmed):
            if candidate_text in exact_index and len(exact_index[candidate_text]) == 1:
                matched_task = exact_index[candidate_text][0]
                score = 1.0
                kind = "exact"
                break

        # 2. Token-boundary substring match (when table row contains title + map + status)
        if matched_task is None:
            padded = f" {norm_full} "
            for norm_q, task in catalog_entries:
                if len(norm_q) < 6:
                    continue
                if f" {norm_q} " in padded:
                    matched_task = task
                    score = 0.96
                    kind = "substring"
                    break

        # 3. Guarded fuzzy match against trimmed line (handles OCR typos like 0/O, I/l, rn/m)
        if matched_task is None and len(norm_trimmed) >= 6:
            best_ratio = 0.0
            second_ratio = 0.0
            best_cand: Optional[Dict[str, Any]] = None
            for norm_q, task in catalog_entries:
                if abs(len(norm_q) - len(norm_trimmed)) > max(5, int(len(norm_q) * 0.35)):
                    continue
                q_digits = re.findall(r"\d+", norm_q)
                l_digits = re.findall(r"\d+", norm_trimmed)
                if q_digits and l_digits and q_digits != l_digits:
                    continue
                ratio = SequenceMatcher(None, norm_trimmed, norm_q).ratio()
                if ratio > best_ratio:
                    second_ratio = best_ratio
                    best_ratio = ratio
                    best_cand = task
                elif ratio > second_ratio:
                    second_ratio = ratio

            if best_cand is not None and best_ratio >= min_review_score:
                if best_ratio - second_ratio >= 0.03 or best_ratio >= 0.95:
                    matched_task = best_cand
                    score = round(best_ratio, 3)
                    kind = "fuzzy"

        if matched_task is None:
            ignored_lines.append(clean_raw)
            continue

        qid = str(matched_task["id"])
        trader = str((matched_task.get("trader") or {}).get("name") or "Desconocido")
        pmap = str((matched_task.get("map") or {}).get("name") or "Sin mapa unico")
        mq = MatchedQuest(
            quest_id=qid,
            name=str(matched_task.get("name") or qid),
            trader=trader,
            primary_map=pmap,
            kappa_required=matched_task.get("kappaRequired"),
            confidence=score,
            match_kind=kind,
            status_hint=hint,
            bucket=bucket,
            source_line=clean_raw,
            source_file=src_file,
        )

        if score >= min_accept_score:
            prev = best_accepted.get(qid)
            if prev is None:
                best_accepted[qid] = mq
            else:
                # Prefer higher-certainty status rank when same quest appears twice; break ties by confidence
                if (bucket_rank.get(mq.bucket, 0), mq.confidence) > (
                    bucket_rank.get(prev.bucket, 0),
                    prev.confidence,
                ):
                    best_accepted[qid] = mq
            best_review.pop(qid, None)
        else:
            if qid not in best_accepted:
                prev = best_review.get(qid)
                if prev is None or mq.confidence > prev.confidence:
                    best_review[qid] = mq

    active_list = sorted(
        [q for q in best_accepted.values() if q.bucket == "active"],
        key=lambda q: (-q.confidence, q.trader, q.name),
    )
    completed_list = sorted(
        [q for q in best_accepted.values() if q.bucket == "completed"],
        key=lambda q: (-q.confidence, q.trader, q.name),
    )
    available_list = sorted(
        [q for q in best_accepted.values() if q.bucket == "available"],
        key=lambda q: (-q.confidence, q.trader, q.name),
    )
    locked_list = sorted(
        [q for q in best_accepted.values() if q.bucket == "locked"],
        key=lambda q: (-q.confidence, q.trader, q.name),
    )
    review_list = sorted(
        best_review.values(), key=lambda q: (-q.confidence, q.name)
    )

    # Infer completed prerequisites ONLY from unlocked/accepted/completed quests (NEVER locked!)
    seed_ids = [q.quest_id for q in (active_list + completed_list + available_list)]
    all_seen_ids = set(best_accepted.keys())
    inferred = infer_completed_prerequisites(
        active_quest_ids=seed_ids,
        catalog=catalog,
        exclude_ids=all_seen_ids,
    )

    return {
        "detected_count": len(active_list),
        "detected_completed_count": len(completed_list),
        "detected_available_count": len(available_list),
        "detected_locked_count": len(locked_list),
        "inferred_completed_count": len(inferred),
        "needs_review_count": len(review_list),
        "ignored_lines_count": len(ignored_lines),
        "detected_active": [_serialize_matched(q) for q in active_list],
        "detected_completed": [_serialize_matched(q) for q in completed_list],
        "detected_available": [_serialize_matched(q) for q in available_list],
        "detected_locked": [_serialize_matched(q) for q in locked_list],
        "inferred_completed": [
            {
                "quest_id": iq.quest_id,
                "name": iq.name,
                "trader": iq.trader,
                "primary_map": iq.primary_map,
                "kappa_required": iq.kappa_required,
                "required_by": iq.required_by,
            }
            for iq in inferred
        ],
        "needs_review": [
            {
                "quest_id": q.quest_id,
                "name": q.name,
                "trader": q.trader,
                "confidence": q.confidence,
                "source_line": q.source_line,
            }
            for q in review_list
        ],
    }


def infer_completed_prerequisites(
    active_quest_ids: List[str],
    catalog: Dict[str, Dict[str, Any]],
    exclude_ids: Optional[set] = None,
) -> List[InferredQuest]:
    """Walk `taskRequirements` backwards to deduce completed prerequisites.

    Only infers tasks whose requirement status explicitly includes `'complete'`,
    and never marks an excluded/already-observed quest as inferred-completed.
    """
    excluded = set(active_quest_ids)
    if exclude_ids:
        excluded |= set(exclude_ids)
    reasons: Dict[str, List[str]] = defaultdict(list)

    for start_id in active_quest_ids:
        start_name = str((catalog.get(start_id) or {}).get("name") or start_id)
        visited = {start_id}
        stack = [start_id]
        while stack:
            curr_id = stack.pop()
            task = catalog.get(curr_id)
            if not task:
                continue
            for req in task.get("taskRequirements") or []:
                if not isinstance(req, dict):
                    continue
                statuses = [str(s).lower() for s in (req.get("status") or [])]
                if statuses and "complete" not in statuses:
                    continue
                req_id = req.get("task_id")
                if not req_id and isinstance(req.get("task"), dict):
                    req_id = req["task"].get("id")
                if not req_id:
                    continue
                req_id = str(req_id)
                if req_id in visited:
                    continue
                visited.add(req_id)
                if req_id not in excluded:
                    if start_name not in reasons[req_id]:
                        reasons[req_id].append(start_name)
                stack.append(req_id)

    inferred: List[InferredQuest] = []
    for qid, req_by in reasons.items():
        task = catalog.get(qid) or {}
        inferred.append(
            InferredQuest(
                quest_id=qid,
                name=str(task.get("name") or qid),
                trader=str((task.get("trader") or {}).get("name") or "Desconocido"),
                primary_map=str((task.get("map") or {}).get("name") or "Sin mapa unico"),
                kappa_required=task.get("kappaRequired"),
                required_by=sorted(req_by),
            )
        )

    inferred.sort(key=lambda x: (x.trader, x.name))
    return inferred


def compare_ocr_with_current_progress(
    report: Dict[str, Any],
    current_quests: Sequence[Dict[str, Any]],
) -> List[Dict[str, Any]]:
    """Compare OCR-detected quest states against TARKOIDE's currently stored quests."""
    by_id = {str(q.get("quest_id") or ""): str(q.get("status") or "") for q in current_quests}
    diffs: List[Dict[str, Any]] = []

    def _check(item: Dict[str, Any], expected_tarkoide: str, ocr_label: str, apply_status: Optional[str]) -> None:
        qid = str(item.get("quest_id") or "")
        curr = by_id.get(qid)
        if curr is None:
            diffs.append(
                {
                    "quest_id": qid,
                    "name": item.get("name", qid),
                    "trader": item.get("trader", ""),
                    "ocr_status": ocr_label,
                    "tarkoide_status": "Sin registro",
                    "target_status": apply_status,
                    "kind": "missing_in_tarkoide",
                }
            )
        elif curr != expected_tarkoide:
            diffs.append(
                {
                    "quest_id": qid,
                    "name": item.get("name", qid),
                    "trader": item.get("trader", ""),
                    "ocr_status": ocr_label,
                    "tarkoide_status": curr,
                    "target_status": apply_status,
                    "kind": "conflict",
                }
            )

    for q in report.get("detected_completed") or []:
        _check(q, "Completada", "Completada (captura)", "Completada")
    for q in report.get("detected_active") or []:
        qid = str(q.get("quest_id") or "")
        # Never propose downgrading an already-completed quest back to Aceptada
        # (prevents older screenshots sitting in the same folder from spamming false conflicts!)
        if by_id.get(qid) == "Completada":
            continue
        _check(q, "Activa", q.get("status_hint") or "Aceptada", "Aceptada")
    for q in report.get("detected_available") or []:
        qid = str(q.get("quest_id") or "")
        curr = by_id.get(qid)
        if curr in ("Activa", "Completada"):
            diffs.append(
                {
                    "quest_id": qid,
                    "name": q.get("name", qid),
                    "trader": q.get("trader", ""),
                    "ocr_status": "No aceptada (disponible)",
                    "tarkoide_status": curr,
                    "target_status": None,
                    "kind": "conflict",
                }
            )
    for q in report.get("inferred_completed") or []:
        qid = str(q.get("quest_id") or "")
        curr = by_id.get(qid)
        if curr == "Activa":
            diffs.append(
                {
                    "quest_id": qid,
                    "name": q.get("name", qid),
                    "trader": q.get("trader", ""),
                    "ocr_status": "Completada (inferida)",
                    "tarkoide_status": curr,
                    "target_status": "Completada",
                    "kind": "conflict",
                }
            )
        elif curr is None:
            diffs.append(
                {
                    "quest_id": qid,
                    "name": q.get("name", qid),
                    "trader": q.get("trader", ""),
                    "ocr_status": "Completada (inferida)",
                    "tarkoide_status": "Sin registro",
                    "target_status": "Completada",
                    "kind": "missing_in_tarkoide",
                }
            )

    # Sort conflicts first, then missing entries
    diffs.sort(key=lambda d: (0 if d["kind"] == "conflict" else 1, d["trader"], d["name"]))
    return diffs


def run_windows_ocr(
    image_paths: Optional[List[Path]] = None,
    folder: Optional[Path] = None,
    language: str = "en",
    repo_root: Optional[Path] = None,
) -> Dict[str, Any]:
    """Invoke `scripts/ocr-extract.ps1` using Windows PowerShell 5.1 (`Windows.Media.Ocr`)."""
    meipass = getattr(sys, "_MEIPASS", None)
    root = repo_root or (Path(meipass) if meipass else Path(__file__).resolve().parent.parent)
    script = root / "scripts" / "ocr-extract.ps1"
    if not script.is_file():
        raise FileNotFoundError(f"Script OCR no encontrado: {script}")

    cmd = [
        "powershell.exe",
        "-NoProfile",
        "-ExecutionPolicy",
        "Bypass",
        "-File",
        str(script),
        "-Idioma",
        language,
    ]
    if image_paths:
        if len(image_paths) == 1:
            cmd.extend(["-Imagen", str(image_paths[0])])
        else:
            escaped = ",".join("'" + str(p).replace("'", "''") + "'" for p in image_paths)
            cmd = [
                "powershell.exe",
                "-NoProfile",
                "-ExecutionPolicy",
                "Bypass",
                "-Command",
                f"& '{str(script).replace(chr(39), chr(39)*2)}' -Idioma '{language}' -Imagen @({escaped})",
            ]
    elif folder is not None:
        cmd.extend(["-Carpeta", str(folder)])
    else:
        raise ValueError("Debes pasar image_paths o folder.")

    run_kwargs: Dict[str, Any] = {
        "capture_output": True,
        "text": True,
        "encoding": "utf-8",
        "check": False,
        "timeout": 120,
    }
    if sys.platform == "win32":
        si = subprocess.STARTUPINFO()
        si.dwFlags |= subprocess.STARTF_USESHOWWINDOW
        si.wShowWindow = 0  # SW_HIDE
        run_kwargs["startupinfo"] = si
        run_kwargs["creationflags"] = getattr(subprocess, "CREATE_NO_WINDOW", 0x08000000)

    proc = subprocess.run(cmd, **run_kwargs)
    if proc.returncode != 0:
        raise RuntimeError(
            f"Windows OCR fallo (exit {proc.returncode}): {proc.stderr.strip() or proc.stdout.strip()}"
        )
    return json.loads(proc.stdout.strip())


def extract_eft_account_profile(ocr_data: Dict[str, Any]) -> Optional[Dict[str, Any]]:
    """Extract PMC nickname and level from full-screen EFT Traders screenshots (top-right header)."""
    name: Optional[str] = None
    level: Optional[int] = None
    you_re = re.compile(r"^([A-Za-z0-9_\-\.]{3,24})\s*\(you\)", re.IGNORECASE)
    lvl_re = re.compile(r"\bLVL\s*(\d{1,2})\b", re.IGNORECASE)

    for img in ocr_data.get("images") or []:
        if not img.get("ok"):
            continue
        w = int(img.get("width") or 0)
        h = int(img.get("height") or 0)
        if w < 1000 or h < 600:
            continue
        for ln in img.get("lines") or []:
            lx = int(ln.get("x") or 0)
            ly = int(ln.get("y") or 0)
            if lx < int(w * 0.62) or ly > int(h * 0.25):
                continue
            txt = str(ln.get("text") or "").strip()
            m_name = you_re.search(txt)
            if m_name and not name:
                name = m_name.group(1)
            m_lvl = lvl_re.search(txt)
            if m_lvl:
                val = int(m_lvl.group(1))
                if 1 <= val <= 79:
                    level = max(level or 0, val)

    if not name and not level:
        return None
    return {"name": name or "", "level": level or 0}


def scan_screenshots_to_quests(
    image_paths: Optional[List[Path]] = None,
    folder: Optional[Path] = None,
    game_mode: str = "regular",
    language: str = "en",
    allow_network_catalog: bool = False,
    cache_dir: Optional[Path] = None,
) -> Dict[str, Any]:
    """Full end-to-end pipeline: Windows OCR -> EFT Visual Parser -> Catalog Match -> Inference."""
    catalog = load_rich_catalog_cached_only(game_mode=game_mode, cache_dir=cache_dir)
    if not catalog and allow_network_catalog:
        catalog = fetch_tarkov_dev_catalog(game_mode=game_mode, cache_dir=cache_dir)
    if not catalog:
        raise FileNotFoundError(
            f"Catalogo local '{game_mode}' no encontrado. Ejecuta `python -m tarkoide_ai.cli refresh-catalog`."
        )

    ocr_data = run_windows_ocr(
        image_paths=image_paths, folder=folder, language=language
    )
    observations, scanned_files = extract_eft_structured_observations(ocr_data)
    images_ok = sum(1 for sf in scanned_files if sf["accepted"])
    images_skipped = sum(1 for sf in scanned_files if not sf["accepted"] and sf["screen_type"] != "error")
    images_failed = sum(1 for sf in scanned_files if sf["screen_type"] == "error")

    match_report = match_ocr_lines_to_catalog(observations, catalog)
    match_report["ocr_engine"] = ocr_data.get("engine", "Windows.Media.Ocr")
    match_report["ocr_language"] = ocr_data.get("language", language)
    match_report["game_mode"] = game_mode
    match_report["images_ok"] = images_ok
    match_report["images_skipped"] = images_skipped
    match_report["images_failed"] = images_failed
    match_report["scanned_files"] = scanned_files
    skipped_selected_rows: List[Dict[str, str]] = []
    seen_sel: set = set()
    for sf in scanned_files:
        for txt in sf.get("skipped_selected") or []:
            key = (sf["file"], txt)
            if key not in seen_sel:
                seen_sel.add(key)
                skipped_selected_rows.append({"file": sf["file"], "text": txt})
    match_report["skipped_selected_rows"] = skipped_selected_rows
    detected_account = extract_eft_account_profile(ocr_data)
    if detected_account:
        match_report["detected_account"] = detected_account
    return match_report
