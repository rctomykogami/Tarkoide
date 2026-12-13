# TARKOIDE v16 — Inventario y Guía de Handoff

- **Fecha de generación:** 2026-12-09 (hora local)
- **Destino en Google Drive:** `G:\Mi unidad\Tarkoide_Dev` (fuera de `TarkoideSync`, que permaneció intacto)
- **Contenido de `Tarkoide_Dev`:**
  - `v16_base_limpia\` — copia limpia del código fuente, diagnósticos vigentes y documentación (34 archivos, 625,17 KB).
  - `tarkoide-v16-clean.zip` — paquete comprimido con el contenido exacto de `v16_base_limpia\` (194,11 KB, SHA-256: `F487D1500333F862D7B7306DA0FD246D7885BCD6D85B5143D8574995A64BA5FA`).
  - `INVENTARIO_HANDOFF.md` — este documento.
- **Integridad de producción:** ningún archivo original de producción, respaldo local ni `TarkoideSync` fue modificado, movido ni eliminado.

---

## 1. Rutas originales encontradas en la PC de origen

| Categoría | Ruta en la PC original | Notas |
|---|---|---|
| Proyecto / código fuente | `D:\Tarkoide` | 83 archivos (4,38 MB). Contiene `Aplicacion\`, `Respaldos-Desarrollo\` y los lanzadores en raíz. |
| Logs del juego (Steam) | `D:\Jueguitos\steamapps\common\Escape from Tarkov\build\Logs` | Solo lectura; **excluido** de esta copia. |
| Core real de producción | `%LOCALAPPDATA%\TarkoideCorePreview` | `evidencia-v1.json`, `ciclos-v1.json`, `almacen.lock` (3,43 MB). **Excluido**. |
| Respaldos locales pre-wipe | `%LOCALAPPDATA%\TarkoideBackups` | 3.371 archivos / **1.140 MB** (incluye las 3 capturas masivas de logs pre-wipe de ~375–383 MB cada una). **Excluido**. |
| Configuración del Launcher v02 | `%LOCALAPPDATA%\TarkoideLauncher` | `sync-v02.txt` y registros de arranque. **Excluido**. |
| Estado / caché / ensayos locales | `%LOCALAPPDATA%\TarkoideAgent*`, `TarkoideCapturasPreview`, `TarkoideCatalogPreview`, `TarkoideIncorporacionPreview`, `TarkoideIntegracionPreview`, `TarkoidePreview`, `TarkoideRecuperacionPreview`, `TarkoideWipeLab` | Datos de runtime/caché local. **Excluidos**. |
| Google Drive local | `G:\Mi unidad` | Google Drive for Desktop (`GoogleDriveFS.exe`). Contiene `TarkoideSync` y `Tarkoide.gsheet` (intactos). |

---

## 2. Dependencias y requisitos en la nueva PC

- **Sistema operativo:** Windows 10 / Windows 11.
- **Shell / Runtime principal:** **Windows PowerShell 5.1** (`powershell.exe`, edición `Desktop` — NO PowerShell 7 / `pwsh`).
  - Versión verificada en origen: `5.1.26100.9818`.
  - Requiere `-STA` para la interfaz WinForms (`System.Windows.Forms`, `System.Drawing`) y para ejecutar `-SoloAutopruebas`.
  - `Tarkoide-Diagnostico-Visual-v18a.ps1` usa OCR de WinRT solo en Windows PowerShell 5.1 (`Desktop`).
- **Compilador C# para el Lanzador v02:** **.NET Framework 4.x** incluido en Windows (`csc.exe`).
  - Versión verificada en origen: `v4.0.30319` (`C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe`).
  - No requiere instalar Visual Studio ni .NET SDK aparte: `Instalar-Tarkoide-Launcher-v02.ps1` compila `Tarkoide-Launcher-v02.exe` directamente con `csc.exe`.
- **Google Apps Script:** `Aplicacion\Tarkoide-Sync2-v16.gs` se pega en el proyecto Apps Script vinculado a la planilla de Google Sheets (módulo `Sync2.gs`).
- **Tarkov instalado para pruebas:** **NO requerido** para las 117 autopruebas ni para los self-tests de los diagnósticos (`v19b1`, `v17e`, `v18a`), ya que todos operan con datos sintéticos en memoria.

---

## 3. Comandos exactos para ejecutar las autopruebas (sin Tarkov instalado)

Abrir **Windows PowerShell 5.1** (`powershell.exe`) posicionado dentro de la carpeta `v16_base_limpia` (o ajustar la ruta):

### Suite completa de las 117+ autopruebas de Agent2 v16
```powershell
powershell.exe -NoProfile -STA -ExecutionPolicy RemoteSigned -File ".\Aplicacion\Tarkoide-Agent2-Preview-v16.ps1" -SoloAutopruebas
```
> **Verificado sobre esta copia limpia antes de subir a Drive (9/12/2026):**
> - Pre-wipe, incorporación, segmentos, inventario, dashboard, rotación y proyección histórica: **Correcto**
> - Temporales e integración: **37/37**
> - Resets y prestigio: **27/27**
> - Autonomía 13: **Correcto**
> - Sync 14: **5/5**
> - Sync 16: **Correcto**
> - Catálogo: **Correcto**
> - Nombres 15: **6/6**
> - Renovación 15: **4/4**
> - Capturas: **10/10**
> - Consolidación: **28/28**
> - **Total con recuento explícito: 117/117** + suites cualitativas correctas (sin acceso a red, Core real ni logs de Tarkov).

### Autopruebas de los diagnósticos independientes
```powershell
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File ".\Diagnosticos\Tarkoide-Diagnostico-Story-v19b1.ps1" -Autoprueba
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File ".\Diagnosticos\Tarkoide-Diagnostico-Operational-v17e.ps1" -SoloAutopruebas
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File ".\Diagnosticos\Tarkoide-Diagnostico-Visual-v18a.ps1" -SoloAutopruebas
```
> **Verificados sobre esta copia limpia:** `v19b1` correcto, `v17e` correcto, `v18a` 4/4 correcto.

### Autoprueba de Sync2 v16 (en el editor de Google Apps Script)
Ejecutar la función `t16Autopruebas()` dentro de `Tarkoide-Sync2-v16.gs` (verifica 7/7 casos sin tocar Drive ni Sheets).

### Recompilar el Lanzador v02 en otra PC (opcional, solo si se configura Sync real)
```powershell
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File ".\Instalar-Tarkoide-Launcher-v02.ps1" -Raiz "<ruta_a_v16_base_limpia>" -CarpetaSync "<ruta_local_a_TarkoideSync>"
```

---

## 4. Archivos incluidos en `v16_base_limpia` (34 archivos — 625,17 KB)

### Núcleo v16, Lanzador v02, Diagnósticos vigentes y Documentación (7 archivos)

| Ruta en `v16_base_limpia` | Ruta original | Tamaño (bytes) | SHA-256 |
|---|---|---:|---|
| `Instalar-Tarkoide-Launcher-v02.ps1` | `D:\Tarkoide\Instalar-Tarkoide-Launcher-v02.ps1` | 12.895 | `CB5E59B2A3343556B54B16ED59B223DD27D7EBD6D3D0AB6A66CCE77B2FD9769D` |
| `Aplicacion\Tarkoide-Agent2-Preview-v16.ps1` | `D:\Tarkoide\Aplicacion\Tarkoide-Agent2-Preview-v16.ps1` | 305.532 | `960F867F8B06927A3F24AB734547D744FA70B59C163B4756C20C685FF0451EEF` |
| `Aplicacion\Tarkoide-Sync2-v16.gs` | `D:\Tarkoide\Aplicacion\Tarkoide-Sync2-v16.gs` | 18.938 | `170F01AE90BD31BB95C98EE0EC431D77A4C75C19C687EA9B249A8D9663D9130E` |
| `Diagnosticos\Tarkoide-Diagnostico-Story-v19b1.ps1` | `D:\Tarkoide\Aplicacion\Tarkoide-Diagnostico-Story-v19b1.ps1` | 9.876 | `FD2A3DF1EE2CBBADC715599F5D9F8124075A0F22198284E49D14F06663BCBFD1` |
| `Diagnosticos\Tarkoide-Diagnostico-Operational-v17e.ps1` | `D:\Tarkoide\Aplicacion\Tarkoide-Diagnostico-Operational-v17e.ps1` | 6.435 | `14DF77E3E49468C5046845924111F301DF2FA02D8834F20F65D9ABD6F6BC7078` |
| `Diagnosticos\Tarkoide-Diagnostico-Visual-v18a.ps1` | `D:\Tarkoide\Aplicacion\Tarkoide-Diagnostico-Visual-v18a.ps1` | 7.676 | `9B7BD82E8CE54BEB92EDAFBE98984BCDC8E91FAA0C8E3252AEC1788E387DD0D5` |
| `Documentacion\TARKOIDE-Punto-de-control-2026-12-07.md` | `D:\Tarkoide\Respaldos-Desarrollo\TARKOIDE-Punto-de-control-2026-12-07.md` | 7.562 | `E4A44F7A45CF8A19F783A602FF643CB8B65ED894BA12CF598B3C25AC634F01C6` |

### Módulos auxiliares vigentes de soporte (24 `.ps1` + 3 `.gs`)

| Ruta en `v16_base_limpia` | Ruta original | Tamaño (bytes) | SHA-256 |
|---|---|---:|---|
| `Aplicacion\Tarkoide-Activar-Seasonal-v02.ps1` | `D:\Tarkoide\Aplicacion\Tarkoide-Activar-Seasonal-v02.ps1` | 11.874 | `EDAACA58E43D22B61E7909F5DB0F1FA2E173D3E85AD696322532271F4688BCDA` |
| `Aplicacion\Tarkoide-Almacen-Local.ps1` | `D:\Tarkoide\Aplicacion\Tarkoide-Almacen-Local.ps1` | 9.300 | `218BF4677CB4324777150AF09101B0D60C5279217CC77EBEC23514C04F6B189C` |
| `Aplicacion\Tarkoide-Archivar-Seasonal.ps1` | `D:\Tarkoide\Aplicacion\Tarkoide-Archivar-Seasonal.ps1` | 7.545 | `537B912FB8EDDAE6BA84FF363ECC13A32738EE1F183EAC82CCE3325FD3A4174F` |
| `Aplicacion\Tarkoide-Bandeja-Recuperacion-v01.ps1` | `D:\Tarkoide\Aplicacion\Tarkoide-Bandeja-Recuperacion-v01.ps1` | 21.709 | `828C5AC25BD6E3C7A7CA85E13FF4E807DA7272D9C8F0193A72A3B615863CF4A2` |
| `Aplicacion\Tarkoide-Captura-PreWipe-v01.ps1` | `D:\Tarkoide\Aplicacion\Tarkoide-Captura-PreWipe-v01.ps1` | 5.105 | `40569D02E464867B848652954A76DAB3AE48E87019FE7C03C563478D5AB46709` |
| `Aplicacion\Tarkoide-Diagnostico-Ciclos.ps1` | `D:\Tarkoide\Aplicacion\Tarkoide-Diagnostico-Ciclos.ps1` | 3.626 | `B28AED44739771C4B32BE03D631579F8F6315A53B29C9240FFDEB285A21A42CC` |
| `Aplicacion\Tarkoide-Diagnostico-Fechas-v02.ps1` | `D:\Tarkoide\Aplicacion\Tarkoide-Diagnostico-Fechas-v02.ps1` | 13.374 | `9F8270E766D58B4AC0CCE5EF023FFEA69644C10571C14956D6C4F4C15F38023E` |
| `Aplicacion\Tarkoide-Diagnostico-Perfiles.ps1` | `D:\Tarkoide\Aplicacion\Tarkoide-Diagnostico-Perfiles.ps1` | 4.670 | `70911A8D4626D3554E403CC57F851E477A8EC8DB9738449BCD025E31DB79899B` |
| `Aplicacion\Tarkoide-Diagnostico-Transiciones-v01.ps1` | `D:\Tarkoide\Aplicacion\Tarkoide-Diagnostico-Transiciones-v01.ps1` | 7.356 | `9274350AFFCBC6AD61417F4603B1F0714C45F46C93E9494512D8DF3D37E87441` |
| `Aplicacion\Tarkoide-Enrutamiento-v01.ps1` | `D:\Tarkoide\Aplicacion\Tarkoide-Enrutamiento-v01.ps1` | 11.726 | `4FDF73EC3441F8A3468B36EC01D64A0B3A6EF695631861CACD119BEA94CAFDE6` |
| `Aplicacion\Tarkoide-Ensayar-Incorporacion-v01.ps1` | `D:\Tarkoide\Aplicacion\Tarkoide-Ensayar-Incorporacion-v01.ps1` | 12.321 | `E934A348B9FFA28A4D58A3A2A50A26ABF49CE307CDB09E25173946CD9E66F061` |
| `Aplicacion\Tarkoide-Exportar-Multiperfil.ps1` | `D:\Tarkoide\Aplicacion\Tarkoide-Exportar-Multiperfil.ps1` | 10.765 | `A2892DF8EFFA763CDC447C9568F679A08FCFE54A49D010931B654A482D9BFA7C` |
| `Aplicacion\Tarkoide-Incorporar-Recuperacion-v01.ps1` | `D:\Tarkoide\Aplicacion\Tarkoide-Incorporar-Recuperacion-v01.ps1` | 13.724 | `F2A0717533D119A1437F945B67F36420BC2F015D1796433FCFAD1E9BAD0CDB58` |
| `Aplicacion\Tarkoide-Integracion-v01.ps1` | `D:\Tarkoide\Aplicacion\Tarkoide-Integracion-v01.ps1` | 5.622 | `E09261E9B6C6A3C066E065F4EE0EF31829333C7173A8B135EAC88E8E04F7A631` |
| `Aplicacion\Tarkoide-Lectura-En-Vivo-v01.ps1` | `D:\Tarkoide\Aplicacion\Tarkoide-Lectura-En-Vivo-v01.ps1` | 9.672 | `EEBFE6CE5E5CBF99561D607EB46A964FEE062047768F0F5A6F92EE6962B22116` |
| `Aplicacion\Tarkoide-Preflight-Temporal-v11b.ps1` | `D:\Tarkoide\Aplicacion\Tarkoide-Preflight-Temporal-v11b.ps1` | 20.956 | `1B20D7A1CDB4593C589F65F745A81AED92415460591B9020F120277E3F10F3C8` |
| `Aplicacion\Tarkoide-Preparar-Ciclos.ps1` | `D:\Tarkoide\Aplicacion\Tarkoide-Preparar-Ciclos.ps1` | 6.850 | `E27C39B74769D49F08856CCC085904AAA4B91B7F1F88415D03831A850625C0B7` |
| `Aplicacion\Tarkoide-Probar-Apertura-v03.ps1` | `D:\Tarkoide\Aplicacion\Tarkoide-Probar-Apertura-v03.ps1` | 11.677 | `42A19E87394A4AEB19BA775DDF910F598DB2A3CB6C28F6E292CCD51E5D599D30` |
| `Aplicacion\Tarkoide-Progreso-Historico.ps1` | `D:\Tarkoide\Aplicacion\Tarkoide-Progreso-Historico.ps1` | 6.621 | `0AC2F5B8B9D2C4D8EBCF666014DC9E4C81B7D0FD5193A9F70E91BFC3BFC7DF5C` |
| `Aplicacion\Tarkoide-Recuperar-Sesiones-v01.ps1` | `D:\Tarkoide\Aplicacion\Tarkoide-Recuperar-Sesiones-v01.ps1` | 16.382 | `425992D93245B3BA1C47C9051C09D316072C916AA92E05C636E6BED07CF240E9` |
| `Aplicacion\Tarkoide-Respaldo-PreWipe.ps1` | `D:\Tarkoide\Aplicacion\Tarkoide-Respaldo-PreWipe.ps1` | 4.708 | `9B6E2F56D32CB0218AE37CD291BD7EEF23BFB61BFC23CE0C4625EEC6A9795A15` |
| `Aplicacion\Tarkoide-Segmentos-v01.ps1` | `D:\Tarkoide\Aplicacion\Tarkoide-Segmentos-v01.ps1` | 12.843 | `D66FF9FD000E542F8866827F14FC17DF8644EDB55EEC463A4619139FE80E01EF` |
| `Aplicacion\Tarkoide-Simular-Wipe.ps1` | `D:\Tarkoide\Aplicacion\Tarkoide-Simular-Wipe.ps1` | 10.451 | `B44B7D0FF7B66A9392B01306DCBA08D8DCD8FD2049FFF286AB8FC4E5EC51AFA1` |
| `Aplicacion\Tarkoide-VistaPrevia-Multiperfil.ps1` | `D:\Tarkoide\Aplicacion\Tarkoide-VistaPrevia-Multiperfil.ps1` | 6.309 | `05170BA631235D9B4B5A038D0118442A5209CAC74F1154F0E4BD1DF56BC20108` |
| `Aplicacion\Objetivos-v03.gs` | `D:\Tarkoide\Aplicacion\Objetivos-v03.gs` | 13.136 | `317EC39C05087B17A2B0A561FE5DFCFDB05E21D360060FE0F1833DDEF7707593` |
| `Aplicacion\Perfiles.gs` | `D:\Tarkoide\Aplicacion\Perfiles.gs` | 6.656 | `3DE45E9FA14A7D82BFEA4853CCCE30B0705F88305922FC6CF71B005938A94422` |
| `Aplicacion\Progreso.gs` | `D:\Tarkoide\Aplicacion\Progreso.gs` | 6.284 | `6BFA508B21035531A2BD43FEA38D2F4A3CA0C0EB4E7FF86387A6EAC06C7C7B6B` |

---

## 5. Archivos y carpetas EXCLUIDOS estrictamente

- **Backups masivos de logs históricos (~1,14 GB):**
  - `C:\Users\valen\AppData\Local\TarkoideBackups\Captura-PreWipe-20261207-025711-ba93a12ed77c4b1f8803336884511c00` (383,58 MB, 1.149 archivos)
  - `C:\Users\valen\AppData\Local\TarkoideBackups\Captura-PreWipe-20261206-184050-52e961dad1af4382b2370baadb88c090` (378,64 MB, 1.112 archivos)
  - `C:\Users\valen\AppData\Local\TarkoideBackups\Logs-PreWipe-20261206-135740` (375,10 MB, 1.099 archivos)
  - Resto de subcarpetas de respaldo y ensayos en `%LOCALAPPDATA%\TarkoideBackups`.
- **Datos de producción, estado local y configuración privada:**
  - `%LOCALAPPDATA%\TarkoideCorePreview` (`evidencia-v1.json`, `ciclos-v1.json`, `almacen.lock`)
  - `%LOCALAPPDATA%\TarkoideLauncher` (`sync-v02.txt` y logs de arranque)
  - `%LOCALAPPDATA%\TarkoideAgent` (`profile.txt`, scripts legacy v1 y `Tarkoide.exe`)
  - Resto de carpetas `%LOCALAPPDATA%\Tarkoide*` (cachés de catálogo, observaciones, exportaciones, laboratorio de wipe).
- **Logs reales del juego:** `D:\Jueguitos\steamapps\common\Escape from Tarkov\build\Logs`.
- **Capturas personales:** `D:\Tarkoide\Aplicacion\Tarkoide-Capturas-Permanente-2026-12-06*.json` (3 archivos con huella y nombres de capturas).
- **Versiones anteriores / obsoletas y binarios locales:** `Tarkoide-Agent2-Preview-v01.ps1` a `v15.ps1`, `Tarkoide-Diagnostico-Operational-v17a..d.ps1`, `Tarkoide-Diagnostico-Story-v19a..b.ps1`, `Tarkoide-Sync2-v14.gs`, `Instalar-Tarkoide-Launcher-v01.ps1`, `Tarkoide-Launcher-v01.exe`, `Tarkoide-Launcher-v02.exe`, accesos directos `.lnk`, y scripts legacy (`Tarkoide-Agent*.ps1`, `Tarkoide-Historial-Preview.ps1`, `Tarkoide-Instalar-Manual.ps1`, `Tarkoide-Reparar-Interfaz.ps1`, `Objetivos.gs`, `Objetivos-v02.gs`, `Tarkoide-Activar-Seasonal.ps1`, `Tarkoide-Diagnostico-Fechas-v01.ps1`, `Tarkoide-Probar-Apertura.ps1`, `Tarkoide-Probar-Apertura-v02.ps1`).
- **Producción Google Apps Script:** `G:\Mi unidad\TarkoideSync` (no fue leída ni modificada).

---

## 6. Auditoría de seguridad previa a la subida
- Se escanearon los 34 archivos incluidos buscando tokens, cookies, contraseñas, claves API y correos electrónicos: **0 secretos reales encontrados** (las únicas 3 coincidencias fueron literales de prueba `SECRET123`/`SECRET456`/`SECRET789` dentro del test unitario de sanitización de `Tarkoide-Diagnostico-Operational-v17e.ps1`).
- Todos los archivos fueron verificados mediante SHA-256 contra sus orígenes en `D:\Tarkoide`.
