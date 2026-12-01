# Combustibles en compras, recepción e inventario — plan de implementación

**Versión 1.0** · 2026-11-28 · App: `ventiq_admin_app` (SQL en `lib/sql/`, Stitch en el proyecto
`projects/4232822798385486487`). Se apoya en el módulo Compras/Fondo ya en producción
(`docs/planes/fondo-inversion/PLAN.md`) y en el modo servicentro ya desplegado
(`funcionalidad_servicentro/`).

## Objetivo

Un producto marcado **combustible** se captura como tal en el alta (excluyente con los demás
tipos), obliga a indicar su **isotanque** en cada línea de compra, ese isotanque viaja a la
**recepción**, y la tienda gana una pestaña **Combustibles** en Inventario con una tarjeta por
producto que muestra sus isotanques con recibido / vendido / mermado / existencia y valor, más las
acciones **recibir más**, **mermar**, **ver detalle** y **liquidar por isotanque**. La liquidación
por isotanque usa el mismo motor de fondo/ganancia que la global y **no se solapa** con ella: lo
liquidado por un isotanque nunca vuelve a contarse en la liquidación global.

**Non-goals:** cambio alguno en `ventiq_app` (el TPV sigue vendiendo como hoy, sin elegir
isotanque); catálogo de isotanques con capacidad/geometría; merma automática por diferencia de
conteo; recepción de combustible financiada por el fondo; multimoneda nueva; offline del admin;
tocar la firma de `fn_fdi_crear_liquidacion` (debe seguir con 11 parámetros).

## Progress

| Fase | Estado |
|---|---|
| 1. Pantallas Stitch y reglas de layout | done — 4 pantallas `COMPLETE`; `01-ui-stitch.md` escrito |
| 2. Motor SQL: sub-libro por isotanque, FIFO y compra | done — aplicado en `newa`, `verify.sql` 34/34, contrato 32/32 |
| 3. Captura: alta de producto y línea de compra | done — 26 pruebas nuevas, 0 errores de análisis |
| 4. Recepción: el isotanque viaja con la mercancía | done — 12 pruebas; recepción libre sigue en fase 6 |
| 5. Pestaña Combustibles (solo lectura) | done — 14 pruebas; acciones deshabilitadas a la espera de la fase 6 |
| 6. Acciones del isotanque: recibir más, mermar, detalle | done — servidor 50/50 y UI con 28 pruebas |
| 7. Liquidación por isotanque | done — servidor 76/76 y UI con 35 pruebas |
| 8. E2E, verificación y documentación | done — E2E servidor con rollback (cero residuos); pasada visual del dueño pendiente |

Current phase: cerrado · Recommended next: pasada visual y pase a `main`
> Executing agent: update this table at the end of your run and note any
> deviation from the plan in one line each, below this block.

### Bitácora

