"""One-click safe MCP auto-connectors for popular AI desktop clients.

Supported clients:
- Antigravity (`~/.gemini/config/mcp_config.json`)
- Claude Desktop (`%APPDATA%/Claude/claude_desktop_config.json`)
- Cursor (`~/.cursor/mcp.json`)
- VS Code (`%APPDATA%/Code/User/mcp.json`)
- Windsurf (`~/.codeium/windsurf/mcp_config.json`)
- LM Studio (`~/.lmstudio/mcp.json`)

Safety guarantees:
- Always creates a timestamped backup before modifying an existing config file.
- Preserves all existing MCP server entries untouched; manages only `"tarkoide"`.
- Uses atomic `.tmp -> replace` writes.
"""

from __future__ import annotations

import json
import os
import shutil
import sys
import time
from pathlib import Path
from typing import Any, Dict, List, Optional


def _default_client_paths(
    home_dir: Optional[Path] = None, appdata_dir: Optional[Path] = None
) -> Dict[str, Dict[str, Any]]:
    home = home_dir or Path.home()
    appdata = appdata_dir or Path(os.environ.get("APPDATA") or (home / "AppData" / "Roaming"))
    return {
        "antigravity": {
            "id": "antigravity",
            "name": "Google Antigravity",
            "config_path": home / ".gemini" / "config" / "mcp_config.json",
            "detect_dir": home / ".gemini",
            "servers_key": "mcpServers",
            "include_stdio_type": False,
        },
        "claude_desktop": {
            "id": "claude_desktop",
            "name": "Claude Desktop",
            "config_path": appdata / "Claude" / "claude_desktop_config.json",
            "detect_dir": appdata / "Claude",
            "servers_key": "mcpServers",
            "include_stdio_type": False,
        },
        "cursor": {
            "id": "cursor",
            "name": "Cursor",
            "config_path": home / ".cursor" / "mcp.json",
            "detect_dir": home / ".cursor",
            "servers_key": "mcpServers",
            "include_stdio_type": False,
        },
        "vscode": {
            "id": "vscode",
            "name": "VS Code (Copilot)",
            "config_path": appdata / "Code" / "User" / "mcp.json",
            "detect_dir": appdata / "Code",
            "servers_key": "servers",
            "include_stdio_type": True,
        },
        "windsurf": {
            "id": "windsurf",
            "name": "Windsurf",
            "config_path": home / ".codeium" / "windsurf" / "mcp_config.json",
            "detect_dir": home / ".codeium" / "windsurf",
            "servers_key": "mcpServers",
            "include_stdio_type": False,
        },
        "lmstudio": {
            "id": "lmstudio",
            "name": "LM Studio",
            "config_path": home / ".lmstudio" / "mcp.json",
            "detect_dir": home / ".lmstudio",
            "servers_key": "mcpServers",
            "include_stdio_type": False,
        },
    }


def build_tarkoide_mcp_entry(repo_root: Optional[Path] = None) -> Dict[str, Any]:
    """Return the cleanest MCP stdio config entry for the current installation."""
    if getattr(sys, "frozen", False):
        exe_dir = Path(sys.executable).resolve().parent
        if exe_dir.name == "_internal":
            exe_dir = exe_dir.parent
        for mcp_exe in (
            exe_dir / "_internal" / "Tarkoide-MCP.exe",
            exe_dir / "Tarkoide-MCP.exe",
        ):
            if mcp_exe.is_file():
                return {
                    "command": str(mcp_exe),
                    "args": ["--mcp"],
                }

    root = repo_root or Path(__file__).resolve().parent.parent
    venv_py = root / ".venv_build" / "Scripts" / "python.exe"
    py_cmd = str(venv_py) if venv_py.is_file() else "python"
    return {
        "command": py_cmd,
        "args": ["-m", "tarkoide_ai.mcp_server"],
        "env": {
            "PYTHONPATH": str(root),
            "PYTHONUTF8": "1",
        },
    }


def _read_json_safe(path: Path) -> Dict[str, Any]:
    if not path.is_file():
        return {}
    raw = path.read_text(encoding="utf-8-sig").strip()
    if not raw:
        return {}
    data = json.loads(raw)
    if not isinstance(data, dict):
        raise ValueError(f"El archivo {path} no contiene un objeto JSON valido.")
    return data


