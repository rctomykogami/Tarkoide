# TARKOIDE

**Asistente autónomo, portable y agnóstico de IA para Escape from Tarkov.**

> **Versión actual:** `v1.0.0-beta.2.6` *(pruebas multi-PC; lanzamiento público estable: `v1.0.0`)*

TARKOIDE lee los logs públicos de *Escape from Tarkov* en modo **estrictamente solo lectura**, consolida tu progreso real (`Regular` y `PvpSeason`) **100 % en Modo Local autónomo** (sin cuentas obligatorias) —con integración opcional con **TarkovTracker** o **Google Sheets / Drive**— y expone tu estado real a **cualquier inteligencia artificial** (Gemini, ChatGPT, Claude, DeepSeek, Antigravity, Cursor, VS Code, Windsurf o LM Studio).

---

## Qué hace TARKOIDE

- **Seguimiento automático desde logs del juego:** autodetecta instalaciones de Steam (`libraryfolders.vdf`) y BSG Launcher, con deduplicación SHA-256 (`0` duplicados) y separación estricta entre modos (`Regular` y `PvpSeason`).
- **Conexión directa con Google (3 pasos, cero dependencias):** login OAuth 2.0 (PKCE) en 1 clic desde el navegador, creación/vinculación automática de tu planilla `Tarkoide` (`T2_Eventos`, `T2_VistaIA`, `T2_Perfil`) y archivo `TARKOIDE_Estado_IA.md` en tu Drive — sin necesidad de Google Drive Desktop ni Apps Script.
- **Protección Multi-PC y PC compartida (fail-closed):** agrupa sesiones por huella anonimizada de cuenta EFT para **nunca mezclar misiones** si usás una computadora con logs de otra cuenta de Steam/BSG.
- **Escáner OCR visual 100 % offline (`Windows.Media.Ocr`):** analizá 1 captura o una carpeta de *Traders → Tasks* para detectar misiones aceptadas, completadas, disponibles o bloqueadas (incluyendo inferencia de prerequisitos) sin gastar créditos de IA.
- **Planificación inteligente en la app:**
  - **Checklist Pre-Raid:** agrupa tus misiones activas por mapa con llaves (verificadas contra la Wiki oficial de EFT), marcadores, bengalas, ítems a plantar, arrastre automático en **Transit** y tildes interactivos.
  - **Misiones y rutas de desbloqueo:** ordenable por misión, comerciante (`LL1–LL4` reales de EFT 1.0), mapa y cadena, con filtros de objetivo (**Kappa**, **Contenedores**, **Municiones T4+**, **Armaduras y placas T4+**, **Cascos y visores**, **Inyectores**, **Armas**, **Equipo y crafts**), ajuste manual en 1 clic y panel **`Ver ruta`** con requisitos exactos.
  - **Ítems FIR:** objetos *Found in Raid* a conservar en stash con cantidades exactas, tachado automático de completadas y misiones clickeables.
- **Compatible con cualquier IA:**
  - Servidor **MCP** estándar (`stdio` y Streamable HTTP `/mcp`) con conexión en 1 clic para Antigravity, Claude Desktop, Cursor, VS Code, Windsurf y LM Studio.
  - **REST API local + OpenAPI 3.1** (`127.0.0.1:8742`) y botones directos para copiar progreso y abrir **Gemini, ChatGPT, Claude o DeepSeek**.
- **Integración opcional con TarkovTracker (`api.tarkovtracker.org` v2.5):** sincronización opcional en doble sentido (lectura de nivel/prestigio/misiones y envío automático al completar misiones en Tarkov).

---

## Instalación rápida (Windows 10/11)

