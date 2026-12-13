# Cómo crear tu Client ID gratuito de Google OAuth (1 sola vez, ~3 minutos)

Esto le permite a **TARKOIDE Desktop 2.0** iniciar sesión con Google, crear/vincular automáticamente la planilla `Tarkoide` y sincronizar `T2_Eventos` + `T2_VistaIA` directo por API (**sin Google Drive Desktop y sin pegar Google Apps Script**).

## Pasos (gratis, sin tarjeta)

1. Abrí [Google Cloud Console](https://console.cloud.google.com/) con tu cuenta de Google.
2. Creá un proyecto nuevo llamado **`TARKOIDE`** (arriba a la izquierda → *New Project*).
3. Activá estas **2 APIs** (menú *APIs & Services → Library*):
   - **Google Sheets API** → *Enable*
   - **Google Drive API** → *Enable*
4. Configurá la pantalla de consentimiento (*Google Auth Platform → Branding / Audience*):
   - Tipo: **External** (en modo *Testing*, soporta hasta 100 usuarios de prueba gratis sin revisión).
   - Agregá tu correo de Gmail (y el de tus amigos si quieren probar) en **Test users**.
5. Creá la credencial (*Google Auth Platform → Clients → Create Client*):
   - Application type: **Desktop app**
   - Name: `TARKOIDE Desktop`
   - Copiá el **Client ID** (`xxxx.apps.googleusercontent.com`) *(y el Client Secret si Google lo pide para Desktop)*.
6. Pegá el **Client ID** en **TARKOIDE Desktop 2.0 → Conectar IA & Google**:
   - Clic en **Guardar configuración**
   - Clic en **1. Iniciar sesión con Google**
   - Clic en **2. Buscar / Crear planilla** (encuentra tu planilla `Tarkoide` o crea una nueva limpia)
   - Clic en **3. Sync directo Sheets + VistaIA**

¡Listo! A partir de ahí, en cualquier PC nueva solo tocás *"Iniciar sesión con Google"* y TARKOIDE se encarga de todo.