- 2026-11-28 · Fase 1 cerrada: `c6392e883e324aef8d9c5515bb9da5cc` (compra), `3b775f4615594b038325cb6e4ce7274d` (recepción), `bde9cb6f1b9c4c31b83dad214640e017` (pestaña), `b1fcb2a92bb54d6a8fe64936b8d21da0` (modal isotanque). El primer intento del modal murió con `Requested entity was not found`; el reintento funcionó.
- 2026-11-28 · Fase 2 cerrada: `lib/sql/combustible/01_esquema.sql`, `02_funciones.sql`, `03_compra.sql`, `verify.sql` + rollbacks. **Los cuerpos de `fn_fdi_compra_crear/_editar` se tomaron del VIVO de `newa` (que ya era `12_compra_contrato`, no `03b`)**, no del repo. `verify.sql` 34/34 ok y 32 pruebas en verde. Desviaciones: el FIFO acumula hasta `p_hasta` y solo devuelve el periodo; el resumen separa cifras de periodo y `*_total` (existencia/valor/descuadre son stock); `sin_asignar` va como campo del producto, no como fila; índice único parcial `(id_operacion, id_compra_linea)` para la idempotencia del vínculo; el vínculo devuelve `combustible_movimientos` y `combustible_sin_isotanque` sin cambiar firma.
- 2026-11-28 · Fase 3 cerrada: `ReglasCombustible` y `validarLineaCompra` extraídas a `lib/utils/` (puras, 26 pruebas), `CompraLinea.isotanque`/`LineaPendiente.isotanque`, campo «Isotanque» solo en líneas de combustible, «Isotanque: X» en el detalle. Desviaciones: el error visible es «Indica el isotanque.» en vez del literal del plan (dice qué hacer y no nombra el esquema); se añadió `_resolverCombustibleDeLineas` porque una línea de combustible histórica sin isotanque no se reconocería al editar; `Es Inventariable` se fuerza pero sigue editable (D10 no pedía bloquearlo).
- 2026-11-28 · Fase 4 cerrada (vinculada a compra): `lib/utils/recepcion_combustible.dart` con el mapeo y la etiqueta puras; la fila muestra «Isotanque: X» o el chip ámbar «Sin isotanque · compra anterior» sin bloquear; `_guardar` quita el isotanque antes de `insertInventoryReception` (la traza la escribe el vínculo). Desviación: como `fn_fdi_compra_recepcion_pendiente` no devuelve `es_combustible`, se añadió `CompraService.productosCombustibles` (una lectura por lote) y la función pura cae a «tiene isotanque ⇒ es combustible» si esa lectura falla.
- 2026-11-28 · Fase 5 cerrada: `models/combustible.dart`, `services/combustible_service.dart`, `utils/formato_combustible.dart` y `screens/inventario/combustibles_tab.dart`; `inventory_screen` con `TabController?` creado tras `tieneCombustibles` y `build` protegido por `_isLoading || controller == null`. 14 pruebas con el JSON real de `fn_combustible_resumen(4, null, null)`. Desviaciones: «Exportar» omitido (no hay patrón reutilizable para exportar un `jsonb` de RPC, y no se deja un botón muerto); la banda muestra periodo y el valor va rotulado «Existencia actual» porque la RPC mezcla flujo y stock; los separadores siguen `NumberFormat` del admin (`1,800 L`), no el render; acciones pintadas deshabilitadas con el motivo «disponible en la siguiente fase».
- 2026-11-28 · Fase 6 servidor cerrada: `04_acciones.sql` con `fn_combustible_recibir_mas` (recepción + `fn_completar_recepcion_operacion` + sub-libro en una transacción), `fn_combustible_registrar_merma` (guarda `MERMA_EXCEDE_EXISTENCIA` y `MERMA_EXCEDE_STOCK`, extracción con motivo resuelto por denominación — en `newa` es el id 22, jamás fijo) y `fn_combustible_asignar_inicial` (única por tanque, no mueve stock). `verify.sql` 50/50 y 43 pruebas. Desviaciones: la recepción reutilizada deja el stock en estado 1, así que se completa dentro de la misma transacción; en `newa` el completado no actualiza `precio_promedio` (vive en un parche aparte) y quedó anotado; el guardia `MERMA_EXCEDE_STOCK` se añadió porque el descuadre habría dado un error opaco.
- 2026-11-28 · Fase 6 UI cerrada: `lib/utils/combustible_acciones.dart` (traducción de errores, validaciones, replay, visibilidad de la inicial) y `lib/widgets/combustible/` con los cuatro diálogos; `permissions_service` con `inventory.receive_fuel` y `inventory.shrink_fuel` para gerente; «Liquidar» sigue cerrado con motivo escrito. 42 pruebas de la fase en verde. Desviaciones: la ubicación por defecto es «Automática» (la RPC elige la zona con más existencia, no la primera con stock); el motivo de merma es de solo lectura porque la RPC rechaza cualquier otro; el enlace a la recepción normal se ofrece como pregunta previa (máx. 20 compras) en vez de un segundo CTA; el detalle carga el histórico completo, no el mes, porque el saldo no se explica con un periodo; la inicial se condiciona a `inventory.receive_fuel` porque es una atribución, no una merma.
- 2026-11-28 · Fase 7 servidor cerrada: `05_liquidacion.sql` con el satélite `fdi_dat_liquidacion_combustible`, el helper `_fdi_combustible_ventas_elegibles` (única definición de venta/costo, así preview y RPC no pueden divergir), `fn_fdi_liquidacion_combustible_preview` (STABLE) y `fn_fdi_crear_liquidacion_combustible` (11 args). `verify.sql` 76/76. Prueba real: preview 2.040 CUP vendidos / 510 de costo / 1.530 de ganancia → liquidación 10, orden 115 congelada, `_fdi_ops_elegibles` deja de devolverla, segundo intento `NO_HAY_ORDENES`, preview global −2.040 exactos. Desviaciones: helper extra no previsto; tasa del costo con `LEFT JOIN LATERAL` + fallback donde la global usa `CROSS JOIN` (con tasa vigente los números son idénticos); ventana FIFO desde `NULL` para no perder ventas con `modo='completado'`; `p_idempotency_key` obligatoria porque la columna es NOT NULL; `p_modo` validado; el satélite solo tiene `SELECT` para `authenticated`.
- 2026-11-28 · Bug preexistente encontrado y corregido: `fn_fdi_repartir_ganancia` exigía dueño y porcentajes que sumaran 100 **antes** de mirar si había retirada; con eso, una liquidación que solo depositaba al fondo fallaba igual (tienda 4: 3 inversores suman 99,99 %). Arreglado en `sql_updates/fix_fdi_reparto_ganancia_retirada_cero.sql` (la salida por retirada 0 pasa antes de dueño y de la suma) con rollback y verificación real: retirada 0 aceptada con uuid sin rol; retirada > 0 sin dueño sigue dando 42501; retirada > 0 con 99,99 % sigue dando el error de suma. Afectaba también a la liquidación global.
- 2026-11-28 · Fase 7 UI cerrada: `models/combustible_liquidacion.dart`, `utils/combustible_liquidacion.dart` (preview tipado, motivos y errores traducidos, `p_detalle` por medio/moneda, decisión del botón), `widgets/combustible/combustible_liquidacion_dialog.dart`, servicio y pestaña, más la clave `inventory.liquidate_fuel`. «Liquidar» se decide con el preview del servidor, abre con periodo e isotanque fijos, «todo al fondo» por defecto y retirada solo para el dueño; si no se puede, chip y motivo escrito. El agente tardó y su estado intermedio no compilaba (`periodo` sin definir) al revisarlo; al reportar, su trabajo estaba completo y el árbol verde (168 pruebas). Desviaciones: preview por tanque en cada carga (N RPC baratas) para deshabilitar con el motivo real antes del clic; `p_detalle` se arma leyendo `app_dat_pago_venta` porque el preview no devuelve medios; «retirar ganancia» se bloquea en cliente si no hay inversores o no suman 100 (el trigger devolvería temprano y la RPC dejaría la retirada en 0 en silencio).
- 2026-11-28 · Hallazgo ajeno al módulo: `test/fdi_liquidacion_dialog_test.dart:24` no compila contra el `supabase_flutter` resuelto (2.9.1): usa `publishableKey:` y esa versión expone `anonKey:`. Ese archivo está en la verificación focal de `AGENTS.md` y no lo tocó ningún agente de este plan. Queda reportado, sin arreglar, porque decidir entre renombrar el parámetro o subir la dependencia no es de esta entrega.
- 2026-11-28 · `verify.sql` ampliado de 76 a 78: el trigger de reparto debe salir por retirada 0 antes de dueño y suma, y `fn_fdi_crear_liquidacion` debe conservar una sola firma de 11 parámetros. Ambos verificados en vivo (`ok = true`) y el contrato SQL en verde (54 pruebas).
- 2026-11-28 · Fase 8 cerrada: E2E **servidor** ejecutado en `newa` sobre las mismas RPC de la UI, en una transacción con `ROLLBACK`: inicial 100 + 80 recibidos − 5 de merma = 174 de existencia; la venta histórica se asigna FIFO y aparece en el detalle; la liquidación 14 sale con 2.040 vendidos / 510 de costo / 1.530 de ganancia; la orden desaparece de `_fdi_ops_elegibles` y el preview global baja exactamente 2.040 (68.740 → 66.700). Cero residuos: 0 movimientos de tanque, 0 ventas congeladas, stock 365.888 restaurado. Falta solo la pasada **visual** en la app ([`E2E.md`](E2E.md)).
- 2026-11-30 · Rediseño de la pestaña por feedback del dueño: el producto ya no pinta una micro-tabla con una fila «Total»; ahora lleva un bloque **«Totales del producto»** (recibido, vendido, mermado, existencia, valor, con históricos) y dentro **una card por isotanque**, cada una con sus cifras, su chip `Liquidado` y **sus** acciones (`Detalle`, `Mermar`, `Recibir más` precargado con ese tanque, `Liquidar`), decididas con el preview de ese tanque. «Existencia inicial» sigue a nivel de producto porque su caso es justo cuando no hay tanque. Se eliminaron `_tablaIsotanques`, `_filaColumnas`, `_isotanquesCompactos`, `_acciones` y `_resolverIsotanque`; 171 pruebas en verde y cero `unused_element` nuevos. Añadido [`SQL-PRODUCCION.md`](SQL-PRODUCCION.md) con el orden de ejecución y el aviso de comparar las cinco funciones de compra con producción antes de aplicar `03_compra.sql`.
- 2026-11-28 · Fase 8 (documentación): `README.md`, `E2E.md`, sección «Combustibles por isotanque» en `CAPABILITY-MAP.md` y en `AGENTS.md`. El E2E manual (11 pasos) queda pendiente del dueño: ningún agente tiene dispositivo para ejecutarlo. Verificado en vivo: satélite y RPC presentes, una sola sobrecarga de `fn_fdi_crear_liquidacion`, trigger con la salida por retirada 0 antes de las validaciones, 0 filas de prueba.

