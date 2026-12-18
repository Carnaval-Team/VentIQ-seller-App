# Red 2G — consumo mínimo y estabilidad online (ventiq_app)

## Objetivo

Al terminar este plan, `ventiq_app` (Inventtia Caja) funciona **establemente online** en un
enlace de 2G real (GPRS/EDGE, RTT 300-800 ms, 2-5 % de pérdida): cada flujo crítico del turno
—arranque, login, abrir categoría, abrir producto, buscar, registrar venta, cerrar turno— tiene
un **presupuesto de bytes y de tiempo** medido con un proxy que simula 2G, y ninguna pantalla se
queda colgada, se cae a modo offline ni duplica una operación por culpa de la red. La app
consumirá lo mínimo imprescindible y lo que consuma estará acotado y verificado.

**Non-goals:** no se rediseña el modo offline ni la cola de sincronización existente
(`AutoSyncService`, `OfflineDatabaseService`); no se elimina la función de fotos de producto (pasa
a ser opt-in, con aviso); no se toca el esquema de datos de ventas/inventario; no se aplica nada en
producción por MCP — el SQL se entrega como archivo, se prueba en **newa** y se promueve con el
pase `newa → main`.

## Progreso

| Fase | Estado |
|---|---|
| 0. Medir: proxy 2G + telemetría + línea base | done |
| 1. Deadlines y clasificación de red | done |
| 2a. Fusión de peticiones: caché de la config de tienda | done |
| 2b. Fusión de peticiones: caché del turno abierto | done |
| 2c. Bundle de Home + catálogo paginado (SQL, aplicado en newa) | done |
| 2d. Cliente del bundle, paginación en la UI y "cargar más" | done |
| 3a. Imágenes apagadas sin permiso, aviso único de ahorro | done |
| 3b. Miniaturas servidas por Storage | done |
| 3c. Caché de fotos en disco | not started (opcional; ver 3b) |
| 4a. Venta y cobro: plazo, clasificación y mensaje sin doble cobro | done |
| 4b. Ritmo del sync por clase de red y prioridad al cobro | done |
| 4c. Banner de progreso global | descartada (decisión del usuario: el overlay del checkout basta) |
| 5. Puertas de calidad: suite 2G, presupuestos y doc canónica | done |

Current phase: — (plan completo) · Siguiente: captura en dispositivo y pase `newa → main` del SQL

> Agente que ejecuta: actualiza esta tabla al final de tu corrida y anota aquí abajo, en una
> línea cada una, cualquier desviación respecto al plan.

### Estado al 2026-12-17

Instrumental construido y verificado. Falta únicamente la captura de la línea base, que
necesita un emulador/dispositivo y a una persona ejecutando los flujos
(`linea-base.md`).

Construido:

| Pieza | Archivo |
|---|---|
| Proxy de túnel con perfiles | `ventiq_app/tool/red_2g/latency_proxy.dart` (+ `profiles.dart`) |
| Clasificador de red | `ventiq_app/lib/config/net_policy.dart` |
| Telemetría por petición | `ventiq_app/lib/services/net_telemetry.dart` |
| Cliente HTTP medido (se inyecta en Supabase) | `ventiq_app/lib/services/net_http_client.dart` |
| Cliente por plataforma (`dart:io` / web) | `ventiq_app/lib/services/net_platform_client*.dart` |
| Pantalla de diagnóstico (solo debug) | `ventiq_app/lib/screens/debug/net_metrics_screen.dart` |
| Enganche | `auth_service.dart` (httpClient) y `settings_screen.dart` (entrada de menú) |
| Tests | `ventiq_app/test/net_telemetry_test.dart` (15 casos) |

Desviaciones respecto al plan (una por línea):

- `profiles.yaml` → `profiles.dart`: dentro de `tool/` no hay `package:yaml` resuelto y no
  merece la pena añadir dependencia para un mapa de 3 perfiles.
- El proxy incorpora `--selftest` (no estaba en el plan): levanta un eco local, se conecta
  a través de sí mismo y comprueba túnel, bytes, estrangulamiento y log sin necesitar red
  ni emulador. Es la verificación de esta fase que un agente puede correr solo.
- `dart.bat` y `flutter.bat` se cuelgan en este shell de DSH y `dart analyze` no puede
  arrancar su servidor de análisis dentro del sandbox: se usa
  `C:\Users\cesar\Documents\develop\flutter\bin\cache\dart-sdk\bin\dart.exe` para el
  proxy y las herramientas MCP de Dart (`analyze_files`, `run_tests`) para el análisis y
  los tests. Ojo: `run_tests` recibe **rutas relativas**, no URIs `file:///`.
- El volcado de telemetría en web no puede escribir archivos: `net_export_web.dart`
  dispara una descarga del navegador. El primer intento devolvía `null` sin motivo (un
  "no se pudo" mudo, justo lo que prohíben las reglas del repo); ahora devuelve
  `ResultadoVolcado` con el destino o la excepción real.
- En web el proxy de 2G **no aplica** (el navegador decide el proxy): allí se mide con
  la telemetría y se estrangula con DevTools → Network → Throttling.

### Estado de la fase 1 al 2026-12-17

Hecho y verificado con tests (33 casos entre los nuevos y los de la fase 0, más 39 de
regresión en `session_refresh_service`, `sync_unificado` y `offline_sale_sync_contract`):

| Pieza | Dónde |
|---|---|
| `NetTimeoutException` (implementa `TimeoutException` a propósito) | `lib/services/net_timeout.dart` |
| Deadlines TTFB y total por clase de red | `lib/config/net_policy.dart` (`DeadlinesRed`) + `net_http_client.dart` |
| Histéresis de conectividad, pura y testeable | `lib/config/link_state.dart` (`EvaluadorEnlace`) |
| Sonda con corte de 15 s en 2G (8 s en wifi, tope 30 s) y sondeo cada 90 s | `net_policy.dart` + `connectivity_service.dart` |
| Refresco de token con margen de 10 min en 2G (y reintento a 5 min) | `session_refresh_service.dart` |
| Websocket de notificaciones → sondeo de 5 min en 2G | `notification_service.dart` |
| Hora del servidor: no se repite si el desfase es de hace < 10 min | `server_time_service.dart` |

Desviaciones:

- El plazo total en 2G se dejó en **90 s**, no en 60: una categoría grande en producción
  (825 productos) puede tardar minutos a 5 KB/s y cortarla antes solo rompe lo que hoy
  funciona. La fase 2 ataca el tamaño; el deadline no sustituye a la paginación.
- No se tocó el intervalo de 60 s del chequeo de token: con margen de 10 min y reintento
  de 5 min ya no genera tráfico útil que recortar.
- **Pendiente de comprobar en dispositivo** (no lo puede hacer un agente): con el proxy en
  `gprs` y pérdida al 20 %, un ciclo de login + abrir categoría no debe mostrar el diálogo
  de modo offline ni dejar una excepción sin capturar.

### Estado de la fase 2a al 2026-12-17

Hecho y verificado (8 tests nuevos de la caché + 57 de regresión en los tests del Home):

