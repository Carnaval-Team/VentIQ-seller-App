# Notificación a Clientes (WAPI) — plan de endurecimiento

Estado: **en ejecución**. Fase 0/1 completadas en esta sesión.
Ruta: `/wapi-notifications` → `ventiq_admin_app/lib/screens/wapi_notifications_screen.dart`

El módulo difunde productos por WhatsApp a grupos y clientes, programa una
difusión diaria y avisa cuando un producto llega a stock 0. Hoy funciona, pero
está construido como una demo que salió a producción: seguridad cross-tenant,
una pantalla que se cae entera si falla una de cuatro consultas, sin control
sobre un envío en curso y sin ninguna ayuda para quien la abre por primera vez.

## Diagnóstico (evidencia)

### Seguridad — producción, cluster `main`, verificado con SELECT

| # | Severidad | Hallazgo |
|---|---|---|
| S1 | **Crítico** | `app_wapi_sesion` tiene policy `wapi_sesion_access` con `USING true / WITH CHECK true`. Cualquier usuario autenticado de **cualquier tienda** lee y escribe las sesiones de todas. |
| S2 | **Crítico** | `anon` tiene `ALL` sobre las 12 tablas `app_wapi_*`. Hoy la política blanket de S1 lo convierte en escritura anónima real sobre `app_wapi_sesion`. |
| S3 | **Crítico** | `fn_wapi_inspect_vault_token()` es `SECURITY DEFINER`, con `EXECUTE` para `anon`/PUBLIC, y devuelve prefijo, sufijo y payload decodificado de la **service_role key**. Función de depuración viva en producción. |
| S4 | **Alto** | `app_wapi_licencia` tiene `SELECT USING true`: cualquier autenticado lista las licencias de todas las tiendas. |
| S5 | **Alto** | `wapi-send-products` despliega con `verify_jwt = false` y `isServiceRoleCall` valida el JWT **decodificando el payload sin verificar la firma** (`_shared/auth.ts:102-119`). Un JWT con `alg:none` y `role:service_role` se salta `assertStoreAccess` → difusión desde el WhatsApp de cualquier tienda y lectura del catálogo ajeno con `dry_run`. |
| S6 | **Alto** | `wapi-send-text` no valida que la sesión pertenezca a la tienda del usuario: manda texto a un número arbitrario desde el WhatsApp de otra tienda. |
| S7 | **Medio** | `fn_wapi_dispatch_diario()` y `fn_wapi_force_dispatch()` con `EXECUTE` para `anon`; el primero sin ninguna comprobación de acceso. |
| S8 | **Medio** | Webhook forjable si `WAPI_WEBHOOK_SECRET` falta o `WAPI_WEBHOOK_ALLOW_UNSIGNED=true`: un POST marca mensajes como `enviado`, tapando fallos reales. |
| S9 | **Medio** | `fn_wapi_dispatch_debug` lee `net._http_response` global, no por tienda: expone respuestas HTTP de otras. |

### Robustez de datos y RPC

| # | Hallazgo |
|---|---|
| R1 | `app_wapi_programacion` **sin UNIQUE por tienda**: la app toma la última por `created_at` y `fn_wapi_force_dispatch`/`dispatch_debug` hacen `ORDER BY created_at DESC LIMIT 1` → se despacha una y se muestra otra. |
| R2 | `app_wapi_envio_log` sin UNIQUE `(id_programacion,id_producto,chat_id)` — es *la* guarda anti-doble-envío y no existe. Tampoco índice en `mensaje_id`, que el webhook filtra en cada ack. |
| R3 | `fn_wapi_force_dispatch` no mira `activa`, no mueve `next_run_at` y no toma lock: se puede solapar con el cron (job 6, cada minuto) y con otra pulsación → doble difusión real. |
| R4 | `fn_wapi_dispatch_diario` postea en bucle y actualiza `last_run_at` en la misma transacción: una excepción después del primer POST hace ROLLBACK de `last_run_at` pero los POST de `pg_net` ya salieron → al minuto siguiente re-difunde. |
| R5 | `saveProgramacion` en el cliente hace `UPDATE/INSERT` y después `delete`+`insert` de productos y destinos en llamadas sueltas: si falla a mitad, la programación queda con la lista de productos vacía. |
| R6 | `fn_wapi_get_dashboard` es `SECURITY DEFINER` sin `SET search_path`. |
| R7 | `app_wapi_licencia`/`_plan` sin trigger de `updated_at`: la columna miente. |

