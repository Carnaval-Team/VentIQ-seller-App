# Precios de venta

- El precio actual se resuelve por vigencia usando CURRENT_DATE del servidor y el ID mayor por producto/variante. NULL y 0 representan la variante base.
- Usar `app_v_precio_venta_vigente` para variantes y `app_v_precio_venta_base_vigente` para precios base. No sustituir consultas históricas por estas vistas.
- La edición base usa `fn_guardar_precio_venta_base`, con permisos de dueño/gerente/superadmin y bloqueo por producto. No reintroducir selección por created_at ni escrituras alternativas tras errores de permisos.
- Migraciones: primero `ventiq_admin_app/lib/sql/fix_trg_convert_price_update_to_insert.sql`, después `ventiq_admin_app/lib/sql/precio_venta_vigente.sql`. Deben aplicarse antes de desplegar el cliente que consume las vistas/RPC nuevas. No asumir que ya están instaladas en un proyecto remoto.
- `ventiq_admin_app/lib/sql/verificar_precio_venta_vigente.sql` contiene verificaciones de solo lectura para después de la migración. Su primer bloque usa datos ficticios y se puede ejecutar independientemente.
- No recalcular ventas, pagos, costos ni liquidaciones históricas al cambiar la gestión del catálogo.
- El TPV reutiliza el pipeline de productos existente para offline. Invalidar detalles en memoria después del merge de productos; no borrar órdenes pendientes ni crear otro catálogo offline.

## Tienda demo (fn_crear_tienda_demo)

- `sql_updates/fn_crear_tienda_demo.sql` crea una tienda completa y activada (`estado_onboarding='activa'`, `es_prueba=true`) para demos de admin y TPV: usuarios Auth reales (insert directo en `auth.users`/`auth.identities` con `crypt`; si el email ya existe solo se vincula cuando la contraseña coincide con `encrypted_password`, si no falla con 23505), dueño+gerente, trabajador-vendedor con TPV, almacén+zona (`id_tipo_layout=1`), catálogo con precios vigentes y stock `origen_cambio=1`, fondo de caja CUP (`dep_dat_banco.id_moneda=2`, única predeterminada por tienda), tasa USD→CUP (`tasa_cambio_extraoficial` 2→1) y suscripción gratuita vía `fn_asignar_suscripcion_gratuita`. `SECURITY DEFINER` con `search_path = pg_catalog, public, auth, extensions`; con sesión solo `app_dat_superadmin` activo, desde SQL editor/service_role pasa directo (anon/authenticated no tienen GRANT).
- Verificado contra el esquema real de main: `app_dat_tienda.es_prueba/estado_onboarding/activada_en/tipo_negocio`, `dep_dat_banco.es_predeterminada_fondo_caja` (índice único por tienda), `tasa_cambio_extraoficial.usar_precio_toque`, `app_dat_layout_almacen.id_tipo_layout` NOT NULL. Los MCP de Supabase son de solo lectura: la creación y ejecución hay que correrla en el SQL editor del dashboard (o `psql`); los MCP solo sirven para verificar después.
- Cada corrida crea una tienda nueva (los usuarios se reutilizan por email). No re-ejecutar para "actualizar": crear otra o parametrizar `p_productos`.

## Verificación focalizada

Desde `ventiq_admin_app`:

`flutter test --no-pub test/precio_venta_contract_test.dart test/precio_venta_sql_contract_test.dart test/app_compile_test.dart test/sales_totals_summary_test.dart`

Desde `ventiq_app`:

`flutter test --no-pub test/home/product_detail_price_cache_test.dart test/home/product_detail_phase5_test.dart test/home/app_compile_test.dart`

Las pruebas de contrato SQL inspeccionan el archivo de migración; no sustituyen su validación de ejecución en PostgreSQL.

## Sincronización del TPV

- Toda subida o escritura de la cola local en `AutoSyncService` pasa por `_enExclusiva`, que espera a la sincronización activa en vez de descartarla. No reintroducir un `_isSyncing` asignable ni vías que llamen a los `_sync*` privados sin el bloqueo. Las pantallas piden `subirPendientes()` y consultan `contarPendientesSubida()`.
- El cierre de un turno de la cola solo se envía cuando sus ventas y egresos ya subieron; un estado de turno ilegible nunca cuenta como cerrado; las ventas de turnos sin apertura en el servidor solo las sube la cola. Escribir `pending_operations` con `reemplazarPendingOperations`, no con la lista leída al inicio.
- Verificación desde `ventiq_app`: `flutter test --no-pub test/sync_unificado_test.dart test/offline_sale_sync_contract_test.dart test/home/app_compile_test.dart`.

## Cobro por líneas multimoneda

