# Dashboard de Productos — auditoría de datos (Resumen, Análisis, Alertas, Estrategia)

Fecha: 2026-12-02. Alcance: `ventiq_admin_app/lib/services/products_analytics_service.dart`
y las cuatro pestañas de `screens/products_dashboard_screen.dart`.

## Cableado ahora (sin tocar RPC)

| Dato | Antes | Ahora |
|---|---|---|
| `stockTotalUnidades` | `0` fijo | Suma de la última `cantidad_final` por producto, en `getProductsKPIs` |
| `categoriasPrincipales` | `0` fijo | Nº de categorías con al menos un producto, en `getProductsKPIs` |

Ambos salen de una sola consulta a `app_dat_inventario_productos` con
`app_dat_producto!inner(id_tienda, id_categoria)`. No hay cambio de RPC ni de
esquema. Si la consulta falla, el KPI queda en 0 y se registra en consola: la
vista no se rompe.

## Pendiente y documentado

| Dato | Dónde | Por qué no se cablea todavía |
|---|---|---|
| `valorInventario` en `getABCAnalysis` | línea ~379, `// TODO: Calcular valor real` | La RPC `get_inventario_analisis_tienda_json` ya devuelve `valor_inventario` (en 65W: 17.292,59). Basta con pasar el KPI al análisis ABC, pero el ABC no se pinta en ninguna de las cuatro pestañas rediseñadas; se hará cuando vuelva a mostrarse. |
| `diasSinMovimiento` | `detalles['dias_sin_movimiento'] ?? 15` | El fallback 15 puede tapar un dato real en 0. Hoy la RPC sí manda el campo (65W devuelve 0). Sustituir el fallback por `null` cuando falte y mostrar "sin dato" es un cambio de contrato de la vista, pendiente de decidir. |
| Stock por producto en `getRecommendations` | líneas ~452-464 | **Bug de dato, no mock**: suma `cantidad_final` de *todas* las filas de inventario del producto en vez de quedarse con la última, así que sobrecuenta el stock y decide "sin stock"/"stock bajo" con un número inflado. Afecta a la pestaña Estrategia. Arreglarlo es solo cliente (ordenar por `id` y quedarse con la última fila), pero cambia el contenido de las recomendaciones: se hace junto al rediseño. |
| `_getDefaultKPIs`, `_getDefaultABCAnalysis`, `_getDefaultBCGAnalysis`, `_getDefaultRecommendations` | final de la clase | No son datos de demo: son fallbacks ante error que devuelven ceros. Se mantienen para que la vista no reviente, pero conviene que la UI muestre "sin datos" en vez de 0 cuando ocurran. |

## Contrato real de la RPC usada

`get_inventario_analisis_tienda_json(p_id_tienda)` devuelve:

```json
{
  "metricas_principales": {
    "total_productos", "productos_con_stock", "productos_elaborados",
    "sin_movimiento", "stock_bajo", "valor_inventario",
    "porcentaje_con_stock", "porcentaje_stock_bajo", "porcentaje_sin_movimiento"
  },
  "detalles_adicionales": {
    "productos_sin_stock", "productos_no_elaborados",
    "stock_promedio_por_producto", "dias_sin_movimiento"
  },
  "metadata": { "id_tienda", "fecha_generacion", "usuario_solicitante" },
  "alertas": [ { "tipo", "nivel", "mensaje" } ]
}
```

`get_bcg_productos_sin_log(p_id_tienda)` devuelve los conteos por cuadrante
(`estrellas`, `vacas_lecheras`, `interrogantes`, `perros`, `total_productos`).