| Pieza | Dónde |
|---|---|
| `SingleFlightCache`: fusión de peticiones en vuelo + TTL + `invalidar` + métricas | `lib/services/single_flight_cache.dart` |
| La fila de config se lee una vez cada 5 min, no 36 veces por sesión | `store_config_service.dart` |
| Se quitó la sonda de red previa a **cada** lectura de config | `store_config_service.dart` |
| Cualquier escritura de config (`_refreshStoreConfigCache`) invalida la entrada | `store_config_service.dart` |

Por qué esto y no el bundle primero: la captura dice que **68 de 291 peticiones** son dos
tablas de configuración, no el catálogo. Cada lectura de config costaba además una sonda a
`/auth/v1/health`, así que eran **dos viajes por lectura**. Quitando la sonda y fusionando
las lecturas, esas ~72 peticiones deberían quedar en ~2 por sesión.

Queda para la 2b:

### Estado de la fase 2b al 2026-12-17

| Pieza | Dónde |
|---|---|
| La fila remota del turno abierto se cachea 15 s (solo la fila) | `turno_service.dart` (`_turnoAbiertoRemoto`) |
| Abrir, cerrar o marcar cierre solicitado invalida esa caché | `invalidarCacheTurnoAbierto()` |
| `invalidarPrefijo` en la caché | `single_flight_cache.dart` |

Se cachea **la consulta**, no `getTurnoAbierto()`: dentro del método viven las comprobaciones de
cierre en cola (`findClosedPendingMatching`, marcador local), y cachearlas podría enseñar como
abierto un turno recién cerrado. Verificado con los 34 tests de regresión de apertura, cierre,
egresos y sync: todos verdes.

### Estado de la fase 2c al 2026-12-17

`ventiq_app/sql_updates/red_2g/01_home_bundle.sql` (+ rollback) **aplicado en newa** y medido:

| Medición (newa, tienda 4 / TPV 3, 10 productos) | Hoy | Bundle v1 |
|---|---|---|
| Llamadas | 3 (catálogo + categorías + subcategorías) | **1** |
| Bytes | 12 705 | **7 479** (−41 %) |
| Bytes por fila de producto | 1 060 | **~537** (−49 %) |
| Con `p_limit = 5` | — | 4 972 |

Paginación verificada de punta a punta: página 1 → 5 filas, `hay_mas = true`, `siguiente_id = 9`;
página 2 con `p_after_id = 9` → 5 filas más, sin solape, `siguiente_id = 14`.

Contrato en `test/red_2g_sql_contract_test.dart` (6 casos: aditiva, keyset sin `offset`, proyección
sin `descripcion`, límite acotado, rollback con la misma firma). El test inspecciona el SQL **sin
comentarios**, porque las explicaciones mencionan a propósito las palabras que se prohíben.

Desviaciones:

- El SQL vive en `ventiq_app/sql_updates/red_2g/`, no en el `sql_updates/` de la raíz: así el
  contract test lo lee con el directorio de trabajo de la app, igual que el resto de sus tests.
- La verificación se hizo con la tienda 4 y no con la 42: el `get_productos_by_categoria_tpv_search_meta_v4`
  de la tienda 42 devuelve 0 filas en newa (sus 134 productos no aparecen por el filtro de
  categorías/vendibilidad de esa tienda), así que no servía para medir.

Queda para la 2d (cliente):

- `home_catalog_service.dart`: intentar `get_home_bundle_tpv_v1` primero y caer a las RPC
  actuales si `esRpcNoDisponible` (el SQL ya está en newa, pero el cliente de producción tiene
  que seguir funcionando sin él).
- `models/home_catalogo.dart`: leer las claves nuevas (`precio_cup`, `categoria`,
  `subcategoria`, `es_elaborado`…) y los campos `hay_mas` / `siguiente_id`.
- `home_shell_screen.dart` / `categories_screen.dart`: «cargar más» sobre `siguiente_id`, y que
  la búsqueda global use el mismo endpoint con `p_limit` en vez de pedir el catálogo entero.
- `test/home_bundle_test.dart`: parseo del bundle, `hay_mas`/`siguiente_id`, y el fallback cuando
  la RPC no existe.

### Estado de la fase 2d al 2026-12-18 — fase 2 completa

| Pieza | Dónde |
|---|---|
| `PaginaProductos` (`hayMas`, `siguienteId`) y `productos(afterId:)` en el gateway | `home_catalog_service.dart` |
| El servicio intenta el bundle y cae a las RPC antiguas si `esRpcNoDisponible` | `home_catalog_service.dart` |
| `parsearBundle` puro, testeable sin red | `home_catalog_service.dart` |
| Estado `hayMasProductos` / `cargandoMas` y `cargarMasProductos()` | `home_controller.dart` |
| Botón «Cargar más» con spinner en el nivel de productos | `categoria_drawer.dart` |
| Tests: 6 de parseo + contrato SQL ajustado | `test/home/home_bundle_test.dart`, `test/red_2g_sql_contract_test.dart` |

Verificación: **77 tests** en el bloque nuevo + **109** en la suite del Home (offline, catálogo,
widgets, shell, smoke, precios), todos verdes.

Decisiones que conviene no deshacer:

- El bundle acepta `p_ids_categorias bigint[]` además de `p_id_categoria`: el grupo colapsado
  del Home suele tener 1-2 categorías reales y sin el array volvería a ser una RPC por categoría.
  Probado en newa con `array[2,4]`: 2 filas, `hay_mas`, keyset a la segunda página.
- La proyección emite **las claves que `HomeProducto.fromJson` ya lee**
  (`stock_disponible`, `categoria_nombre`, `subcategoria_nombre`, `precio_lista_cup`, `metadata`
  con tres claves). Así el modelo no tiene dos caminos de parseo.
- «Cargar más» **no se ofrece cuando el nivel está filtrado por subcategoría**: el filtro se hace
  en el cliente sobre la página, y paginar ahí escondería productos. Se deja como estaba.
- El bundle vive en **newa**. Contra producción (sin la RPC) el cliente cae al camino anterior y
  se comporta exactamente como hoy, así que desplegar el cliente antes que el SQL es seguro.

Medición de newa tras el cambio de firma (tienda 4 / TPV 3, 10 productos): hoy 3 llamadas y
12 705 B; bundle 1 llamada y **7 989 B** (−37 %), con página de 2 productos = 3 454 B.

### Estado de la fase 3a al 2026-12-18

| Pieza | Dónde |
|---|---|
| Puerta única de las fotos (síncrona, para el `build`) | `lib/services/data_saver_service.dart` |
| Miniatura que no descarga sin permiso y se pide tocándola | `lib/widgets/common/product_thumb.dart` |
| Aviso único al abrir el Home (una vez, queda en Ajustes) | `home_shell_screen.dart` |
| El interruptor de Ajustes mantiene la puerta al día | `settings_screen.dart` |
| Claves del aviso en preferencias | `user_preferences_service.dart` |
| Tests: 5 de política + 5 del widget | `test/data_saver_test.dart`, `test/product_thumb_test.dart` |

Reglas (y por qué):

- **Ahorro activo ⇒ cero descargas.** No es "una imagen por defecto que hay que desactivar":
  es un marcador tocable que baja **solo esa** foto. El vendedor decide.
- **2G o sin red ⇒ tampoco**, aunque el interruptor esté apagado: la clase de red se mide,
  no se supone.
- Se fue el `assets/no_image.png` de la lista de productos: además de feo, mentía (parecía
  que el producto no tenía foto).