- El checkout permite distribuir pagos independientemente de los medios asignados a los productos; redistribuir el cobro no recalcula sus precios. Con desglose editado, usar las mismas líneas en `Order.pagos` online y `desglose_pagos` offline, no reconstruirlas desde los ítems.
- En `producto-v1` (incluidas las órdenes que `ContratoVentaOperacion` convierte al enviar) el cobro sale de `seleccion.idMedioPago` de cada línea y `fn_m01_registrar_pagos_v1` exige medio y moneda iguales a los de la línea. El desglose editado se lleva a las selecciones con `CobroV1Medios.aplicar` (online y offline) antes de enviar; guardarlo solo en `Order.pagos` hace que la venta salga en efectivo. Cada línea se cobra con un solo medio en su moneda: un desglose que parte un producto o usa otra moneda se rechaza, no se aproxima.
- Verificación desde `ventiq_app`: `flutter test --no-pub test/cobro_v1_medios_test.dart test/checkout_payment_lines_test.dart test/multimoneda_core_test.dart test/descuento_multimoneda_test.dart test/order_usd_payments_test.dart test/payment_currency_amounts_test.dart test/home/app_compile_test.dart`.
- Las pruebas locales no sustituyen una venta real, su sincronización remota ni la impresión física del ticket.
- Las tarjetas y el detalle de órdenes `producto-v1` muestran `TicketV1.totalesNativos`; su equivalente CUP usa el snapshot de cada línea, no la tasa actual ni el total escalar persistido. Esto también aplica a órdenes restauradas offline.
- El contador compartido valida las líneas `producto-v1` en su moneda nativa, excluye transferencias/pendientes y conserva conteos al cambiar de moneda. No compensar faltantes de una moneda con sobrantes de otra.
- Pruebas del contador y listado: desde `ventiq_app`, `flutter test --no-pub test/bill_count_dialog_test.dart test/order_card_totals_test.dart test/preorder_totales_moneda_test.dart test/home/app_compile_test.dart`.
- La factura PDF del cliente sigue el formato de la factura de operación del Admin (`ExportService.exportOperationInvoicePdf`): diálogo intermedio de columnas → `OrdersScreen.buildCustomerInvoicePdf` (`lib/utils/customer_invoice_pdf.dart`) → «Guardar en dispositivo / Compartir» (`file_picker` 8.3.7, igual que Admin; web descarga). Encabezado de tienda, bloque «Cliente» (nombre/teléfono o «Cliente Final»), tabla y fila de totales; si `Order.descuento` tiene `monto_descontado > 0`, resumen Subtotal CUP − descuento = «Total a pagar CUP». Sin totales por moneda ni aditamentos. La opción «Incluir pies de firma» añade «Elaborado por» y «Recibido por» (firma, Nombre y Apellidos, Cargo, CI, Fecha) como bloque indivisible. Los bloques comunes (`InvoicePdfSections`) son la misma maqueta que `ventiq_admin_app/lib/utils/invoice_pdf_sections.dart`: cambiar los dos a la vez. Sin consultas remotas: orden persistida + `getStorePrintInfo`; CUP por snapshot de cada línea, USD nativo en líneas USD y, para las demás, la tasa del snapshot USD de la orden o la cacheada en su fecha (`_orderFallbackRate`); sin tasa, «-». El login cachea también dirección, ubicación y teléfono; caché vacío permite generar sin esos datos opcionales. Verificación: `flutter test --no-pub test/customer_invoice_offline_test.dart test/home/app_compile_test.dart`.

## Exportación de inventario con precios (admin)

- `InventoryExportDialog` decide por rol con `PermissionsService.puedeExportarInventarioConCostosPara` (costo, ganancia y %: Dueño y **Auditor**) y `puedeExportarInventarioConPrecioVentaPara` (precio de venta: Dueño, Gerente y Auditor). Es una excepción acotada a esa exportación: `canViewGanancias` sigue siendo solo del Dueño en el resto de la app. Verificación: `flutter test --no-pub test/ganancias_role_gate_test.dart test/app_compile_test.dart`.
- «Exportar IPV» (Stock → Acciones) es el mismo diálogo con `ipv: true`: solo Dueño y Gerente (`puedeExportarIpvPara`). Añade la columna «Disponible» = inicial + entradas (`ExportService.disponibleInventario`) entre Entradas y Extracciones en Excel y PDF. «Incluir Precios» viene marcado y solo se ofrece al Dueño (`puedeVerPreciosIpvPara`); el Gerente exporta solo movimientos, sin ninguna columna de precio.

## Factura de operación del admin

- `InventoryOperationsScreen` → diálogo de columnas (+ «Incluir pies de firma») → `ExportService.exportOperationInvoicePdf`. El bloque «Cliente» sale de `operationInvoiceCustomerLines` (`cliente_info` o, sin ficha, `resolveOperationClienteNombre`); sin cliente no se pinta. En ventas, el descuento sale de sus pagos (`importe_sin_descuento` − `monto`, pasados a CUP con `monto_cup_equivalente` o la tasa del pago) con `operationInvoiceDiscount`; un pago sin forma de pasarlo a CUP no se cuenta. Fuentes Roboto vía `ThemeData.withFont` (las pruebas pasan Helvetica).
- Verificación desde `ventiq_admin_app`: `flutter test --no-pub test/operation_invoice_test.dart test/app_compile_test.dart`.

## Catálogo del admin

- En el admin, `especial` pertenece a `app_dat_categoria_tienda`, no a la subcategoría ni al nomenclador global de categorías. El diálogo combinado del alta de productos envía el valor a `ProductService.createCategoria`. Verificación desde `ventiq_admin_app`: `flutter test --no-pub test/add_product_category_special_test.dart test/app_compile_test.dart`.

## Pendientes producto-v1