## Decisiones y contexto

Decisiones cerradas con el dueño (2026-11-28) y hechos verificados en el repo.

| # | Decisión | Por qué / alternativa rechazada |
|---|---|---|
| D1 | **El isotanque es texto libre normalizado**, no un catálogo ni una ubicación de inventario. | El vendedor ya vende FIFO, así que la atribución por orden de llegada basta. Rechazado «isotanque = ubicación de almacén» (obligaría a crear ubicaciones y a que el TPV eligiera tanque) y rechazado catálogo con capacidad (más tabla y más mantenimiento para cero exactitud extra). |
| D2 | **El «vendido» por isotanque se asigna FIFO al leer y al liquidar**, no en el momento de la venta. | Evita tocar `ventiq_app`. La asignación es determinista (ventas por fecha/id de operación contra saldos de isotanque del más antiguo al más nuevo) y se **congela** en las filas que se liquidan. |
| D3 | **Merma = extracción con motivo «Merma»** (`app_nom_motivo_extraccion`) **y** fila en el sub-libro de combustible. | La extracción descuenta stock real, deja línea en `app_dat_extraccion_productos` y el motivo es agregable; el ajuste negativo tiene motivo de texto libre y no se puede sumar. |
| D4 | **«Recibir más» = recepción normal sin fondo**, enganchada al pendiente de una compra o libre. | Pedido del dueño. La recepción financiada por FDI queda fuera de esta entrega. |
| D5 | **Liquidación por isotanque = RPC nueva**; `fn_fdi_crear_liquidacion` no cambia de firma. | `AGENTS.md` y `docs/planes/fondo-inversion/PLAN.md:738` exigen que quede solo con 11 parámetros para el pase `newa → main`. |
| D6 | **El no-solape no se reimplementa: ya existe.** | `fdi_dat_liquidacion_orden.id_operacion_venta` es `UNIQUE` (`fondo_inversion_schema.sql:200-204`) y `_fdi_ops_elegibles` excluye lo ya presente (`:471-473`, `:494-496`). La liquidación por isotanque inserta ahí sus órdenes; la global las ignora solas. |
| D7 | **La liquidación por isotanque nace con reparto a socios solo si el usuario es dueño**; si no, solo destino fondo (`monto_ganancia_retirada = 0`). | El trigger de reparto exige dueño y porcentajes que sumen 100 (`compra/01_motor_dinero.sql:214-273`); hacerlo estallar a mitad de una liquidación sería peor que limitar la UI. |
| D8 | **La pestaña Combustibles aparece si la tienda tiene ≥1 producto `es_combustible`**; acciones de escritura solo dueño/gerente; liquidar ya exige gerente/superadmin en servidor (`fondo_inversion_schema.sql:663-665`). | Pedido del dueño + regla existente de permisos. |
| D9 | **Pantallas nuevas en el proyecto Stitch existente** con el design system `assets/c6b06057a9464b0d89f5593a1f4a8a3b`. | Coherencia con Compras/Liquidación; cero configuración. |
| D10 | **Al marcar «Es combustible»** se desmarcan y bloquean **Elaborado, Servicio y Paquete** (y se limpian ingredientes), y se fuerza **Inventariable = true**. Refrigerado/Frágil/Peligroso/Vendible/Comprable quedan libres. | Son los tipos que se solapan con un producto físico simple; los flags de condición no se excluyen (un combustible es peligroso, y eso está bien). |

### Hechos del repo que la fase 3 no debe redescubrir

- El check **ya existe**: `add_product_screen.dart:4677-4697` (`_esCombustible`, campo
  `es_combustible`). Lo que falta es la exclusividad, no el flag. `es_combustible` nace en
  `funcionalidad_servicentro/01_schema.sql:24-32` y `insert_producto_completo_v3` **no lo
  persiste**: se actualiza aparte (`add_product_screen.dart:5793-5811`).
- La compra usa `fdi_dat_compra_linea` (`03a_compra_esquema.sql:89-102`) con `id_producto`,
  `cantidad`, `costo_unitario`, `id_almacen`, `id_ubicacion`; **no** hay campo de tanque.
- `fn_fdi_compra_crear` / `_editar` insertan la línea **clave a clave**
  (`03b_compra_rpcs.sql:113-125`, `:236-244`): una clave nueva en el JSON se ignora en silencio
  si no se toca el INSERT. `fn_fdi_compra_detalle` (`:358-362`) también hay que ampliarlo.
