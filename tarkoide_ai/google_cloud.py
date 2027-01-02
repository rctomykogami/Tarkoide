"""Direct Google OAuth 2.0 (PKCE) + Google Sheets API v4 + Drive (`drive.file`) client.

Eliminates the need for Google Drive Desktop and manual Apps Script setup on new PCs:
- Signs in via browser using OAuth 2.0 Authorization Code + PKCE on localhost callback.
- Uses minimal privacy-friendly scopes: `drive.file` (only files created/opened by TARKOIDE)
  + `spreadsheets`.
- Automatically finds an existing `Tarkoide` spreadsheet or creates a brand-new one
  with all canonical sheets (`T2_Eventos`, `T2_Rutas`, `T2_Importaciones`, `T2_Nombres`,
  `T2_VistaIA`, `Perfiles`) formatted and ready for any AI.
- Reads and appends events directly via Google Sheets API v4 with EventoID deduplication.
- Zero external pip dependencies (pure Python 3 standard library).
"""

from __future__ import annotations

import base64
import hashlib
import json
import os
import secrets
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
import webbrowser
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

from .config import default_app_data_dir
from .consolidator import TarkoideConsolidator
from .log_reader import evaluate_profile_guard, scan_eft_logs
from .multi_pc import build_ai_prompt_brief, build_vista_ia_rows
from .store import LoadedSnapshot, sha256_bytes

DRIVE_UPLOAD_URL = "https://www.googleapis.com/upload/drive/v3/files"

GOOGLE_AUTH_URL = "https://accounts.google.com/o/oauth2/v2/auth"
GOOGLE_TOKEN_URL = "https://oauth2.googleapis.com/token"
DRIVE_FILES_URL = "https://www.googleapis.com/drive/v3/files"
SHEETS_API_BASE = "https://sheets.googleapis.com/v4/spreadsheets"

# Optional built-in Desktop OAuth Client ID for zero-config 1-click Google Sign-In
DEFAULT_GOOGLE_CLIENT_ID = ""
DEFAULT_GOOGLE_CLIENT_SECRET = ""

DEFAULT_SCOPES = [
    "https://www.googleapis.com/auth/drive.file",
    "https://www.googleapis.com/auth/spreadsheets",
]


def is_valid_google_client_id(value: str) -> bool:
    s = (value or "").strip()
    return bool(s) and "@" not in s and s.endswith(".apps.googleusercontent.com")


def resolve_oauth_client(
    client_id: str = "",
    client_secret: str = "",
) -> Tuple[str, str]:
    """Resolve Google OAuth Desktop credentials (user config -> env -> local json -> built-in)."""
    cid = (client_id or "").strip()
    csec = (client_secret or "").strip()
    if is_valid_google_client_id(cid):
        return cid, csec

    env_cid = os.environ.get("TARKOIDE_GOOGLE_CLIENT_ID", "").strip()
    env_sec = os.environ.get("TARKOIDE_GOOGLE_CLIENT_SECRET", "").strip()
    if is_valid_google_client_id(env_cid):
        return env_cid, env_sec

    candidates: List[Path] = [
        default_app_data_dir() / "oauth_client.json",
        Path(__file__).resolve().parent.parent / "oauth_client.json",
    ]
    if getattr(sys, "frozen", False):
        candidates.append(Path(sys.executable).resolve().parent / "oauth_client.json")
    meipass = getattr(sys, "_MEIPASS", None)
    if meipass:
        candidates.append(Path(meipass) / "oauth_client.json")

    for candidate in candidates:
        if candidate.is_file():
            try:
                raw = json.loads(candidate.read_text(encoding="utf-8"))
                installed = raw.get("installed") or raw.get("web") or raw
                fcid = str(installed.get("client_id") or "").strip()
                fsec = str(installed.get("client_secret") or "").strip()
                if is_valid_google_client_id(fcid):
                    return fcid, fsec
            except Exception:  # noqa: BLE001
                pass

    if is_valid_google_client_id(DEFAULT_GOOGLE_CLIENT_ID):
        return DEFAULT_GOOGLE_CLIENT_ID.strip(), DEFAULT_GOOGLE_CLIENT_SECRET.strip()
    return "", ""

CANONICAL_SHEETS: List[Tuple[str, List[str]]] = [
    (
        "T2_VistaIA",
        [
            "Modo",
            "MisionID",
            "Nombre",
            "Estado",
            "Comerciante",
            "MapaPrincipal",
            "Mapas",
            "Kappa",
            "NivelMin",
            "DesbloqueaCadena",
            "UltimoEvento",
            "TotalEventos",
            "Wiki",
        ],
    ),
    (
        "T2_Eventos",
        [
            "EventoID",
            "PerfilHuella",
            "Modo",
            "MisionID",
            "Tipo",
            "Evento",
            "FechaLog",
            "BaseTemporal",
            "PrimeraImportacionUTC",
            "SnapshotSHA256",
        ],
    ),
    (
        "T2_Rutas",
        [
            "ClaveRuta",
            "EventoID",
            "BaseProvisionalID",
            "CategoriaRuta",
            "PrimeraImportacionUTC",
            "SnapshotSHA256",
        ],
    ),
    (
        "T2_Importaciones",
        [
            "SnapshotSHA256",
            "CoreSHA256",
            "RegistroSHA256",
            "TotalSnapshot",
            "EventosNuevos",
            "RutasNuevas",
            "ImportadoUTC",
            "CiclosJSON",
        ],
    ),
    (
        "T2_Nombres",
        [
            "Modo",
            "MisionID",
            "Nombre",
            "Vinculo",
            "ModoFuente",
            "CatalogoUTC",
            "CatalogoSHA256",
        ],
    ),
    (
        "Perfiles",
        [
            "HuellaPerfil",
            "Modo",
            "Alias",
            "Estado",
            "PrimerEvento",
            "UltimoEvento",
        ],
    ),
    (
        "T2_Perfil",
        [
            "Clave",
            "Valor",
            "ActualizadoUTC",
        ],
    ),
]


class GoogleAuthError(RuntimeError):
    """Raised when Google OAuth or API requests fail."""


