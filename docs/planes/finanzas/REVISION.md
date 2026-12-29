# Módulo de Finanzas del Admin: revisión del estado actual

**Fecha:** 2026-12-29. **Alcance:** `ventiq_admin_app` (finanzas y gastos) y su backend en main y newa.
**Método:** lectura del código y consultas de solo lectura en las dos bases, más una prueba en newa que no dejó datos (G1). No se ejecutaron las pantallas.
**Plan derivado:** [`PLAN.md`](./PLAN.md).

## 1. Conclusión

1. **Gastos no funciona hoy.** Main tiene **0 gastos registrados** en 155 tiendas, frente a 2.829 egresos de caja y 9.191 recepciones de compra.
2. **El alta manual falla en el servidor.** Un trigger intenta escribir un registro con un campo obligatorio vacío y se cae el alta completa (G1).
3. **Los reportes están conectados a datos reales, pero sin gastos la utilidad neta sale inflada**: es igual a la utilidad bruta.
4. **Registrar recepciones como gasto duplicaría el costo**, porque la mercancía vendida ya se descuenta como costo de ventas (G4).
5. **En main, las tablas de gastos no tienen RLS** y el rol anónimo tiene permiso de lectura y escritura (S1).

## 2. Qué hay hecho

| Pieza | Estado | Detalle |
|---|---|---|
| Inicio de Finanzas | Funciona, contador poco fiable | Ver G7 |
| Gastos: listado y filtros | Parcial | Sin moneda, descripción, buscador ni exportación |
| Gastos: alta manual | **Roto** | G1 |
| Gastos: editar y eliminar | **Sin conectar** | El código existe, ningún botón lo llama (G2) |
| Pendientes: egresos de caja | Parcial | Crea la regla que falta en el alta manual, pero ignora la moneda (G3) |
| Pendientes: recepciones | **Conceptualmente incorrecto** | G4 y G5 |
| Categorías y subcategorías | Hecho | Main: 10 y 29. **Newa: 0 y 0** |
| Centros de costo | Hecho, cobertura baja | Main: 115 en 20 tiendas; 135 tiendas no tienen ninguno |
| Tipos de costo | Hecho | Solo Importadora, Flete, Aduana y Seguro: son de compras, no de gastos operativos |
| Asignación de costos | Pantallas hechas, sin uso | 0 reglas en ambas bases |
| Márgenes comerciales | Hecho | 20 en main |
| Dashboard financiero | Parcial | Filas y KPI siempre en cero (R1, R2) |
| Reportes: rentabilidad y proyecciones | Hecho | Periodo fijo: mes en curso |
| Reportes: presupuesto | **Solo lectura** | No hay pantalla para crearlo (R4) |
| Reportes: aprobaciones | **Solo la mitad** | Nadie puede solicitarlas, y aprobar no crea el gasto (R5) |
| Historial de actividad | Parcial | El filtro por tipo no se aplica (R6) |
| Auditoría de costos, tasas, costos de restaurante | Sin ruta | Pantallas que nadie abre |

El backend `fn_fin_*` (9 funciones, más las tablas de presupuesto y aprobaciones) existe en las dos bases.

## 3. Problemas en Gastos

### G1. El alta manual falla siempre que no haya una regla de asignación · crítico
`fn_registrar_asignaciones_gasto` se ejecuta tras cada alta. Si no encuentra reglas, inserta en `app_cont_log_costos` con `id_asignacion` vacío, y esa columna es obligatoria. El error revierte el gasto. Con 0 reglas en main y newa, le ocurre a todas las tiendas.
*Reproducido en newa el 2026-12-29, sin dejar datos: error 23502, `id_asignacion` nulo.*

### G2. Editar y eliminar no se pueden usar · alto
- `_editExpense` y `_deleteExpense` no tienen llamador en `financial_expenses_screen.dart`.
- Editar envía `descripcion`, columna que **no existe** en `app_cont_gastos`.
- Eliminar chocaría con la clave foránea de `app_cont_gasto_asignacion`, que no borra en cascada.
- Las RPC antiguas `fn_registrar_gasto` y `fn_modificar_gasto` usan `descripcion` y `comprobante`, que tampoco existen. Nadie las llama.

### G3. No hay moneda ni descripción · alto
- `app_cont_gastos` no tiene moneda, tasa, descripción, comprobante, beneficiario ni medio de pago.
- El formulario **exige** una descripción y luego la descarta sin avisar.
- Los egresos sí tienen moneda, pero la consulta no la pide: 100 USD entrarían como 100 CUP. En main hay 2 egresos en USD.

### G4. Las recepciones se proponen como gasto · alto
`fn_fin_resumen` calcula `utilidad = ingresos − costo de ventas − gastos`. Si una compra se registra además como gasto, se resta dos veces. Además, 9.159 de las 9.198 recepciones por compra están en **USD** y el importe se guardaría como CUP.

### G5. Omitir una recepción no tiene efecto · alto
Escribe en `app_cont_operacion_gasto`, que **no existe** en ninguna base. El cliente captura el error, muestra «omitida exitosamente» y la recepción vuelve a aparecer.