- El selector de producto de compras devuelve el `Map` crudo de
  `get_productos_completos_by_tienda_*` y hoy solo se leen `id` y `denominacion`
  (`compra_form_screen.dart:334-394`). No se garantiza que ese RPC traiga `es_combustible`:
  **resolver el flag con una lectura puntual por id**, no ampliar un RPC compartido.
- La recepción **no se lanza desde Compras**: se lanza desde
  `inventory_reception_screen.dart` eligiendo la compra (`:358-401`), y el vínculo se cierra
  después con `vincularRecepcion` → `fn_fdi_compra_vincular_recepcion`
  (`13a_vincular_recepcion.sql:136-284`). Ese punto ya conoce la línea de compra y su isotanque:
  **ahí se escribe la fila de recepción del sub-libro**, en la misma transacción.
- `app_dat_inventario_productos` es el libro real de stock por ubicación
  (`VentiQ.sql:527-555`); las ventas de combustible son ventas normales
  (`ventiq_app/lib/screens/servicentro_cantidad_screen.dart:249-303`, un solo combustible por
  ticket) y `obtener_reporte_inventario_export.sql:1-33` ya documenta cómo clasificar
  entradas/extracciones/ventas por **tipo de operación** (no por `origen_cambio`, que no
  identifica el tipo).
- El stock que ve el TPV se agrega por producto en el almacén del TPV
  (`funcionalidad_servicentro/05_stock_en_config.sql:59-92`): el isotanque **no** cambia ese
  cálculo; es un sub-libro paralelo que debe cuadrar con él, no sustituirlo.

### Reglas de cálculo (una sola definición, usada por card y liquidación)

Para un `(id_producto, isotanque)`:

- **Recibido** = Σ `fdi_dat_combustible_movimiento.cantidad` con `tipo='recepcion'` **cuya
  operación no esté cancelada ni devuelta** (último `app_dat_estado_operacion` en 3/4 se excluye;
  las filas no se borran).
- **Mermado** = Σ `... tipo='merma'`.
- **Inicial** = Σ `... tipo='inicial'` (asignación de existencia previa, fase 6).
- **Vendido** = Σ `fdi_dat_combustible_venta.cantidad` (asignación FIFO).
- **Existencia teórica** = inicial + recibido − mermado − vendido.
- **Existencia real** = stock del producto en los almacenes de la tienda (mismo criterio que
  `05_stock_en_config.sql`).
- **Descuadre** = existencia real − Σ(existencia teórica de todos los isotanques del producto).
  Con descuadre ≠ 0, el card muestra aviso `warning`; nunca se corrige solo.
- **Valor** = existencia teórica × `precio_promedio` de la presentación base.

FIFO: ventas del producto ordenadas por `app_dat_operaciones.created_at, id`, asignadas contra
isotanques ordenados por **fecha de su primera recepción** (y `id` como desempate); si la venta
excede el saldo de todos, el remanente va a un isotanque comodín `SIN ASIGNAR` que el card muestra
como alerta. Las filas de `fdi_dat_combustible_venta` se escriben al liquidar y son inmutables.

## Execution rule

At the start of each phase, verify this plan against the live repo and any deviations recorded
above. Do not reopen settled decisions without new evidence. If an assumption is invalidated,
update this file and say so.

Convenciones de ejecución en este repo:

- Todo comando Flutter se lanza desde `ventiq_admin_app` y, en el shell de DSH, con
  `$env:APPDATA = 'C:\Users\cesar\Documents\VentIQ-seller-App\.dsh\dart-tool'` antes de `flutter`.
- Las migraciones son **aditivas**, idempotentes y con su `_rollback.sql` al lado, siguiendo
  `lib/sql/compra/03a_compra_esquema.sql` / `03a_compra_esquema_rollback.sql`.
- Ningún cambio de esta entrega puede modificar filas históricas de ventas, pagos, costos ni
  liquidaciones.

---

## Fase 1 — Pantallas Stitch y reglas de layout

**Goal:** tener las pantallas nuevas generadas y sus decisiones de layout escritas antes de tocar
código, para que las fases 3-7 implementen contra una referencia y no inventen estilo.

**Build:**

- Proyecto `projects/4232822798385486487`, design system
  `assets/c6b06057a9464b0d89f5593a1f4a8a3b`, `deviceType: DESKTOP` (el admin es PC primero; móvil
  se resuelve con `LayoutBuilder`).
- Cuatro pantallas, en este orden (un fallo de generación no bloquea las demás):
  1. **Compra — alta con línea de combustible**: misma estructura que la pantalla B de
     `13-ui-compras.md` (70/30, panel sticky 360) con una línea que muestra
     `Producto · SKU · [Isotanque ______]` y el campo en `error` cuando falta.
  2. **Recepción con compra — isotanque visible**: reutiliza la pantalla de recepción existente;
     añade en cada fila de compra el isotanque de la línea, en solo lectura, junto a
     «Comprado X · recibido Y · pendiente Z».
  3. **Inventario → Combustibles**: cabecera con selector de periodo y totales (recibido, vendido,
     mermado, valor), y por producto una tarjeta con sus isotanques en micro-tabla
     (Isotanque · Recibido · Vendido · Mermado · Existencia · Valor) y las acciones
     `Recibir más`, `Mermar`, `Detalle`, `Liquidar`.
  4. **Detalle de isotanque / mermar / recibir más**: un `Dialog`/`Sheet` con las cuatro acciones
     y la tabla de operaciones (fecha, tipo, cantidad, operación, autor).
- Reglas transversales que la implementación debe copiar (no inventar): reutilizar
  `compras_widgets.dart` (`panelCompras`, `tituloSeccionCompras`, `cifraCompra`, `chipEstadoCompra`,
  `avisoCompras`, `formatearImporteMoneda`); sin colores ni radios nuevos; cifras siempre con su
  unidad (`L`) y su moneda; el descuadre nunca en verde; prohibido mostrar un total sin desglose.
- Escribir `docs/planes/combustibles/01-ui-stitch.md` con `screenId`, título, render y las
  decisiones de layout por ancho (PC ≥1024 / tablet 600-1024 / móvil <600), como
  `13-ui-compras.md` y `14-ui-liquidacion.md`.

