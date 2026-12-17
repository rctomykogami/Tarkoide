# Changelog

Todas las novedades relevantes de **TARKOIDE** siguen [Semantic Versioning](https://semver.org/).

## [v1.0.0-beta.2.2] — 2026-12-17

Auditoría completa de las 971 misiones de EFT 1.0 (`regular` + `pvp-season`), limpieza del Checklist Pre-Raid y sincronización automática de versión.

### Corregido
- **Llaves desactualizadas de EFT 1.0 corregidas y validadas contra cerrojos reales (`maps.locks`):**
  - **Vitamins (Skier):** corregido a solo **Factory** y sin llave (se eliminó la llave cruzada de Shoreline *West Wing 112*).
  - **Golden Swag (Skier):** corregida la llave de plantado a **`Dorm room 303 key`** (reemplazando la vieja *Trailer park portable cabin key*).
  - **Chemical - Part 1 (Skier):** eliminada la llave `Dorm room 220 key` del vagón abierto (la 220 solo abre puerta en *Chemical - Part 2*).
  - **Protección automática anti-llaves cruzadas:** al refrescar el catálogo, cualquier llave cuyos cerrojos pertenezcan exclusivamente a otro mapa se descarta automáticamente.
- **Mapas incorrectos y duplicados eliminados:**
  - **Work Smarter** corregido a solo **Customs** (sin *The Labyrinth*) y **Counteraction** corregido agregando **Reserve**.
  - Colapsados los sub-mapas duplicados (`Night Factory` → **Factory**, `Ground Zero 21+` / `Tutorial` → **Ground Zero**, `The Lab (Dark)` → **The Lab**).
- **Barra de título de la ventana:** ahora sincroniza automáticamente la versión real desde `tarkoide_ai/__init__.py` (nunca vuelve a quedar desfasada respecto al badge).

### Mejorado
- **Checklist Pre-Raid más limpio y completo:**
  - Elimina objetivos de entrega al comerciante (`giveItem` / `giveQuestItem`) y objetivos opcionales de otros mapas dentro de la vista de un mapa puntual.
  - Enriquecidas **120 descripciones genéricas** (*"Hand over the items"* → *"Hand over: Respirator (x4)"*, *"Hand over: Dollars (x5,000)"*, etc.).
  - Recuperados **10 ítems a plantar multi-opción** en la tarjeta *Marcadores e ítems a plantar* (*Break the Deal*, *Health Care Privacy - Part 5*, *Invasive Therapy*, *Confidential Info*, *Hindsight 20/20*).
  - Combos de equipamiento como *Setup* ahora se muestran agrupados claramente (`Ushanka ear flap hat (+2) + Scav Vest (+2)`).
  - Auto-refresco inmediato del caché de catálogo (`schemaVersion = 2`) al abrir esta versión.
- **GitHub Releases con resumen automático:** cada nuevo Release publica automáticamente este resumen en español arriba del *Full Changelog*.

## [v1.0.0-beta.2.1] — 2026-12-15

Modo Local Autónomo (cero dependencia de Google) + Checklist Pre-Raid + Ítems FIR unificados.

### Agregado
- **Modo Local Autónomo (por defecto en instalaciones nuevas):** TARKOIDE funciona 100 % sin cuenta de Google ni nube obligatoria, guardando tu progreso de forma atómica en `local_db.json` (o `TarkoideData/local_db.json` en Modo Portable) con la misma Protección Multi-PC, filtro anti-operacionales, Escáner OCR local y servidor MCP/IA.
- **3 vías claras de funcionamiento:**
  1. **Modo Local autónomo** (0 cuentas, 100 % offline).
  2. **Modo Local + TarkovTracker** (sincronización bidireccional automática sin usar Google).
  3. **Google Sheets / Drive directo** (100 % opcional; migración automática sin duplicados desde `local_db.json` o de vuelta a Modo Local).
- **Respaldos portables (`.json`):** botones de **Exportar respaldo (`.json`)** e **Importar respaldo (`.json`)** (aditivo y sin duplicados, incluyendo perfil PMC) para mover o resguardar tu progreso entre PCs sin cuentas.
- **Checklist Pre-Raid por mapa:** reemplaza *Plan de Raids* con selector por mapa y 3 tarjetas tácticas (**Llaves**, **Marcadores e ítems a plantar**, **Equipo/Armas/Horario**) + misiones clickeables hacia **`Ver ruta`**.

### Corregido y mejorado
- **Ítems FIR unificados y exactos:** corrige el doble conteo (`findItem + giveItem`) y la duplicación BEAR/USEC, integra variantes multi-opción en una tabla única, agrega selector de alcance (*Activas / Completadas / Todas / Solo Kappa*), tacha automáticamente las misiones completadas y hace clickeables los chips de misiones.
- **Limpieza de misiones operacionales:** las misiones diarias/semanales fuera de catálogo se omiten al sincronizar logs y en *Actividad reciente*.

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
