# Línea base 2G — ventiq_app

Este documento es la **plantilla de la medición inicial** del plan
[PLAN_RED_2G.md](PLAN_RED_2G.md). Se rellena una vez, antes de tocar nada de la app, y
se vuelve a medir al final de cada fase para comparar.

Mientras no esté relleno, el plan no tiene línea base: los presupuestos de la fase 5
no se pueden dar por buenos.

## Qué se mide

Dos cosas, porque ninguna sola cuenta la historia:

| Dato | De dónde sale | Para qué |
|---|---|---|
| Bytes **en el cable** | `latency_proxy.dart` (JSONL: `bytes_up`, `bytes_down`, `connect_ms`) | Lo que el vendedor paga en datos y lo que tarda de verdad |
| Bytes **lógicos** y tiempos | `lib/services/net_telemetry.dart` (pantalla Ajustes → Diagnóstico de red) | Qué ruta concreta pesa y cuánto tarda; separa TTFB de transferencia |

La relación cable/lógico es la respuesta a "¿Supabase comprime?". No se supone: se mide.

## Preparación

```powershell
$dart = 'C:\Users\cesar\Documents\develop\flutter\bin\cache\dart-sdk\bin\dart.exe'
cd C:\Users\cesar\Documents\VentIQ-seller-App\ventiq_app

# 1. Proxy en un perfil (deja esta terminal abierta)
& $dart tool/red_2g/latency_proxy.dart --profile=gprs --port=8888 `
    --log=docs/planes/red-2g/capturas/gprs.jsonl
```

```powershell
# 2. La app apuntando al proxy. En emulador Android el host del PC es 10.0.2.2.
flutter run --dart-define=NET_PROXY=http://10.0.2.2:8888
```

Para un móvil físico: el móvil y el PC en la misma red, y `NET_PROXY` con la IP del PC
(`ipconfig`), p. ej. `--dart-define=NET_PROXY=http://192.168.1.40:8888`.

Comprobar que el proxy engancha: en su terminal deben aparecer líneas `→ CONNECT host:443`.

Si el proxy no ve tráfico, la app no está viendo el define: revisa que compilaste con
`flutter run --dart-define=...` (no vale recargar en caliente un build sin el define).

### En web (Chrome) el proxy **no aplica**

En web el proxy lo decide el navegador: `NET_PROXY` no hace nada ahí, porque no existe
`findProxy`. Para la build web hay dos mitades y solo una sirve:

- **Sí sirve** la telemetría: Ajustes → Diagnóstico de red mide bytes lógicos, TTFB y
  tiempo por petición. El botón de descarga genera un `.jsonl` que el navegador baja.
- **No sirve** el proxy. Para estrangular la red en web: DevTools → Network → Throttling
  → perfil «Slow 3G» o uno personalizado (latencia 700 ms, 5 KB/s). Es más tosco que el
  proxy (no simula pérdida) pero sirve para ver la forma.

La medición buena de 2G se hace en el emulador Android con el proxy, que sí aplica.

### Conectar el móvil al proxy: usa `adb reverse`, no la IP de Wi-Fi

> **Regla de la casa:** el camino por defecto es `adb reverse`. La IP de Wi-Fi del PC es
> opcional y, en este equipo, hoy no funciona por un filtro de red del sistema que no es
> el firewall (ver abajo). No se pierde tiempo ahí: el proxy simula la 2G igual por USB,
> porque el estrangulamiento ocurre en el proxy, no en el cable.

**Síntoma:** `http://127.0.0.1:8888` responde pero `http://<IP-del-PC>:8888` no — ni desde
el móvil, ni desde el navegador del propio PC, ni con `curl`. La regla de firewall está bien
y el proxy escucha en `0.0.0.0`. Medido en este equipo (2026-12-17):

| Dirección | Puerto 8888 |
|---|---|
| `127.0.0.1` (loopback) | responde |
| `172.20.80.1` (vEthernet WSL/Hyper-V) | responde |
| `192.168.0.108` (Wi-Fi) | **timeout** |

Un socket en `0.0.0.0` que atiende loopback y Hyper-V pero no la Wi-Fi apunta a un **filtro
de red en modo kernel** (WFP), invisible para `netsh winsock show catalog`. En este equipo
estaban instalados OpenVPN Connect y Avast; desinstalar o cerrar esas apps **no descarga sus
callouts** hasta reiniciar. Comprobado: con Windows Firewall **apagado** en los tres perfiles
y Avast desinstalado, el ping a la propia IP seguía en 0/2. Si hace falta la vía Wi-Fi, el
paso que falta es **reiniciar Windows** (y, si persiste, revisar conflicto de IP: que ningún
otro equipo tenga la .108).

El firewall de Windows no era: tus reglas no se aplican porque el firewall está apagado.