def detect_ai_clients(
    home_dir: Optional[Path] = None, appdata_dir: Optional[Path] = None
) -> List[Dict[str, Any]]:
    """Inspect supported AI clients and whether TARKOIDE MCP is already connected."""
    clients = _default_client_paths(home_dir=home_dir, appdata_dir=appdata_dir)
    results: List[Dict[str, Any]] = []
    for cid, meta in clients.items():
        cfg_path: Path = meta["config_path"]
        detect_dir: Path = meta["detect_dir"]
        installed = detect_dir.is_dir() or cfg_path.is_file()
        connected = False
        parse_error = ""
        if cfg_path.is_file():
            try:
                data = _read_json_safe(cfg_path)
                skey = str(meta.get("servers_key") or "mcpServers")
                servers = data.get(skey) or {}
                connected = isinstance(servers, dict) and "tarkoide" in servers
            except Exception as exc:  # noqa: BLE001
                parse_error = str(exc)
        results.append(
            {
                "id": cid,
                "name": meta["name"],
                "installed": installed,
                "connected": connected,
                "config_path": str(cfg_path),
                "error": parse_error,
            }
        )
    return results


def connect_ai_client(
    client_id: str,
    repo_root: Optional[Path] = None,
    home_dir: Optional[Path] = None,
    appdata_dir: Optional[Path] = None,
) -> Dict[str, Any]:
    """Safely register `mcpServers.tarkoide` into an AI client config with backup."""
    clients = _default_client_paths(home_dir=home_dir, appdata_dir=appdata_dir)
    if client_id not in clients:
        raise ValueError(f"Cliente IA no soportado: {client_id}")
    cfg_path: Path = clients[client_id]["config_path"]
    cfg_path.parent.mkdir(parents=True, exist_ok=True)

    backup_path: Optional[str] = None
    if cfg_path.is_file():
        stamp = time.strftime("%Y%m%d-%H%M%S", time.gmtime())
        bak = cfg_path.with_name(f"{cfg_path.name}.bak-{stamp}")
        shutil.copy2(cfg_path, bak)
        backup_path = str(bak)

    skey = str(clients[client_id].get("servers_key") or "mcpServers")
    data = _read_json_safe(cfg_path) if cfg_path.is_file() else {}
    servers = data.get(skey)
    if servers is None:
        servers = {}
        data[skey] = servers
    if not isinstance(servers, dict):
        raise ValueError(f"Campo '{skey}' invalido en {cfg_path}")

    entry = build_tarkoide_mcp_entry(repo_root=repo_root)
    if clients[client_id].get("include_stdio_type"):
        entry = {"type": "stdio", **entry}
    servers["tarkoide"] = entry

    tmp = cfg_path.with_suffix(".tmp")
    tmp.write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    tmp.replace(cfg_path)

    return {
        "client_id": client_id,
        "name": clients[client_id]["name"],
        "connected": True,
        "config_path": str(cfg_path),
        "backup_path": backup_path,
        "entry": servers["tarkoide"],
    }


def disconnect_ai_client(
    client_id: str,
    home_dir: Optional[Path] = None,
    appdata_dir: Optional[Path] = None,
) -> Dict[str, Any]:
    """Safely remove only `mcpServers.tarkoide` from an AI client config with backup."""
    clients = _default_client_paths(home_dir=home_dir, appdata_dir=appdata_dir)
    if client_id not in clients:
        raise ValueError(f"Cliente IA no soportado: {client_id}")
    cfg_path: Path = clients[client_id]["config_path"]
    if not cfg_path.is_file():
        return {"client_id": client_id, "connected": False, "config_path": str(cfg_path)}

    stamp = time.strftime("%Y%m%d-%H%M%S", time.gmtime())
    bak = cfg_path.with_name(f"{cfg_path.name}.bak-{stamp}")
    shutil.copy2(cfg_path, bak)

    skey = str(clients[client_id].get("servers_key") or "mcpServers")
    data = _read_json_safe(cfg_path)
    servers = data.get(skey)
    if isinstance(servers, dict) and "tarkoide" in servers:
        del servers["tarkoide"]
        tmp = cfg_path.with_suffix(".tmp")
        tmp.write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        tmp.replace(cfg_path)

    return {
        "client_id": client_id,
        "name": clients[client_id]["name"],
        "connected": False,
        "config_path": str(cfg_path),
        "backup_path": str(bak),
    }