- En pendientes `producto-v1`, `es_pagada=false` no equivale a cuenta por cobrar: esa clasificación usa la selección explícita pendiente. El alta diferida (`fn_m01_registrar_orden_pendiente_v1`) no registra dinero; `cobro_diferido=true` se conserva en su solicitud original. Confirmar (`fn_m01_confirmar_orden_pendiente_v1`) cobra el total acumulado si no hubo abonos reales, o su diferencia si los hubo, y completa atómicamente. El sync no debe fabricar recibos desde las selecciones. Requiere `sql_updates/fn_m01_pendientes_cobro_al_confirmar_v1.sql` y cliente recompilado; la propuesta anterior de saldo queda sustituida. Las v1 anteriores sin evidencia requieren revisión, nunca reinterpretación automática de pagos. No asumir instalación en main ni degradar a confirmación legacy.
- Ese cobro de saldo es solo online. Persistir solicitud/UUID antes de enviar y reutilizarlos si se pierde la respuesta, incluso si el detalle cacheado está incompleto; no solicitar dinero ni conteo de nuevo al reintentar. Para un cobro nuevo, una lectura v1 incompleta conserva su versión y bloquea hasta recargar. `BillCountDialog.expectedNativeCash` recibe solo el efectivo pendiente por moneda.
- La ruta v1 usa `PendingOrderEditV1` y `fn_m01_editar_orden_pendiente_v1`, sin fallback a la edición legacy. La ruta antigua se conserva para órdenes antiguas y tiendas con el flag apagado; no convierte órdenes ni aplica cobros nuevos implícitamente.
- La edición de una orden sincronizada requiere conexión. Las líneas existentes usan sus snapshots; las añadidas tienen identidad, moneda, precio nativo, medio y tasa propios. Una línea v1 retirada con cantidad cero no debe hacer que el lector degrade el resto de la orden a legacy.
- La propuesta SQL añade la RPC y un helper privado de restitución por traza; también serializa cobro y edición con un bloqueo de la operación, verificando antes el hash del cuerpo de cobro revisado. Los contratos Dart solo inspeccionan el texto SQL. La ejecución PostgreSQL se prueba en newa mediante `sql_updates/probar_edicion_pendiente_v1_rollback.sql`; concurrencia de dos sesiones y pruebas en dispositivo son puertas separadas, no cubiertas por ese harness.
- Verificación de edición/cobro pendiente desde `ventiq_app`: `flutter test --no-pub test/pending_order_edit_v1_test.dart test/pending_order_payment_v1_test.dart test/order_detail_payment_scroll_test.dart test/m01_r13_r16_sql_contract_test.dart test/bill_count_dialog_test.dart test/offline_pending_order_detail_test.dart test/rpc_m01_test.dart test/order_product_summary_test.dart test/home/app_compile_test.dart`. El harness SQL ampliado debe probarse aparte en newa con ROLLBACK.

## Servicios e inventario

- Al crear servicios o elaborados desde el admin, `crearInventarioInicialProducto` registra cantidad 1 en una zona por almacén de la tienda usando la presentación base. No duplicar por zona ni habilitar inventario si falla el guardado de la receta. El alta no exige stock de ingredientes ni los descuenta: la disponibilidad real se comprueba al crear la orden. Los productos físicos normales no reciben inventario artificial.
- Recepción usa `ProductSearchType.reception`: excluir servicios antes de paginar, también al buscar por texto. Otros selectores conservan los servicios.
- En preorden, los ingredientes de servicios se verifican en el almacén del TPV con `exigirAlmacen: true`; no usar stock global ni interpretar errores como receta vacía. Offline sin receta o sin alcance de almacén verificado bloquea la operación.
- Pruebas admin: `flutter test --no-pub test/service_inventory_test.dart test/app_compile_test.dart`.
- Pruebas vendedor: `flutter test --no-pub test/service_ingredients_warehouse_test.dart test/home/app_compile_test.dart test/home/product_detail_phase5_test.dart test/venta_ingredient_consumo_test.dart`.
- En Windows, si el wrapper Bash de Flutter no produce salida, ejecutar `flutter.bat` desde PowerShell.

## Receta por presentación

- Una línea de receta se captura en **una presentación** del ingrediente: `app_dat_producto_ingredientes.id_presentacion` (FK a `app_dat_producto_presentacion.id`, la fila del producto). `cantidad_necesaria` sigue guardando lo que tecleó el usuario («30 Gramo»); lo que descuenta y compara el inventario es la **unidad base**, y se obtiene con `fn_cantidad_en_base(p_id_presentacion, p_cantidad)` — el id va **primero**. Sin presentación (`NULL`, `'und'`, `'un'`) devuelve la cantidad intacta: ese es el contrato de las recetas heredadas.
- `unidad_medida` es solo texto informativo y **no** entra en ningún cálculo. No deducir el factor de ahí.
- El motor es `fn_obtener_ingredientes_recursivos` y `fn_ingredientes_con_parada_tanda`; `fn_cantidad_en_base` ya está aplicado en los dos, más en las devoluciones de estado, `fn_costo_ingredientes_producto` y los siete reportes de costo. Si se añade un consumidor nuevo de `cantidad_necesaria`, tiene que convertir igual o medirá 400× de más en una receta en gramos.
- La **base de la cadena de presentaciones no tiene que ser el último nivel**. Un producto puede inventariarse en paquetes y usarse en gramos (`Unidad` base + `Gramo` sub-unidad); los validadores del motor v2 aceptan la base en cualquier posición. La regla es «existe un único nivel con `factor_rel = 1`», no «el último es la base». Eso incluye la **cantidad fraccionaria**: pedir `0.1 Unidad` (50 g de un paquete de 500 g) se permite porque la presentación pedida es la base; antes se comparaba con «el último nivel». Migraciones `supabase/migrations/20261210110000_cadena_base_no_ultima.sql` (`fn_ingrediente_base_alcanzable` + las tres reglas de `fn_planificar_entrega_fisica_v2`) y `20261210111000_cadena_base_fraccionario.sql` (la cuarta: cantidad pedida). Si se re-crea cualquiera de las dos funciones desde una copia anterior, la venta vuelve a fallar con `INVALID_PRESENTATION_CHAIN`, `NON_FRACTIONABLE_QUANTITY` o `NON_INTEGRAL_ADJACENT_FACTOR` en todo plato cuyo ingrediente esté en gramos.
- En el cliente TPV, cada fila de receta lleva `cantidad_necesaria` (para mostrar) y `cantidad_en_base` (para calcular). Todo cálculo de stock, reserva o descuento usa `cantidad_en_base`. `expandirReceta` convierte **antes** de multiplicar, para que un sub-elaborado comprado en bolsas no infle la receta del hijo.
- Los reportes de ventas del Admin obtienen la receta con `fn_receta_hojas_base(id_producto)`: ingredientes finales, recursiva y ya en unidad base (`id_presentacion` NULL). No volver a unir `app_dat_producto_ingredientes` a un solo nivel: un sub-elaborado sin `precio_promedio` cuenta 0 y el costo no coincide con Precios de productos (`sql_updates/fix_reporte_ventas_costo_receta_recursivo.sql`).
- Al re-crear una función existente, repetir sus `DEFAULT`: `pg_get_function_identity_arguments` los oculta (`pg_get_function_arguments` sí los muestra) y `create or replace` falla con `42P13` si desaparecen.
- Plan y bitácora con las desviaciones: `docs/planes/recetas/receta-por-presentacion.md`. Verificación: `sql_updates/verificar_receta_por_presentacion.sql`, `verificar_devoluciones_costos.sql`, `verificar_reportes_receta.sql` y `fase5_receta_presentacion.sql`.
- Pruebas: admin `flutter test --no-pub test/service_inventory_test.dart test/receta_por_presentacion_sql_contract_test.dart test/app_compile_test.dart`; vendedor `flutter test --no-pub test/elaborado_recipe_expand_test.dart test/service_ingredients_warehouse_test.dart test/home/product_detail_phase5_test.dart test/home/app_compile_test.dart`.

