# Changelog

Todas las novedades relevantes de **TARKOIDE** siguen [Semantic Versioning](https://semver.org/).

## [v1.0.0-beta.2.6] — 2026-12-27

Nueva pestaña dedicada de **Configuración**, corte de **Wipe Seasonal / Prestigio Permanente** con fecha/hora personalizada opcional, captura automática de misiones aceptadas antes del primer raid en los logs EFT y arreglo del Escáner OCR para recortes horizontales cortos (como `Burning Rubber`).

### Agregado
- **Nueva pestaña `Configuración`:** reúne en un solo lugar ordenado:
  - **General, Windows y Escaneo:** modo predeterminado al abrir (`Regular` / `PvpSeason`), iniciar con Windows, minimizar a la bandeja al cerrar, activar/pausar sincronización automática en segundo plano, frecuencia del watcher (`15` / `30` / `60` / `120` seg), idioma del juego para OCR (`en` / `es` / `ru`) y carpeta de logs de Tarkov.
  - **Almacenamiento, Respaldos y Diagnóstico:** resumen del modo activo, exportar/importar respaldo portable `.json`, volver a Modo Local, actualizar catálogo `tarkov.dev`, botón **Buscar actualizaciones** en 1 clic, abrir carpeta de datos y ver log de diagnóstico.
  - **Ciclos (Wipe Seasonal y Prestigio Permanente):** mudado desde *Vincular Apps* a *Configuración* con selector desplegable opcional de **fecha/hora de corte personalizada** (útil si arrancaste el wipe o prestigio antes de tocar el botón y querés incluir las misiones de los logs desde esa hora).

### Corregido
- **Escáner OCR en recortes cortos de la lista de tareas (ej. `569×212`):** ya no confunde recortes angostos y bajos con capturas a pantalla completa horizontal; evita recortar la fila superior (`Burning Rubber`) y muestrea el color de fondo y el candado rojo en el borde derecho correctamente.
- **Misiones aceptadas en Traders antes del primer raid (`PvpSeason` / `Regular`):** el lector de logs ahora ancla la primera identidad observada (`ProfileId`) al inicio de `Session mode:`, evitando que se omitan misiones aceptadas en el menú de comerciantes antes de cargar tu primer raid de la sesión.
- **Idioma OCR respetado end-to-end:** el escáner usa automáticamente el idioma configurado en *Configuración* (`en` / `es` / `ru`).

> **Nota sobre Windows SmartScreen:** TARKOIDE es código abierto (GPLv3) compilado públicamente por GitHub Actions sin certificado comercial pago. Si Windows muestra *"Windows protegió su PC"* la primera vez, verificá el hash en `SHA256SUMS.txt` y elegí **Más información → Ejecutar de todas formas**.

## [v1.0.0-beta.2.5] — 2026-12-25

Gran puesta a punto pre-`v1.0.0`: objetivos y requisitos inteligentes dentro de **`Ver ruta`**, ciclo seguro de **Wipe Seasonal / Prestigio Permanente** sin borrar historial, escudo de modo en **Escáner OCR**, enlaces externos en **tu navegador predeterminado**, auto-refresco en vivo en segundo monitor, instancia única real y básicos completos de app Windows.

### Agregado
- **Objetivos completos de la misión dentro de `Ver ruta`:** al expandir cualquier misión en *Misiones*, ahora ves sus objetivos exactos (mapa, llaves `🔑`, marcadores/ítems a plantar `📦`, bengalas `🧨`, `FIR` y opcionales) junto a requisitos, previas, cadena y recompensas.
- **Flujo seguro de Wipe Seasonal y Prestigio Permanente (modos 100 % aislados):**
  - Cortes independientes por modo en *Vincular Apps* (**Nuevo Wipe Seasonal** solo reinicia `PvpSeason`; **Prestigio Permanente** solo reinicia `Regular`, sube Prestigio +1 y reinicia Nivel a 1).
  - Respaldo automático `.json` en `backups\` antes de aplicar el corte, **0 eventos históricos borrados**, botón **`Deshacer reset`** en 1 clic, sincronización multi-PC vía `T2_Perfil` / respaldos `.json` y prevención de colisiones de `EventoID` post-wipe en OCR/manual.
- **Escudo anti-mezcla en Escáner OCR:** selector visible de **Modo destino** (`Regular` / `PvpSeason`) dentro del escáner, limpieza automática al cambiar de modo, bloqueo del modo escaneado y confirmación explícita indicando el modo destino antes de aplicar.
- **Enlaces externos en tu navegador predeterminado:** Wiki, Google Sheets, TarkovTracker, Gemini, ChatGPT, Claude, DeepSeek y GitHub Releases ahora abren en tu navegador predeterminado de Windows (Chrome, Firefox, Brave, etc.) en lugar de Edge.
- **Auto-refresco en vivo (modo segundo monitor):** el watcher en segundo plano ahora sincroniza los 3 modos (**Local**, **Google OAuth directo** y **TarkoideSync**) cada ≤30 s con auto-push a TarkovTracker, y la UI se actualiza automáticamente al detectar nuevos eventos de Tarkov.
- **Básicos de app Windows:** botón **Cerrar sesión de Google**, botón **Elegir carpeta** para logs EFT, botón **Actualizar catálogo de misiones** con fecha del caché, casilla **Minimizar a la bandeja al cerrar**, botones **Abrir carpeta de datos** y **Ver log de diagnóstico**, filtro por **Comerciante** en *Misiones*, botón `×` / tecla `Esc` en buscadores, *Asistente rápido* colapsable, scrollbars oscuros y encabezados de tabla `sticky`.

### Corregido
- **`Ver ruta` (requisitos en verde y contador de previas exacto):** los requisitos ya alcanzados (o de misiones ya activas/completadas) ahora aparecen en **verde (`✓`)**, y la ruta de misiones previas cuenta solo las misiones previas sin contar la propia misión (ej. `✓ Te faltan 0/3`).
- **Salto a `Ver ruta` desde *Ítems FIR* y *Checklist Pre-Raid*:** corregido para que despliegue automáticamente el panel `Ver ruta` de la misión clickeada.
- **Instancia única real sin ventanas duplicadas:** abrir `Tarkoide.exe` cuando ya está en ejecución restaura y trae al frente la ventana abierta en vez de crear una segunda ventana.
- **Arranque resiliente y toasts por severidad:** fallback automático de puerto (`8742..8752`), log rotativo (`tarkoide.log`), alerta nativa solo ante errores fatales y toasts diferenciados en verde (éxito), ámbar (aviso) y rojo (error).

> **Nota sobre Windows SmartScreen:** TARKOIDE es código abierto (GPLv3) compilado públicamente por GitHub Actions sin certificado comercial pago. Si Windows muestra *"Windows protegió su PC"* la primera vez, verificá el hash en `SHA256SUMS.txt` y elegí **Más información → Ejecutar de todas formas**.

## [v1.0.0-beta.2.4] — 2026-12-25

Selectores nativos Windows 10/11 reescritos in-process, Escáner OCR blindado para recortes y colores reales de Tarkov, carpeta portable más limpia y mejor manejo de sesiones OAuth vencidas.

### Corregido
- **Botones *Elegir captura* y *Elegir carpeta* en `Tarkoide.exe`:** reemplazado el helper oculto de PowerShell (`SW_HIDE`) por diálogos COM nativos `IFileOpenDialog` de Windows 10/11 con ventana dueña transparente `WS_EX_TOPMOST`. Ahora abren al instante siempre por encima de TARKOIDE (tanto archivo como carpeta real de Windows), sin consola y con bloqueo anti doble-clic.
- **Escáner OCR en recortes verticales y colores de estado:**
  - Reconoce automáticamente recortes verticales de `Traders → Tasks` por firma visual de colores EFT (incluso sin encabezado) y respeta los colores RGB en todos los modos.
  - Une fragmentos horizontales divididos por guion (`The Survivalist Path - Wounded Beast`, `Cold Blooded`, `The Tarkov Shooter - Part 3`, `The Huntsman Path - Justice / Big Game / Controller`), limpia prefijos de íconos múltiples y descarta versiones del juego (`1.3.5...`).
  - Las filas seleccionadas en **beige** dentro de un recorte sin panel derecho ya nunca se marcan erróneamente como `Aceptada`: se omiten con un aviso claro en pantalla y se infieren automáticamente como `Completada (inferida)` cuando hay misiones posteriores desbloqueadas.
  - Protección contra capturas viejas en la misma carpeta: nunca propone degradar a `Aceptada` una misión que ya figura `Completada` en TARKOIDE.
- **Sesión de Google OAuth vencida (`invalid_grant`):** limpia automáticamente el token expirado y muestra un aviso claro en español para reconectar en 1 clic.

### Mejorado
- **Carpeta portable más limpia:** `Tarkoide-MCP.exe` (el puente técnico para IAs por `stdio`) ahora vive dentro de `_internal\`, dejando solo **`Tarkoide.exe`** visible en la raíz del paquete portable. Los conectores MCP en 1 clic lo detectan automáticamente.

## [v1.0.0-beta.2.3] — 2026-12-18

Auditoría completa contra las **498 páginas de la Wiki oficial de Escape from Tarkov**, arrastre automático en misiones con **Transit**, bengalas, tildes Pre-Raid, ajuste manual de misiones, detector de actualizaciones y accesos directos a cualquier IA.

### Agregado
- **Arrastre automático en misiones con Transit (Checklist Pre-Raid):** si una misión usa Transit sin pasar por el stash (ej. *Special Comms* Woods → Reserve, *Saving Private Roman*, *Beneath The Streets*, *The Price of Independence*), el mapa de salida ahora incluye automáticamente las llaves, marcadores, bengalas e ítems a plantar necesarios para el mapa destino (etiquetados `↳ Tras transit → Mapa`).
- **Tildes interactivos en el Checklist Pre-Raid:** casillas persistentes por mapa para ir tildando llaves, marcadores, bengalas, ítems y equipo mientras armás el loadout, con contador de avance y botón *Limpiar tildes del mapa*.
- **Ajuste manual en 1 clic desde `Ver ruta`:** botones discretos para marcar cualquier misión como **Completada** o **Activa** de forma 100 % aditiva (sin borrar historial y sincronizando automáticamente con Local / Google Sheets / TarkovTracker).
- **Aviso automático de nuevas versiones:** consulta silenciosa a GitHub Releases al abrir TARKOIDE (totalmente tolerante a modo offline) con enlace directo en la barra superior cuando hay una versión más nueva.
- **Accesos directos a cualquier IA web + más conectores MCP:** botones dedicados en *Conectar IA & Google* para copiar progreso y abrir directo **Gemini**, **ChatGPT**, **Claude** o **DeepSeek**, guía rápida con instrucciones listas para armar un **Gem de Gemini** conectado a Drive, y conectores MCP en 1 clic sumando **VS Code (Copilot)**, **Windsurf** y **LM Studio** junto a Antigravity, Claude Desktop y Cursor.

### Corregido contra la Wiki oficial (498 páginas auditadas)
- **10 llaves reales que faltaban en `tarkov.dev` agregadas** (`schemaVersion = 3`): *Saving the Mole* (`TerraGroup science office key`), *Debtor* (`Chekannaya 15 apartment key`), *Following the Bread Crumbs* (`TerraGroup Labs manager's office room key`), *Health Care Privacy - Part 6* (`Keycard with a blue marking`), *Between Two Fires* (`Dorm overseer key`), *Hidden Layer* y *Offensive Reconnaissance* (`Knossos LLC facility key` / `Labrys access keycard`), *Hypotheses Testing* (`Labrys access keycard`), *Beneath The Streets* y *Quality Standard* (`TerraGroup Labs access keycard`).
- **Detección automática de bengalas (`RSP-30` roja, amarilla y verde):** todas las misiones con `useItem` de bengala o extracción `(Flare)` (*Airmail*, *Payback*, *Administrator*, *The Price of Independence*, *Trouble in the Big City*, *Belka and Strelka*, *Cease Fire!*) ahora aparecen en *Marcadores, bengalas e ítems a plantar*.
- **Mapa faltante en *Belka and Strelka*** (`Customs`) y **conteos de bajas (`(x20)`, `(x10)`, `(x6)`, etc.)** agregados automáticamente en objetivos `shoot`.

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
