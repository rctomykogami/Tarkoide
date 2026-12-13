# TARKOIDE — Punto de control y continuidad

**Fecha:** 7 de diciembre de 2026. Estado previo a la validación del wipe real.

## Cómo retomar en un chat nuevo
Adjuntar este documento y, preferentemente, el ZIP de fuentes que lo acompaña. Pedir continuar desde Agent2 v16 + Sync2 v16, sin rehacer funcionalidades aprobadas. Consultar los fuentes antes de cambiar código y conservar intacto el Core real durante diagnósticos y ensayos. Este documento no sustituye las fuentes ni el respaldo local de datos.

## Base oficial
- `Tarkoide-Agent2-Preview-v16.ps1`: aplicación principal para Windows PowerShell 5.1; interfaz, autonomía, recuperación, catálogos, consolidación, sincronización opt-in y asistente de wipe.
- `Tarkoide-Sync2-v16.gs`: integración con Google Sheets, importación de evidencia histórica y catálogos; no incluye el progreso parcial de objetivos en el contrato de evidencia exportada.
- v17e (Operational), v18a (Visual), v19a/v19b/v19b1 (STORY) son diagnósticos independientes, no reemplazos de Agent2.
- La v16 tiene detección de bibliotecas Steam mediante registro y `libraryfolders.vdf`; busca `build\Logs` y `Logs`. La búsqueda automática del diagnóstico v19b1 no cubrió la instalación particular; se resolvió pasando `-Logs` explícitamente.

## Instalación y ubicaciones
- Instalación Steam confirmada: `D:\Jueguitos\steamapps\common\Escape from Tarkov`.
- Logs confirmados mediante Test-Path: `D:\Jueguitos\steamapps\common\Escape from Tarkov\build\Logs`.
- Core por defecto: `%LOCALAPPDATA%\TarkoideCorePreview`; archivos principales `evidencia-v1.json`, `ciclos-v1.json` y bloqueo `almacen.lock`.
- Respaldos por defecto: `%LOCALAPPDATA%\TarkoideBackups`.
- Scripts descargados: `%USERPROFILE%\Downloads`.

## Estado y evidencia de validación
- SIDE Regular y Seasonal: funcionamiento automático informado y aprobado por el usuario en las pruebas anteriores. Se aceptó una misión de Skier, se entregaron objetos, se completó The Cult y se reconoció una SIDE Seasonal (posiblemente de nivel 4). No se dispone de la conversación anterior completa para certificar cada combinación de acción/modo; no repetir innecesariamente las pruebas aprobadas.
- Modo autónomo e interfaz funcional: aprobados por el usuario. Estética deliberadamente postergada.
- Eventos de misiones en el motor v16: 10 = Aceptada, 11 = Fallida, 12 = Completada. El catálogo y el perfil permiten interpretar los identificadores; no se debe inferir que toda notificación similar sea STORY ni que indique avance de un objetivo.
- Infraestructura de perfiles, ciclos, enrutamiento, deduplicación, recuperación, respaldos y simulación: implementada; distinguir implementación y autopruebas de validación con datos reales.
- Wipe real: pendiente. La v16 contempla indicios de cambio de identidad, ensayos de cierre/apertura, y cierre real controlado. La apertura real tiene módulo independiente. No confirmar cierre o apertura ni modificar datos reales antes de verificar la transición en el juego.

### Respaldo local pre-wipe — confirmado por captura de PowerShell
- 6 de diciembre de 2026, 23:57 hora local; carpeta nombrada en UTC del 7 de diciembre, 02:57:11.
- Regular: 140 eventos; PvpSeason: 335 eventos; total: 475 eventos históricos (no número de misiones distintas).
- 1.146 archivos de logs copiados y verificados; 382,60 MB mostrados; cero errores de copia.
- SHA-256 de logs y Core correcto; resultado: captura pre-wipe verificada.
- Carpeta bajo `%LOCALAPPDATA%\TarkoideBackups\Captura-PreWipe-20261207-025711-ba93a12ed77c4b1f8803336884511c00`.
- El script de captura copia los logs, los dos JSON del Core y genera un manifiesto. No modifica el Core ni envía datos. Este respaldo permanece en la PC del usuario: no está incluido en el ZIP de fuentes.

