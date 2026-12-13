# Seguridad, Privacidad y Juego Limpio

## Reglas no negociables de TARKOIDE

1. **Solo lectura sobre logs locales:** TARKOIDE únicamente lee los archivos `.log` estándar generados por *Escape from Tarkov*. **Jamás** lee memoria del proceso, intercepta paquetes de red, inyecta código ni modifica archivos del juego.
2. **Almacenamiento privado y local:**
   - Los tokens OAuth de Google, el token opcional de TarkovTracker y la configuración local se almacenan únicamente en `%LOCALAPPDATA%\TarkoideDesktop` (o en `TarkoideData\` si activás el modo portable).
   - El servidor HTTP/MCP se enlaza estrictamente a `127.0.0.1` (solo accesible desde tu propia PC).
   - Los scopes de Google solicitados son mínimos (`drive.file` + `spreadsheets`), limitando el acceso solo a los archivos creados o abiertos por TARKOIDE.
3. **Protección Multi-PC (fail-closed):** las huellas de perfil de EFT se anonimizan mediante SHA-256 antes de guardarse. Si se detectan logs de otra cuenta de Steam/BSG en la misma PC, TARKOIDE bloquea automáticamente esos eventos para evitar mezclar progreso.
4. **Cero secretos en Git:** archivos como `oauth_client.json`, `google_tokens.json`, `tarkovtracker_token.json`, `config.json` y `.env` están bloqueados por `.gitignore`. En compilaciones de GitHub Actions, las credenciales Desktop OAuth se inyectan exclusivamente mediante *GitHub Secrets*.

## Reportar un problema de seguridad

Si encontrás una vulnerabilidad o filtración accidental, abrí un reporte privado (GitHub Security Advisories) antes de publicarlo en un issue abierto.