**Camino recomendado (sin red, sin firewall, sin VPN de por medio):**

```powershell
adb reverse tcp:8888 tcp:8888    # requiere el móvil por USB (o adb por Wi-Fi)
adb reverse --list               # comprobar que quedó
flutter run --dart-define=NET_PROXY=http://127.0.0.1:8888
```

`adb reverse` no ejecuta el proxy en el teléfono: abre un túnel que lleva `127.0.0.1:8888`
del móvil al `127.0.0.1:8888` del PC. Hay que repetirlo tras desconectar el cable o
reiniciar el móvil.

**Alternativas:**

- Emulador Android: `--dart-define=NET_PROXY=http://10.0.2.2:8888` (el emulador llega al
  host por alias, sin reglas de entrada).
- Wi-Fi + salir del cliente VPN (bandeja del sistema → desconectar/salir) mientras se mide.

## Cómo se toma cada flujo

1. Ajustes → **Diagnóstico de red** → botón de papelera (limpiar).
2. Ejecutar el flujo **una vez**, sin prisa y sin tocar nada más.
3. Anotar las filas de la pantalla (ruta, ttfb, total, bytes) y el estado del encabezado
   (enlace, RTT, caudal).
4. Repetir el flujo 3 veces por perfil; se apunta el peor (p95 ≈ el peor de 3).
5. Al terminar el perfil, botón de descarga (volcar JSONL). En el móvil se abre el selector
   del sistema y el archivo se guarda donde elijas (por defecto Descargas); en web se
   descarga; en escritorio se escribe en la carpeta de soporte de la app y el aviso dice
   la ruta. Después, copiarlo a `docs/planes/red-2g/capturas/`.

Flujos y cómo provocarlos:

| # | Flujo | Cómo |
|---|---|---|
| 1 | Arranque en frío hasta login pintado | Matar la app (`adb shell am force-stop <pkg>`) y abrir |
| 2 | Login → Home con categorías | Entrar con el vendedor de pruebas y esperar a que el Home pinte |
| 3 | Abrir categoría grande | Abrir la categoría más grande de la tienda de pruebas |
| 4 | Detalle de producto | Tocar un producto del listado |
| 5 | Búsqueda global | Buscar 2 letras en el buscador del Home |
| 6 | Registrar venta (3 líneas) | Preorden de 3 líneas → cobrar → confirmar |
| 7 | Cierre de turno | Cerrar el turno desde Ajustes |
| 8 | Turno de 8 h, 60 ventas | No es una medición puntual: sumar los bytes del JSONL de un turno real |
| 9 | Foto de producto a mano | Con ahorro de datos **desactivado**, abrir una ficha con foto |

## Hoja de resultados

Copiar este bloque por perfil (`gprs` y `edge`), rellenar y fechar.

### Perfil `gprs` — 2026-12-17 — Android (móvil real, build debug)

Captura: `net_2g_2026-12-17T13-20-25.jsonl` (291 registros, 6 min de una sesión de
vendedor). Perfil `gprs` del proxy (RTT 700 ms, ↓5 KB/s, ↑2,5 KB/s, 5 % de pérdida).
La app clasificó 288 de 291 registros como `movil2g`: el perfil se está aplicando.

**Totales de la sesión:** 291 peticiones · **191,6 KB bajados** · 7,3 KB subidos ·
79 rutas distintas · 48 peticiones/minuto · **suma de TTFB = 679 s** (11 minutos de espera
repartidos en 6 minutos de reloj, porque se solapan).

Rutas por peso:

| Ruta | Llamadas | KB | TTFB p50 | TTFB p95 | Total p95 | Errores |
|---|---|---|---|---|---|---|
| `POST rpc/fn_listar_ordenes_m01` | 4 | 46,3 | 2242 | 2455 | 2470 | 0 |
| `GET app_dat_configuracion_tienda` | **36** | 33,8 | 2094 | 3051 | 3054 | 8 |
| `POST rpc/listar_ordenes` | 2 | 13,7 | 2011 | 2218 | 2221 | 0 |
| `GET app_dat_caja_turno` | **32** | 12,6 | 2309 | 3712 | 3729 | 0 |
| `POST rpc/get_detalles_productos_batch_v2` | 4 | 10,8 | 2448 | 3719 | 3722 | 0 |
| `POST rpc/get_productos_by_categoria_tpv_search_meta_v4` | 5 | 10,7 | 2640 | 5060 | 5072 | 0 |
| `GET app_dat_denominaciones_moneda` | 5 | 10,1 | 1874 | 2289 | 2298 | 2 |
| `POST rpc/fn_listar_motivos_extraccion` | 2 | 7,7 | 1785 | 2196 | 2220 | 0 |
| `POST rpc/obtener_reporte_inventario_export` | 1 | 6,9 | 3171 | 3171 | 3202 | 0 |
| resto (70 rutas) | 199 | 39,0 | — | — | — | 17 |