**Checklist:**

- [ ] Cuatro pantallas `COMPLETE` con `screenId` anotados
- [ ] `01-ui-stitch.md` con las reglas por ancho y lo que Stitch no condiciona
- [ ] Lista de widgets existentes que se reutilizan, sin duplicar componentes

**Exit criteria:**

- `list_screens`/respuesta de generación con los cuatro `screenId` y estado `COMPLETE`.
- `01-ui-stitch.md` revisado contra los renders (una sección por pantalla, no prosa suelta).
- Ningún archivo de `lib/` modificado en esta fase.

## Fase 2 — Motor SQL: sub-libro por isotanque, FIFO y compra

**Goal:** que el servidor sepa guardar el isotanque de una compra, registrar recepciones y mermas
por isotanque, calcular el resumen y asignar las ventas FIFO, con su rollback y sus verificaciones.

**Build:**

- (nuevo) `ventiq_admin_app/lib/sql/combustible/01_esquema.sql`:
  - `ALTER TABLE public.fdi_dat_compra_linea ADD COLUMN IF NOT EXISTS isotanque text;`
  - `fdi_dat_combustible_movimiento`: `id, id_tienda, id_producto, isotanque text NOT NULL,
    tipo text CHECK (tipo IN ('inicial','recepcion','merma','ajuste')), cantidad numeric(14,4)
    CHECK (cantidad > 0), id_operacion bigint, id_compra_linea bigint, nota text, created_by uuid,
    idempotency_key uuid UNIQUE, created_at timestamptz`. RLS + policies en el mismo bloque
    (lectura por `fn_user_can_read_tienda`, escritura por gerente/superadmin), `REVOKE`/`GRANT` como
    `funcionalidad_servicentro/01_schema.sql:86-105`.
  - `fdi_dat_combustible_venta`: `id, id_tienda, id_producto, isotanque text, id_operacion_venta
    bigint NOT NULL, cantidad numeric(14,4), id_liquidacion bigint NULL, created_at`.
    `UNIQUE (id_operacion_venta, id_producto, isotanque)` + índice por producto/isotanque.
  - `fn_combustible_normalizar(p_etiqueta text) RETURNS text`: `btrim`, colapsa espacios, `upper`.
    Sin acentos ni símbolos raros: se guarda tal cual lo escribe el cliente, solo normalizado.
  - Semilla idempotente del motivo **Merma** en `app_nom_motivo_extraccion` (no hay seeds en el
    repo; el TPV solo lo tiene como fallback local). `INSERT ... WHERE NOT EXISTS (lower(denominacion)
    IN ('merma','merma / daño'))`; la fase 6 resuelve el id por denominación, nunca por número fijo.
- (nuevo) `ventiq_admin_app/lib/sql/combustible/02_funciones.sql`:
  - `fn_combustible_resumen(p_id_tienda, p_desde, p_hasta)` → JSON por producto e isotanque con
    inicial/recibido/mermado/vendido/existencia/valor/descuadre (reglas de la sección «Reglas de
    cálculo»). **El universo sale de `app_dat_producto` con `es_combustible = true` y
    `deleted_at IS NULL`** (LEFT JOIN con movimientos): un combustible sin recepciones debe salir
    igual, porque la tarjeta existe desde el primer día.
  - `fn_combustible_asignacion_fifo(p_id_tienda, p_id_producto, p_desde, p_hasta)` → tabla
    `(id_operacion_venta, id_producto, isotanque, cantidad)`; determinista y `STABLE`; no escribe.
  - `fn_combustible_detalle(p_id_tienda, p_id_producto, p_isotanque, p_desde, p_hasta)` → unión de
    recepciones, mermas, iniciales y ventas asignadas, ordenada por fecha.
- (nuevo) `ventiq_admin_app/lib/sql/combustible/03_compra.sql`:
  - `fn_fdi_compra_crear` y `_editar`: leer `v_linea->>'isotanque'`, normalizarlo y persistirlo;
    **exigir** `isotanque` no vacío si el producto tiene `es_combustible = true`
    (`RAISE EXCEPTION 'ISOTANQUE_REQUERIDO: ...'`). No cambiar firmas.
  - `fn_fdi_compra_detalle`: devolver `isotanque` en cada línea del JSON.
  - `fn_fdi_compra_recepcion_pendiente`: devolver `isotanque` por línea.
  - `fn_fdi_compra_vincular_recepcion`: por cada línea recibida de un producto combustible,
    insertar la fila `tipo='recepcion'` en `fdi_dat_combustible_movimiento` con
    `id_operacion = p_id_operacion`, `id_compra_linea` y la cantidad recibida. Idempotente: no
    duplicar si el vínculo ya existía.
- (nuevo) `ventiq_admin_app/lib/sql/combustible/verify.sql`: solo lectura; comprueba columnas,
  tablas, RLS activo, políticas, `UNIQUE`s y `to_regprocedure` de las funciones.
- (nuevos) `01_esquema_rollback.sql`, `02_funciones_rollback.sql`, `03_compra_rollback.sql`.
- (nuevo) `ventiq_admin_app/test/combustible_sql_contract_test.dart`: lee los `.sql` y asserts sobre
  DDL y nombres de función, al estilo de `precio_venta_sql_contract_test.dart`.

**Checklist:**

- [ ] Esquema + RLS + rollback aplicables en bloque, idempotentes
- [ ] Compra exige isotanque en combustible y lo devuelve en el detalle
- [ ] Vínculo de recepción escribe el movimiento de tanque una sola vez
- [ ] Resumen y FIFO dan el mismo número para los mismos datos en dos llamadas

**Exit criteria:**

- `verify.sql` ejecutado en `newa` (`qhprswhhfasrikhawjoz`): todo `ok`.
- `flutter test --no-pub test/combustible_sql_contract_test.dart test/app_compile_test.dart` pasa.
- Prueba manual SQL: una compra con 2 líneas (gasolina y un producto normal) exige isotanque solo
  en la de gasolina; `fn_combustible_resumen` devuelve la fila del isotanque con recibido 0.