def _b64url(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).decode("ascii").rstrip("=")


def generate_pkce_pair() -> Tuple[str, str]:
    verifier = _b64url(secrets.token_bytes(32))
    challenge = _b64url(hashlib.sha256(verifier.encode("ascii")).digest())
    return verifier, challenge


def token_file_path(app_dir: Optional[Path] = None) -> Path:
    return (app_dir or default_app_data_dir()) / "google_oauth_token.json"


def load_saved_tokens(app_dir: Optional[Path] = None) -> Optional[Dict[str, Any]]:
    path = token_file_path(app_dir)
    if not path.is_file():
        return None
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
        return data if isinstance(data, dict) and data.get("access_token") else None
    except (OSError, json.JSONDecodeError):
        return None


def save_tokens(tokens: Dict[str, Any], app_dir: Optional[Path] = None) -> Path:
    path = token_file_path(app_dir)
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(".tmp")
    tmp.write_text(json.dumps(tokens, ensure_ascii=False, indent=2), encoding="utf-8")
    tmp.replace(path)
    return path


def clear_tokens(app_dir: Optional[Path] = None) -> None:
    path = token_file_path(app_dir)
    if path.exists():
        path.unlink(missing_ok=True)


def build_create_spreadsheet_payload(title: str = "Tarkoide") -> Dict[str, Any]:
    """Build Google Sheets API v4 `spreadsheets.create` request body with all TARKOIDE tabs."""
    sheets = []
    for idx, (sheet_title, headers) in enumerate(CANONICAL_SHEETS):
        sheets.append(
            {
                "properties": {
                    "sheetId": idx,
                    "title": sheet_title,
                    "gridProperties": {"frozenRowCount": 1},
                },
                "data": [
                    {
                        "startRow": 0,
                        "startColumn": 0,
                        "rowData": [
                            {
                                "values": [
                                    {
                                        "userEnteredValue": {"stringValue": h},
                                        "userEnteredFormat": {
                                            "backgroundColor": {
                                                "red": 0.149,
                                                "green": 0.2,
                                                "blue": 0.184,
                                            },
                                            "textFormat": {
                                                "bold": True,
                                                "foregroundColor": {
                                                    "red": 1.0,
                                                    "green": 1.0,
                                                    "blue": 1.0,
                                                },
                                            },
                                        },
                                    }
                                    for h in headers
                                ]
                            }
                        ],
                    }
                ],
            }
        )
    return {"properties": {"title": title}, "sheets": sheets}


def _api_request(
    url: str,
    access_token: str,
    method: str = "GET",
    body: Optional[Dict[str, Any]] = None,
    timeout: int = 25,
) -> Dict[str, Any]:
    data = json.dumps(body, ensure_ascii=False).encode("utf-8") if body is not None else None
    headers = {
        "Authorization": f"Bearer {access_token}",
        "Accept": "application/json",
    }
    if data is not None:
        headers["Content-Type"] = "application/json; charset=utf-8"
    req = urllib.request.Request(url, data=data, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            raw = resp.read().decode("utf-8")
            return json.loads(raw) if raw else {}
    except urllib.error.HTTPError as exc:
        detail = exc.read().decode("utf-8", errors="ignore")
        raise GoogleAuthError(f"Google API HTTP {exc.code}: {detail[:400]}") from exc
    except urllib.error.URLError as exc:
        raise GoogleAuthError(f"Error de red con Google API: {exc}") from exc


def _token_post(params: Dict[str, str], timeout: int = 20) -> Dict[str, Any]:
    encoded = urllib.parse.urlencode(params).encode("utf-8")
    req = urllib.request.Request(
        GOOGLE_TOKEN_URL,
        data=encoded,
        headers={"Content-Type": "application/x-www-form-urlencoded"},
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            return json.loads(resp.read().decode("utf-8"))
    except urllib.error.HTTPError as exc:
        detail = exc.read().decode("utf-8", errors="ignore")
        raise GoogleAuthError(f"Error OAuth token ({exc.code}): {detail[:400]}") from exc


def run_interactive_oauth_login(
    client_id: str,
    client_secret: str = "",
    app_dir: Optional[Path] = None,
    timeout_seconds: int = 180,
) -> Dict[str, Any]:
    """Perform Google OAuth 2.0 PKCE browser sign-in on localhost and persist tokens."""
    raw_cid = (client_id or "").strip()
    if "@" in raw_cid:
        raise GoogleAuthError(
            "Ahi no va tu email: Google abre su propia ventana para elegir tu cuenta. "
            "Se necesita el Client ID de la app (...apps.googleusercontent.com) configurado una sola vez."
        )
    resolved_cid, resolved_sec = resolve_oauth_client(raw_cid, client_secret)
    if not resolved_cid:
        raise GoogleAuthError(
            "Falta cargar 1 sola vez el OAuth Client ID de la app TARKOIDE (...apps.googleusercontent.com). "
            "Ver guia docs/GOOGLE_OAUTH_SETUP.md."
        )
    client_id = resolved_cid
    client_secret = resolved_sec

    verifier, challenge = generate_pkce_pair()
    state = secrets.token_urlsafe(24)
    captured: Dict[str, Optional[str]] = {"code": None, "state": None, "error": None}

    class CallbackHandler(BaseHTTPRequestHandler):
        def log_message(self, format: str, *args: Any) -> None:  # noqa: A002
            return

        def do_GET(self) -> None:  # noqa: N802
            parsed = urllib.parse.urlparse(self.path)
            qs = urllib.parse.parse_qs(parsed.query)
            captured["code"] = (qs.get("code") or [None])[0]
            captured["state"] = (qs.get("state") or [None])[0]
            captured["error"] = (qs.get("error") or [None])[0]
            ok = captured["code"] is not None and captured["state"] == state
            html = (
                "<html><body style='background:#141618;color:#e8e2d5;font-family:Segoe UI,sans-serif;"
                "display:flex;align-items:center;justify-content:center;height:100vh;margin:0'>"
                "<div style='text-align:center;border:1px solid #3c3830;padding:32px;border-radius:10px'>"
                + (
                    "<h2 style='color:#9ec57d'>TARKOIDE conectado a Google</h2>"
                    "<p>Ya podes cerrar esta pestana y volver a TARKOIDE.</p>"
                    if ok
                    else "<h2 style='color:#e07a5f'>Autorizacion cancelada o invalida</h2>"
                    "<p>Podes cerrar esta pestana e intentar nuevamente.</p>"
                )
                + "</div></body></html>"
            ).encode("utf-8")
            self.send_response(200 if ok else 400)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(html)))
            self.end_headers()
            self.wfile.write(html)

    server = HTTPServer(("127.0.0.1", 0), CallbackHandler)
    server.timeout = timeout_seconds
    port = server.server_address[1]
    redirect_uri = f"http://127.0.0.1:{port}/oauth/callback"

    auth_params = urllib.parse.urlencode(
        {
            "client_id": client_id.strip(),
            "redirect_uri": redirect_uri,
            "response_type": "code",
            "scope": " ".join(DEFAULT_SCOPES),
            "code_challenge": challenge,
            "code_challenge_method": "S256",
            "state": state,
            "access_type": "offline",
            "prompt": "select_account consent",
        }
    )
    auth_url = f"{GOOGLE_AUTH_URL}?{auth_params}"
    webbrowser.open(auth_url)

    try:
        server.handle_request()
    finally:
        server.server_close()

    if captured["error"]:
        raise GoogleAuthError(f"Google OAuth rechazado: {captured['error']}")
    if not captured["code"] or captured["state"] != state:
        raise GoogleAuthError("No se recibio codigo OAuth valido (timeout o state invalido).")

    token_params = {
        "client_id": client_id.strip(),
        "code": captured["code"],
        "code_verifier": verifier,
        "grant_type": "authorization_code",
        "redirect_uri": redirect_uri,
    }
    if client_secret.strip():
        token_params["client_secret"] = client_secret.strip()

    tokens = _token_post(token_params)
    tokens["obtained_at"] = int(time.time())
    tokens["expires_at"] = int(time.time()) + int(tokens.get("expires_in", 3600)) - 60
    save_tokens(tokens, app_dir=app_dir)
    return tokens