## Recepciones financiadas con el fondo

- La financiación directa usa `fn_fdi_registrar_recepcion`: varias fuentes cuenta/medio/moneda, importes nativos y `tasa_a_ref` (moneda de factura por una unidad de moneda origen). La suma de los equivalentes redondeados por fuente debe cubrir exactamente la factura. Las inversiones existentes ya retiraron dinero: amortizarlas no vuelve a descontar saldos.
- La RPC crea inversión, movimientos, recepción y vínculo en una transacción, bloquea saldos y conserva una clave por formulario para reintentos. No sustituirla por llamadas separadas ni reintentar mediante la recepción sin financiación cuando falle.
- Migración aditiva: `ventiq_admin_app/lib/sql/fondo_inversion_financiar_recepcion.sql`. Requiere el esquema FDI y la firma de recepción del parche `fondo_inversion_recepcion_patch.sql`; valida las dependencias al iniciar. No asumir que está desplegada. La cancelación conserva la política existente del módulo: desvincula y recalcula la inversión, sin devolver automáticamente dinero al fondo.
- Verificación desde `ventiq_admin_app`: `flutter test --no-pub test/fdi_recepcion_test.dart test/fdi_recepcion_rpc_test.dart test/fdi_liquidacion_dialog_test.dart test/service_inventory_test.dart test/app_compile_test.dart`. Las pruebas SQL de contrato no sustituyen una ejecución transaccional en PostgreSQL.

## Pase newa → main: recepciones, turnos y firmas

- Cancelar o devolver una recepción (`fn_registrar_cambio_estado_operacion_mejorado`, estados 3 y 4) no borra filas de `app_dat_inventario_productos`. Sin movimientos posteriores devuelve la cantidad con un movimiento compensatorio (`origen_cambio` 4 o 5). Si algún producto ya se usó, devuelve `RECEPCION_INVENTARIO_USADO` con `productos_con_problema` y no cancela nada; Admin lo muestra. No publicar ese cliente contra un proyecto sin `sql_updates/fix_cambio_estado_operacion_mejorado_recepcion.sql`. No revierte costos.
- Una venta pertenece al turno por rango de ids de operación cuando el turno tiene `id_operacion_cierre`. Sin él, por fecha de cierre (o `now()` si está abierto) y sin pasar de la apertura siguiente del mismo TPV y vendedor (`sql_updates/fix_reporte_ventas_por_turno_sin_cierre.sql`).
- En el pase manda el cuerpo de main salvo donde una decisión documentada diga otra cosa (`docs/plan-multimoneda/comparacion_funciones_newa_main.md`). No copiar de newa los cuerpos de las 16 funciones donde main está más nueva, ni copiar a newa lo que solo main tiene (trigger `trg_bloquear_operaciones_maria`, WhatsApp, referidos). `buscar_producto_por_codigo_barras_v3` resuelve el precio por ID mayor, no por fecha.
- Al promover M01, los baselines `md5` de los preflight de los scripts 14, 17 y 56 se regeneran contra main. `fn_fdi_crear_liquidacion` debe quedar solo con la firma de 11 parámetros (Admin siempre manda `p_repartir_igual`).
- Todo defecto que aparezca probando en newa (síntoma, causa, arreglo, script y si existe en main) se anota en `tasks/hallazgos_pruebas_newa.md` al momento; no se pasa a main nada con filas «pendiente». El plan de promoción está en `tasks/plan_promocion_main.md` (nombres `_m01` para funciones con cambio de contrato, expansión → clientes → contrato).
- Estado, orden y pendientes: `tasks/plan_sync_newa_main.md` y `tasks/plan_admin_multimoneda.md` (sección «Estado al 2026-11-19»). Verificación desde `ventiq_admin_app`: `flutter test --no-pub test/sync_newa_main_sql_contract_test.dart test/app_compile_test.dart`.

## Pagos del superadmin

- En `ventiq_superadmin`, la vista Pago a Inventtia separa Resumen, Licencias, Carnaval App y Agentes. El total vendido de Carnaval descuenta `excluidoCup`; su 1% se muestra como importe CUP sin cambiar las reglas del reparto. Los filtros recargan al cambiar; ignorar respuestas de cargas anteriores.
- Verificación focalizada desde `ventiq_superadmin`: `flutter test --no-pub test/pago_inventtia_resumen_test.dart`.


## Costo promedio al completar recepciones