## Fase 3 — Captura: alta de producto y línea de compra

**Goal:** que un producto combustible no pueda configurarse de forma incoherente y que la compra
pida el isotanque con un error claro cuando falta.

**Build:**

- `add_product_screen.dart:4677-4697`: al marcar «Es combustible» → `_esElaborado = false`,
  `_esServicio = false`, `_esPaquete = false` (`:4941-4955`), limpiar `_ingredientes` y
  `_costoProduccionCalculado`, `_esInventariable = true`. Los tres `CheckboxListTile` quedan
  `onChanged: null` + subtítulo «No aplica a combustibles» mientras `_esCombustible` sea true.
  Al desmarcar combustible, se rehabilitan (sin re-marcar nada).
- `lib/models/compra.dart:146-204`: `CompraLinea.isotanque` (nullable `String`), constructor,
  `fromJson`, `toJson`; `LineaPendiente` (`:212-251`) también lo lee.
- `lib/screens/compras/compra_form_screen.dart`:
  - Resolver `es_combustible` del producto elegido con lectura puntual por id (nuevo método en
    `compra_service.dart` o `product_service.dart`), no ampliando el RPC del selector.
  - `_LineaForm` (`:2539-2568`): campo `TextEditingController isotanque` + `dispose` + listener.
  - Fila de línea (`:1588-1656` y variante compacta): input «Isotanque» visible **solo** si la línea
    es combustible; `errorText` cuando falta.
  - `_validar()` (`:421-468`): `Línea N (producto): el isotanque es obligatorio para combustibles.`
  - `_guardar()` (`:486-493`): enviar `isotanque`; `_hidratarDesdeDetalle` (`:140-174`) lo recupera.
- `lib/screens/compras/compra_detail_screen.dart` `_panelLineas` (`:1229-1312`) y su variante
  compacta: mostrar `Isotanque` bajo el producto cuando exista.
- `compra_service.dart`: sin cambios de firma; solo el payload de línea.

**Checklist:**

- [ ] Combustible bloquea Elaborado/Servicio/Paquete e ingredientes, y fuerza inventariable
- [ ] Editar un producto combustible existente no reabre los checks
- [ ] Compra: línea de combustible sin isotanque no deja guardar; con isotanque guarda y se ve en detalle
- [ ] Línea normal no muestra el campo y guarda igual que antes

**Exit criteria:**

- `flutter test --no-pub test/combustible_producto_test.dart test/combustible_compra_form_test.dart test/app_compile_test.dart` pasa.
- `flutter analyze` sin errores nuevos en los archivos tocados.
- Manual: alta de «Gasolina Especial 95» con el check, guardar, reabrir, y compra de ese producto +
  un producto normal.

## Fase 4 — Recepción: el isotanque viaja con la mercancía

**Goal:** que la recepción de una línea de combustible muestre el isotanque de la compra y que el
stock entre sabiendo a qué isotanque pertenece, sin pasos extra para el almacenero.

**Build:**

- `inventory_reception_screen.dart`:
  - `_cargarPendiente` (`:424-460`) y `_productoDeLineaCompra` (`:513-532`): propagar
    `isotanque` desde `LineaPendiente`.
  - `_buildLineaCompraRow` (`:2210-2280`): mostrar `Isotanque: X` en solo lectura. Si la compra es
    vieja y la línea no trae isotanque, mostrar `warning` «sin isotanque» y dejar seguir (no
    bloquear recepciones históricas).
  - Recepción **sin compra** de un producto combustible (`ProductQuantityDialog`, `:1013-1048`):
    pedir isotanque obligatorio antes de añadir; viaja en el `Map` de la línea y llega al RPC.
  - El campo **no** debe viajar en `productosParaEnviar` (`:1202-1230`) si el RPC de recepción no lo
    conoce: la traza real la escribe el vínculo (`fn_fdi_compra_vincular_recepcion`, fase 2). Para
    recepción libre, usar `fn_combustible_recibir_mas` (fase 6, una sola transacción); si falla,
    mostrar el error y no fingir éxito.
- `lib/sql/02_lotes_recepcion_rpc.sql` / `fn_registrar_recepcion_con_inventario`: sin cambios de
  firma en esta fase.

**Checklist:**

- [ ] Recepción con compra muestra el isotanque de cada línea
- [ ] El movimiento de tanque se crea al vincular, con la operación correcta
- [ ] Recepción libre de combustible exige isotanque
- [ ] Cancelar/devolver una recepción deja de contar en el resumen (exclusión por estado de la
      operación, sin borrar filas) y hay prueba de contrato

**Exit criteria:**

- `flutter test --no-pub test/combustible_recepcion_test.dart test/app_compile_test.dart` pasa.
- Manual en `newa`: compra de 100 L → recepción de 60 L → `fn_combustible_resumen` muestra
  recibido 60 en ese isotanque; segunda recepción de 40 L suma 100.

## Fase 5 — Pestaña Combustibles (solo lectura)

**Goal:** ver, sin poder tocar nada todavía, el estado de cada combustible por isotanque.

**Build:**

- `inventory_screen.dart`: la pestaña nueva **no puede condicionarse en `initState`**, porque
  `TabController(length: 4)` se crea ahí (`:49`). Patrón: `late TabController? _tabController` +
  `_initTabs()` que espera a `tieneCombustibles` y construye el controller con 4 o 5; el `build`
  ya tiene el `_isLoading` (`:519-522`) para no pintar un `TabBarView` sin controller; `dispose`
  (`:91-95`) y `_onTabChanged` (`:97-99`) toleran null. `TabBar`/`TabBarView` en `:487-517` y
  `:547-558`.
- Condición: `CombustibleService.tieneCombustibles(idTienda)` con el precedente exacto de
  `servicentro_service.dart:121-147` (`.from('app_dat_producto').eq('id_tienda', idTienda)
  .eq('es_combustible', true).isFilter('deleted_at', null)`). **No** ampliar
  `fn_listar_inventario_productos_paged2`: no expone `es_combustible` y su definición viva no está
  en el repo.
