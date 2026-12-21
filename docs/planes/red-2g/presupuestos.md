# Presupuestos red 2G — estado medido

Comparación entre la línea base y el estado al terminar el plan
([PLAN_RED_2G.md](PLAN_RED_2G.md)). Los números salen de dos fuentes y están marcados:

- **[medido]** captura real con el proxy o medición en PostgreSQL.
- **[pendiente]** requiere dispositivo con el proxy o un turno real; no se inventa.

## Nivel de sesión

| Métrica | Línea base (2026-12-17) | Ahora | Objetivo | Estado |
|---|---|---|---|---|
| Peticiones por minuto | 48 **[medido]** | — **[pendiente]** | ≤ 8 | pendiente |
| Bytes bajados por minuto | 32 KB **[medido]** | — **[pendiente]** | ≤ 12 KB | pendiente |
| `app_dat_configuracion_tienda` por sesión | 36 **[medido]** | **1** **[medido en dispositivo]** | ≤ 2 | ✅ |
| `app_dat_caja_turno` por sesión | 32 **[medido]** | — **[pendiente]** | ≤ 4 | pendiente |
| TTFB p50 por petición | 2,2 s **[medido]** | — **[pendiente]** | ≤ 2,5 s | pendiente |
| Turno de 8 h (extrapolado) | ≈ 15 MB · 23 000 peticiones | — | ≤ 1,5 MB · 3 000 | pendiente |

El «1» de la configuración de tienda se confirmó abriendo Ajustes → Diagnóstico de red
después de iniciar sesión: la fila apareció una sola vez en vez de 36.

## Bytes por respuesta del catálogo

| Medición | Antes | Ahora | Estado |
|---|---|---|---|
| Fila de producto (JSON) | 293-1 060 B **[medido newa]** | **537 B** **[medido newa]** | −49 % |
| Página de 10 productos + categorías + subcategorías | 12 705 B en **3 llamadas** **[medido newa]** | **7 989 B en 1 llamada** **[medido newa]** | −37 % de bytes, −67 % de viajes |
| Página de 2 productos | — | 3 454 B **[medido newa]** | — |
| Categoría de 825 productos sin paginar | ≈ 236 KB **[medido prod, SQL]** | 50 por página **[test]** | resuelto por diseño |
| Presupuesto de una página de 50 | — | ≤ 40 KB **[test]** | blindado |

Medido en newa con tienda 4 / TPV 3. Ojo: el `get_productos_by_categoria_tpv_search_meta_v4`
de la tienda 42 devuelve 0 filas en newa (filtro de categorías/vendibilidad de esa tienda),
así que no servía para medir.

## Comportamiento bajo red mala

| Caso | Antes | Ahora | Verificación |
|---|---|---|---|
| Servidor mudo | colgado hasta el timeout del SO (>100 s) | `NetTimeoutException` (25 s TTFB / 90 s total en 2G) | `net_telemetry_test` |
| Sonda de conectividad con la red viva | 8 s fijos → «sin conexión» | 15 s en 2G, dos fallos para declarar caída, protegida por éxito reciente | `connectivity_hysteresis_test` |
| Refresco de token en 2G | margen 2 min, llegaba tarde | margen 10 min, reintento a 5 min | `session_refresh_network_test` |
| Fotos en una lista de 30 | 30 descargas | **0** con el ahorro activo | `product_thumb_test` |
| Foto de producto | PNG de cientos de KB | miniatura 96 px (`render/image`, 60 % calidad) | `imagen_thumb_test` |
| Venta con la red muda | espera hasta 90 s | corta a 60 s en 2G con «pudo quedar registrada, reenvía la misma» | `operation_deadline_test` |

## Lo que falta para cerrar los números

1. **Captura en dispositivo** de los 9 flujos con el proxy en `gprs` y `edge` (hoja en
   `linea-base.md`). Es lo que convierte los «pendiente» de la primera tabla en números.
2. **20 ventas seguidas** con `gprs` y 5 % de pérdida contra newa: 0 duplicados en
   `app_dat_operacion_venta`, 0 ventas perdidas, p95 ≤ 12 s.
3. **Turno real de 8 h** sumando los bytes del JSONL del proxy.

Comando para la captura: `tool/red_2g/run_journey.ps1` (ver el propio script).