### Opción 1 — Paquete Portable (sin instalar Python)
1. Descargá `Tarkoide-v1.0.0-beta.2.6-win64-portable.zip` desde **GitHub Releases**.
2. Descomprimí la carpeta donde prefieras (ej. `C:\Tarkoide`) y ejecutá **`Tarkoide.exe`** (arranca directo en **Modo Local autónomo**, sin cuentas obligatorias).
3. *(Opcional)*: en **Configuración** podés gestionar ciclos de **Wipe Seasonal / Prestigio Permanente**, respaldos `.json` y ajustes de Windows/OCR; en **Vincular Apps** conectar **TarkovTracker**; y en **Conectar IA & Google** vincular tu propia planilla de Google Sheets y tus IAs.
4. *(Opcional — Modo Portable/USB)*: creá un archivo vacío llamado `portable.flag` junto a `Tarkoide.exe` para que toda la base local, configuración y caché se guarden dentro de `TarkoideData\` en la misma carpeta.

> **Nota sobre Windows SmartScreen:** como TARKOIDE es software libre independiente (GPLv3) sin certificado comercial pago de firma digital, la primera vez que ejecutes `Tarkoide.exe` Windows puede mostrar *"Windows protegió su PC"*. Podés verificar la integridad del ZIP con `SHA256SUMS.txt` (compilado públicamente en GitHub Actions desde este código fuente) y hacer clic en **Más información → Ejecutar de todas formas**.

### Opción 2 — Desde código fuente (desarrollo)
Requisitos: **Windows 10/11** y **Python 3.11+** (sin dependencias externas para correr la app y el gateway; `pystray`, `pillow` y `pyinstaller` solo para compilar el `.exe`).

```powershell
# Ejecutar la aplicación
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\scripts\launch-tarkoide-tray.ps1"

# Ejecutar la suite completa de pruebas unitarias
python -m unittest discover -s tests -v

# Compilar paquete portable standalone (requiere .venv_build con requirements-build.txt)
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\scripts\build-exe.ps1" -Clean
```

---

## Estructura del repositorio

```text
Tarkoide/
├── tarkoide_ai/             # Motor principal, UI desktop, Google OAuth/Sheets, OCR, MCP y REST API
│   ├── ui/index.html        # Interfaz oscura de escritorio
│   ├── log_reader.py        # Lector solo-lectura de logs EFT + guardia multi-cuenta
│   ├── consolidator.py      # Consolidación, planificador de raids, rutas y filtros de objetivos
│   ├── google_cloud.py      # OAuth 2.0 PKCE + Google Sheets API v4 + Drive API
│   ├── ocr_scanner.py       # Motor OCR visual offline + inferencia de prerequisitos
│   ├── tarkov_tracker.py    # Integración opcional bidireccional con api.tarkovtracker.org v2.5
│   ├── mcp_server.py        # Servidor MCP (JSON-RPC 2.0 stdio)
│   ├── http_api.py          # Gateway localhost (REST + OpenAPI 3.1 + MCP Streamable HTTP)
│   ├── desktop_app.py       # Lanzador de escritorio, instancia única y bandeja del sistema
│   └── win_dialogs.py       # Diálogos nativos Windows compatibles con Python y EXE
├── scripts/                 # Scripts de compilación, OCR, pruebas y respaldo
├── tests/                   # Suite de pruebas automatizadas (datos 100 % sintéticos)
├── docs/                    # Arquitectura, estado del proyecto y ejemplos de config MCP
├── v16_base_limpia/         # Línea base histórica v16 PowerShell (117 autopruebas intactas)
├── .github/workflows/       # CI de pruebas en Windows y publicación automática de Releases
├── tarkoide_entry.py        # Entrypoint para PyInstaller
├── CHANGELOG.md
├── SECURITY.md
└── LICENSE
```

---

## Privacidad y juego limpio

TARKOIDE cumple estrictamente con las reglas de juego limpio (ver [SECURITY.md](SECURITY.md)):
- **Nunca** lee memoria del proceso del juego, no inyecta DLLs, no intercepta tráfico de red ni modifica archivos de *Escape from Tarkov*.
- Solo lee archivos `.log` locales en modo solo lectura, APIs públicas (`json.tarkov.dev`) y capturas elegidas explícitamente por el usuario.
- Tus credenciales OAuth, tokens de TarkovTracker y caché viven únicamente en tu PC y **nunca** se suben al repositorio.

---

## Licencia

Distribuido bajo licencia **GNU General Public License v3.0 (GPLv3)**. Consultá [LICENSE](LICENSE) para más detalles.