Verificación: **90 tests** (10 nuevos + 80 de regresión en Home, órdenes y compilación).

Lo que **no** se hizo y por qué:

- **Miniaturas servidas** (fase 3b): dependen del add-on de transformaciones de imágenes de
  Storage. No se puede comprobar si está activo desde aquí (el shell no tiene salida a
  internet), y sin él no hay nada que servir. Mientras tanto, con el ahorro activo no se baja
  ninguna foto, que es el 100 % del problema en 2G.
- **Caché de fotos en disco**: no se añadió `cached_network_image` (dependencia nueva) ni se
  improvisó un caché propio. Con el ahorro activo no hay nada que cachear; con red buena,
  Flutter ya reutiliza en memoria durante la sesión. Queda como mejora de la 3b.

Pendiente de comprobar en dispositivo (no lo puede hacer un agente): con el proxy en `gprs` y
el ahorro activo, abrir una categoría de 30 productos **no** debe generar ninguna conexión al
host de Storage en el JSONL del proxy.

Corrección posterior (2026-12-18, vista en web): el aviso **salía y se cerraba solo** porque se
lanzaba con `unawaited` en paralelo con el tutorial del primer arranque; el tutorial se montaba
encima y arrastraba el diálogo. Ahora va **al final y en serie** (después del tutorial y del
changelog), con una guarda extra (`ModalRoute.isCurrent`) y un test de contrato que impide
volver a paralelizarlo. Si el tutorial arranca, el aviso se pospone al siguiente Home: la marca
de «visto» solo se escribe cuando el diálogo se llega a mostrar.

### Estado de la fase 3b al 2026-12-18

| Pieza | Dónde |
|---|---|
| URL de miniatura, función pura y sin dependencias | `lib/utils/imagen_thumb.dart` |
| La miniatura la usa; reintenta una vez con la original si falla | `lib/widgets/common/product_thumb.dart` |
| La foto grande de la ficha va a 600 px | `product_details_screen.dart` (`_urlHero`) |
| Tests: 8 de URL + 1 de no-bucle | `test/imagen_thumb_test.dart`, `test/product_thumb_test.dart` |

Decisiones:

- **La URL se construye en el cliente**, no en SQL: el `imagen` guardado puede apuntar a Storage
  (`.../object/public/images_back/x.png`) o a un CDN externo (`img2.elyerromenu.com`). Una
  función pura distingue ambos casos y no hay migración que desplegar.
- Solo se transforma `.supabase.co` **y** extensión de imagen. El mismo bucket sirve APKs
  (`update_service`); reescribir esa URL la rompería (me lo pilló un test).
- **Degradación limpia**: si el add-on de transformaciones no está activo, la imagen falla, se
  reintenta **una vez** con la URL original y se deja un `debugPrint` explícito. Así la 3b se
  puede desplegar contra un entorno sin el add-on sin romper las fotos.
- La calidad baja a 60 y el lado se acota a 800 px como máximo: pedir 5 000 px no devuelve una
  imagen mejor, devuelve una factura de egress mayor.

Pendiente (3c): **caché de fotos en disco**. No se añadió `cached_network_image`. Motivo medido:
con el ahorro activo no hay descargas que cachear, y con red buena la miniatura ya pesa decenas
de KB y Flutter la reutiliza en memoria durante la sesión. La caché en disco solo ahorra la
primera vista de la sesión siguiente; no compensa una dependencia nueva todavía.

Cómo saber si el add-on está activo en un entorno: abrir una lista con fotos. Si se ven, está.
Si en la consola aparece «Miniatura transformada falló; se reintenta con la URL original», no
está y la app sigue funcionando con la foto completa.

### Estado de la fase 4a al 2026-12-18

| Pieza | Dónde |
|---|---|
| Plazo + clasificación de escrituras (`ok`/`vencida`/`errorRed`/`errorNegocio`) | `lib/utils/operation_deadline.dart` |
| Plazo de escritura por clase de red (30 s normal, 60 s en 2G) | `NetPolicy.deadlineEscritura` |
| El alta y el cobro v1 van con plazo y mensaje «pudo quedar registrada» | `venta_v1_cliente.dart` |
| Tests: 13 (9 del helper + 5 de contrato) | `test/operation_deadline_test.dart`, `test/red_2g_escrituras_contract_test.dart` |

Lo que cambia en la práctica: antes, una venta con la red muda esperaba hasta el corte del
cliente HTTP (90 s en 2G) y el cajero se quedaba mirando una pantalla quieta. Ahora corta a los
60 s y devuelve un mensaje explícito: **«pudo quedar registrada — reenvía la MISMA venta, no
cobres de nuevo»**. Y no se reintenta sola: reintentar a ciegas es exactamente cómo se duplica
un cobro.

Lo que **no** hizo falta tocar, y por qué (verificado en código, no supuesto):

- El **cierre de turno** ya genera su `client_uuid` antes de enviar y, ante un fallo de red,
  devuelve `TurnoErrorKind.network` **con esa misma clave** para que la cola la conserve
  (`turno_service.dart`, `cerrarTurnoDetailed`). `cierre_online_rpc_contract_test` ya afirma
  «un corte de red devuelve la misma clave». Añadir un segundo plazo sobre un camino de dinero
  que funciona no compensaba el riesgo; el cliente HTTP ya corta a los 90 s.
- La **cola de sincronización** ya pasa por `_enExclusiva` y conserva `client_uuid` en cada
  operación (`sync_unificado_test` lo cubre). El presupuesto por clase de red (4b) queda como
  mejora de eficiencia, no de integridad.

Pendiente:

- **4b**: presupuesto de tanda y backoff con jitter en `AutoSyncService` según la clase de red.
- **4c**: banner de progreso. No se añadió: el checkout ya bloquea con su propio overlay
  (`SyncBlockingOverlay`); un tercer overlay encima sería ruido. Decidir con el usuario.
- La prueba de verdad: **20 ventas seguidas en newa con `gprs` y 5 % de pérdida, 0 duplicados**
  en `app_dat_operacion_venta`. Eso es dispositivo + base, no un test unitario.

### Estado de la fase 5 al 2026-12-18 — plan cerrado

| Puerta | Archivo |
|---|---|
| Presupuesto de bytes del catálogo (fila ≤ 800 B, página ≤ 40 KB) | `test/red_2g_budget_test.dart` |
| Contrato de los invariantes de las fases 0-4 leyendo el código | `test/red_2g_contract_test.dart` |
| Contrato de las escrituras de dinero | `test/red_2g_escrituras_contract_test.dart` |
| Contrato del SQL del bundle | `test/red_2g_sql_contract_test.dart` |
| Guion de captura (proxy + `adb reverse` + resumen por host) | `tool/red_2g/run_journey.ps1` |
| Tabla de presupuestos con lo medido y lo pendiente | `docs/planes/red-2g/presupuestos.md` |
| Regla permanente | `AGENTS.md` → «Red 2G (ventiq_app)» |

Puerta completa: `flutter test --no-pub test/red_2g_contract_test.dart
test/red_2g_budget_test.dart test/red_2g_escrituras_contract_test.dart
test/red_2g_sql_contract_test.dart test/home/app_compile_test.dart` → **28 tests**.