- Completar una recepción **manualmente** (estado 2) debe actualizar `app_dat_producto_presentacion.precio_promedio` desde `recepcion_productos.precio_unitario`. Excepciones que NO actualizan costo: motivo 2 (transferencias), envíos de consignación `tipo_envio = 2` (devolución) y operaciones en `app_dat_operacion_transferencia` — lo decide `fn_es_operacion_sin_actualizar_precio_costo`.
- La actualización ocurre **server-side** dentro de `fn_completar_recepcion_operacion` (misma transacción que contabiliza inventario), llamando `fn_actualizar_precio_promedio_recepcion_v2_m01` con el payload reconstruido desde `app_dat_recepcion_productos`. El resultado viaja en el campo `precio_costo` de la respuesta; no debe tragarse el error en el cliente.
- Migración: `sql_updates/fn_completar_recepcion_operacion_precio_costo.sql`. Reparación de recepciones históricas sin costo: `sql_updates/reparar_precio_costo_recepciones_sin_costo.sql`.
- Completar una recepción por cualquier otra vía (`fn_registrar_cambio_estado_operacion*`, insert directo a `app_dat_estado_operacion`) contabiliza o no inventario pero nunca el costo — prohibido para recepciones manuales.
- `precio_promedio` alimenta `app_dat_precio_costo` vía el trigger `trg_registrar_precio_costo`; un precio NULL/0 deja al producto sin costo de referencia (caso medido: 24 productos en tienda 196, p. ej. op 192359).

## Costo aterrizado en la recepción