Arranque: 11 peticiones / 4,2 KB en los primeros 30 s; 37 / 15,4 KB en el primer minuto.
El primer TTFB del login (`/auth/v1/token`) fue de 3,1 s.

## Conclusiones de la primera captura

1. **El coste dominante es el viaje, no el byte.** El TTFB es plano, ~2,0-2,6 s, sirva la
   respuesta 2 bytes o 11 KB. Con 291 peticiones, la app pasa la sesión esperando
   handshakes. Reducir peticiones vale más que reducir bytes, y con diferencia.
2. **Supabase comprime**: 198 de 291 respuestas traen `content-encoding: gzip`. La
   hipótesis de la fase 0 queda contestada: no hay que activar nada en el servidor.
3. **Dos tablas de configuración se piden 68 veces** (`app_dat_configuracion_tienda` 36 +
   `app_dat_caja_turno` 32 = 23 % de todas las peticiones) y suman 46 KB. 20 peticiones
   llegan duplicadas a menos de 1 s de su gemela: falta *single-flight* + TTL, no caché de
   disco.
4. **El catálogo no es el problema en esta tienda** (5 llamadas, 2 KB cada una) porque la
   tienda de pruebas tiene pocos productos. En producción la categoría grande son 825
   productos (~236 KB de JSON): ahí el riesgo sigue siendo real y es lo que ataca la fase 2
   con paginación.
5. **27 errores (9,3 %)**, de los cuales:
   - **16 son artefactos del proxy** (`rechazada`: su backlog se desbordó con tantas
     conexiones). Corregido con `backlog: 128` en `latency_proxy.dart`; no son del app.
   - **8 son 403 reales** en `fn_m01_emitir_constancia_politica` (8 de 8 llamadas fallan):
     no es red, es permisos/RLS. Hay que mirarlo aparte; hoy la app reintenta y gasta
     tráfico en una llamada que nunca va a funcionar.
   - **1 es 404** en `fn_alinear_apertura_turno_offline_m01`: la RPC no existe en newa y el
     cliente no la trata con `esRpcNoDisponible`.
6. **El proxy es honesto en las dos direcciones** (verificado con `--selftest` en perfil
   gprs: 40 KB de eco en 15,1 s, 20 KB de bajada en 3,7 s).

### Perfil `edge` — fecha `____-__-__` — dispositivo `____________`

| # | Flujo | Peticiones | Bytes cable | Bytes lógicos | TTFB p95 | Total p95 | Notas |
|---|---|---|---|---|---|---|---|
| 1 | Arranque en frío | | | | | | |
| 2 | Login → Home | | | | | | |
| 3 | Abrir categoría | | | | | | |
| 4 | Detalle producto | | | | | | |
| 5 | Búsqueda global | | | | | | |
| 6 | Registrar venta | | | | | | |
| 7 | Cierre de turno | | | | | | |
| 8 | Turno 8 h | | | | | | |
| 9 | Foto pedida | | | | | | |

## Preguntas que esta medición tiene que responder

1. **¿Supabase comprime?** Comparar `bytes_down` del proxy con la suma de `bytes_in`
   lógicos en un flujo sin imágenes. Si cable ≈ lógico, no hay gzip.
2. **¿Cuánto pesa abrir la categoría grande?** El número del plan (236 KB de JSON en la
   categoría de 825 productos) es una estimación por consulta SQL, no una medición de
   red. Aquí se confirma o se corrige.
3. **¿Cuántas peticiones hace el Home de verdad?** La telemetría las cuenta; el código
   sugiere hasta 9.
4. **¿Cuánto pesa una foto de producto?** La fila 9, con el perfil `edge`, da el número
   que justifica (o no) la fase 3.
5. **¿El proxy añade latencia creíble?** Comparar el TTFB medido con el RTT del perfil:
   si el TTFB es menor que el RTT, el proxy no está aplicando la latencia y hay que
   corregirlo antes de creer ningún número.

## Después de medir

- Rellenar la tabla de presupuestos en `PLAN_RED_2G.md` con estos números (hoy son
  provisionales).
- Anotar en el propio plan las desviaciones y la fecha de la captura.
- Si algún número contradice el diagnóstico del plan (por ejemplo, la categoría grande
  resulta pesar la mitad), decirlo y corregir el plan antes de la fase 1.

## Estado actual

La primera captura está hecha (2026-12-17, perfil `gprs`, 291 peticiones): sus conclusiones
viven en la sección del perfil `gprs` de este mismo archivo. La comparación antes/después,
con lo medido y lo que sigue pendiente de dispositivo, está en
[presupuestos.md](presupuestos.md).
