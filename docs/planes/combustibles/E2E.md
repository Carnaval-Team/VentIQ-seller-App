# E2E manual — combustibles por isotanque

Guion para ejecutar en la app con `newa` (`qhprswhhfasrikhawjoz`). No sustituye a las pruebas
automáticas: comprueba lo que solo se ve con dedos en la pantalla.

**Precondiciones:** usuario dueño o gerente de una tienda con un producto `es_combustible` (y sin
histórico de combustible si quieres cifras limpias; si hay histórico, el paso 5 explicará el
descuadre). TPV de la tienda abierto para el paso 7.

| # | Acción | Qué debe verse | Cifras esperadas (tienda limpia) |
|---|---|---|---|
| 1 | Productos → nuevo → marcar «Es combustible» | Elaborado, Servicio y Paquete quedan deshabilitados con «No aplica a combustibles»; Inventariable marcado. Guarda y reabre: sigue igual. | — |
| 2 | Compras → nueva → línea de esa gasolina **sin** isotanque | No deja guardar; el error dice «indica el isotanque». Con `T-01` guarda. | 100 L |
| 3 | Inventario → FAB → Recepción de productos → elegir la compra | La fila muestra «Isotanque: T-01» bajo el producto, en solo lectura. | Recibe 60 de 100 |
| 4 | Inventario → pestaña **Combustibles** | Aparece la tarjeta del producto con el isotanque `T-01`. | Recibido 60 L · Existencia 60 L · Pendiente de compra 40 L |
| 5 | Misma tarjeta, si la tienda ya tenía stock | Recuadro ámbar de descuadre con la cifra. Pulsar «Asignar existencia inicial» y atribuirla a `T-01`. | El descuadre desaparece |
| 6 | «Recibir más» 20 L y luego «Mermar» 5 L | Al confirmar, el resumen se recarga y el aviso dice el resultado real; mermar por encima de la existencia se bloquea con «quedan X L». | Recibido 80 L · Mermado 5 L · Existencia 75 L (menos ventas) |
| 7 | Vender 2 L de esa gasolina en el TPV | La venta descuenta stock como cualquier producto. Al volver a Combustibles, el «Vendido» la incluye (asignada FIFO a `T-01`). | Vendido 2 L · Existencia 73 L |
| 8 | «Detalle» del isotanque | Tabla con la recepción (+60), la recepción (+20), la merma (−5) y la venta (−2), con tipo, operación y autor. Nota de FIFO al pie. | 4 movimientos |
| 9 | «Liquidar» del isotanque | Preview con vendido, costo y ganancia del tanque; «Todo al fondo» por defecto. Confirmar. | Vendido 2 L · Gasto/costo según `precio_promedio` · Ganancia = vendido − costo |
| 10 | Repetir «Liquidar» en el mismo periodo | El botón queda deshabilitado con «Ya se liquidaron N ventas de este isotanque». Si se fuerza, el servidor responde `NO_HAY_ORDENES`. | 0 ventas nuevas |
| 11 | Ventas → liquidación global del mismo periodo | La venta de gasolina del paso 7 **no** aparece; el total baja exactamente el importe liquidado en el paso 9. | Diferencia = importe del paso 9 |

## Qué mirar además de las cifras

- **Nada de códigos crudos en pantalla.** Ni `MERMA_EXCEDE_EXISTENCIA` ni `NO_HAY_ORDENES` ni
  nombres de tabla. Si aparece uno, es un defecto.
- **Botones deshabilitados con motivo escrito.** Un botón gris sin explicación es un defecto.
- **Replay honesto.** Repetir una recepción o merma con la misma clave debe decir «ya se había
  registrado», no crear otra.
- **Móvil:** la pestaña debe mostrar una tarjeta por isotanque, sin scroll horizontal, y el detalle
  en hoja inferior.

## E2E servidor ejecutado (2026-11-28, `newa`)

Cadena completa sobre **las mismas RPC que llama la UI**, en una transacción con `ROLLBACK`: cero
residuos (0 movimientos de tanque, 0 ventas congeladas, stock 365.888 restaurado, 0 operaciones 303-305).
Tienda 4, producto GASOLINA (`id 9`), ubicación 3.

| Paso | Resultado real |
|---|---|
| Existencia inicial 100 L en `E2E-01` | ok · `stock_movido: false` (atribuye histórico) |
| Recibir más 50 L (operación 303) | ok · recepción contabilizada + sub-libro |
| Recibir más 30 L (operación 304) | ok |
| Mermar 5 L (operación 305) | ok · motivo «Merma» resuelto por denominación |
| Mermar 9.999 L | **rechazada**: `MERMA_EXCEDE_EXISTENCIA … disponible de 174.0000` |
| `fn_combustible_resumen` | inicial 100 · recibido 80 · mermado 5 · vendido 1 (FIFO) · existencia 174 · valor 104,40 USD · stock real 365.963 |
| `fn_combustible_detalle` | 4 movimientos + 1 venta, con operación y autor |
| Preview de liquidación | 1 venta · 2.040 CUP vendidos · 510 de costo · 1.530 de ganancia · `puede_liquidar: true` |
| Liquidación | `id_liquidacion 14` · 1 venta congelada · retirada 0 |
| `_fdi_ops_elegibles` después | la operación 115 ya no aparece (0); quedan 2 |
| Preview global después | 66.700 CUP y 27 excluidas (antes 68.740 y 26): **exactamente −2.040** |

Cuadre verificado: `365.963 = 365.888 + 80 − 5`. El no-solape se demuestra en las dos direcciones
(la venta liquidada por tanque sale de la global; un segundo intento de tanque da `NO_HAY_ORDENES`).

**Lo que falta** es la pasada **visual** de la tabla de arriba con un humano (botones, textos, estados
vacíos, móvil). Los datos ya están probados; lo que no puede probar un agente es cómo se ve.

## Después del E2E

Si algo falla, anotarlo en `tasks/hallazgos_pruebas_newa.md` (síntoma, causa, arreglo, script) y
actualizar la bitácora de [`PLAN.md`](PLAN.md). El pase a `main` no se hace con defectos abiertos.