- El aterrizado **no** se guarda en `app_dat_recepcion_productos.precio_unitario` (esa columna es el costo de factura): va en `costo_real` = factura + Σ adicionales / cantidad. `precio_promedio` sigue siendo del completar (`_v2`). Poner el aterrizado en `precio_unitario` duplica el adicional, porque `_v2` suma factura + filas de costo.
- `costo_real` se escribe al crear la recepción con costos (`fn_fdi_recepcion_con_costos`), al repartir el aterrizaje (`fn_fdi_compra_repartir_aterrizaje`) y dentro del vínculo compra↔recepción (`fn_fdi_compra_vincular_recepcion`), que aterriza en la misma llamada y devuelve el resultado en `aterrizaje`. El cliente ya no hace la segunda RPC: solo la usa si el servidor no trae el campo.
- `fn_fdi_compra_repartir_aterrizaje` no puede borrar filas que no escribió: si no hay cargo ni ajustes capitalizables sale con `sin_cargo` **sin** `DELETE`, y el `DELETE` se acota a `id_ajuste` o al tipo Importadora del vínculo. Medido: reaterrizar la compra 113 devolvía el costo de 2,20 a 2,00.
- Migración: `ventiq_admin_app/lib/sql/compra/18_costo_real_en_recepcion.sql` (+ `_rollback.sql`), aplicada solo en newa. No asumir que está en main.
- Verificación desde `ventiq_admin_app`: `flutter test --no-pub test/aterrizaje_recepcion_test.dart test/costo_real_recepcion_sql_contract_test.dart test/app_compile_test.dart`.
- El detalle de la operación de recepción **explica** su costo final: `detalles.items[].costos` con `{denominacion, monto_usd, monto_unitario}` (importe TOTAL de la línea y su unitario, sin filas revertidas) y `detalles.compra` con `{id_compra, numero_compra}`. Lo pinta `InventoryOperationsScreen` («Compra: #N» y «Incluye: Importadora 5,000.00 USD (0.20/u)»). Migración: `lib/sql/compra/19_recepcion_detalle_costos.sql` (+ `_rollback.sql`).
- Los scripts 18 y 19 normalizan CRLF→LF antes de anclar: **main guarda los cuerpos con CRLF** y sin normalizar las anclas fallan (fue el error real al intentar aplicarlos en main). También son idempotentes: si el parche ya está, salen sin tocar nada.
- Verificación del detalle desde `ventiq_admin_app`: `flutter test --no-pub test/recepcion_detalle_costos_test.dart test/recepcion_detalle_costos_sql_contract_test.dart test/app_compile_test.dart`.
- **Financiación de los costos de la compra (decisión del dueño, 2026-12-17).** El ajuste de una compra se guarda con `origen_pago = 'fondo'` en los **dos** modos: «fondo» significa «lo financia la fuente de la compra» — el fondo en modo `fondo`, los aportes en `inversores`. `fn_fdi_compra_recalcular` sólo suma a `total_financiado` los ajustes `fondo`, así que derivar `externo` en modo inversores dejaba el costo sin financiar (medido: compra 115, Seguro 5.000, aportes 50.000 y liquidación con costo de 55.000). R8 (`fn_fdi_cargo_solo_fondo`) dejó de bloquear `fondo` **sólo** para `fdi_dat_compra_ajuste`; el cargo de la **recepción** sigue sin admitirlo. Migración: `lib/sql/compra/20_ajustes_compra_financiados.sql` (+ rollback); reparación de datos: `21_reparar_ajustes_externos_inversores.sql` (devuelve la compra a `creada`, sube `total_financiado` y **no inventa aportes**: deja el faltante visible). Verificación desde `ventiq_admin_app`: `flutter test --no-pub test/costos_compra_inversores_sql_contract_test.dart test/app_compile_test.dart`.

## Devolución de capital en liquidaciones FDI

- El capital se devuelve en las monedas en que se cobraron las ventas del período, en la proporción de cada una y con la tasa de la venta (`_fdi_distribucion_monedas_venta`), no en la moneda del aporte. Cada inversor recibe según su % en la línea de compra. El pendiente se descuenta con `monto_equivalente_aporte` (moneda del aporte); las filas viejas sin ese campo usan `monto`.
- Hay una fila de `fdi_dat_inversor_devolucion` por aporte **y moneda**: los índices únicos llevan `moneda`.
- El capital por unidad incluye los ajustes de compra financiados (`fdi_v_aporte_linea` los reparte por línea) y los costos de recepción (`fdi_v_recepcion_costo_pendiente`), también en la liquidación general. Si se quita uno, Vendido ≠ Inversión + Ganancia.
- Con capital por inversor, la ganancia de cada moneda es lo vendido menos el capital de esa moneda; no usar la ganancia del reporte (precio promedio), que no coincide con el costo de las compras. `fn_fdi_crear_liquidacion` rechaza `LIQUIDACION_EXCEDE_VENDIDO`. `monto_inversion` del detalle queda en 0 con inversores: leer el capital de `fdi_dat_inversor_devolucion` (`fn_fdi_liquidaciones` ya lo hace) y no escribir esa columna.
- La ganancia repartida va en **enteros** en los dos modos (igual y por %): `fn_fdi_repartir_ganancia` trunca a unidades y `fn_fdi_crear_liquidacion` guarda la diferencia como `remanente` del inversor de mayor %, que se le paga con su reparto. Coincide con `repartirGanancia` del cliente. Los cuerpos de `compra/01_motor_dinero.sql` y `sql_updates/fix_fdi_reparto_ganancia_retirada_cero.sql` truncan a centavos: si se re-aplican después de `19_reparto_ganancia_enteros.sql`, vuelven los centavos.
- Scripts `ventiq_admin_app/lib/sql/devolucion_capital/13_*` a `19_*`, aplicados solo en newa. Main no tiene el módulo; el pase y los hallazgos están en `tasks/plan_sync_newa_main.md` y `tasks/hallazgos_pruebas_newa.md` (L1–L7).

## Multitienda (superadmin)

- La relación principal↔secundaria vive en `app_dat_tienda.id_tienda_principal` (migración `ventiq_superadmin/SQL/tienda_multitienda.sql`, debe aplicarse antes de usar el tab). Se gestiona en el tab Multitienda de Pago a Inventtia vía `TiendaGrupoService`; no hay cadenas (una secundaria no puede ser principal).
- Las secundarias no se listan como clientes independientes: el reparto las colapsa en la principal (`InventtiaRepartoService.agruparCobros`; el grupo cobra solo por la licencia de la principal, la secundaria no suma) y Licencias solo lista la principal con nota de sus secundarias. Renovar la licencia de la principal propaga plan/vencimiento/estado a la suscripción vigente de cada secundaria; el bloque de propagación por gerente del plan Pro se mantiene aparte.
- Verificación desde `ventiq_superadmin`: `flutter test --no-pub test/multitienda_agrupacion_test.dart test/pago_inventtia_resumen_test.dart`.

## Navegación del Admin

- Los menús laterales se montan con `endDrawer` y se abren con `openEndDrawer` / `EndDrawerButton`, no con `drawer`. `AdminDrawer` es el menú general; `HRDrawer` conserva las opciones específicas de Recursos Humanos.
- `DrawerMenuService` precarga las opciones visibles por usuario y tienda en login, restauración de sesión y cambio de tienda. No consultar permisos ni configuración remota desde el `build` del drawer. La caché de visibilidad no sustituye a `NavigationGuard` al navegar.
- Verificación desde `ventiq_admin_app`: `flutter test --no-pub test/drawer_menu_test.dart test/app_compile_test.dart test/compra_ayuda_tutorial_test.dart test/store_registration_dueno_tutorial_test.dart`.

## Cierre de sesión del Admin

- «Recordarme» solo precarga email y contraseña en el formulario de login. `UserPreferencesService.clearUserData` conserva esas credenciales, pero borra sesión, tienda, roles y suscripción. `AuthService` nunca usa credenciales guardadas para reautenticar automáticamente; `ensureValidSession` solo valida o refresca una sesión Supabase existente.
- Verificación desde `ventiq_admin_app`: `flutter test --no-pub test/admin_session_persistence_test.dart test/auth_session_guard_contract_test.dart test/drawer_menu_test.dart test/app_compile_test.dart`.

## Combustibles por isotanque

- Un producto `es_combustible` es un producto físico simple: el alta bloquea Elaborado, Servicio y Paquete y fuerza Inventariable (`ReglasCombustible` en `lib/utils/reglas_producto_combustible.dart`). No reintroducir la lógica en el widget.
- El isotanque es **texto libre normalizado** (`fn_combustible_normalizar`: mayúsculas y espacios colapsados), no un catálogo ni una ubicación de almacén. No convertirlo en entidad sin revisar D1 del plan.
- Toda línea de compra de un combustible exige isotanque; la RPC falla con `ISOTANQUE_REQUERIDO` si falta. El isotanque viaja a la recepción, pero **el cliente no lo envía al RPC de recepción**: lo escribe el servidor al vincular (`fn_fdi_compra_vincular_recepcion`), en la misma transacción que el stock.
- El sub-libro (`fdi_dat_combustible_movimiento` / `_venta`) **no sustituye** a `app_dat_inventario_productos`: la recepción y la merma mueven stock por los caminos existentes y el sub-libro guarda la traza del tanque. Si divergen se muestra el descuadre; nunca se corrige solo.
- «Vendido» por isotanque es asignación **FIFO** del servidor (`fn_combustible_asignacion_fifo`), congelada al liquidar. No calcularla en el cliente ni con `origen_cambio` (no identifica el tipo de movimiento).
- La merma es una extracción con motivo «Merma» resuelto por `denominacion`, nunca por id fijo (`fn_combustible_registrar_merma`). Prohibido usar `fn_insertar_ajuste_inventario2` para esto: su motivo es texto libre y no se puede agregar.
- La liquidación por isotanque usa `fn_fdi_crear_liquidacion_combustible`. **`fn_fdi_crear_liquidacion` debe seguir con 11 parámetros**: no añadirle el alcance. El no-solape lo da `fdi_dat_liquidacion_orden.id_operacion_venta` (UNIQUE) y `_fdi_ops_elegibles`; no reimplementarlo.
- `fn_fdi_repartir_ganancia` solo exige dueño y porcentajes al 100 % cuando hay retirada > 0. La salida por retirada 0 va antes de esas validaciones (`sql_updates/fix_fdi_reparto_ganancia_retirada_cero.sql`); si se restaura el cuerpo viejo, una liquidación que solo deposita al fondo vuelve a fallar.
- El stock de combustible anterior a esta función no tiene isotanque: mientras no se use «Asignar existencia inicial», el card muestra descuadre. Es esperado.
- Verificación desde `ventiq_admin_app`: `flutter test --no-pub test/combustible_producto_test.dart test/combustible_compra_form_test.dart test/combustible_recepcion_test.dart test/combustible_tab_test.dart test/combustible_acciones_test.dart test/combustible_liquidacion_test.dart test/combustible_sql_contract_test.dart test/app_compile_test.dart`. En `newa`, `lib/sql/combustible/verify.sql` (76 cheques de solo lectura). El E2E manual está en `docs/planes/combustibles/E2E.md`.

## Importación de productos desde Excel (Admin)

- La categoría y la subcategoría son obligatorias en `ExcelImportScreen`; si la categoría solo tiene subcategorías ocultas se usan esas. `ExcelImportService` envía `id_subcategoria` a `bulk_import_productos_excel`, que la vincula en `app_dat_productos_subcategorias` si pertenece a `id_categoria` (si no viene, usa la primera subcategoría de la categoría). Los productos existentes no se modifican. Migración: `sql_updates/fix_bulk_import_subcategoria.sql`, que parte del cuerpo de main del 2026-11-30. No asumir que está desplegada.

## Imágenes de productos en órdenes del TPV

- `OrderService.loadOrderProductPhotos` reutiliza `getOfflineData()['products']` y consulta las imágenes faltantes en un lote de `app_dat_producto(id, imagen)` solo fuera de modo local. No hacer una consulta de detalle por cada línea ni crear otro catálogo offline. Las miniaturas muestran un marcador si no hay imagen o falla la carga; cachear la URL no garantiza que la imagen esté disponible sin conexión.
- Verificación desde `ventiq_app`: `flutter test --no-pub test/order_product_summary_test.dart test/order_card_totals_test.dart test/offline_pending_order_detail_test.dart test/home/app_compile_test.dart`.
- En pruebas nativas, `getOfflineData` lee SQLite, no el JSON legacy de SharedPreferences. Para pruebas unitarias de imágenes se inyecta `UserPreferencesService` mediante `preferences`.

## Diseño de tarjetas y paneles (admin web)

- Un `Border` no uniforme **no admite** `borderRadius` en `BoxDecoration`: lanza un assert en runtime y la tarjeta queda en blanco (`dart analyze` no lo detecta). El acento va como hijo: `Border.all` uniforme + `Container(clipBehavior: Clip.antiAlias, child: Column([Container(height: 2, color: accent), contenido]))`.
- Un `Container` con `alignment` ocupa todo el ancho disponible; dentro de un `Wrap` convierte un selector segmentado en una columna de pastillas de ancho completo. Para pastillas usar `TextButton` con `minimumSize: Size(0, 28)`.
- `fl_chart` 0.68: el radio total de la dona es `centerSpaceRadius + section.radius`; dimensionar el `SizedBox` a `2 * (centro + anillo)`.
- En escritorio (≥ 1100 px) no montar `AdminBottomNavigation`: la navegación es el `endDrawer` y la barra inferior rompe la densidad.
- Receta completa y checklist en la skill `ventiq-dashboard-ui` (`.dsh/skills/ventiq-dashboard-ui.md`; requiere reiniciar DSH para aparecer en el catálogo). Verificación mínima: `analyze_files` + `test/app_compile_test.dart`; el assert del primer punto solo se ve con hot reload.

## Precios por TPV

- Estado verificado al 2026-12-08 en `docs/_analisis/PRECIOS_TPV_ESTADO_MAIN_NEWA.md`: `app_dat_precio_tpv` (USD, RLS, policies `m01_*`) y sus funciones son idénticos en main y newa; los documentos de multimoneda que dicen lo contrario están desactualizados. Al comparar cuerpos, normalizar `\r` (main guarda CRLF).
- El TPV de venta no aplica precios por TPV: catálogo y detalle leen solo el precio general y nadie llama a `fn_m01_resolver_precio_tpv`. `fn_admin_caja_precio_tpv_offline` es DEFINER sin guardas de rol/tienda; no usarla como modelo.
- El rediseño (listas de precios asignables a TPV) está en `tasks/plan_listas_precios_tpv.md`, con el diseño cerrado (D1–D32) y los casos de prueba en su §7.
- La actualización obligatoria de `ventiq_app` (`app_versiones` + `fn_check_update`) hoy no bloquea: la comprobación del splash se cancela al navegar, Categorías la limita a una cada 3 h y el modo full offline la omite. No contar con ella como barrera hasta implementar el guardián del plan (§4.5).

## Datos mock en el admin (contrato ejecutable)

- `ventiq_admin_app` **no admite** datos inventados en `lib/`: `_getMock*`, `_createTestData(`, `// Mock data` y `// Fallback to hardcoded` están prohibidos y `test/no_mock_data_contract_test.dart` rompe el build si aparecen. La allowlist está **vacía**; no añadir entradas, quitar el mock.
- Un fallback que devuelve datos plausibles impide distinguir "error" de "sin datos". Patrón correcto: `try` → datos; `catch` → error visible con reintento; sin filas → estado vacío explícito (`—`, nunca un cero que parezca medida).
- Si una RPC no existe o falla, el cliente **no** completa la operación por una vía alternativa: se devuelve un error tipado (p. ej. `INVENTORY_COST_NOT_UPDATED` en recepciones) y no se cierra nada.
- Antes de crear una vista o servicio, buscar si el dato ya lo calcula una RPC existente (`pg_proc`). Las pantallas de Marketing/CRM/Finanzas se cablearon reutilizando `fn_analisis_*`, `fn_reporte_ventas_*` y `get_*`; las fachadas nuevas (`fn_fin_*`) solo leen.
- Verificación desde `ventiq_admin_app`: `flutter test --no-pub test/no_mock_data_contract_test.dart test/app_compile_test.dart`.
- Plan e inventario: `docs/planes/vistas-mock/PLAN.md` y `docs/planes/vistas-mock/INVENTARIO.md` (§6.2 lista las RPC aún sin versionar; §7 la deuda viva).

## Alta atómica de extracciones del fondo

- Aplicar `sql_updates/dep_crear_extraccion_atomica.sql` antes de desplegar el Admin. `DepositosBancariosService.crearDeposito` usa exclusivamente esa RPC (SECURITY INVOKER, conserva RLS): extracción, saldo bloqueado e historiales se confirman juntos. No recuperar el alta mediante inserts separados si falla la RPC.
- El formulario conserva `solicitudId` durante sus reintentos; la RPC rechaza cambiar el cuerpo para la misma clave y números ya registrados en la misma cuenta. Los adjuntos van después del commit financiero; se reintentan sobre la misma extracción omitiendo páginas ya guardadas. La clave del formulario no sobrevive cerrar la app; un nuevo formulario con el mismo número se bloquea en vez de descontar otra vez. Los clientes antiguos y otros escritores de saldo siguen siendo un riesgo separado.
- Verificación: desde `ventiq_admin_app`, `flutter test --no-pub test/extraccion_atomica_contract_test.dart test/app_compile_test.dart`. Estos contratos no sustituyen pruebas PostgreSQL de rollback, concurrencia y permisos en newa.

## Entornos Supabase (newa vs producción)

- `mcp__supabase-debug__*` → base de trabajo **newa** (dev). `mcp__supabase__*` → **producción (main)**. No son intercambiables: todo DDL, prueba destructiva o RPC nueva se ejecuta **solo** por `supabase-debug`.
- `current_setting('cluster_name')` devuelve `main` en **ambas** y `current_database()` devuelve `postgres` en ambas: ninguno de los dos sirve para distinguirlas. No usarlos como comprobación de entorno.
- Comprobación fiable antes de escribir: `select (select count(*) from app_dat_tienda)`. Hoy newa tiene ~14 tiendas y producción ~154; si la cifra no encaja con el entorno que crees estar usando, para y confirma con el usuario.
- Producción es **solo lectura** por MCP: los cambios se entregan como archivo SQL y se aplican en el pase newa → main (`tasks/plan_sync_newa_main.md`), nunca ejecutándolos por el MCP de producción.
- Las pruebas Dart de contrato SQL solo inspeccionan el texto del archivo; la ejecución real se valida en newa, con ROLLBACK cuando toca datos.

## Red 2G (ventiq_app)

- Plan y estado: `docs/planes/red-2g/PLAN_RED_2G.md`; medición y presupuestos en `linea-base.md` y `presupuestos.md`. Antes de tocar red, catálogo o fotos, leer el estado.
- **Toda petición pasa por `NetHttpClient`**: se inyecta en `Supabase.initialize(httpClient:)` (`auth_service.dart`). No crear `SupabaseClient`, `http.Client` ni `Image.network` por fuera sin motivo: los deadlines, la telemetría y la clasificación de errores viven ahí.
- **Deadlines por clase de red** en `NetPolicy` (`DeadlinesRed`, `deadlineEscritura`). La clase se **mide** (TTFB y caudal), no se deduce del tipo de enlace. Una escritura vencida se devuelve como «pudo quedar registrada, reenvía la misma», nunca como «falló»; **no** añadir reintentos automáticos alrededor de una escritura de dinero.
- **Conectividad con histéresis** (`EvaluadorEnlace`): dos fallos para declarar caída y nunca si la app habló con el servidor hace menos de 2 sondeos. La sonda corta a 15 s en 2G y sondea cada 90 s.
- **Fotos**: la única puerta es `DataSaverService.permiteImagenesSync` + `ProductThumb` (`lib/widgets/common/product_thumb.dart`). Ahorro activo, 2G o sin red ⇒ no se descarga; el marcador se toca para pedir una. Las listas (Home, líneas de orden, catálogo) no deben volver a `Image.network`. La miniatura se construye con `urlMiniatura` (transformaciones de Storage) y reintenta una vez con la URL original si el add-on no está.
- **Menos viajes**: `SingleFlightCache` para lecturas repetidas (config de tienda 5 min, turno abierto 15 s) e invalidación al escribir. El Home usa `get_home_bundle_tpv_v1` paginado (50 por página, keyset por id) con fallback a las RPC antiguas si la RPC no existe; el SQL vive en `ventiq_app/sql_updates/red_2g/` y **solo está aplicado en newa**.
- **Ritmo del sync**: el temporizador de `AutoSyncService` se reagenda (no `Timer.periodic`), dura 1 min en wifi/4G y 5 min en 2G, lleva jitter ±15 % y **no arranca una pasada si hay una venta en vuelo** (`EscriturasEnVuelo`). No cambiar *qué* se sube ni el orden; eso sigue en `_enExclusiva`.
- Verificación: desde `ventiq_app`, `flutter test --no-pub test/red_2g_contract_test.dart test/red_2g_budget_test.dart test/red_2g_escrituras_contract_test.dart test/red_2g_sql_contract_test.dart test/escrituras_en_vuelo_test.dart test/home/app_compile_test.dart`. Para medir: `tool/red_2g/latency_proxy.dart` (+ `run_journey.ps1`); el móvil se conecta con `adb reverse tcp:8888 tcp:8888` y `--dart-define=NET_PROXY=http://127.0.0.1:8888` (la IP de Wi-Fi del PC puede estar filtrada por antivirus/VPN; no perder tiempo ahí).