### Autopruebas Agent2 v16 — confirmadas por captura de PowerShell
Ejecutadas con `-SoloAutopruebas` y retorno al prompt sin error visible:

| Suite | Resultado |
|---|---|
| Pre-wipe, incorporación, segmentos, inventario, dashboard, rotación y proyección histórica | Correcto |
| Temporales e integración | 37/37 |
| Resets y prestigio | 27/27 |
| Autonomía 13 | Correcto |
| Sync 14 | 5/5 |
| Sync 16 | Correcto |
| Catálogo | Correcto |
| Nombres 15 | 6/6 |
| Renovación 15 | 4/4 |
| Capturas | 10/10 |
| Consolidación | 28/28 |

117/117 comprobaciones en los siete grupos con recuento explícito, más los demás grupos correctos sin recuento visible. Datos ficticios: no certifica el wipe real ni la sincronización real con Google.

## Diagnósticos STORY y Operational
- v19a: 72/72 archivos, 13.894 bloques, cero fallos; sin indicios explícitos STORY en los patrones examinados. Notificaciones reflejadas en push y otros logs; marcadores Regular y PvpSeason. No asignar modos a notificaciones solo por cercanía temporal.
- v19b1: autoprueba correcta, ruta explícita resuelta. Se inició una ejecución de control a partir de 2026-12-06 23:35:01 con marca 23:37:15, pero el usuario no realizó acción de misión y no se recibió el resultado final. No considerar prueba STORY real.
- Operational: una misión no reconocida en pruebas previas; conservar v17e y v18a para investigar.

## Próximos pasos, en orden
1. Conservar el respaldo local intacto. Ante el wipe real, observar la v16 y comprobar conservación del Regular, historial Seasonal, ausencia de contaminación por eventos antiguos y manejo del nuevo ciclo. No ejecutar operaciones reales de cierre/apertura sin verificación y autorización.
2. Para STORY, realizar una prueba controlada de una única acción conocida, con logs antes/después y modo conocido; usar la copia pre-wipe para análisis históricos cuando sea útil. Reutilizar el lector de v16 cuando el formato lo permita. No atribuir avances sin evidencia.
3. Operational: revisar los diagnósticos existentes antes de diseñar alternativas. Capturas/manual solo si la evidencia automática no alcanza.
4. Mejorar rendimiento y detección de instalación de los diagnósticos reutilizando el mecanismo de v16. Pruebas de regresión antes de integrar cambios.
5. Rediseño estético y distribución después de consolidar funcionalidad.

## Comandos de referencia
PowerShell 5.1, en la misma sesión cuando se usan variables:

```powershell
$script = "$env:USERPROFILE\Downloads\Tarkoide-Agent2-Preview-v16.ps1"
powershell.exe -NoProfile -STA -ExecutionPolicy RemoteSigned -File $script -SoloAutopruebas
```

Modo autónomo conocido (puede incorporar evidencia al Core; no usar como ensayo aislado):

```powershell
powershell.exe -NoProfile -STA -ExecutionPolicy RemoteSigned -File $script -Autonomo
```

Diagnóstico STORY (requiere definir horarios reales en la misma sesión; solo lectura):

```powershell
$logs = 'D:\Jueguitos\steamapps\common\Escape from Tarkov\build\Logs'
$script = "$env:USERPROFILE\Downloads\Tarkoide-Diagnostico-Story-v19b1.ps1"
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File $script -Desde $desde -Accion $accion -Hasta $hasta -Logs $logs
```

## Reglas acordadas
Automatización prioritaria, no perder progreso ni mezclar modos, no acceder a memoria del juego ni interceptar tráfico, no modificar el Core durante diagnósticos, no inventar avances. Mantener fuentes versionadas y documentar cada validación. El ZIP conserva los 16 fuentes disponibles en este chat sin cambios y un manifiesto SHA-256; no incluye todos los archivos que existen en Descargas, capturas de datos personales ni los logs reales. No se han ejecutado los scripts desde este entorno.