Lo que este plan **no** puede cerrar solo, y queda anotado en `presupuestos.md`:

1. Captura de los 9 flujos en dispositivo con el proxy (`gprs` y `edge`).
2. 20 ventas seguidas contra newa con 5 % de pérdida: 0 duplicados.
3. Turno real de 8 h para el total de bytes.
4. Pase `newa → main` del SQL del bundle (`ventiq_app/sql_updates/red_2g/`), que es lo que
   lleva el ahorro del catálogo a producción.

Mejoras que quedaron fuera, con su motivo:

- **4b** (ritmo del sync por clase de red y prioridad al cobro): rendimiento percibido, no
  integridad. Sin medición en dispositivo sería una optimización a ciegas.
- **4c** (banner de progreso): el checkout ya bloquea con su propio overlay.
- **3c** (caché de fotos en disco): con el ahorro activo no hay nada que cachear.

### Estado de la fase 4b al 2026-12-18 — cierre del plan

| Pieza | Dónde |
|---|---|
| Contador de escrituras en vuelo (`conPrioridad`, libera en `finally`) | `lib/services/escrituras_en_vuelo.dart` |
| La venta y su cobro se marcan como escritura en vuelo | `venta_v1_cliente.dart` (`enviar` → `_enviarInterno` bajo `conPrioridad`) |
| El sync no arranca una pasada mientras hay una venta | `auto_sync_service.dart` (`_programarSiguienteSync`) |
| Intervalo por clase de red: 1 min normal, **5 min en 2G** | `auto_sync_service.dart` (`_intervaloSync`) |
| Jitter ±15 % para que las cajas no sincronicen en lockstep | `auto_sync_service.dart` (`_jitterFraccion`, temporizador reagendado) |
| Tests: 5 del contador + 1 de contrato | `test/escrituras_en_vuelo_test.dart`, `test/red_2g_contract_test.dart` |

Lo que **no** se hizo y por qué: **backoff entre pasadas fallidas**. El resultado de una pasada se
consume dentro de `_pasadaDeFondo` (un `catch` que emite `syncFailed` y un `result.errors` que solo
se imprime); propagarlo hasta el temporizador obliga a tocar cinco puntos de código de dinero para
ganar poco: el jitter ya rompe el lockstep entre dispositivos, que era la mitad del problema. Queda
como mejora si la captura muestra pasadas fallidas repetidas.

Verificación: **46 tests** (5 nuevos + contrato actualizado + `sync_unificado` +
`offline_sale_sync_contract` + `app_compile`). Nada cambió en *qué* se sube, en qué orden ni en el
bloqueo `_enExclusiva`: solo *cuándo* arranca una pasada de fondo.

## Decisiones y contexto

Estas decisiones ya están tomadas. No reabrirlas sin evidencia nueva.

- **D1 · El proxy de 2G es de túnel (CONNECT), sin MITM.** No descifra TLS, así que no hace falta
  instalar una CA en el móvil ni en el emulador. Contrapartida: mide bytes *en el cable* por
  conexión y host, no por petición. La medida *por petición* la da la telemetría dentro de la app.
  Rechazado interceptar TLS con mitmproxy: instalar certificados en Android (y explicárselo al
  usuario) cuesta más que el beneficio.
- **D2 · Un único cliente HTTP instrumentado.** `Supabase.initialize(httpClient: ...)` acepta un
  `http.Client` y lo usa para auth, PostgREST y storage (verificado en
  `supabase_flutter-2.16.0/lib/src/supabase.dart:88` y `supabase-2.14.0/lib/src/supabase_client.dart:131`).
  Ese es el único punto donde se pueden aplicar deadlines, contadores y clasificación de errores de
  red sin parchear cada `rpc()`.
- **D3 · Perfiles de red con nombre, no "2G" genérico.** `gprs` (pesimista, el que manda para
  aceptar), `edge` (el típico) y `medido` (un perfil que se rellena con una captura real de un
  móvil en Cuba). Los números de "2G Cuba" no se inventan: se miden una vez y se guardan.
- **D4 · El interruptor de ahorro de datos ya existe.** `UserPreferencesService.isLimitDataUsageEnabled()`
  ya alimenta `atenuarImagenes`, y `_Miniatura` en `lib/widgets/home/producto_tile.dart:187` ya
  **no descarga** la foto cuando el flag está activo. Se reutiliza ese flag; no se crea otro. Lo que
  falta es aplicarlo en el resto de pantallas, ponerlo por defecto donde toca y avisar al usuario.
- **D5 · SQL aditivo con fallback.** La RPC nueva se llama primero y, si `esRpcNoDisponible`
  (`lib/utils/rpc_disponible.dart`) dice que no existe, el cliente cae a la RPC actual. Así se
  puede desplegar el cliente antes que el SQL sin romper nada.
- **D6 · Paginación keyset por `id`, nunca `OFFSET`.** `OFFSET` en una tabla de 10 k filas y con
  conexiones lentas es la receta del timeout.
- **D7 · Medir antes de optimizar.** La fase 0 no cambia comportamiento: instala el instrumental y
  produce la línea base. Si la línea base contradice el diagnóstico de abajo, el plan se corrige y
  se avisa; no se sigue a ciegas.

Restricciones:

- `sdk: ^3.7.0`, herramientas en `C:\Users\cesar\Documents\develop\flutter` (Flutter 3.44).
- `supabase_flutter: 2.16.0`, `supabase: 2.14.0`, `postgrest: 2.8.0`, `http: 1.5.0`.
- Estado con `provider` (`ChangeNotifier`); no hay riverpod/bloc.
- Desarrollo en Windows + emulador/dispositivo Android. En PowerShell hay que redirigir
  `$env:APPDATA` antes de usar `flutter`/`dart` (ver comandos de verificación).
- Producción: `mcp__supabase` es **solo lectura**; cualquier DDL se entrega como archivo y se
  prueba en newa (`mcp__supabase-debug`).

### Lo que hay hoy (medido, 2026-12-17)

**Primera captura real** (perfil `gprs` del proxy, móvil Android, 6 minutos de una sesión de
vendedor; detalle en `linea-base.md`): **291 peticiones, 191,6 KB bajados, 7,3 KB subidos,
48 peticiones/minuto y 679 s de TTFB acumulado**. El TTFB es plano (~2,0-2,6 s) sirva la
respuesta 2 bytes o 11 KB: **el coste es el viaje, no el byte**. 68 de esas 291 peticiones
son dos tablas de configuración (`app_dat_configuracion_tienda` 36, `app_dat_caja_turno` 32)
y 20 llegan duplicadas a menos de 1 s de su gemela. gzip está activo en el 68 % de las
respuestas.

Estructura de datos, con consultas de solo lectura:

