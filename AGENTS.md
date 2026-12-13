# TARKOIDE — Reglas de Proyecto para Agentes IA

Este repositorio contiene **TARKOIDE**, un agente autónomo multiequipo y agnóstico de IA para seguimiento del progreso de *Escape from Tarkov*.

## Reglas de oro (innegociables)
1. **Nunca modificar `v16_base_limpia/` sin validación explícita:** es la línea base probada (`Agent2 Preview v16`, `Sync2 v16`, `Launcher v02`, 117/117 autopruebas).
2. **Solo lectura sobre logs de Tarkov y Core real:** jamás leer memoria del juego, interceptar tráfico de red ni modificar archivos del juego.
3. **Protección de `TarkoideSync` y Google Sheets:** cualquier escritura en `G:\Mi unidad\TarkoideSync` debe pasar validación estricta `validate_sync2_snapshot` + `verify_sync2_additive_plan` (0 conflictos, 0 duplicados) y contar con aprobación explícita (`--publish`).
4. **Separación estricta de modos:** nunca mezclar eventos ni misiones de `Regular` (Permanente) con `PvpSeason` (Seasonal).
5. **No inventar progreso:** distinguir siempre evidencia observada en logs, candidatos OCR e inferencias por `taskRequirements`.
6. **Respaldo limpio en la nube:** mantener el código fuera de `.gemini` y respaldar con `scripts/sync-dev-to-drive.ps1` hacia `G:\Mi unidad\Tarkoide_Dev` (nunca escribir dentro de `TarkoideSync`).

## Comandos clave
- **Correr todas las pruebas (PowerShell 117/117 + diagnósticos + Python):**
  `powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\scripts\run-tests.ps1"`
- **Respaldar cambios limpios en Drive (`Tarkoide_Dev`):**
  `powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\scripts\sync-dev-to-drive.ps1"`
- **Consultar estado actual y hoja de ruta:** leer `docs/ESTADO_PROYECTO.md` y `docs/ARQUITECTURA.md`.