- Permisos: la ruta `/inventory` ya es gerente/supervisor/auditor (`permissions_service.dart:591`);
  declarar en `_actionPermissions` (`:769`) las claves `inventory.receive_fuel` y
  `inventory.shrink_fuel` para gerente (dueño siempre true, `:494-497`). El auditor ve, no escribe.
- (nuevo) `lib/services/combustible_service.dart`: `resumen`, `detalle`, `tieneCombustibles`, y
  luego las escrituras de la fase 6. Todo por RPC; ninguna escritura directa a tabla.
- (nuevo) `lib/screens/inventario/combustibles_tab.dart`:
  - Cabecera con selector de periodo (mes actual por defecto, igual que `sales_screen.dart:62-63`)
    y cuatro cifras: recibido, vendido, mermado, valor.
  - Una tarjeta por producto combustible con su lista de isotanques (micro-tabla del diseño de la
    fase 1) y el descuadre en `warning` si ≠ 0.
  - Producto combustible sin ningún movimiento: tarjeta con «Sin recepciones registradas» y las
    acciones visibles pero deshabilitadas con motivo escrito.
- Respetar `AppColors` y los cortes de ancho; en móvil, una tarjeta por isotanque.

**Checklist:**

- [ ] Tienda sin combustibles no ve la pestaña y no paga la consulta
- [ ] Tienda con combustibles ve cifras coherentes con `fn_combustible_resumen`
- [ ] Descuadre y «sin asignar» se muestran como alerta, nunca se ocultan

**Exit criteria:**

- `flutter test --no-pub test/combustible_tab_test.dart test/app_compile_test.dart` pasa.
- Manual: tienda con 2 combustibles y 3 isotanques muestra 2 tarjetas y 3 filas.

## Fase 6 — Acciones del isotanque: recibir más, mermar, detalle

**Goal:** operar el isotanque desde el card sin salir de Inventario, con las cifras moviéndose en
el acto.

**Build:**

- `lib/sql/combustible/04_acciones.sql`:
  - `fn_combustible_recibir_mas(p_id_tienda, p_id_producto, p_isotanque, p_cantidad,
    p_precio_unitario, p_id_ubicacion, p_nota, p_idempotency_key)` → **una sola transacción**:
    reutiliza `fn_registrar_recepcion_con_inventario` (o `fn_fdi_recepcion_con_costos` si hay costos)
    para crear la operación y el stock, y escribe la fila de tanque con el `id_operacion` resultante.
    Si esa reutilización no es viable en `newa`, la RPC se limita a exigir `p_id_operacion` y el
    cliente hace los dos pasos con clave de idempotencia y un error explícito
    `RECEPCION_SIN_ISOTANQUE` para reparar; **nunca** un éxito silencioso a medias.
  - `fn_combustible_registrar_merma(p_id_tienda, p_id_producto, p_isotanque, p_cantidad, p_motivo,
    p_id_operacion, p_nota, p_idempotency_key)` → valida que no deje existencia teórica negativa,
    inserta `tipo='merma'` e **incluye el id de la extracción que descuenta stock real**. La
    extracción se crea con el camino existente (`fn_crear_extraccion_con_movimiento_v2`,
    `presentaciones_inventario/42_extraccion_cumplimiento_v2.sql:281`) **dentro de la misma
    transacción**; si no es invocable desde otra función, `p_id_operacion` pasa a obligatorio y el
    cliente hace los dos pasos con clave de idempotencia y error explícito para reparar. Motivo
    resuelto por `denominacion = 'Merma'` en `app_nom_motivo_extraccion`, nunca por id fijo.
    **No usar `fn_insertar_ajuste_inventario2`**: su motivo es texto libre
    (`inventory_adjustment_screen.dart:525`) y no se puede agregar.
  - `fn_combustible_asignar_inicial(p_id_tienda, p_id_producto, p_isotanque, p_cantidad, p_nota)` →
    `tipo='inicial'`, una sola vez por isotanque (si ya hay inicial, rechaza y pide merma/ajuste).
  - Idempotencia: columna `idempotency_key uuid UNIQUE` en `fdi_dat_combustible_movimiento`; misma
    clave → misma fila, como `fn_fdi_compra_crear`.
- `lib/screens/inventario/combustibles_tab.dart`:
  - **Recibir más**: elige compra con pendiente (reutiliza `CompraService.pendiente`) o «sin compra»;
    cantidad, fecha, nota. Sin compra → `fn_combustible_recibir_mas` (crea recepción + tanque en una
    transacción). Con compra → el flujo normal de recepción de la fase 4.
  - **Mermar**: cantidad, motivo (por defecto «Merma»), nota → `fn_combustible_registrar_merma`, que
    crea la extracción y la fila de tanque en una transacción. Nunca un ajuste con motivo libre.
  - **Detalle**: sheet con `fn_combustible_detalle` y filtro por tipo/fecha.
  - **Asignar existencia inicial** (visible solo si el isotanque no tiene inicial y el producto
    tiene stock): evita que el histórico sin tanque deje el card en negativo.
- Permisos: acciones ocultas para roles sin escritura de inventario; el servidor vuelve a validar.

**Checklist:**

- [ ] Recibir más sube recibido y stock real en la misma proporción
- [ ] Mermar baja stock real y mermado; no permite dejar existencia teórica negativa
- [ ] Detalle lista recepciones, mermas e iniciales en orden
- [ ] Reintento con la misma clave no duplica

**Exit criteria:**

- `flutter test --no-pub test/combustible_acciones_test.dart test/combustible_rpc_contract_test.dart test/app_compile_test.dart` pasa.
- Manual: recibir 20 L, mermar 5 L, ver detalle con 2 filas y existencia teórica 15.

## Fase 7 — Liquidación por isotanque

**Goal:** liquidar fondo/ganancia de un isotanque en un periodo, con el mismo reparto que la
global, y que la global posterior no vuelva a contar esas ventas.

**Build:**