| Hecho | Dato | Fuente |
|---|---|---|
| Fila del catálogo que pide el Home | ~293-476 B de JSON por producto | `app_dat_producto`, tienda 196 / newa 42 |
| Categoría más grande en producción | 825 productos vendibles → **236 KB** de JSON en una sola llamada | tienda 196, categoría 1042 |
| Catálogo de la tienda más grande | 1 332 productos → **~640 KB** si se pide sin filtro de categoría | tienda 196 |
| La RPC del catálogo | `get_productos_by_categoria_tpv_search_meta_v4` **no tiene LIMIT ni OFFSET** | `sql_updates/listas_precio_tpv/05_catalogo_precio_tpv.sql:81` |
| Abrir un grupo del Home | fan-out de **1 RPC por categoría**, hasta 8 en paralelo | `home_catalog_service.dart:275` |
| Timeouts en la ruta caliente | **0**: ningún `rpc()` de `lib/services` tiene deadline (12 `.timeout(` en total, ninguno en RPC) | grep sobre `lib/services` |
| Sonda de conectividad | cada **30 s**, con corte de **8 s** | `connectivity_service.dart:32-33` |
| Websocket permanente | canal realtime de notificaciones | `notification_service.dart:203` |
| Fotos | URLs a PNG de Storage, sin miniatura ni caché en disco; 11 `Image.network` | `producto_tile.dart:187`, `orders_screen.dart:2680` |

Lectura de esos números: en 2G, **abrir una categoría grande no tarda "un poco más": no termina**
(236 KB a 5 KB/s son ~47 s de transferencia, más el TTFB y el handshake). El problema no es que la
app "pida texto": es que pide demasiado texto de una vez, en demasiadas conexiones, sin deadline y
con fotos encima.

### Leer antes de tocar

- `ventiq_app/lib/services/home_catalog_service.dart` (camino de lectura del Home)
- `ventiq_app/lib/services/connectivity_service.dart` (sonda y flip a offline)
- `ventiq_app/lib/services/supabase_retry_helper.dart` (qué se considera "error de red")
- `ventiq_app/lib/services/session_refresh_service.dart` (token en 2G)
- `ventiq_app/lib/services/auth_service.dart` (único `Supabase.initialize`)
- `ventiq_app/lib/widgets/home/producto_tile.dart` (`_Miniatura`, el flag de ahorro)
- `sql_updates/listas_precio_tpv/05_catalogo_precio_tpv.sql` (RPC del catálogo)
- `docs/PLAN_OPTIMIZACION_VENTA.md` (optimización de servidor ya hecha; no repetirla)
- `SPEC-offline-readiness.md` y `PLAN_OFFLINE_COMPLETO.md` (qué ya resuelve el offline)

## Regla de ejecución

Al empezar cada fase, verifica el plan contra el repo vivo y contra las desviaciones anotadas
arriba. No reabras decisiones cerradas sin evidencia nueva. Si una suposición se invalida, actualiza
este archivo y dilo; no cambies de dirección en silencio. Cada fase tiene que dejar el proyecto en
verde: `flutter analyze` sin errores nuevos y los tests de la app pasando.

Comandos base (siempre desde `ventiq_app`):

```powershell
$env:APPDATA = 'C:\Users\cesar\Documents\VentIQ-seller-App\.dsh\dart-tool'
cd C:\Users\cesar\Documents\VentIQ-seller-App\ventiq_app
flutter analyze
flutter test --no-pub test/home/app_compile_test.dart
```

---

## Fase 0 — Medir: proxy 2G, telemetría y línea base

**Goal:** existe un instrumental reproducible que dice, para cada petición, cuántos bytes viajan y
cuánto tarda bajo un perfil de 2G, y una línea base firmada con la que comparar todas las fases.

**Build:**

- `ventiq_app/tool/red_2g/latency_proxy.dart` (nuevo) — proxy HTTP `CONNECT` en `dart:io`
  (`HttpServer` + `response.detachSocket()`), **sin dependencias nuevas**. Por perfil aplica:
  latencia de ida y vuelta (con jitter), ancho de banda de subida/bajada por token bucket, y
  descarte aleatorio de paquetes/chunks. Log JSONL por conexión: `{ts, host, port, bytes_up,
  bytes_down, connect_ms, close_ms, closed_by}`.
- `ventiq_app/tool/red_2g/profiles.yaml` (nuevo) — `gprs`, `edge` y `medido` (este último vacío
  hasta que exista una captura real).
- `ventiq_app/lib/config/net_policy.dart` (nuevo) — enum `ClaseRed {wifi, movil4g, movil3g,
  movil2g, offline}`; clasificación por tipo de conexión de `connectivity_plus` **más** una ventana
  móvil de las últimas N mediciones (RTT y throughput); getters `ttfb`, `total`, `maxEnParalelo`,
  `imagenesPermitidas`, `tamanoPagina`, `sondaCada`.
- `ventiq_app/lib/services/net_telemetry.dart` (nuevo) — registro en memoria (buffer circular 500)
  de `{ts, metodo, ruta, status, ttfb_ms, total_ms, bytes_in, bytes_out, content_encoding,
  clase_red, intento, error}`; volcado a JSONL en el directorio de soporte de la app; `resumen()`
  agregado por ruta (p50/p95, bytes medios, tasa de error).
- `ventiq_app/lib/services/net_http_client.dart` (nuevo) — `class NetHttpClient extends
  http.BaseClient` envolviendo un `IOClient` cuyo `HttpClient` interno sale de una fábrica
  configurable (`connectionTimeout`, `findProxy`, `idleTimeout`). Cuenta bytes del stream, mide
  TTFB y total, y clasifica errores (`NetTimeout`, `NetDns`, `NetTls`, `NetReset`, `NetHttp5xx`).
  En esta fase **no** impone deadline todavía (eso es la fase 1); solo mide.
- `ventiq_app/lib/services/auth_service.dart` (modificar) — pasar
  `httpClient: NetHttpClient.instance` a `Supabase.initialize`, y honrar
  `--dart-define=NET_PROXY=http://host:port` poniendo `HttpClient.findProxy` (así el móvil usa el
  proxy sin tocar la configuración del sistema).
- `ventiq_app/lib/screens/debug/net_metrics_screen.dart` (nuevo, solo `kDebugMode`) — tabla en
  vivo del buffer y botón "Volcar JSONL".
- `ventiq_app/lib/main.dart` (modificar) — un acceso a esa pantalla desde Ajustes en debug.
- `ventiq_app/test/net_telemetry_test.dart` (nuevo) — conteo de bytes, TTFB, clasificación de
  errores y agregados, con un cliente falso (sin red).
- `docs/planes/red-2g/linea-base.md` (nuevo) — plantilla con los 9 flujos de §Presupuestos y una
  fila por flujo para rellenar con la medición real.

**Checklist:**
- [ ] El proxy arranca con `--profile gprs` y `--profile edge`, aplica latencia/ancho de banda y
      escribe el JSONL.
- [ ] La app en el emulador apunta al proxy solo con `--dart-define=NET_PROXY=...` y sigue
      funcionando sin el define (proxy off).
- [ ] Toda petición de auth, PostgREST y storage aparece en el buffer con bytes y tiempos.
- [ ] `resumen()` da p50/p95 por ruta.
- [ ] Línea base de los 9 flujos capturada en `linea-base.md`, con el perfil `gprs` y con `edge`.

**Exit criteria:**
- `flutter analyze` limpio.
- `flutter test --no-pub test/home/app_compile_test.dart test/net_telemetry_test.dart` pasa.
- `dart run tool/red_2g/latency_proxy.dart --profile gprs --port 8888` arranca y su JSONL tiene
  al menos una conexión con `bytes_down > 0`.
- `linea-base.md` tiene los 9 flujos con números, no con "pendiente".

