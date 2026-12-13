# TARKOIDE — Estado Actual del Proyecto y Hoja de Ruta

**Última actualización:** 13 de diciembre de 2026  
**Workspace de desarrollo:** `C:\Proyectos\Tarkoide`  
**Respaldo limpio en la nube:** `G:\Mi unidad\Tarkoide_Dev` (`workspace_actual/` + `snapshots/` + `v16_base_limpia/`)  
**Planilla activa (Google OAuth directo):** `Tarkoide` (auto-creada por usuario en Google Drive)  
**Planilla legacy (`Sync2 v16`):** compatible con instalaciones existentes de `TarkoideSync`

---

## 1. Hito validado en partida real (🟢)

- **Prueba end-to-end 100 % autónoma aprobada (12/12/2026):** al completar **`Swift`** y **`The Survivalist Path - Tough Guy`** jugando normalmente en Tarkov, TARKOIDE las detectó solas desde los logs locales, actualizó Google Sheets (`666` eventos, `67` completadas / `88` activas, `0` duplicados) y las sincronizó automáticamente en **TarkovTracker** sin ninguna intervención manual.

---

## 2. Estado por fase de la hoja de ruta original

| Fase | Objetivo | Estado | Qué logramos / qué queda |
|---|---|---|---|
| **Fase 1** | Motor de seguimiento (logs, SIDE, perfiles, SHA-256) | 🟢 Completa | Lectura automática de logs Steam/BSG, deduplicación, Regular y Seasonal, 117/117 pruebas v16 + 23/23 pruebas Python. |
| **Fase 2** | Aplicación autónoma de escritorio | 🟢 Completa | UI oscura compacta (`1080x720`), instancia única, cierre limpio (bandeja lista para activar en versión final), overlays modernos. |
| **Fase 3** | Sincronización integral con Google | 🟢 Completa | Login OAuth 2.0 en 1 clic sin Drive Desktop ni Apps Script; auto-crea planilla `Tarkoide`, `T2_VistaIA` y `TARKOIDE_Estado_IA.md` + sync al iniciar. |
| **Fase 4** | Gestión de wipes / temporadas / Prestigio | 🟡 Base lista | Infraestructura de temporadas + alerta automática de Prestigio/caída de nivel en TarkovTracker; falta cierre real del próximo wipe/prestigio. |
| **Fase 5** | Desarrollo moderno local + respaldo en la nube | 🟢 Completa | Workspace limpio en `C:\Proyectos\Tarkoide` + espejo limpio en `G:\Mi unidad\Tarkoide_Dev` + pruebas automatizadas (`23/23` Python + `117/117` PS). |
| **Fase 6** | Independencia multiequipo / PC limpia | 🟢 Funcional · 🟡 1 mejora | Funciona en PC limpia (`cloud_cache.json` + descarga automática de catálogo + OCR directo a Sheets). Pendiente: **protección multi-cuenta en PC compartida** y **prueba en una segunda PC real**. |
| **Fase 7** | Ampliación de cobertura | 🟡 En progreso | **Hecho:** OCR visual 100 % offline (capturas completas y recortes), Cuenta PMC (`Nombre · P0 · Nivel`), TarkovTracker bidireccional opcional, requisitos EFT 1.0 (`LL1–LL4` reales + contadores `LLx`). **Pendiente:** `STORY`, diarias/semanales con nombres, objetivos parciales, Hideout y logros. |
| **Fase 8** | Asistente inteligente agnóstico de IA | 🟢 Base completa · 🟡 Squad | MCP en vivo (Antigravity/Claude/Cursor) + REST/OpenAPI + exporte universal (ChatGPT/Claude/Gemini/DeepSeek) + Plan de Raids + Ítems FIR + pestaña **Misiones** con rutas y filtros (`Kappa`, `Contenedores`, `Municiones`, `Armaduras y placas`, `Cascos y visores`, `Inyectores`, `Armas`, `Equipo y crafts`). Pendiente: **coordinación grupal con amigos**. |
| **Fase 9** | Experiencia de usuario y pulido | 🟡 Tweaks | Ya es muy cómoda; quedan ajustes finos visuales/UX, re-activar **bandeja del sistema** + **inicio automático con Windows** al cerrar la versión final. |
| **Fase 10** | Distribución a otros jugadores | ⚪ Pendiente | Publicar OAuth de Google Cloud (*Prueba → Producción*), empaquetar instalador/portable actualizado y evaluar firma digital para Smart App Control. |

---

## 3. Próximos tweaks y mejoras sugeridas

1. **Seguridad Multi-PC / PC compartida:** detectar automáticamente si los logs locales pertenecen a otra cuenta de Steam/EFT antes de mezclar progreso.
2. **Prueba en segunda PC limpia:** validar la experiencia completa de 0 a conectado (descarga → login Google 1 clic → progreso cargado).
3. **Cobertura extra (a demanda):** Hideout / objetivos parciales / misiones `STORY` / diarias con nombre / coordinación de squad (vía TarkovTracker `/team/progress` o planillas compartidas).
4. **Pulido final y distribución:** activar minimización a bandeja, inicio con Windows, instalador final y publicación OAuth en Google Cloud.