def get_valid_access_token(
    client_id: str = "",
    client_secret: str = "",
    app_dir: Optional[Path] = None,
) -> str:
    client_id, client_secret = resolve_oauth_client(client_id, client_secret)
    tokens = load_saved_tokens(app_dir)
    if not tokens:
        raise GoogleAuthError("No hay sesion de Google activa. Inicia sesion primero.")
    if int(time.time()) < int(tokens.get("expires_at", 0)):
        return str(tokens["access_token"])

    refresh_token = tokens.get("refresh_token")
    if not refresh_token:
        raise GoogleAuthError("Token vencido sin refresh_token. Volve a iniciar sesion con Google.")

    params = {
        "client_id": client_id.strip(),
        "refresh_token": str(refresh_token),
        "grant_type": "refresh_token",
    }
    if client_secret.strip():
        params["client_secret"] = client_secret.strip()
    try:
        refreshed = _token_post(params)
    except GoogleAuthError as exc:
        if "invalid_grant" in str(exc).lower():
            clear_tokens(app_dir=app_dir)
            raise GoogleAuthError(
                "Tu sesion de Google vencio o fue revocada. "
                "Anda a 'Conectar IA & Google' -> '1. Iniciar sesion con Google' para reconectar en 1 clic."
            ) from exc
        raise
    tokens["access_token"] = refreshed["access_token"]
    tokens["expires_at"] = int(time.time()) + int(refreshed.get("expires_in", 3600)) - 60
    save_tokens(tokens, app_dir=app_dir)
    return str(tokens["access_token"])


def find_or_create_spreadsheet(
    access_token: str,
    title: str = "Tarkoide",
    existing_id: str = "",
) -> Dict[str, Any]:
    """Locate an existing Tarkoide spreadsheet or automatically create a clean new one."""
    if existing_id.strip():
        info = _api_request(
            f"{SHEETS_API_BASE}/{urllib.parse.quote(existing_id.strip())}?fields=spreadsheetId,spreadsheetUrl,properties.title,sheets.properties.title",
            access_token=access_token,
        )
        return {
            "created": False,
            "spreadsheet_id": info["spreadsheetId"],
            "title": info.get("properties", {}).get("title", title),
            "url": info.get("spreadsheetUrl", ""),
            "sheets": [s["properties"]["title"] for s in info.get("sheets", [])],
        }

    # Search Drive for an existing spreadsheet owned by TARKOIDE with exact title
    q = f"name = '{title.replace(chr(39), '')}' and mimeType = 'application/vnd.google-apps.spreadsheet' and trashed = false"
    search_url = f"{DRIVE_FILES_URL}?q={urllib.parse.quote(q)}&fields=files(id,name,modifiedTime)&orderBy=modifiedTime%20desc&pageSize=5"
    res = _api_request(search_url, access_token=access_token)
    files = res.get("files") or []
    if files:
        sid = files[0]["id"]
        return find_or_create_spreadsheet(access_token, title=title, existing_id=sid)

    # Create a brand-new TARKOIDE spreadsheet automatically
    created = _api_request(
        SHEETS_API_BASE,
        access_token=access_token,
        method="POST",
        body=build_create_spreadsheet_payload(title=title),
    )
    return {
        "created": True,
        "spreadsheet_id": created["spreadsheetId"],
        "title": created.get("properties", {}).get("title", title),
        "url": created.get("spreadsheetUrl", ""),
        "sheets": [s["properties"]["title"] for s in created.get("sheets", [])],
    }


def sanitize_cell_value(val: Any) -> Any:
    """Guard against spreadsheet formula injection (parity with Sync2 v16)."""
    if isinstance(val, str) and val and val[0] in ("=", "+", "-", "@", "'"):
        return "'" + val
    return val