**Nota de checkpoint:** la captura de la línea base necesita que alguien ejecute los flujos en el
emulador con el proxy. Es la única parte de esta fase que no puede hacer un agente solo; el resto
del plan depende de esos números.

---

## Fase 1 — Deadlines y clasificación de red

**Goal:** ninguna petición de la app puede quedarse colgada indefinidamente, y la app deja de
declararse "sin conexión" (y de saltar a modo offline) por un timeout demasiado corto en una red
que en realidad funciona.

**Build:**

- `ventiq_app/lib/services/net_http_client.dart` — deadline por petición desde `NetPolicy`
  (conexión, TTFB y total, escalados por clase de red; p. ej. `edge` 10/20/40 s, `gprs` 15/30/60 s),
  aplicado con `.timeout()` sobre el `send` y sobre el consumo del stream. Al vencer, cierra la
  conexión y lanza `NetTimeout` (una excepción propia, no `SocketException`).
- `ventiq_app/lib/services/supabase_retry_helper.dart` — `_isNetworkError` reconoce `NetTimeout`,
  `NetDns`, `NetTls`, `NetReset`; un `HttpsException`/handshake fallido cuenta como red, no como
  error de aplicación.
- `ventiq_app/lib/services/connectivity_service.dart` — tres cambios: (1) timeout de la sonda
  adaptativo (`max(8 s, 3 × último TTFB medido)`); (2) **histéresis**: dos fallos consecutivos
  antes de declarar "sin conexión"; (3) no declarar caída si hay una petición real en curso o si la
  última respuesta buena tiene menos de `2 × intervalo de sonda`. Intervalo 30 s → 90 s en clase
  `movil2g`/`offline`.
- `ventiq_app/lib/services/session_refresh_service.dart` — margen de refresco 2 min → 10 min en
  red lenta; el fallo por timeout **no** dispara reautenticación (solo un `invalid_grant`/401 real
  lo hace). Un refresco lento no debe expulsar al vendedor a media venta.
- `ventiq_app/lib/services/notification_service.dart` — el websocket de notificaciones solo se abre
  en `wifi`/`movil4g`/`movil3g`; en `movil2g` se sustituye por un sondeo cada 5 min (o se
  desactiva hasta que la clase de red suba). Evita la tormenta de reconexiones.
- `ventiq_app/lib/services/server_time_service.dart` — no lanzar el refresco de hora en cada
  oportunidad cuando la clase es `movil2g`; como mucho uno cada 10 min y solo si ya hay tráfico.
- Tests: `test/net_policy_test.dart` (deadlines por clase, histeresis, clasificación),
  `test/connectivity_hysteresis_test.dart` (un timeout aislado no cambia el estado; dos sí),
  `test/session_refresh_network_test.dart` (timeout ≠ logout).

**Checklist:**
- [ ] Un `rpc()` con el servidor mudo durante 5 min termina en `NetTimeout`, no en cuelgue.
- [ ] Con pérdida del 20 % y el servidor vivo, la app no entra en modo offline.
- [ ] El refresco de token con timeout no cierra sesión.
- [ ] En `movil2g` no hay websocket abierto.

**Exit criteria:**
- `flutter analyze` limpio.
- `flutter test --no-pub test/home/app_compile_test.dart test/net_policy_test.dart test/connectivity_hysteresis_test.dart test/session_refresh_network_test.dart test/sync_unificado_test.dart` pasa.
- Con el proxy en `gprs` y `--set loss=20`, un ciclo de login + abrir categoría no produce ningún
  "modo offline" ni excepción sin capturar.

---

## Fase 2 — Menos viajes y menos bytes: bundle de Home y catálogo paginado

**Goal:** abrir el Home y una categoría cuesta **una** petición y un payload acotado, y ninguna
pantalla vuelve a pedir la misma tabla de configuración que ya está en memoria. Con TTFB plano en
2G, cada petición de más son 2 segundos de más.

**Build:**

- `ventiq_app/lib/services/single_flight_cache.dart` (nuevo) — caché genérica con **petición en
  vuelo única** (dos widgets que piden lo mismo comparten el `Future`) + TTL configurable +
  `invalidar(clave)`. Es la respuesta a la línea base: `app_dat_configuracion_tienda` se pidió 36
  veces, `app_dat_caja_turno` 32, y 20 peticiones llegaron duplicadas a menos de 1 s de su gemela.
- Aplicarla en los cuatro puntos que producen ese tráfico: `store_config_service.dart`,
  `user_preferences_service.dart` (configuración), `moneda_venta_service.dart` y
  `turno_service.dart` (turno abierto). TTL por dato, no global: la config de tienda 5 min, el
  turno 30 s.
- `ventiq_app/lib/services/net_telemetry.dart` — contador de peticiones por clave en la ventana,
  para que el test pueda afirmar "esta tabla no se pidió dos veces".
- `sql_updates/red_2g/01_home_bundle.sql` (nuevo, **aditivo**, solo se prueba en newa) —
  `get_home_bundle_tpv_v1(p_tienda_id bigint, p_tpv_id bigint, p_id_categoria bigint default null,
  p_text_search text default null, p_solo_disponibles boolean default false, p_limit int default 50,
  p_after_id bigint default null)` que devuelve **un** `jsonb`:
  `{generado_en, categorias:[...], subcategorias:[...], productos:[...], hay_mas:bool,
  siguiente_id:bigint}`. Reutiliza el cuerpo de las RPC actuales; no reimplementa la resolución de
  precio ni de stock.
- `sql_updates/red_2g/01_home_bundle_rollback.sql` (nuevo) — `drop function` de lo anterior.
- `sql_updates/red_2g/02_catalogo_slim.sql` (nuevo) — proyección mínima para la tarjeta:
  sin `descripcion` (basta `denominacion` + `um`), sin `metadata` redundante, con
  `imagen_thumb`/`imagen_full` en vez de `imagen`, y `LIMIT` keyset obligatorio
  (`p_after_id`). Objetivo: ≤ 200 B por fila (hoy ~293-476).
- `ventiq_app/lib/services/home_catalog_service.dart` — intentar el bundle; si
  `esRpcNoDisponible`, caer a las RPC actuales (camino de hoy, sin cambios). Eliminar el
  `Future.wait` de 1 RPC por categoría (`:275`): pasa a una llamada.
- `ventiq_app/lib/models/home_catalogo.dart` — parsear el bundle y la paginación (`hay_mas`,
  `siguiente_id`); la UI muestra "cargar más" en vez de pedir 800 productos de golpe.
- `ventiq_app/lib/screens/categories_screen.dart` y `.../home_shell_screen.dart` — botón/scroll
  "cargar más" sobre `siguiente_id`; la búsqueda global usa el mismo endpoint con `p_limit` (hoy
  pide el catálogo entero).
- Tests: `test/red_2g_sql_contract_test.dart` (inspecciona el texto SQL: firma, `LIMIT`, ausencia
  de `descripcion` en la proyección slim, rollback coherente — mismo patrón que
  `precio_venta_sql_contract_test.dart`), `test/home_bundle_test.dart` (parseo del bundle, fallback
  cuando la RPC no existe, "cargar más").