### G6. Elegir una categoría principal guarda otra cosa · alto
Las categorías principales son seleccionables con valor `cat_N`. En el alta manual ese valor no se puede convertir y se guarda la subcategoría 1, **Alquileres**. En pendientes da error.

### G7. Contadores y fechas no cuadran · medio
- La RPC de conteo solo reconoce a vendedores y auditores. A un dueño o gerente que no sea vendedor lo rechaza, y el respaldo cuenta solo recepciones.
- El filtro compara fecha y hora contra el día a medianoche: **se pierde el último día**, y «Hoy» sale prácticamente vacío.

### G8. Otros · medio
- Una consulta por recepción y hasta dos por egreso. La tienda 234 tuvo 329 recepciones en 30 días.
- Los errores se convierten en lista vacía: un fallo se ve igual que «no hay gastos».
- Sin tienda seleccionada se usa la tienda 1.
- La pantalla de Gastos no comprueba el permiso `financial.edit`: un auditor ve el alta.
- No reacciona al cambio de tienda ni permite elegir la fecha del gasto.
- El alta no tiene protección contra doble pulsación.

### Trampa latente
`trg_registrar_gasto_post_recepcion` está activo sobre los cambios de estado. No actúa porque busca el tipo de operación `compra` y el real es `Recepcion`. **Si alguien corrige ese nombre, con G1 presente, dejarían de poder completarse las recepciones.**

## 4. Problemas en Dashboard y Reportes

| # | Problema | Severidad |
|---|---|---|
| R1 | Gastos operativos, administrativos y financieros siempre muestran 0: el servicio no devuelve esos campos | Alta |
| R2 | «Rotación de inventario» siempre muestra 0,0x, porque nadie la calcula | Media |
| R3 | El gráfico resta el costo de ventas a los gastos, aunque los gastos no lo incluyen | Media |
| R4 | `createBudget` no tiene llamador, y el aviso remite a una pantalla que no lo ofrece | Alta |
| R5 | `requestExpenseApproval` no tiene llamador; aprobar solo cambia el estado | Alta |
| R6 | El filtro del historial construye la consulta filtrada y ejecuta otra sin filtro | Baja |
| R7 | La «utilidad» mensual de tendencias es ventas menos gastos, sin costo de ventas | Alta |
| R8 | Importes tipados como `double`: un entero en la respuesta puede romper el dashboard en Android | Media |
| R9 | «Margen bruto» muestra el margen neto | Media |
| R10 | `fn_fin_guardia` rechaza al auditor, aunque la ruta se lo permite, y acepta al almacenero | Media |

## 5. Dinero que sale y Finanzas no ve

| Salida | Dónde vive | ¿Llega a Gastos? |
|---|---|---|
| Egresos del TPV | `app_dat_entregas_parciales_caja` | Solo a mano, desde Pendientes |
| Gastos del fondo de inversión | `fdi_dat_movimiento`, tipo `gasto` (2 en main) | No |
| Extracciones bancarias | `dep_dat_*` | No |
| Pagos a proveedores e importadora | `prv_dat_*`, `imp_dat_*` | No; aparecen como compromisos |
| Salarios de RR. HH. | Informe de asistencia | No |

### No todo egreso es un gasto
Motivos más repetidos en main, últimos 180 días:

| Motivo | Veces | Naturaleza |
|---|---|---|
| «usd # x #» y «compra # usd x #» | 133 | Compra de divisa |
| «para depositar» y «deposito» | 89 | Traslado de dinero |
| «venta de panel solar cobrado en usd» (variantes) | 79 | Ajuste de cobro |
| Salarios y custodios (variantes frecuentes) | Más de 300 | **Gasto real** |

Contarlos todos como gasto falsearía la utilidad. El uso está concentrado: 310 egresos en 30 días, en tres tiendas (235, 177 y 234).

## 6. Seguridad

| # | Main | Newa |
|---|---|---|
| S1 | **Sin RLS** en gastos, asignaciones, historiales, log, márgenes, egresos procesados y entregas de caja; `anon` puede leer e insertar | RLS activa y `anon` sin acceso |
| S2 | No aplica | La política es `true`: cualquier usuario autenticado accede a los gastos de **cualquier tienda** |
| S3 | Categorías y centros de costo editables por cualquier usuario autenticado | Igual |
| S4 | Supervisor y auditor pueden aprobar gastos y cambiar presupuestos llamando a la API | Igual |

## 7. Diferencias entre main y newa

- La estructura de las tablas de gastos es la misma, y también sus triggers y funciones.
- Newa no tiene categorías ni subcategorías: hay que sembrarlas para poder probar.
- Los id de tipos de costo **no coinciden** (Importadora es 2 en main y 3 en newa). El cliente usa el id 1 por defecto, que en main no existe.
- Los permisos difieren (S1, S2). La migración debe dejar ambas bases iguales.

## 8. Límites de esta revisión

- No se cambiaron datos ni se probó la app en un dispositivo. La única escritura fue la prueba fallida de G1 en newa.
- La clasificación de egresos se basa en texto libre y es orientativa.
- `docs/specs/SPEC-ventiq-admin.md` (línea 231) está desactualizado: dice que el dashboard usa cifras de ejemplo, y eso ya se retiró.
