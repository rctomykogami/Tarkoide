# TARKOIDE — Arquitectura Evolutiva (Multiequipo + Cualquier IA)

## 1. Principio rector: separar Captura, Almacenamiento y Capa IA

La versión estable **v16** ya resolvió con mucha solidez la captura de logs de *Escape from Tarkov*, el almacenamiento local con integridad SHA-256 y la exportación histórica hacia Google Sheets (`T2_Eventos`, `T2_Rutas`, `T2_Importaciones`, `T2_Nombres`).

Para dar el salto a **cualquier IA** y **múltiples equipos** sin romper las 117/117 pruebas aprobadas, el sistema se divide en 4 capas desacopladas:

```text
[1. Captura Local (PC con Tarkov)]
  Logs EFT / OCR opcional / Catálogos
        │
        ▼
[2. Core de Evidencia Inmutable (append-only)]
  evidencia-v1.json + ciclos-v1.json (SHA-256)
  Eventos canónicos: 10=Aceptada, 11=Fallida, 12=Completada
        │
        ▼
[3. Transporte y Base Central (Nube)]
  Hoy: TarkoideSync (Drive) -> Sync2 v16 (Apps Script) -> Google Sheets (T2_*)
  Siguiente paso (Fase 6): Snapshot/Delta multi-dispositivo + deduplicación por EventoID
        │
        ▼
[4. Capa Agnóstica de Consulta e IA (tarkoide_ai/)]
  Motor de Consolidación (estado real + catálogo tarkov.dev)
     ├── Servidor MCP (stdio) ──► Antigravity, Claude, ChatGPT, Cursor, Ollama/OpenWebUI
     ├── CLI + Export MD/JSON ──► Cualquier chat web (Gemini, ChatGPT, DeepSeek, etc.)
     └── Vista consolidada    ──► Pestaña limpia para Sheets / Dashboard futuro
```

## 2. Reglas de integridad heredadas de v16 (innegociables)

1. **Solo lectura sobre fuentes de producción:** `tarkoide_ai` nunca modifica `TarkoideSync`, `TarkoideCorePreview` ni los logs del juego.
2. **Separación estricta de modos y perfiles:** `Regular` (Permanente) y `PvpSeason` (Seasonal) nunca se mezclan al consolidar estados.
3. **Verificación criptográfica:** al leer archivos `tarkoide2-seguimiento-<sha256>.json` o `tarkoide2-nombres-*-<sha256>.json`, se verifica el hash SHA-256 contra el nombre del archivo (fail-closed si está corrupto).
4. **No inventar progreso:** una misión sin evento en logs figura como `Sin evidencia` (no se asume aceptada ni completada). Los eventos `10/11/12` determinan el último estado observado por orden cronológico del log.

## 3. Herramientas MCP expuestas (`tarkoide_ai.mcp_server`)

| Herramienta MCP | Propósito |
|---|---|
| `tarkoide_summary` | Resumen general: modos, perfiles, ciclos, conteo de eventos, estados consolidados, última fecha de log e integridad SHA-256. |
| `tarkoide_list_quests` | Lista misiones filtradas por modo (`Regular`/`PvpSeason`), estado (`Activa`/`Completada`/`Fallida`), mapa, comerciante, solo Kappa o búsqueda por texto. |
| `tarkoide_plan_raid` | Agrupa misiones **activas** por mapa (y muestra objetivos, comerciantes y mapas recomendados con mayor superposición). |
| `tarkoide_items_to_keep` | Lista objetos necesarios (destacando *Found in Raid*) para misiones activas y, opcionalmente, misiones futuras/Kappa del catálogo. |
| `tarkoide_recent_progress` | Resumen de actividad en los últimos `N` días (aceptadas, completadas, fallidas y cronología). |
| `tarkoide_quest_detail` | Detalle completo de una misión (historial exacto de eventos + objetivos del catálogo + enlace Wiki). |
| `tarkoide_export_brief` | Genera un resumen compacto en Markdown o JSON listo para pegar en cualquier IA sin soporte MCP. |

## 4. Respaldo del desarrollo en la nube (`Tarkoide_Dev`)

- El código activo se edita y prueba en carpeta local (`C:\Proyectos\Tarkoide`) para evitar bloqueos de archivos de Google Drive for Desktop durante compilaciones o futuras operaciones Git.
- El script `scripts/sync-dev-to-drive.ps1` sincroniza de forma segura el desarrollo hacia `G:\Mi unidad\Tarkoide_Dev`:
  - `workspace_actual/` — espejo limpio del código fuente, pruebas y docs.
  - `snapshots/tarkoide-dev-YYYYMMDD-HHMMSS.zip` — respaldo versionado + `MANIFEST_SHA256.json`.
- Cuando se instale Git (`winget install Git.Git`), el mismo script podrá generar también un `tarkoide-repo.bundle` atómico con todo el historial de commits en Drive (y opcionalmente sincronizar con un repo privado en GitHub).