**Checklist:**
- [ ] Abrir el Home hace 1 petición (no 1 + N).
- [ ] Abrir una categoría de 825 productos hace 1 petición y trae ≤ 50.
- [ ] "Cargar más" funciona y no repite filas.
- [ ] Sin el SQL aplicado, la app sigue funcionando por el camino actual.

**Exit criteria:**
- `flutter analyze` limpio.
- `flutter test --no-pub test/home/app_compile_test.dart test/home_bundle_test.dart test/red_2g_sql_contract_test.dart test/home/home_controller_test.dart test/home/offline_home_test.dart test/home/elaborated_availability_test.dart` pasa.
- En el proxy `gprs`: abrir la categoría grande baja de cientos de KB a ≤ 25 KB (medido en el
  JSONL + telemetría), y el tiempo p95 ≤ 6 s.
- El SQL se probó en **newa** con `select octet_length(get_home_bundle_tpv_v1(...)::text)` y el
  resultado quedó anotado en el plan. **No** se aplica en producción.

---

## Fase 3 — Imágenes: apagadas en red lenta, aviso de ahorro, miniaturas

**Goal:** la app no descarga una sola foto de producto sin que el usuario lo pida, y cuando la pide
baja una miniatura de decenas de KB en vez de un PNG de cientos.

**Build:**

- `ventiq_app/lib/services/data_saver_service.dart` (nuevo) — fuente única de verdad sobre el flag
  existente `isLimitDataUsageEnabled()`: `bool imagenesPermitidas(ClaseRed)` (siempre `false` en
  `movil2g` salvo override explícito del usuario), `bool avisoMostrado`,
  `Future<void> marcarAvisoMostrado()`.
- `ventiq_app/lib/widgets/common/product_thumb.dart` (nuevo) — sustituye los 11 `Image.network`
  (`orders_screen.dart:2680,2685,3007,3063`, `products_screen.dart:1218`,
  `product_details_screen.dart:2160`, `categories_screen.dart:1370`,
  `categories_web_screen.dart:1096`, `assign_supplier_screen.dart:438`,
  `order_product_summary.dart:32` y el de `producto_tile.dart`). Reglas: si no hay permiso →
  placeholder con acción "ver foto"; si hay permiso → miniatura con `cacheWidth` acotado y caché
  **en disco** (`cached_network_image` o `flutter_cache_manager`; añadir la dependencia).
- `ventiq_app/lib/widgets/data_saver_onboarding.dart` (nuevo) — aviso único al primer Home:
  "Tu conexión es lenta. ¿Ahorrar datos? (las fotos se descargan solo si las pides)". Se muestra
  una vez, se guarda la respuesta en el flag existente y queda accesible en Ajustes.
- `ventiq_app/lib/screens/settings_screen.dart` — sección "Datos y red": interruptor de ahorro,
  "descargar fotos ahora" (solo wifi/4G) y botón "borrar caché de fotos".
- `sql_updates/red_2g/03_imagenes_thumb.sql` (nuevo, opcional y aditivo) — RPC que devuelve
  `imagen_thumb` construida con las transformaciones de Storage
  (`/render/image/public/...?width=96&quality=60`) cuando estén disponibles, y `imagen_full`.
  Si el add-on de transformaciones no está activo, el cliente usa `imagen_full` y la fase sigue
  cumpliendo su objetivo (no descargar nada sin pedirlo).
- Tests: `test/data_saver_test.dart` (matriz clase de red × flag × pedido explícito),
  `test/product_thumb_test.dart` (sin permiso no construye `Image`; con permiso usa la URL de
  miniatura; placeholder en error).

**Checklist:**
- [ ] En `movil2g` ninguna pantalla pide una imagen al abrirse.
- [ ] El aviso aparece una sola vez y su respuesta cambia el comportamiento.
- [ ] La foto pedida baja ≤ 20 KB y se reutiliza entre sesiones (caché en disco).
- [ ] El interruptor de Ajustes sigue funcionando como antes (compatibilidad con el flag viejo).

**Exit criteria:**
- `flutter analyze` limpio.
- `flutter test --no-pub test/home/app_compile_test.dart test/data_saver_test.dart test/product_thumb_test.dart test/home/home_widgets_test.dart test/order_product_summary_test.dart` pasa.
- En el proxy `gprs`: abrir una categoría con 30 productos con foto no genera **ninguna**
  conexión al host de storage en el JSONL.

---

## Fase 4 — Escrituras: venta, cierre y sync sin timeout ni duplicados

**Goal:** registrar una venta o cerrar un turno en 2G termina en un resultado **conocido** (éxito,
fallo, o "en cola") en un tiempo acotado, y un reintento nunca crea una segunda venta.

**Build:**

- `ventiq_app/lib/utils/operation_deadline.dart` (nuevo) — helper `conProgreso<T>(...)` que
  ejecuta una escritura con deadline por clase de red, emite progreso ("enviando… 8 s") y al vencer
  devuelve un estado tipado, no una excepción suelta.
- `ventiq_app/lib/services/venta_v1_cliente.dart` y `order_service.dart` — la venta viaja con su
  UUID de idempotencia ya generado **antes** del envío; ante `NetTimeout` **no** se reintenta a
  ciegas: primero se consulta por id (lectura idempotente) y solo si no existe se reenvía.
- `ventiq_app/lib/services/turno_service.dart` — mismo patrón para apertura, egreso y cierre;
  el cierre no se marca como hecho hasta que el servidor lo confirma o la cola lo acepta.
- `ventiq_app/lib/services/auto_sync_service.dart` — presupuesto por tanda (nº de operaciones y
  bytes) adaptado a la clase de red, backoff con jitter y reanudación al subir de clase; se mantiene
  el `_enExclusiva` actual (no introducir un `_isSyncing` asignable).
- `ventiq_app/lib/widgets/net_operation_banner.dart` (nuevo) — banner global con estado, tiempo
  transcurrido y acción ("seguirá en segundo plano" / "reintentar").
- Tests: `test/venta_timeout_no_duplica_test.dart` (cliente falso que tarda más que el deadline →
  una sola orden persistida), `test/cierre_timeout_test.dart`, y mantener
  `test/sync_unificado_test.dart` verde.

**Checklist:**
- [ ] Una venta con el servidor lento (> deadline) no queda "a medias": o confirmada o en cola.
- [ ] Reintentar tras timeout no duplica.
- [ ] El cierre de turno no se pierde ni se duplica.
- [ ] El banner aparece en < 1 s desde que se pulsa cobrar.

**Exit criteria:**
- `flutter analyze` limpio.
- `flutter test --no-pub test/home/app_compile_test.dart test/venta_timeout_no_duplica_test.dart test/cierre_timeout_test.dart test/sync_unificado_test.dart test/offline_sale_sync_contract_test.dart test/checkout_payment_lines_test.dart` pasa.
- En el proxy `gprs` con `loss=5`: 20 ventas seguidas, 0 duplicados en la base de newa, 0 ventas
  perdidas y p95 ≤ 12 s por venta.

---

## Fase 5 — Puertas de calidad: suite 2G, presupuestos y doc canónica

**Goal:** que la mejora no se degrade sola: hay tests que fallan si un flujo vuelve a pasarse del
presupuesto, un guion que reproduce la 2G, y la regla escrita donde se lee antes de tocar red.

**Build:**