def write_vista_ia_to_sheet(
    access_token: str,
    spreadsheet_id: str,
    rows: List[List[Any]],
    api_fn: Any = None,
) -> Dict[str, Any]:
    """Clear stale T2_VistaIA rows and write fresh consolidated rows via Sheets API v4."""
    call = api_fn or _api_request
    safe_rows = [[sanitize_cell_value(cell) for cell in row] for row in rows]
    sid = urllib.parse.quote(spreadsheet_id)
    # Clear only T2_VistaIA!A2:M (NEVER touches T2_Eventos or T2_Rutas)
    clear_range = urllib.parse.quote("T2_VistaIA!A2:M")
    try:
        call(
            f"{SHEETS_API_BASE}/{sid}/values/{clear_range}:clear",
            access_token=access_token,
            method="POST",
            body={},
        )
    except GoogleAuthError:
        pass
    range_name = urllib.parse.quote("T2_VistaIA!A1")
    url = f"{SHEETS_API_BASE}/{sid}/values/{range_name}?valueInputOption=RAW"
    res = call(
        url,
        access_token=access_token,
        method="PUT",
        body={"range": "T2_VistaIA!A1", "majorDimension": "ROWS", "values": safe_rows},
    )
    return {
        "updated_range": res.get("updatedRange"),
        "updated_rows": res.get("updatedRows", len(safe_rows)),
    }


def ensure_canonical_tabs(
    access_token: str,
    spreadsheet_id: str,
    required_tabs: Optional[List[str]] = None,
    api_fn: Any = None,
) -> List[str]:
    """Add any missing canonical TARKOIDE tabs (with headers) without touching existing tabs."""
    call = api_fn or _api_request
    sid = urllib.parse.quote(spreadsheet_id)
    meta = call(
        f"{SHEETS_API_BASE}/{sid}?fields=sheets.properties.title",
        access_token=access_token,
    )
    existing = {s["properties"]["title"] for s in meta.get("sheets", [])}
    wanted = set(required_tabs) if required_tabs else {t for t, _ in CANONICAL_SHEETS}
    missing = [(t, h) for t, h in CANONICAL_SHEETS if t in wanted and t not in existing]
    if not missing:
        return []

    requests_body = [
        {
            "addSheet": {
                "properties": {
                    "title": title,
                    "gridProperties": {"frozenRowCount": 1},
                }
            }
        }
        for title, _ in missing
    ]
    call(
        f"{SHEETS_API_BASE}/{sid}:batchUpdate",
        access_token=access_token,
        method="POST",
        body={"requests": requests_body},
    )
    for title, headers in missing:
        rng = urllib.parse.quote(f"'{title}'!A1")
        call(
            f"{SHEETS_API_BASE}/{sid}/values/{rng}?valueInputOption=RAW",
            access_token=access_token,
            method="PUT",
            body={"range": f"'{title}'!A1", "majorDimension": "ROWS", "values": [headers]},
        )
    return [t for t, _ in missing]


def cloud_cache_file_path(app_dir: Optional[Path] = None) -> Path:
    return (app_dir or default_app_data_dir()) / "cloud_cache.json"


