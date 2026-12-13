# Guía para activar GitHub Pages y verificar Google OAuth (gratis, sin auditoría CASA)

TARKOIDE usa únicamente 2 scopes mínimos de Google:
- `https://www.googleapis.com/auth/drive.file` (**No sensible**)
- `https://www.googleapis.com/auth/spreadsheets` (**Sensible** — verificación estándar gratuita de Google, **NO requiere auditoría paga CASA** porque no usamos scopes *Restricted* como `auth/drive` completo ni servidores propios).

---

## Paso 1 — Publicar el sitio gratis en GitHub Pages
1. Subí el repositorio `Tarkoide` a tu cuenta de GitHub (público para que Google pueda leer la Política de Privacidad).
2. En GitHub, entrá a **Settings → Pages**:
   - **Source:** `Deploy from a branch`
   - **Branch:** `main` · **Folder:** `/docs`
   - Clic en **Save**.
3. En 1–2 minutos tu sitio quedará publicado gratis en:
   - Inicio: `https://<TU_USUARIO>.github.io/tarkoide/`
   - Política de Privacidad: `https://<TU_USUARIO>.github.io/tarkoide/privacy.html`
   - Términos de Uso: `https://<TU_USUARIO>.github.io/tarkoide/terms.html`

---

## Paso 2 — Configurar la Pantalla de Consentimiento en Google Cloud
1. Entrá a [Google Cloud Console](https://console.cloud.google.com/) → proyecto **`Tarkoide`** → **Google Auth Platform → Branding / Marca**:
   - **App name:** `TARKOIDE`
   - **App home page:** `https://<TU_USUARIO>.github.io/tarkoide/`
   - **Privacy policy link:** `https://<TU_USUARIO>.github.io/tarkoide/privacy.html`
   - **Terms of service link:** `https://<TU_USUARIO>.github.io/tarkoide/terms.html`
   - **Authorized domains:** `<TU_USUARIO>.github.io` *(verificá propiedad en Google Search Console con la etiqueta meta HTML si Google lo solicita — se agrega en `<head>` de `docs/index.html` en 10 segundos)*.
2. En **Audience / Público** → clic en **Publish App** (*Publicar aplicación*).
3. En **Verification Center / Centro de verificación** → clic en **Prepare for verification**.

---

## Paso 3 — Justificación de scopes (lista para copiar y pegar en inglés)

- **Scope `https://www.googleapis.com/auth/drive.file`:**
  > TARKOIDE is a 100% local-first open-source Windows desktop application with no developer backend servers. It uses `drive.file` strictly to locate, create, and update only the files created by TARKOIDE itself: the user's personal `Tarkoide` quest-tracking Google Sheet and a portable `TARKOIDE_Estado_IA.md` progress summary in the user's own Drive.

- **Scope `https://www.googleapis.com/auth/spreadsheets`:**
  > TARKOIDE reads standard local Escape from Tarkov quest logs and synchronizes the user's personal quest events, consolidated quest view (`T2_VistaIA`), and PMC profile metadata (`T2_Perfil`) directly between the user's Windows PC and their personal `Tarkoide` Google Sheet via Google Sheets API v4. All communication occurs directly between the user's PC and Google APIs; no user data is collected or transmitted to any developer server.

---

## Paso 4 — Video demo corto para YouTube (1 minuto, Oculto / Unlisted)
Google pide un enlace a un video en YouTube (*No listado / Unlisted*) en inglés o sin audio mostrando el flujo real:
1. Abrir **TARKOIDE** → pestaña **Conectar IA & Google**.
2. Clic en **1. Iniciar sesión con Google** → mostrar la barra de URL del navegador (donde se vea el `client_id`) y la pantalla de consentimiento en inglés con los scopes `drive.file` y `spreadsheets` → clic en **Allow**.
3. Clic en **2. Crear o vincular planilla Tarkoide** y **3. Sincronizar ahora**.
4. Clic en **Abrir planilla en Google Sheets** mostrando `T2_Eventos`, `T2_VistaIA` y `T2_Perfil` actualizados en vivo.

Una vez enviado, Google suele aprobar la verificación estándar en **3 a 7 días hábiles** (sin costo).
