# Changelog

Todas las novedades relevantes de **TARKOIDE** siguen [Semantic Versioning](https://semver.org/).

## [v1.0.0-beta.2.0] — 2026-12-13

Primera beta portable completa lista para pruebas multi-PC (evolución directa desde `Agent2 Preview v16`).

### Agregado
- **Conexión directa con Google (3 pasos):** login OAuth 2.0 PKCE en 1 clic, creación/vinculación automática de planilla `Tarkoide` (`T2_Eventos`, `T2_VistaIA`, `T2_Perfil`) y `TARKOIDE_Estado_IA.md` directo en Google Drive (sin Drive Desktop ni Apps Script).
- **Protección Multi-PC y PC compartida:** agrupación por cuenta EFT anonimizada (`account_hash`), bloqueo automático (*fail-closed*) de cuentas ajenas en PCs compartidas, panel de gestión en **Vincular Apps** y **Modo Portable** (`portable.flag` / `TarkoideData/`).
- **Perfil PMC portable en la nube (`T2_Perfil`):** sincroniza Nombre, Nivel, Prestigio y Facción entre computadoras.
- **Escáner OCR visual 100 % offline (`Windows.Media.Ocr`):** analiza 1 captura o carpeta completa (pantalla completa o recorte vertical), filtra capturas ajenas, clasifica estados reales por color/candado y aplica diferencias en 1 clic.
- **Pestaña Misiones rediseñada:** columnas ordenables, niveles de lealtad reales de EFT 1.0 (`LL1–LL4` + contadores `LLx` + herencia en cadenas), filtros de alcance (*Activas / Completadas / Todas*), objetivos (*Kappa, Contenedores, Municiones T4+, Armaduras y placas T4+, Cascos y visores, Inyectores, Armas, Equipo y crafts*) y panel **`Ver ruta`**.
- **Integración opcional bidireccional con TarkovTracker (`api.tarkovtracker.org` v2.5):** lectura de progreso/nivel, detección de prestigio y envío automático de misiones completadas.
- **Capa universal agnóstica de IA:** servidor MCP (`stdio` y Streamable HTTP `/mcp`), REST API + OpenAPI 3.1 y exporte universal para ChatGPT, Claude, Gemini y DeepSeek.
- **Paquete portable Windows (`build-exe.ps1`):** `Tarkoide.exe`, `Tarkoide-MCP.exe` y diálogos nativos Windows compatibles sin Python.