- `ventiq_app/test/red_2g_budget_test.dart` (nuevo) — con fixtures JSON reales de cada respuesta
  (guardadas en `test/fixtures/red_2g/`), asserta bytes serializados por respuesta y nº de
  peticiones por flujo. Es un test de bytes, sin red ni servidor: la regresión se detecta en CI.
- `ventiq_app/test/red_2g_contract_test.dart` (nuevo) — inspección de texto: `auth_service.dart`
  pasa `httpClient:` a `Supabase.initialize`; no hay `Image.network` fuera de `product_thumb.dart`;
  ningún `rpc(` de `lib/services` se ejecuta sin pasar por el cliente instrumentado.
- `ventiq_app/tool/red_2g/run_journey.ps1` (nuevo) — arranca el proxy con un perfil, lanza la app
  con `--dart-define=NET_PROXY=...`, espera el JSONL y resume p50/p95/bytes por flujo en una tabla
  markdown que se pega en `presupuestos.md`.
- `docs/planes/red-2g/presupuestos.md` (nuevo) — la tabla de §Presupuestos con los números
  **finales medidos**, fecha y perfil, y una columna PASS/FAIL.
- `AGENTS.md` (raíz del repo) — sección corta "Red 2G" con los invariantes: deadline obligatorio en
  la ruta caliente, imágenes nunca automáticas en `movil2g`, una petición por pantalla de catálogo,
  paginación keyset, y el comando de verificación.
- `docs/planes/red-2g/linea-base.md` — se completa con la comparación antes/después.

**Checklist:**
- [ ] `red_2g_budget_test` falla si alguien vuelve a meter `descripcion` o quita el `LIMIT`.
- [ ] `run_journey.ps1` produce la tabla sin intervención manual más allá de arrancar el emulador.
- [ ] `AGENTS.md` tiene la sección y no contradice las reglas existentes de sync/offline.

**Exit criteria:**
- `flutter analyze` limpio.
- `flutter test --no-pub test/home/app_compile_test.dart test/red_2g_budget_test.dart test/red_2g_contract_test.dart test/net_policy_test.dart test/data_saver_test.dart test/home_bundle_test.dart` pasa.
- `presupuestos.md` muestra los 9 flujos en PASS en perfil `edge`, y al menos 7 en PASS en `gprs`
  (los 2 restantes, si los hay, justificados por escrito).

---

## Presupuestos

**Línea base medida** (perfil `gprs`, 6 min de sesión, 2026-12-17): 291 peticiones,
191,6 KB bajados, 48 peticiones/minuto, TTFB ~2,2 s por petición.

De ahí salen las dos metas que gobiernan el plan, porque con TTFB plano el número de viajes
es lo que se paga:

| Métrica de sesión | Hoy | Objetivo fase 5 |
|---|---|---|
| Peticiones por minuto | **48** | ≤ 8 |
| Bytes bajados por minuto | **32 KB** | ≤ 12 KB |
| TTFB p95 por petición | 3,0-5,0 s | ≤ 2,5 s (suelo del handshake en 2G) |
| Turno de 8 h (extrapolado) | ≈ 15 MB · ≈ 23 000 peticiones | ≤ 1,5 MB · ≤ 3 000 |

Las tablas por flujo de abajo siguen siendo el criterio de aceptación de cada pantalla; la
captura no las separó por flujo todavía (falta la pasada con el flujo aislado).

Wire = bytes en el cable (proxy). "Sin fotos" = modo ahorro activo, que debería ser el defecto en
2G. Los tiempos son p95 de punta a punta desde que el usuario toca hasta que la pantalla está
usable.

| # | Flujo | Peticiones | Wire EDGE | p95 EDGE | p95 GPRS |
|---|---|---|---|---|---|
| 1 | Arranque en frío hasta login pintado | ≤ 2 | ≤ 25 KB | ≤ 5 s | ≤ 9 s |
| 2 | Login → Home con categorías | ≤ 4 | ≤ 45 KB | ≤ 9 s | ≤ 18 s |
| 3 | Abrir categoría (50 productos, sin fotos) | 1 | ≤ 20 KB | ≤ 3 s | ≤ 6 s |
| 4 | Detalle de producto | 1 | ≤ 12 KB | ≤ 2,5 s | ≤ 5 s |
| 5 | Búsqueda global (50 resultados) | 1 | ≤ 20 KB | ≤ 4 s | ≤ 8 s |
| 6 | Registrar venta (3 líneas) | 1 | ≤ 3 KB subida | ≤ 6 s | ≤ 12 s |
| 7 | Cierre de turno | ≤ 2 | ≤ 18 KB | ≤ 8 s | ≤ 16 s |
| 8 | Turno de 8 h, 60 ventas + 1 cierre | — | ≤ 1,5 MB total | — | — |
| 9 | Foto de producto pedida a mano | 1 | ≤ 20 KB | ≤ 4 s | ≤ 8 s |

Criterios de estabilidad (valen en todas las fases, se verifican en la 5):

- Perfil `gprs` + 5 % de pérdida: **0** excepciones no capturadas, **0** pantallas sin respuesta
  durante más de 15 s, **0** operaciones duplicadas.
- "Sin conexión" solo tras dos fallos reales consecutivos; nunca por un timeout aislado.
- Ningún `await` de red en la ruta caliente sin deadline verificable por test.
- La app no declara modo offline mientras una petición esté en curso con éxito.

## Hallazgos colaterales (no son de red, se arreglan aparte)

La primera captura los destapó y no deben perderse:

1. **`fn_m01_emitir_constancia_politica` devuelve 403 en 8 de 8 llamadas.** No es 2G: es
   permisos/RLS o un contrato mal alineado. Además la app **reintenta** y gasta tráfico en una
   llamada que nunca va a funcionar. Fuera del alcance de este plan: abrir trabajo propio y,
   mientras tanto, no reintentar ese 403.
2. **`fn_alinear_apertura_turno_offline_m01` devuelve 404**: la RPC no existe en newa y el cliente
   no la trata con `esRpcNoDisponible` (`lib/utils/rpc_disponible.dart`). O falta la migración o
   falta el fallback; hay que decidir cuál, no adivinar.
3. **El backlog del proxy era 0** y con 291 conexiones en 6 minutos rechazó 16 SYN (los 16 errores
   `rechazada` de la captura). Corregido: `backlog: 128`. Es un artefacto del instrumento, no de la
   app.

## Preguntas abiertas

Ninguna bloquea la fase 0. Las tres se resuelven donde se indican:

1. **¿Añadir `cached_network_image` como dependencia?** (fase 3) — recomendado sí; si se prefiere
   cero dependencias nuevas, se implementa un caché de disco mínimo sobre `path_provider`, que ya
   está en el proyecto. Decidir al empezar la fase 3.
2. **¿El aviso de ahorro de datos se muestra solo la primera vez, o cada vez que se detecta 2G?**
   (fase 3) — recomendado solo la primera vez + acceso permanente en Ajustes: repetirlo cada vez que
   el vendedor entra en una zona mala es ruido.
3. ~~**¿Cuántos productos tiene la tienda más grande que realmente usa la app?**~~ **Contestada
   (fase 0):** la mayor de producción es la tienda 196 con 1 332 productos y su categoría mayor
   tiene 825 vendibles. El límite por defecto de la fase 2 (`p_limit`) se dimensiona con eso.