### Cliente (Flutter)

| # | Hallazgo |
|---|---|
| C1 | `getLicenciaActual`/`getPlanVigente` atrapan **todo** y devuelven `null`. Un timeout de red al abrir = "sin licencia" → un cliente que paga ve la **pantalla de venta**. |
| C2 | `_reloadData` usa `Future.wait` de 4 llamadas: si `getEtiquetasDestinatarios` falla, cae sesiones + programación + historial y la pantalla queda en `_ErrorState` con el texto crudo de la excepción. |
| C3 | `RefreshIndicator` y `_onConfigureSchedule` llaman a `_reloadData` sin `catch`: si falla, el spinner se apaga, la lista queda vieja y no hay aviso. |
| C4 | `_reconectar` incluye `await _reloadData()` en el mismo `try`: un fallo de lectura se reporta como "falló la reconexión" aunque el bot sí volvió. |
| C5 | `setProgramacionActiva` sin manejo de error: si la escritura falla, el `Switch` vuelve solo y el usuario cree que apagó la difusión. |
| C6 | `wapi_agotado_config_screen`: `divisions` puede ser `0` → assert de `Slider` y pantalla en blanco; `_cooldown` guardado fuera de rango revienta el otro slider. |
| C7 | `_DispatchDebugDialog`: `setState` sin `mounted` tras `Future.delayed(4s)`; casts `as Map` sobre el JSON del RPC dentro de `build`. |
| C8 | `wapi_schedule_config_screen`: `sesiones.first` y `firstWhere(orElse: () => .first)` → `StateError` si la lista llega vacía. |
| C9 | `wapi_product_selector_screen`: `_pageSize = 20` pero pide `limit: 999`; `_hasMore` casi siempre falso → el selector corta en la primera página sin decirlo. |
| C10 | Sin confirmación con conteo, sin previsualización del mensaje y sin poder pausar/cancelar una tanda en curso. |

## Diseño (Stitch)

Proyecto **`projects/4118719205687446505`** — "Inventtia · Notificación a Clientes"
Sistema de diseño **`assets/3909949151734930491`** — "Inventtia Gestión · Operaciones"
(tokens del admin: `#194B8C`, canvas `#F8F9FA`, tarjetas radio 12, borde `#E5E7EB`,
Inter, densidad de herramienta de trabajo).

| Vista | Screen id |
|---|---|
| Centro de control (móvil) | `7a390a1d3ae84195894d318d82335056` |
| Nueva difusión · paso 2 | `414005506064406a8fc01ac254f790b0` |
| Historial de envíos | `1842decb0ca6418c986d75348213b669` |
| Difusión diaria programada | `4bc90e7bcaad49ecadb2c1c3fc09a218` |
| Avisos de agotado | `9b85ce2e7ad64f95b345a12d8fd69634` |
| Tutorial guiado (coach mark) | `20fce3fdb6c34ccf9e17b0cba9198424` |
| Salud del bot (escritorio) | `280ca48937584a628f6b008ad40f07e3` |
| Destinos | `a5cd5fd50dd1455abb552c442bc0ebdb` |
| Detalle de la tanda | `9dbc3442e4eb4a55aa99d510c596e7a1` |
| Activar licencia | `d77f8a232b6b4b1f9befd3cae6d03189` |
| Estados vacíos y errores recuperables | `1aefbe182c034f7f90dec3b10ed4c775` |

## Fases

### Fase 1 — Que no se caiga (cliente) ✅ esta sesión
Carga tolerante por sección (`lib/utils/wapi_carga.dart`): cada consulta corre
aislada, la que falla deja un hueco con su propio "Reintentar" y **no borra** los
datos buenos que ya había. Lectura de licencia que distingue "sin licencia" de
"no se pudo leer" (`WapiLicenciaLectura`). Sinergia con C1–C4, C6, C7.

Aceptación: con Supabase inaccesible, la pantalla muestra el estado de error por
sección y conserva bot/programación si ya se habían cargado; nunca cae en la
oferta de compra por un timeout.