def read_events_from_sheet(
    access_token: str,
    spreadsheet_id: str,
    api_fn: Any = None,
) -> LoadedSnapshot:
    """Pull canonical events directly from `T2_Eventos!A2:J` via Google Sheets API v4."""
    call = api_fn or _api_request
    sid = urllib.parse.quote(spreadsheet_id)
    rng = urllib.parse.quote("T2_Eventos!A2:J")
    data = call(
        f"{SHEETS_API_BASE}/{sid}/values/{rng}",
        access_token=access_token,
    )
    rows = data.get("values") or []
    events: List[Dict[str, Any]] = []
    seen_ids: set = set()
    for r in rows:
        if len(r) < 7:
            continue
        eid = str(r[0]).strip()
        if not eid or eid in seen_ids:
            continue
        seen_ids.add(eid)
        try:
            tipo = int(str(r[4]).strip())
        except ValueError:
            continue
        events.append(
            {
                "EventoID": eid,
                "Perfil": str(r[1]).strip(),
                "Modo": str(r[2]).strip(),
                "MisionID": str(r[3]).strip(),
                "Tipo": tipo,
                "Evento": str(r[5]).strip(),
                "FechaLog": str(r[6]).strip(),
                "BaseTemporal": str(r[7]).strip() if len(r) > 7 and r[7] else "Local",
                "CicloVerificado": None,
                "BaseProvisionalID": None,
                "CategoriaRuta": "Sincronizado Sheets API",
            }
        )

    raw_bytes = json.dumps(events, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    digest = sha256_bytes(raw_bytes)
    return LoadedSnapshot(
        source_type="google_sheets_api",
        source_path=f"https://docs.google.com/spreadsheets/d/{spreadsheet_id}/edit",
        snapshot_sha256=digest,
        core_sha256=digest,
        registro_sha256=digest,
        total_events=len(events),
        cycles=[],
        events=events,
        receipt={
            "Esquema": 1,
            "Tipo": "Google Sheets API v4 directo",
            "SnapshotSHA256": digest,
            "TotalEventos": len(events),
            "ImportadoUTC": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        },
    )


def save_cloud_cache_snapshot(
    snapshot: LoadedSnapshot, app_dir: Optional[Path] = None
) -> Path:
    """Persist read-through local cache so UI/MCP work offline without Drive Desktop."""
    path = cloud_cache_file_path(app_dir)
    path.parent.mkdir(parents=True, exist_ok=True)
    doc = {
        "Esquema": 1,
        "Tipo": "Tarkoide cache local desde Google Sheets API v4",
        "SourcePath": snapshot.source_path,
        "CoreSHA256": snapshot.core_sha256,
        "RegistroSHA256": snapshot.registro_sha256,
        "TotalEventos": snapshot.total_events,
        "Ciclos": snapshot.cycles,
        "Eventos": snapshot.events,
        "Receipt": snapshot.receipt,
    }
    tmp = path.with_suffix(".tmp")
    tmp.write_text(json.dumps(doc, ensure_ascii=False), encoding="utf-8")
    tmp.replace(path)
    return path


def _raw_upload_request(
    url: str,
    access_token: str,
    method: str,
    content_type: str,
    body_bytes: bytes,
    timeout: int = 25,
) -> Dict[str, Any]:
    req = urllib.request.Request(
        url,
        data=body_bytes,
        headers={
            "Authorization": f"Bearer {access_token}",
            "Content-Type": content_type,
            "Accept": "application/json",
        },
        method=method,
    )
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            raw = resp.read().decode("utf-8")
            return json.loads(raw) if raw else {}
    except urllib.error.HTTPError as exc:
        detail = exc.read().decode("utf-8", errors="ignore")
        raise GoogleAuthError(f"Drive upload HTTP {exc.code}: {detail[:400]}") from exc
    except urllib.error.URLError as exc:
        raise GoogleAuthError(f"Error de red en Drive upload: {exc}") from exc


def upload_or_update_drive_markdown(
    access_token: str,
    markdown_text: str,
    filename: str = "TARKOIDE_Estado_IA.md",
    api_fn: Any = None,
    upload_fn: Any = None,
) -> Dict[str, Any]:
    """Create or update `TARKOIDE_Estado_IA.md` directly via Drive API (`drive.file`), no Drive Desktop needed."""
    call = api_fn or _api_request
    uploader = upload_fn or _raw_upload_request

    q = f"name = '{filename.replace(chr(39), '')}' and trashed = false"
    search_url = f"{DRIVE_FILES_URL}?q={urllib.parse.quote(q)}&fields=files(id,name)&pageSize=5"
    found = call(search_url, access_token=access_token)
    files = found.get("files") or []
    md_bytes = markdown_text.encode("utf-8")

    if files:
        fid = files[0]["id"]
        upd_url = f"{DRIVE_UPLOAD_URL}/{urllib.parse.quote(fid)}?uploadType=media&fields=id,name,webViewLink"
        res = uploader(upd_url, access_token, "PATCH", "text/markdown; charset=utf-8", md_bytes)
        return {"created": False, "file_id": res.get("id", fid), "name": res.get("name", filename)}

    boundary = "tarkoide_multipart_boundary_7f9c"
    meta_json = json.dumps({"name": filename, "mimeType": "text/markdown"}).encode("utf-8")
    multipart = (
        f"--{boundary}\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n".encode("utf-8")
        + meta_json
        + f"\r\n--{boundary}\r\nContent-Type: text/markdown; charset=UTF-8\r\n\r\n".encode("utf-8")
        + md_bytes
        + f"\r\n--{boundary}--\r\n".encode("utf-8")
    )
    create_url = f"{DRIVE_UPLOAD_URL}?uploadType=multipart&fields=id,name,webViewLink"
    res = uploader(
        create_url,
        access_token,
        "POST",
        f"multipart/related; boundary={boundary}",
        multipart,
    )
    return {"created": True, "file_id": res.get("id", ""), "name": res.get("name", filename)}


def read_account_profile_from_sheet(
    access_token: str,
    spreadsheet_id: str,
    api_fn: Any = None,
) -> Dict[str, Any]:
    """Read portable PMC profile metadata (`T2_Perfil`) from Google Sheets."""
    call = api_fn or _api_request
    sid = urllib.parse.quote(spreadsheet_id)
    rng = urllib.parse.quote("T2_Perfil!A2:C20")
    try:
        data = call(f"{SHEETS_API_BASE}/{sid}/values/{rng}", access_token=access_token)
    except Exception:  # noqa: BLE001
        return {}
    out: Dict[str, Any] = {}
    for row in data.get("values") or []:
        if len(row) >= 2 and str(row[0]).strip():
            out[str(row[0]).strip()] = str(row[1]).strip()
    if not out:
        return {}
    mode_reset_at: Dict[str, str] = {}
    if out.get("reset_regular"):
        mode_reset_at["Regular"] = out["reset_regular"]
    if out.get("reset_pvpseason"):
        mode_reset_at["PvpSeason"] = out["reset_pvpseason"]
    reg_prof = {
        "name": out.get("account_name", ""),
        "level": int(out["account_level"]) if out.get("account_level", "").isdigit() else 0,
        "prestige": int(out["account_prestige"]) if out.get("account_prestige", "").isdigit() else 0,
        "faction": out.get("account_faction", ""),
    }
    szn_prof = {
        "name": out.get("szn_account_name", ""),
        "level": int(out["szn_account_level"]) if out.get("szn_account_level", "").isdigit() else 0,
        "prestige": int(out["szn_account_prestige"]) if out.get("szn_account_prestige", "").isdigit() else 0,
        "faction": out.get("szn_account_faction", ""),
    }
    res_prof: Dict[str, Any] = {
        **reg_prof,
        "profiles": {
            "Regular": reg_prof,
            "PvpSeason": szn_prof,
        },
    }
    if mode_reset_at:
        res_prof["mode_reset_at"] = mode_reset_at
    return res_prof


def write_account_profile_to_sheet(
    access_token: str,
    spreadsheet_id: str,
    name: str,
    level: int,
    prestige: int,
    faction: str,
    api_fn: Any = None,
    mode_reset_at: Optional[Dict[str, str]] = None,
    mode_profiles: Optional[Dict[str, Dict[str, Any]]] = None,
) -> Dict[str, Any]:
    """Persist portable PMC profile metadata (Regular + PvpSeason) to `T2_Perfil`."""
    call = api_fn or _api_request
    ensure_canonical_tabs(
        access_token,
        spreadsheet_id,
        required_tabs=["T2_Perfil"],
        api_fn=call,
    )
    now_utc = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
    reg = (mode_profiles or {}).get("Regular") or {}
    reg_name = str(reg.get("name") if reg.get("name") is not None else name)
    reg_level = int(reg.get("level") if reg.get("level") is not None else (level or 0))
    reg_prestige = int(reg.get("prestige") if reg.get("prestige") is not None else (prestige or 0))
    reg_faction = str(reg.get("faction") if reg.get("faction") is not None else faction)
    rows = [
        ["Clave", "Valor", "ActualizadoUTC"],
        ["account_name", sanitize_cell_value(reg_name), now_utc],
        ["account_level", str(max(0, reg_level)), now_utc],
        ["account_prestige", str(max(0, reg_prestige)), now_utc],
        ["account_faction", sanitize_cell_value(reg_faction), now_utc],
    ]
    szn = (mode_profiles or {}).get("PvpSeason")
    if isinstance(szn, dict) and any(
        (szn.get("name"), int(szn.get("level") or 0), int(szn.get("prestige") or 0), szn.get("faction"))
    ):
        rows.append(["szn_account_name", sanitize_cell_value(str(szn.get("name") or "")), now_utc])
        rows.append(["szn_account_level", str(max(0, int(szn.get("level") or 0))), now_utc])
        rows.append(["szn_account_prestige", str(max(0, int(szn.get("prestige") or 0))), now_utc])
        rows.append(["szn_account_faction", sanitize_cell_value(str(szn.get("faction") or "")), now_utc])
    if mode_reset_at is not None:
        rows.append(["reset_regular", sanitize_cell_value(str(mode_reset_at.get("Regular") or "")), now_utc])
        rows.append(["reset_pvpseason", sanitize_cell_value(str(mode_reset_at.get("PvpSeason") or "")), now_utc])
    sid = urllib.parse.quote(spreadsheet_id)
    rng = urllib.parse.quote(f"T2_Perfil!A1:C{len(rows)}")
    call(
        f"{SHEETS_API_BASE}/{sid}/values/{rng}?valueInputOption=RAW",
        access_token=access_token,
        method="PUT",
        body={"values": rows},
    )
    return {"updated": True, "updated_utc": now_utc}


def sync_local_logs_directly_to_sheets(
    access_token: str,
    spreadsheet_id: str,
    logs_root: Optional[Path] = None,
    rich_catalog: Optional[Dict[str, Dict[str, Any]]] = None,
    app_dir: Optional[Path] = None,
    dry_run: bool = False,
    api_fn: Any = None,
    upload_fn: Any = None,
    seed_events: Optional[List[Dict[str, Any]]] = None,
    trusted_profiles: Optional[Dict[str, str]] = None,
    ignored_profiles: Optional[List[str]] = None,
    valid_quest_ids: Optional[set] = None,
    mode_reset_at: Optional[Dict[str, str]] = None,
) -> Dict[str, Any]:
    """Direct bidirectional Drive-free sync between local EFT logs and Google Sheets API v4."""
    call = api_fn or _api_request
    added_tabs = ensure_canonical_tabs(
        access_token,
        spreadsheet_id,
        required_tabs=["T2_Eventos", "T2_VistaIA"],
        api_fn=call,
    )
    remote = read_events_from_sheet(access_token, spreadsheet_id, api_fn=call)

    existing_ids = {str(e["EventoID"]) for e in remote.events}
    existing_sem = {
        (
            str(e["Perfil"]),
            str(e["Modo"]),
            str(e["MisionID"]),
            int(e["Tipo"]),
            str(e["FechaLog"]).replace(".", "-", 2)[:19],
        )
        for e in remote.events
    }

    now_utc = time.strftime("%Y-%m-%dT%H:%M:%S.000Z", time.gmtime())
    new_event_dicts: List[Dict[str, Any]] = []
    new_sheet_rows: List[List[Any]] = []
    scanned = 0
    skipped = 0

    # Optional seed events (e.g., migrating historical v16 TarkoideSync snapshot into direct Sheets)
    if seed_events:
        for ev in seed_events:
            eid = str(ev.get("EventoID") or "")
            perf = str(ev.get("Perfil") or "")
            modo = str(ev.get("Modo") or "")
            mid = str(ev.get("MisionID") or "")
            tipo = int(ev.get("Tipo") or 0)
            fecha = str(ev.get("FechaLog") or "")
            if not (eid and perf and modo and mid and tipo):
                continue
            sem = (perf, modo, mid, tipo, fecha.replace(".", "-", 2)[:19])
            if eid in existing_ids or sem in existing_sem:
                skipped += 1
                continue
            existing_ids.add(eid)
            existing_sem.add(sem)
            ev_name = str(ev.get("Evento") or {10: "Aceptada", 11: "Fallida", 12: "Completada"}.get(tipo, ""))
            base_t = str(ev.get("BaseTemporal") or "Local")
            new_event_dicts.append(
                {
                    "EventoID": eid,
                    "Perfil": perf,
                    "Modo": modo,
                    "MisionID": mid,
                    "Tipo": tipo,
                    "Evento": ev_name,
                    "FechaLog": fecha,
                    "BaseTemporal": base_t,
                    "CicloVerificado": None,
                    "BaseProvisionalID": None,
                    "CategoriaRuta": str(ev.get("CategoriaRuta") or "Migrado Sheets API"),
                }
            )
            new_sheet_rows.append(
                [
                    sanitize_cell_value(eid),
                    sanitize_cell_value(perf),
                    sanitize_cell_value(modo),
                    sanitize_cell_value(mid),
                    str(tipo),
                    sanitize_cell_value(ev_name),
                    sanitize_cell_value(fecha),
                    sanitize_cell_value(base_t),
                    now_utc,
                    "seed-migrated-sheets-api",
                ]
            )

    guard_report: Dict[str, Any] = {
        "status": "no_logs",
        "needs_selection": False,
        "local_accounts": [],
        "matched_accounts_count": 0,
        "foreign_accounts_count": 0,
        "unacknowledged_foreign_count": 0,
        "blocked_events_count": 0,
        "message": "No se detectaron logs locales de Escape from Tarkov en esta PC.",
    }
    if logs_root is not None and Path(logs_root).is_dir():
        known_events = list(remote.events) + new_event_dicts
        cloud_profiles = {str(e["Perfil"]): str(e["Modo"]) for e in known_events if e.get("Perfil") and e.get("Modo")}
        # First pass: discover ALL local EFT accounts & evaluate Multi-PC / Shared-PC guard (fail-closed!)
        discovery = scan_eft_logs(Path(logs_root), allowed_profiles=None)
        guard_report = dict(
            evaluate_profile_guard(
                local_accounts=discovery.accounts_summary,
                cloud_profiles=cloud_profiles,
                trusted_profiles=trusted_profiles,
                ignored_profiles=ignored_profiles,
            )
        )
        eff_allowed = guard_report.get("effective_allowed_profiles")
        if eff_allowed is None:
            allowed_events = discovery.events
            blocked_count = 0
        else:
            allowed_events = []
            blocked_count = 0
            for ev in discovery.events:
                if ev.perfil in eff_allowed and eff_allowed[ev.perfil] == ev.modo:
                    allowed_events.append(ev)
                else:
                    blocked_count += 1
        guard_report["blocked_events_count"] = blocked_count
        scanned = len(allowed_events)
        operational_skipped = 0
        for ev in allowed_events:
            if valid_quest_ids and ev.mision_id.lower() not in valid_quest_ids:
                operational_skipped += 1
                continue
            sem = (
                ev.perfil,
                ev.modo,
                ev.mision_id,
                ev.tipo,
                ev.fecha_log.replace(".", "-", 2)[:19],
            )
            if ev.evento_id in existing_ids or sem in existing_sem:
                skipped += 1
                continue
            existing_ids.add(ev.evento_id)
            existing_sem.add(sem)
            new_event_dicts.append(
                {
                    "EventoID": ev.evento_id,
                    "Perfil": ev.perfil,
                    "Modo": ev.modo,
                    "MisionID": ev.mision_id,
                    "Tipo": ev.tipo,
                    "Evento": ev.evento,
                    "FechaLog": ev.fecha_log,
                    "BaseTemporal": ev.base_temporal,
                    "CicloVerificado": None,
                    "BaseProvisionalID": None,
                    "CategoriaRuta": "Sincronizado Sheets API",
                }
            )
            new_sheet_rows.append(
                [
                    sanitize_cell_value(ev.evento_id),
                    sanitize_cell_value(ev.perfil),
                    sanitize_cell_value(ev.modo),
                    sanitize_cell_value(ev.mision_id),
                    str(ev.tipo),
                    sanitize_cell_value(ev.evento),
                    sanitize_cell_value(ev.fecha_log),
                    sanitize_cell_value(ev.base_temporal),
                    now_utc,
                    "direct-sheets-api-v4",
                ]
            )

    if new_sheet_rows and not dry_run:
        sid = urllib.parse.quote(spreadsheet_id)
        rng = urllib.parse.quote("T2_Eventos!A1")
        call(
            f"{SHEETS_API_BASE}/{sid}/values/{rng}:append?valueInputOption=RAW&insertDataOption=INSERT_ROWS",
            access_token=access_token,
            method="POST",
            body={"values": new_sheet_rows},
        )

    combined_events = list(remote.events) + new_event_dicts
    combined_bytes = json.dumps(
        combined_events, ensure_ascii=False, separators=(",", ":")
    ).encode("utf-8")
    combined_sha = sha256_bytes(combined_bytes)
    combined_snap = LoadedSnapshot(
        source_type="google_sheets_api",
        source_path=remote.source_path,
        snapshot_sha256=combined_sha,
        core_sha256=combined_sha,
        registro_sha256=combined_sha,
        total_events=len(combined_events),
        cycles=remote.cycles,
        events=combined_events,
        receipt={
            "Esquema": 1,
            "Tipo": "Google Sheets API v4 directo",
            "SnapshotSHA256": combined_sha,
            "TotalEventos": len(combined_events),
            "ImportadoUTC": now_utc,
        },
    )

    vista_rows_written = 0
    drive_md_info: Optional[Dict[str, Any]] = None
    if not dry_run:
        save_cloud_cache_snapshot(combined_snap, app_dir=app_dir)
        consolidator = TarkoideConsolidator(
            snapshot=combined_snap,
            rich_catalog=rich_catalog or {},
            mode_reset_at=mode_reset_at,
        )
        vista_rows = build_vista_ia_rows(consolidator)
        res_v = write_vista_ia_to_sheet(
            access_token, spreadsheet_id, vista_rows, api_fn=call
        )
        vista_rows_written = int(res_v.get("updated_rows", len(vista_rows)))
        try:
            brief_md = build_ai_prompt_brief(consolidator)
            drive_md_info = upload_or_update_drive_markdown(
                access_token,
                brief_md,
                api_fn=call,
                upload_fn=upload_fn,
            )
        except Exception:  # noqa: BLE001
            drive_md_info = None

    return {
        "spreadsheet_id": spreadsheet_id,
        "spreadsheet_url": f"https://docs.google.com/spreadsheets/d/{spreadsheet_id}/edit",
        "tabs_created": added_tabs,
        "remote_events_before": remote.total_events,
        "local_events_scanned": scanned,
        "duplicates_skipped": skipped,
        "events_appended": len(new_sheet_rows),
        "total_events_after": len(combined_events),
        "vista_ia_rows_written": vista_rows_written,
        "drive_markdown": drive_md_info,
        "dry_run": dry_run,
        "account_guard": {
            "status": guard_report.get("status", "ok"),
            "needs_selection": bool(guard_report.get("needs_selection", False)),
            "matched_accounts_count": int(guard_report.get("matched_accounts_count", 0)),
            "foreign_accounts_count": int(guard_report.get("foreign_accounts_count", 0)),
            "unacknowledged_foreign_count": int(guard_report.get("unacknowledged_foreign_count", 0)),
            "blocked_events_count": int(guard_report.get("blocked_events_count", 0)),
            "local_accounts": guard_report.get("local_accounts") or [],
            "message": str(guard_report.get("message") or ""),
        },
    }


def apply_ocr_reconciliation_directly_to_sheets(
    access_token: str,
    spreadsheet_id: str,
    mode: str,
    updates: List[Dict[str, Any]],
    rich_catalog: Optional[Dict[str, Dict[str, Any]]] = None,
    app_dir: Optional[Path] = None,
    dry_run: bool = False,
    api_fn: Any = None,
    upload_fn: Any = None,
    timestamp_local: Optional[str] = None,
    cycle_cutoff: Optional[str] = None,
    mode_reset_at: Optional[Dict[str, str]] = None,
) -> Dict[str, Any]:
    """Apply verified OCR quest updates directly to Google Sheets API v4 (zero Drive Desktop needed)."""
    import re

    hex24 = re.compile(r"^[0-9a-f]{24}$")
    if mode not in ("Regular", "PvpSeason"):
        raise ValueError(f"Modo no valido para reconciliacion OCR: {mode}")

    call = api_fn or _api_request
    ensure_canonical_tabs(
        access_token,
        spreadsheet_id,
        required_tabs=["T2_Eventos", "T2_VistaIA"],
        api_fn=call,
    )
    remote = read_events_from_sheet(access_token, spreadsheet_id, api_fn=call)
    mode_events = sorted(
        [e for e in remote.events if e.get("Modo") == mode],
        key=lambda e: str(e.get("FechaLog") or ""),
    )
    if mode_events:
        perfil = str(mode_events[-1]["Perfil"])
    else:
        perfil = sha256_bytes(f"ocr-only|{mode}".encode("utf-8"))

    cut_clean = str(cycle_cutoff or (mode_reset_at or {}).get(mode) or "").strip()
    active_mode_events = (
        [e for e in mode_events if str(e.get("FechaLog") or "") >= cut_clean]
        if cut_clean
        else mode_events
    )
    latest_tipo_by_quest: Dict[str, int] = {
        str(ev["MisionID"]): int(ev["Tipo"]) for ev in active_mode_events
    }
    existing_ids = {str(e["EventoID"]) for e in remote.events}
    now_local = timestamp_local or time.strftime("%Y-%m-%d %H:%M:%S.000")
    now_utc = time.strftime("%Y-%m-%dT%H:%M:%S.000Z", time.gmtime())

    new_event_dicts: List[Dict[str, Any]] = []
    new_sheet_rows: List[List[Any]] = []
    skipped = 0
    seen_req: set = set()

    for upd in updates:
        qid = str(upd.get("quest_id") or "").strip().lower()
        target_status = str(upd.get("target_status") or "").strip()
        if not hex24.match(qid):
            skipped += 1
            continue
        if target_status == "Completada":
            tipo, ev_name = 12, "Completada"
        elif target_status in ("Aceptada", "Activa"):
            tipo, ev_name = 10, "Aceptada"
        else:
            skipped += 1
            continue

        if (qid, tipo) in seen_req or latest_tipo_by_quest.get(qid) == tipo:
            skipped += 1
            continue
        seen_req.add((qid, tipo))

        eid_seed = (
            f"ocr-reconcile|{mode}|{perfil}|{qid}|{tipo}|{cut_clean}"
            if cut_clean
            else f"ocr-reconcile|{mode}|{perfil}|{qid}|{tipo}"
        )
        eid = sha256_bytes(eid_seed.encode("utf-8"))
        if eid in existing_ids:
            skipped += 1
            continue
        existing_ids.add(eid)
        latest_tipo_by_quest[qid] = tipo

        new_event_dicts.append(
            {
                "EventoID": eid,
                "Perfil": perfil,
                "Modo": mode,
                "MisionID": qid,
                "Tipo": tipo,
                "Evento": ev_name,
                "FechaLog": now_local,
                "BaseTemporal": "Local",
                "CicloVerificado": None,
                "BaseProvisionalID": None,
                "CategoriaRuta": "OCR Sheets API",
            }
        )
        new_sheet_rows.append(
            [
                sanitize_cell_value(eid),
                sanitize_cell_value(perfil),
                sanitize_cell_value(mode),
                sanitize_cell_value(qid),
                str(tipo),
                sanitize_cell_value(ev_name),
                sanitize_cell_value(now_local),
                "Local",
                now_utc,
                "ocr-reconcile-sheets-api",
            ]
        )

    if new_sheet_rows and not dry_run:
        sid = urllib.parse.quote(spreadsheet_id)
        rng = urllib.parse.quote("T2_Eventos!A1")
        call(
            f"{SHEETS_API_BASE}/{sid}/values/{rng}:append?valueInputOption=RAW&insertDataOption=INSERT_ROWS",
            access_token=access_token,
            method="POST",
            body={"values": new_sheet_rows},
        )

    combined_events = list(remote.events) + new_event_dicts
    combined_bytes = json.dumps(
        combined_events, ensure_ascii=False, separators=(",", ":")
    ).encode("utf-8")
    combined_sha = sha256_bytes(combined_bytes)
    combined_snap = LoadedSnapshot(
        source_type="google_sheets_api",
        source_path=remote.source_path,
        snapshot_sha256=combined_sha,
        core_sha256=combined_sha,
        registro_sha256=combined_sha,
        total_events=len(combined_events),
        cycles=remote.cycles,
        events=combined_events,
        receipt={
            "Esquema": 1,
            "Tipo": "Google Sheets API v4 directo",
            "SnapshotSHA256": combined_sha,
            "TotalEventos": len(combined_events),
            "ImportadoUTC": now_utc,
        },
    )

    vista_rows_written = 0
    drive_md_info: Optional[Dict[str, Any]] = None
    if not dry_run and new_sheet_rows:
        save_cloud_cache_snapshot(combined_snap, app_dir=app_dir)
        consolidator = TarkoideConsolidator(
            snapshot=combined_snap,
            rich_catalog=rich_catalog or {},
            mode_reset_at=mode_reset_at,
        )
        vista_rows = build_vista_ia_rows(consolidator)
        res_v = write_vista_ia_to_sheet(
            access_token, spreadsheet_id, vista_rows, api_fn=call
        )
        vista_rows_written = int(res_v.get("updated_rows", len(vista_rows)))
        try:
            brief_md = build_ai_prompt_brief(consolidator)
            drive_md_info = upload_or_update_drive_markdown(
                access_token, brief_md, api_fn=call, upload_fn=upload_fn
            )
        except Exception:  # noqa: BLE001
            drive_md_info = None

    return {
        "mode": mode,
        "backend": "google_oauth",
        "applied_count": len(new_sheet_rows),
        "skipped_count": skipped,
        "total_events_before": remote.total_events,
        "total_events_after": len(combined_events),
        "vista_ia_rows_written": vista_rows_written,
        "drive_markdown": drive_md_info,
        "sync2_contract_valid": True,
        "dry_run": dry_run,
    }