- `lib/sql/combustible/05_liquidacion.sql`:
  - `fn_fdi_crear_liquidacion_combustible(p_id_tienda, p_id_producto, p_isotanque, p_desde,
    p_hasta, p_modo, p_id_cuenta_destino, p_detalle, p_observacion, p_idempotency_key,
    p_repartir_igual)`:
    1. `_fdi_elig` = `_fdi_ops_elegibles(...)` **intersección** con las órdenes que
       `fn_combustible_asignacion_fifo` asigna a ese isotanque.
    2. Rechaza órdenes que contengan extracciones de **otros productos** (`VENTA_MIXTA`): el pago es
       por orden y atribuirlo entero al tanque falsearía la ganancia.
    3. `venta_total` = Σ pagos de esas órdenes (mismo criterio que la global); `costo_total` = Σ
       cantidad extraída × costo histórico, **solo líneas de ese producto**; `ganancia = venta −
       costo`.
    4. Inserta `fdi_dat_liquidacion` (misma tabla, sin columnas nuevas: el alcance va en
       `observacion` y en una tabla satélite `fdi_dat_liquidacion_combustible (id_liquidacion PK,
       id_producto, isotanque)`), `_detalle`, y las filas de `_fdi_elig` en
       `fdi_dat_liquidacion_orden` → **el no-solape sale gratis** (D6).
    5. Congela `fdi_dat_combustible_venta` con `id_liquidacion`.
    6. Si `monto_ganancia_retirada > 0` y el usuario no es dueño → error explícito `SOLO_DUENO`;
       si es dueño, aplica el trigger existente.
  - `fn_fdi_liquidacion_combustible_preview(...)` → mismas cifras que escribiría la RPC, sin escribir
    (para que el wizard no mienta).
- `lib/services/combustible_service.dart`: `liquidacionPreview` y `liquidarIsotanque`.
- UI: acción **Liquidar** del card → reutiliza la estructura del wizard
  (`widgets/fdi_liquidacion_dialog.dart`) pero con periodo + isotanque fijos y sin selector de
  compra. Muestra: vendido del tanque, costo, ganancia, destino fondo/inversores, y un aviso
  `info` con «N ventas ya liquidadas globalmente no entran en este cálculo».
- `liquidaciones`/global: **sin cambios de código**. Verificar que la global excluye esas órdenes y
  que si corre primero, la de isotanque falla con «No hay órdenes elegibles».

**Checklist:**

- [ ] Preview y liquidación dan la misma cifra
- [ ] Liquidar tanque A y luego global en el mismo periodo no cuenta dos veces A
- [ ] Global primero deja la de A sin órdenes y con error legible
- [ ] Orden con dos productos distintos se rechaza para liquidación por tanque

**Exit criteria:**

- `flutter test --no-pub test/combustible_liquidacion_test.dart test/fdi_liquidacion_dialog_test.dart test/app_compile_test.dart` pasa.
- Prueba transaccional en `newa` con 3 ventas de un tanque y 2 de otro: global = suma de ambas;
  por tanque + global = global sola.

## Fase 8 — E2E, verificación y documentación

**Goal:** cerrar el ciclo con una corrida completa y dejar la documentación que la siguiente sesión
necesita.

**Build:**

- `docs/planes/combustibles/E2E.md` con el guion de 8 pasos y las cifras esperadas: alta de
  producto → compra con isotanque → recepción parcial → segunda recepción → venta en TPV →
  merma → card cuadra → liquidación por tanque → liquidación global sin doble conteo.
- `docs/planes/combustibles/README.md` con el índice y el estado real (qué está aplicado en `newa`).
- Sección nueva en `CAPABILITY-MAP.md` («Combustibles por isotanque») con los módulos
  `combustible-subledger` → `compra-isotanque` → `recepcion-isotanque` → `combustibles-tab` →
  `liquidacion-isotanque` y sus contratos.
- Volcar a `AGENTS.md` (sección nueva «Combustibles») las reglas permanentes: isotanque texto
  normalizado, FIFO congelado al liquidar, merma por extracción, liquidación por tanque con RPC
  propia y no-solape por `fdi_dat_liquidacion_orden`.
- `save_lesson` de las decisiones D1/D2/D6 y del comando de verificación.

**Checklist:**

- [ ] E2E ejecutado en `newa` con capturas de las cifras antes/después
- [ ] `README.md` del plan creado y `CAPABILITY-MAP.md` con la sección de combustibles
- [ ] `AGENTS.md` actualizado sin duplicar el plan

**Exit criteria:**

- `flutter test --no-pub test/combustible_sql_contract_test.dart test/combustible_compra_form_test.dart test/combustible_tab_test.dart test/combustible_acciones_test.dart test/combustible_liquidacion_test.dart test/fdi_liquidacion_dialog_test.dart test/app_compile_test.dart` pasa.
- `verify.sql` en `newa`: todo `ok`, cero pendientes.
- E2E firmado por el dueño.

---

## Preguntas abiertas

1. **Alcance del periodo por defecto del card**: mes en curso (propuesto, igual que ventas) o
   «desde la última liquidación del isotanque». Cambia solo la UI, no el modelo.
2. **¿El isotanque se puede corregir en una compra ya emitida (estado `creada`)?** Propuesta: sí,
   como el resto de la línea; después de reservada, no.

## Riesgos

- **Compras históricas sin isotanque**: al desplegar, todo el stock de combustible existente no
  tiene tanque y el card saldrá descuadrado. La acción «Asignar existencia inicial» (fase 6) es la
  salida; sin ella la fase 5 es engañosa.
- **`fn_fdi_compra_crear/_editar` son cuerpo del pase `newa → main`**: cambiar su cuerpo obliga a
  regenerar baselines (`tasks/plan_promocion_main.md`). Hacerlo en un solo archivo nuevo
  (`03_compra.sql`) y anotarlo en el pase.
- **Reparto a socios en liquidación por tanque**: el trigger exige dueño y 100 % por fila de
  detalle. Si el dueño liquida tanques con porcentajes distintos, la suma por tanque no equivale a
  la global. Documentar que el reparto consolidado se hace en la global.
- **Ventas mixtas**: hoy servicentro fuerza un combustible por ticket
  (`servicentro_cantidad_screen.dart:249`), pero nada impide una venta manual con gasolina + otro
  producto. La RPC por tanque las rechaza; el card debe explicarlo.