### Fase 2 — Seguridad del backend ✅ esta sesión (SQL escrito, pendiente de aplicar)
`supabase/migrations/20261208_wapi_seguridad_hardening.sql`: revoca `anon` de las
12 tablas, sustituye la policy blanket de `app_wapi_sesion`, cierra el `SELECT`
de `app_wapi_licencia`, deja `fn_wapi_inspect_vault_token` fuera del alcance de
usuarios, revoca `EXECUTE` de `anon` en las RPC de operador, añade
`SET search_path` y los índices que faltan.

Pendiente y **fuera** del SQL (requiere desplegar Edge Functions): `verify_jwt =
true` en `wapi-send-products`, quitar la rama de payload sin firma de
`isServiceRoleCall`, `assertStoreAccess` en `wapi-send-text`, rechazar webhook sin
secreto, lock de tanda (`fn_wapi_begin_batch` / `end_batch`).

Aceptación: con la anon key, `select * from app_wapi_sesion` devuelve 0 filas;
`rpc('fn_wapi_inspect_vault_token')` da `permission denied`.

### Fase 3 — Control del envío ✅ parcial esta sesión
Hecho: confirmación con conteo real antes de disparar (`_confirmarEnvio`), con
aviso explícito de riesgo de bloqueo y del bot que se va a usar. Guardas de
`mounted` en el refresco y en el toggle de programación.
Pendiente: pausar/cancelar tanda (necesita `fn_wapi_begin_batch` + cancelación
cooperativa en `wapi-send-products`), límite configurable de mensajes, auditoría
de quién activa/desactiva.

### Fase 4 — Tutorial guiado ✅ esta sesión
Reutiliza el motor existente `lib/widgets/tutorial_guiado.dart` (coach marks sobre
`GlobalKey`). Pasos en `lib/widgets/wapi_tutorial_pasos.dart`, persistencia
"ya visto" por usuario+tienda en `lib/services/wapi_tutorial_store.dart`, botón
`Icons.school_outlined` en el AppBar y auto-apertura la primera vez que la
licencia está activa y los datos cargaron.

Aceptación: primera apertura tras activar el módulo muestra el recorrido; al
terminarlo o saltarlo no vuelve a salir; el icono lo reabre; `test/` verifica que
cada `clave:` de un paso está anclada a un widget real.

### Fase 5 — Rediseño visual según Stitch ⏳ parcial
Hecho: `lib/widgets/wapi_ui.dart` (una sola fuente de verdad para radio, borde,
sombra, chips, KPIs, barra de progreso, cabecera de sección, estado vacío y tira
de fallo, con el acento **como hijo** y no como borde no uniforme) y
`lib/widgets/wapi_centro_control.dart` (hero del bot + rejilla de 4 KPIs del día
calculados desde las tandas en memoria, sin consultas nuevas). Cableado arriba de
la pantalla, por encima de la licencia y del banner.

Pendiente: detalle de la tanda, historial, nueva difusión (stepper con preview de
burbuja de WhatsApp) y salud del bot. Los 11 diseños existen y comparten tokens;
queda trabajo de widgets, no de decisión visual.

### Fase 6 — Cierre de los huecos ✅ esta sesión (queda backend)
Hecho: C9 (paginación real del selector: una sola `kWapiProductSelectorPageSize`,
`offset` por filas del servidor, dedupe por id y botón "Cargar más" honesto — el
RPC `get_productos_marketplace` no devuelve `total`, así que la señal es "página
completa"), C6 (sliders que ya no pueden quedar fuera de rango), C8 (`first` sin
`orElse`), C7 (`mounted` tras el `Future.delayed` y casts seguros en el diálogo
de diagnóstico) y el `delete` del bot con el alcance real del daño.

Pendiente y fuera del SQL: S5/S6 (verify_jwt y `assertStoreAccess` en las Edge
Functions), S8 (webhook sin firma), límite configurable de mensajes, auditoría de
quién activa/desactiva, y `ORDER BY p.denominacion, p.id` en el RPC de productos
(sin eso, el OFFSET puede **saltarse** filas entre páginas; el dedupe evita
duplicados visibles, no el salto).
