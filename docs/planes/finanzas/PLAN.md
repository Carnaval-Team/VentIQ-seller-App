x# Módulo de Finanzas del Admin: plan para completarlo

**Fecha:** 2026-12-29. **Estado:** versión 2. Aprobados el apartado 5, P7, P10 y P11. **La base de datos de las fases 0 y 1 ya está aplicada en newa** (ver apartado 0). Main sin cambios.
**Punto de partida:** [`REVISION.md`](./REVISION.md) (los códigos G1, R1, S1… remiten a ella).
**Orden:** primero Gastos completo, después reportes y presupuesto. Todo se prueba en newa antes de pasar a main.

**Leyenda:** `[x]` hecho en newa · `[~]` parcial o escrito sin ejecutar · `[ ]` falta.

## 0. Estado actual (2026-12-29)

**Se aplicó en newa antes de tu visto bueno sobre el plan completo.** Lo aprobado fue el apartado 5, P7, P10 y P11; P1 a P6, P8 y P9 siguen sin confirmar aunque la base ya aplica P2, P5, P6 y P8. Si cambias alguna, se corrige en newa.

| Qué | Estado |
|---|---|
| `lib/sql/finanzas/01_gastos_estructura.sql` (catálogo, columnas, triggers, RLS) | Aplicado en newa |
| `lib/sql/finanzas/02_gastos_funciones.sql` (`fn_gasto_*`, contador) | Aplicado en newa; incluye `_gasto_plan_avanzado` y el bloqueo `GASTO_PLAN_SIN_FONDO` |
| `lib/sql/finanzas/03_gastos_en_reportes.sql` (reportes solo con confirmados, en CUP) | Aplicado en newa |
| `lib/sql/finanzas/04_salidas_fdi.sql` (gastos directos del Fondo en la bandeja) | Aplicado en newa; `_gasto_egresos` incluye movimientos `gasto` del FDI con id negativo; clasificar no mueve saldo; reclasificar anula sin devolver; anular un gasto manual del Fondo sí devuelve; anular un gasto creado desde un movimiento existente lo devuelve a la bandeja sin mover dinero (regla fijada en 05) |
| `lib/sql/finanzas/05_aprobaciones.sql` (límite y aprobaciones) | Aplicado en newa: tabla `app_cont_config_financiera`, límite por tienda, `fn_gasto_limite_leer/guardar`, gastos/egresos sobre límite en `pendiente_aprobacion`, `fn_fin_resolver_aprobacion` corregida (confirma/descuenta o rechaza), RLS y permisos; sin escritura directa de clientes |
| `lib/sql/finanzas/06_dashboard_reportes_presupuesto.sql` (Fase 5) | Aplicado en newa: `fn_fin_guardia` alineada con la ruta (dueño/gerente/auditor/superadmin), `_fin_resumen_base` con las cuatro dimensiones, utilidad bruta/operativa/neta y márgenes separados; `fn_fin_tendencias` y `fn_fin_flujo_caja` con costo de ventas; presupuesto por subcategoría con `fn_fin_presupuesto_guardar`, `fn_fin_presupuesto_copiar` y `fn_fin_presupuesto_vs_real`; RLS de presupuesto sin escritura directa |
| `verify/06_dashboard_reportes_presupuesto_rollback.sql` | Ejecutado en newa con ROLLBACK: **21 comprobaciones del script OK** (identidades contables, suma de las cuatro dimensiones, auditor permitido, supervisor rechazado, guardar/editar/quitar, copia sin duplicar, RLS) más **3 comprobaciones de cruce** listado/dashboard/presupuesto (100,00 CUP en la tienda 44). Sin datos persistidos |
| `lib/sql/finanzas/07_tpv_clasificacion_egresos.sql` (Fase 6) | Aplicado en newa: helper `_gasto_usuario_tpv_tienda`, RLS de lectura de categorías de gasto para vendedores del TPV, `_gasto_egresos` con `id_subcategoria_gasto`, `_gasto_clasificar_egreso_tpv` (idempotente por `client_uuid`/`id_egreso`, respeta la aprobación por límite), `fn_registrar_egreso_offline_v3`/`_v3_m01` y `fn_gasto_clasificar_egresos` que corrige la categoría editando el gasto existente sin duplicarlo. Los egresos «Contabilizar en Fondo de Caja» siguen siendo traslados y las versiones antiguas del TPV siguen usando v2 (sin clasificar) |
| `verify/07_tpv_clasificacion_egresos_rollback.sql` | Ejecutado en newa con ROLLBACK: v3 con clasificación crea un solo gasto, reintento idempotente, categoría inválida no bloquea el egreso y no crea gasto, v2 antiguo no crea gasto ni clasificación, el dueño corrige la categoría y repetir no cambia nada. RLS del vendedor: lee 34 subcategorías globales de `sale_dinero = true`. Sin datos persistidos |
| `lib/sql/finanzas/08_fin_ingresos_ventas_tpv.sql` (fix HL35) | Aplicado en newa: `_fin_resumen_base` pasa a una envoltura que toma los ingresos de `fn_reporte_ventas_gananciasv5` (ventas completadas y pagadas, las mismas del costo de ventas) en vez de `app_dat_operacion_venta.importe_total` (nulo en las ventas de prueba). La base anterior queda como `_fin_resumen_base_ingresos_ov`. Corrige utilidad bruta/operativa/neta, márgenes, ticket promedio, productos vendidos y las series de `fn_fin_tendencias`; `fn_fin_resumen`, `fn_fin_tendencias` y `fn_fin_flujo_caja` lo heredan sin cambiar sus llamadas |
| `verify/08_fin_ingresos_ventas_rollback.sql` | Ejecutado en newa con ROLLBACK: **6/6 OK**. Tienda 44, diciembre 2026: ingresos 2.180.250,00 CUP (4 ventas completadas y pagadas), costo de ventas 1.668.123,19, gastos 100,00, utilidad bruta/operativa/neta 512.026,81, margen bruto 23,48 %; la tendencia del mes coincide con el resumen |
| `verify/02_pruebas_newa_rollback.sql` | Ejecutado en newa antes de esta sesión: **54 comprobaciones OK**, todo revertido. Ahora incluye además el cambio de plan de la tienda 44 para el bloque FDI; **no se re-ejecutó completo**. El plan del Fondo se verificó aparte en `verify/04` (3 OK) y el flujo TPV tras `04` con 9 comprobaciones focalizadas (OK) |
| `verify/03_salidas_fdi_rollback.sql` | Ejecutado en newa: **12 comprobaciones OK**, todo revertido |
| `verify/04_plan_fondo_rollback.sql` | Ejecutado en newa: **3 comprobaciones OK**, todo revertido |
| `verify/05_aprobaciones_rollback.sql` | Ejecutado en newa: **30 comprobaciones OK**, todo revertido (límite, pendiente sin descontar, gerente sin permiso, saldo insuficiente, aprobar/rechazar TPV y FDI, sin escritura directa) |
| `verify/01_estructura_solo_lectura.sql` | Ejecutado en newa: **17/17 OK** |
| `test/gastos_sql_contract_test.dart` | Ejecutado: **9/9 OK** |
| `test/finanzas_fase5_sql_contract_test.dart` | Ejecutado: **5/5 OK** (contrato del SQL de la Fase 5: guardia, dimensiones, márgenes, tendencias con costo, presupuesto por categoría y ROLLBACK) |
| `test/finanzas_fase6_tpv_test.dart` | Ejecutado: **7/7 OK** (normalización de categorías de gasto, catálogo de sync, formulario/cola/RPC v3 y contrato SQL de idempotencia y corrección del Admin) |
| Fase 4.1: rediseño visual de `/financial` y Gastos con Google Stitch | **Implementado en código; pendiente recorrido visual en la app real**: proyecto Stitch `2838417235159678433`, sistema de diseño "Inventtia Finanzas" (`assets/17011824390508782910`), pantallas escritorio y móvil aplicadas. `analyze` sin errores y **30/30 pruebas** (incluye `finance_ui_layout_test`). La inspección con CUA de Firefox no se pudo completar por falta de permiso. **Ajuste posterior (2026-12-30):** AppBar en `AppColors.primary` en todo el módulo Finanzas y `FinancialMenuWidget` + `EndDrawerButton` en todas sus pantallas |
| `99_rollback.sql` (reversión) | Escrito y probado en newa con `ROLLBACK`: restaura funciones, trigger, permisos y RLS; guarda si hay gastos |
| `fn_gasto_cuentas` / `fn_gasto_registrar`: plan Avanzado para el Fondo | Aplicado en newa y probado con rollback (3 comprobaciones) |
| Pantallas Flutter | Fases 2 a 6 implementadas: Admin con `GastosTab`, `SalidasCajaTab`, formulario, filtros, historial, anulación, exportación Excel/PDF, clasificación individual y en lote, `LimiteGastoCard` en Configuración Financiera, `GastosAprobarDialog`; Dashboard Financiero con estado de resultados, composición de gastos, análisis por cuatro dimensiones, tendencias con costo de ventas y productos rentables; Reportes con selector de mes, rentabilidad, proyecciones, presupuesto editable/copiable y aprobaciones; Historial con filtro corregido. TPV: egreso con «¿Es un gasto?» + subcategoría, cola offline con `id_subcategoria_gasto`, sync con RPC v3 (fallback v2), categorías de gasto descargadas en la caché offline (`expense_subcategories`) y corrección de categoría desde Salidas de caja del Admin. Admin: `gastos_fase2_test` 15/15, `gastos_sql_contract_test` 9/9, `finanzas_fase5_sql_contract_test` 5/5, `finance_ui_layout_test` 4/4, `app_compile_test` y `no_mock_data_contract_test` OK (**36/36**). TPV: `finanzas_fase6_tpv_test` 7/7, `sync_module_catalog_test` 4/4, contratos de egreso/saldo, `offline_readiness_test`, `app_compile_test` y `sync_unificado_test` OK (**37/37** en la corrida final) |
| Main | Sin tocar |

**Newa:** Gastos ya guarda, edita y anula mediante RPC y respeta el límite/aprobaciones; los clientes no escriben directamente en las tablas. Las fases 5 y 6 están aplicadas y verificadas en newa (dashboard/reportes/presupuesto y clasificación del egreso en el TPV). Falta el recorrido manual en web y Android/dispositivo, los scripts de reversión de las fases 5 y 6 y el pase a main.

## 1. Resultado esperado

- Dueño y gerente saben cuánto se gastó, en qué, en qué moneda y de dónde salió el dinero.
- Cada salida de caja del TPV queda marcada como gasto o como otra cosa.
- La utilidad neta descuenta los gastos reales una sola vez.
- Cada gasto se puede analizar por naturaleza, función, relación con la operación y comportamiento.

## 2. Decisiones tomadas

| # | Decisión |
|---|---|
| D1 | Las recepciones de mercancía **salen de Gastos**. Se restan al venderse, como costo de ventas |
| D2 | Un egreso del TPV **ya descontó el dinero** de la venta. En Finanzas solo se marca si es gasto; **no se vuelve a descontar** |
| D3 | Se clasifica primero en el Admin y, en una fase posterior, también en el TPV |
| D4 | Un gasto manual descuenta siempre de una cuenta, del **Fondo de Caja o del Fondo de Inversión** |
| D5 | Un gasto que supere el límite de la tienda queda pendiente hasta que lo apruebe el dueño |
| D6 | Se implementa en newa con permiso de escritura. Main sigue en solo lectura |
| D7 | Un gasto **nunca se borra**: se anula, el dinero vuelve a su origen y el registro sigue en el historial |
| D8 | Todo gasto se clasifica en cuatro dimensiones independientes (apartado 5) |

**Consecuencia de D2 y D4:** una tienda sin cuentas registra sus gastos mediante egresos del TPV. Al intentar un gasto manual, la app le explica que necesita una cuenta. Hoy solo 4 tiendas de main tienen alguna.

## 3. Propuestas mías

| # | Propuesta | ¿Confirmada? | ¿En newa? |
|---|---|---|---|
| P1 | La bandeja muestra egresos **desde el mes de activación**. Los anteriores se consultan cambiando el periodo | No | No (la función acepta periodo; el valor por defecto lo pondrá la pantalla) |
| P2 | La tasa se **congela** con la fecha del gasto. Sin tasa configurada no se guarda: se avisa | No | Sí |
| P3 | Sin límite configurado, no hay aprobación | No | No |
| P4 | El límite se compara en CUP y también se aplica al marcar un egreso como gasto | No | No |
| P5 | El auditor ve los gastos, pero no los modifica | No | Sí |
| P6 | Anular exige motivo. Si el gasto salió de una cuenta, se devuelve el saldo; si venía de un egreso del TPV, el egreso **vuelve a la bandeja** sin mover dinero | No (coincide con D7) | Sí |
| P7 | Importe, moneda, cuenta y fecha no se editan, porque cambian el saldo o la tasa: se anula y se registra de nuevo. El resto sí, y queda en el historial | **Sí** | Sí |
| P8 | Las cuatro dimensiones sustituyen a «tipo de costo», cuyos valores actuales son de compras. El presupuesto pasa a ser por categoría | No | Sí en gastos; presupuesto pendiente (fase 5) |
| P9 | Fuera de este plan: gastos recurrentes, pago de nómina desde RR. HH., cálculo automático de la depreciación y contabilidad de doble partida | No | — |
| P10 | **Excepción a D4:** depreciación, amortización, deterioro y pérdidas cambiarias no sacan dinero, así que se registran sin cuenta | **Sí** | Sí |
| P11 | El catálogo común solo lo cambia un superadmin, y cada tienda puede añadir sus propias subcategorías. Hoy cualquier usuario puede cambiar el de todas | **Sí** | Sí |

## 4. Clasificación de las salidas de caja

Primero se decide **si es un gasto**. Solo entonces se aplica el apartado 5.

| Clasificación | Ejemplo real | ¿Resta utilidad? |
|---|---|---|
| Gasto | «salario custodio» | **Sí** |
| Traslado de dinero | «para depositar» | No |
| Compra de divisa | «usd # x #» | No |
| Compra de mercancía | Pago a proveedor | No, por D1 |
| Ajuste de cobro | «venta cobrada en usd» | No |
| Otro | Requiere nota | No |

- La app **sugiere** según el motivo, y el usuario confirma. Nunca clasifica sola.
- Excepción: un egreso ya contabilizado en Fondo de Caja se reconoce como traslado.
- Se pueden clasificar varios a la vez.

## 5. Clasificación de los gastos

Cada gasto tiene **cuatro clasificaciones a la vez**, que no se excluyen entre sí:

| Dimensión | Pregunta | Valores |
|---|---|---|
| Naturaleza | ¿Qué se gastó? | Depreciación y amortización · Materias primas y materiales · Personal · Transporte · Publicidad · Otros |
| Función | ¿Para qué? | Costo de ventas · Distribución y venta · Administración · Otros |
| Relación con la operación | ¿Es de la actividad normal? | Operativo · No operativo |
| Comportamiento | ¿Cambia con las ventas? | Fijo · Variable |

### Cómo se usa
- El usuario elige solo la **subcategoría**; las cuatro dimensiones se rellenan solas.
- Puede cambiarlas en un gasto concreto. Por ejemplo, el alquiler de un almacén puede pasar de Administración a Distribución y venta.
- Se guardan en el propio gasto: cambiar el catálogo después **no altera los gastos anteriores**.

**Estado:** aprobado. Las 38 subcategorías (29 actuales + 9 nuevas) y sus dimensiones están sembradas en newa, en 12 categorías.

### Valores para el catálogo actual

| Subcategoría | Naturaleza | Función | Relación | Comportamiento |
|---|---|---|---|---|
| Alquileres, Seguros, Consultorías | Otros | Administración | Operativo | Fijo |
| Servicios Públicos | Otros | Administración | Operativo | Variable |
| Comisiones (a vendedores) | Personal | Distribución y venta | Operativo | Variable |
| Viajes y Viáticos | Transporte | Distribución y venta | Operativo | Variable |
| Entretenimiento | Otros | Distribución y venta | Operativo | Variable |
| Publicidad, Redes Sociales, Eventos | Publicidad | Distribución y venta | Operativo | Fijo |
| Materiales ⚠ | Materiales | Costo de ventas | Operativo | Variable |
| Embalaje ⚠ | Materiales | Distribución y venta | Operativo | Variable |
| Herramientas | Materiales | Administración | Operativo | Fijo |
| Fletes ⚠ | Transporte | Distribución y venta | Operativo | Variable |
| Almacenamiento | Otros | Distribución y venta | Operativo | Fijo |
| Gastos Aduaneros ⚠ | Otros | Costo de ventas | Operativo | Variable |
| Salarios, Seguro Social, Capacitación | Personal | Administración | Operativo | Fijo |
| Bonificaciones | Personal | Administración | Operativo | Variable |
| Software, Hardware, Soporte Técnico | Otros | Administración | Operativo | Fijo |
| Mantenimiento de Equipos y de Instalaciones | Otros | Administración | Operativo | Fijo |
| Impuestos Municipales, Otros Impuestos | Otros | Administración | Operativo | Fijo |
| Intereses, Comisiones Bancarias | Otros | Otros | No operativo | Fijo |

### Subcategorías que propongo añadir

| Subcategoría | Naturaleza | Función | Relación | Comportamiento | ¿Sale dinero? |
|---|---|---|---|---|---|
| Salarios de Ventas | Personal | Distribución y venta | Operativo | Fijo | Sí |
| Mano de Obra Directa | Personal | Costo de ventas | Operativo | Variable | Sí |
| Suministros de Oficina | Materiales | Administración | Operativo | Fijo | Sí |
| Depreciación de Equipos | Depreciación | Administración | Operativo | Fijo | **No** |
| Amortización de Intangibles | Depreciación | Administración | Operativo | Fijo | **No** |
| Multas y Sanciones | Otros | Otros | No operativo | Variable | Sí |
| Litigios | Otros | Otros | No operativo | Variable | Sí |
| Pérdidas Cambiarias | Otros | Otros | No operativo | Variable | **No** |
| Deterioro de Activos | Otros | Otros | No operativo | Variable | **No** |

### ⚠ Para no contar dos veces
- La mercancía, los ingredientes, y los fletes y aduanas incluidos en una compra **ya están en el costo del producto**. Las subcategorías marcadas son solo para lo que no pasó por inventario ni por una compra. La pantalla lo avisará.
- Un equipo se registra como gasto al comprarlo **o** se deprecia, nunca las dos cosas.

### Estado de resultados que se obtiene

```
  Ingresos
− Costo de lo vendido (inventario)
− Gastos operativos con función «Costo de ventas»
= Utilidad bruta
− Gastos operativos de distribución y venta
− Gastos operativos de administración
− Otros gastos operativos
= Utilidad operativa
− Gastos no operativos
= Utilidad neta
```

Un gasto no operativo aparece una sola vez, en su línea, sea cual sea su función. Los mismos gastos se podrán ver **por naturaleza** y separados en fijos y variables.

## 6. Fases

Al cerrar cada fase te enseño el resultado y **espero tu visto bueno** antes de empezar la siguiente.

### Fase 0. Preparación
- [x] Activar la escritura del MCP de newa. Antes de cada script se comprueba que es newa (14 tiendas).
- [x] Reproducir G1 en newa. Confirmado, sin dejar datos.
- [x] Sembrar en newa las 10 categorías y 29 subcategorías de main, más las nuevas del apartado 5. Hecho: 12 categorías y 38 subcategorías, resueltas por nombre. También los 4 estados de Fondo de Caja que newa no tenía.
- [x] Guardar los cuerpos anteriores de triggers y funciones en `99_rollback.sql`. Hecho: restaura `fn_registrar_asignaciones_gasto`, `fn_count_pending_operations_optimized` y las 5 funciones de reportes; recrea `trg_registrar_gasto_post_recepcion`; revierte RLS/GRANT a la línea base de main o newa. Probado en newa dentro de una transacción con `ROLLBACK`.

**Listo cuando:** existe un punto de retorno y newa tiene el catálogo. → **Hecho.**

### Fase 1. Base de datos de Gastos
- [x] Ampliar `app_cont_gastos`:
  - descripción, moneda, tasa, importe en CUP, medio de pago, beneficiario y comprobante;
  - las cuatro dimensiones;
  - estado, origen del dinero, cuenta y movimiento vinculados, y clave de reintento;
  - quién anuló, cuándo y por qué.
- [x] Añadir a las subcategorías sus dimensiones por defecto, el aviso de doble conteo, si sale dinero y la tienda propietaria.
- [x] Impedir dos gastos activos para el mismo egreso con un índice único.
- [x] Ampliar `app_cont_egresos_procesados` con la tienda, la clasificación y la nota.
- [x] Corregir el trigger de asignaciones (G1) y retirar el de recepciones (D1 y trampa latente).
- [x] Crear las funciones de servidor:

| Función | Qué hace |
|---|---|
| `fn_gasto_registrar` | Gasto manual: valida, descuenta la cuenta y guarda en una sola transacción |
| `fn_gasto_clasificar_egresos` | Marca uno o varios egresos, **sin mover saldo** |
| `fn_gasto_editar` / `fn_gasto_anular` | Reglas D7, P6 y P7, con historial |
| `fn_gasto_listar` / `fn_gasto_pendientes` | Filtros, paginación y totales por moneda y por dimensión. Sustituyen las consultas una a una |
| `fn_gasto_historial` / `fn_gasto_cuentas` | Añadidas: historial de un gasto y cuentas con saldo para el alta |

- [x] Reutilizar los movimientos de saldo existentes (`dep_crear_extraccion_atomica` y `_fdi_aplicar_movimiento`), sin duplicar su lógica.
- [x] Quitar el permiso de borrar gastos y dejar sin acceso las funciones antiguas (`fn_registrar_gasto`, `fn_modificar_gasto`, `fn_eliminar_gasto`).
- [x] Hacer que `fn_fin_*` y `obtener_analisis_tienda` ignoren los gastos anulados y sumen en CUP (vista `app_v_gasto_confirmado`).
- [x] RLS por tienda en las tablas de gastos: lectura para quien tiene acceso; escritura solo mediante las funciones, para dueño, gerente y superadmin (S1, S2, S3).
- [x] Ofrecer solo las cuentas que permite el plan de la tienda (riesgo del apartado 8). Hecho: `_gasto_plan_avanzado` resuelve el plan por denominación; `fn_gasto_cuentas` solo devuelve cuentas del Fondo con plan Avanzado activo y `fn_gasto_registrar` rechaza `GASTO_PLAN_SIN_FONDO` sin él. Probado en newa con rollback.
- [x] Ejecutar `verify/01_estructura_solo_lectura.sql` y el test `gastos_sql_contract_test.dart`. Hecho: 12/12 y 7/7 OK.

**Listo cuando:** pasan en newa, con `ROLLBACK`, las pruebas de saldo insuficiente, reintento sin duplicar, otra tienda, rol sin permiso, USD sin tasa, egreso repetido, gasto sin salida de dinero, anulación con devolución y egreso que vuelve a la bandeja. → **Hecho: 54 comprobaciones OK.** Sin probar: dos sesiones a la vez.

> **Ya ocurre en newa:** la pantalla actual de Gastos no puede guardar hasta la fase 2.

### Fase 2. Pantalla de Gastos
- [x] Alta con descripción, importe, moneda, cuenta con su saldo, subcategoría, fecha, beneficiario y comprobante. Hecho en `gasto_form_dialog.dart`; usa `fn_gasto_registrar`, clave de idempotencia por formulario y protección contra doble pulsación.
- [x] Solo se pueden elegir subcategorías (G6). Las cuatro dimensiones aparecen rellenas y se pueden cambiar. Hecho: el desplegable solo lista subcategorías; al elegir una se cargan sus cuatro dimensiones y se pueden sobrescribir.
- [x] Editar y anular desde cada gasto (G2). Hecho: `fn_gasto_editar` solo envía campos editables (P7); `fn_gasto_anular` exige motivo y conserva el historial.
- [x] Filtro «Anulados» e historial de cada gasto: quién lo creó, editó o anuló, y por qué. Hecho: estado Confirmados/Pendientes/Anulados/Todos e historial con usuario, fecha, acción, motivo y detalle.
- [x] Buscador, filtros por dimensión, periodo personalizado y totales por moneda con equivalente en CUP. Hecho: `fn_gasto_listar` con búsqueda, cuatro dimensiones, subcategorías, periodo (presets, personalizado y todo el historial) y totales por moneda + CUP.
- [x] Exportar a Excel y PDF. Hecho en `GastosExportService` con datos filtrados (paginando hasta completar el total) y guardado/compartido web y nativo.
- [x] Permiso `financial.edit`, cambio de tienda, protección contra doble pulsación y errores visibles (G8). Hecho: el alta/edición/anulación se oculta sin permiso; auditor solo lee; cambio de tienda recarga; errores con Reintentar; ya no se usa la tienda 1 por defecto.
- [x] Dividir la pantalla actual, de 2.340 líneas, en piezas más pequeñas. Hecho: `financial_expenses_screen.dart` es una cáscara de pestañas; el resto está en `lib/screens/finanzas/`.

**Listo cuando:** se registra, edita y anula un gasto en CUP y otro en USD, el saldo cuadra y los anulados siguen consultables. → **Código y pruebas locales OK; falta el recorrido manual con usuarios reales en web y Android.**

### Fase 3. Bandeja «Salidas de caja»
Sustituye a «Operaciones pendientes».
- [x] Lista de egresos sin clasificar, con turno, vendedor, moneda y sugerencia. Hecho en `salidas_caja_tab.dart` con `fn_gasto_pendientes`; muestra turno, TPV, vendedor, motivo, moneda, sugerencia y filtros de periodo/clasificación.
- [x] Clasificación individual y en lote, reversible con historial. Hecho: `SalidaClasificarDialog` confirma la sugerencia (nunca clasifica sola), exige subcategoría si es gasto y nota si es «Otro»; permite lote y «Volver a pendiente»; cada cambio queda en el historial.
- [x] Retirar las recepciones y la omisión que no funciona (G4, G5). Hecho: la pantalla ya no consulta recepciones ni ofrece «omitir»; la bandeja es solo de egresos/salidas.
- [x] Un solo contador para inicio y bandeja (G7). Hecho: `getPendingOperationsCountOptimized` ya no tiene fallback ni devuelve 0 ante error; inicio y bandeja leen la misma fuente; la bandeja usa por defecto «Todo el historial» para cuadrar con el contador de inicio.
- [x] Incluir los gastos hechos directamente desde el Fondo de Inversión, para que también cuenten. Hecho en `04_salidas_fdi.sql` y corregido en `05`: movimientos `gasto` del FDI en la bandeja con id negativo; clasificar como gasto no vuelve a descontar; reclasificar anula sin devolver; anular un gasto creado desde un movimiento existente lo devuelve a la bandeja sin mover dinero; solo un gasto manual del Fondo devuelve dinero al anularse. Probado con 12 comprobaciones en newa.

**Listo cuando:** marcar un egreso como gasto lo suma una vez, y marcarlo como traslado no cambia la utilidad ni ningún saldo. → **Servidor y pruebas de rollback OK; falta recorrido manual web/Android.**

### Fase 4. Aprobaciones
- [x] Límite por tienda en la configuración financiera, editable solo por el dueño. Hecho: `LimiteGastoCard` en Configuración Financiera; `fn_gasto_limite_leer/guardar`; el servidor solo permite dueño o superadmin activo y el gerente recibe `GASTO_LIMITE_SIN_PERMISO`.
- [x] Un gasto manual que supere el límite queda pendiente **sin descontar**. Al aprobarlo se comprueba el saldo y se descuenta. Hecho: `fn_gasto_registrar` crea `pendiente_aprobacion` y la fila de aprobación sin mover dinero; `fn_fin_resolver_aprobacion` crea la extracción/movimiento al aprobar y falla si no hay saldo, dejando el gasto pendiente. P3/P4 adoptados: sin límite no hay aprobación y la comparación es en CUP.
- [x] Un egreso que supere el límite queda pendiente de reconocer; su dinero ya salió. Hecho: `fn_gasto_clasificar_egresos` crea el gasto pendiente si el equivalente CUP supera el límite; aprobarlo solo lo confirma (no mueve dinero); rechazarlo lo devuelve a la bandeja.
- [x] Solo el dueño o un superadmin aprueba, comprobado en el servidor (S4, R5). Hecho: `fn_gasto_puede_aprobar` dentro de `fn_fin_resolver_aprobacion`; un gerente distinto del dueño recibe `GASTO_APROBACION_SIN_PERMISO`; se revocó la escritura directa en `app_cont_aprobacion_gastos` y `app_cont_config_financiera`; `fn_fin_listar_aprobaciones` usa la guarda de lectura y ya permite al auditor. Probado con 30 comprobaciones en newa.

**Listo cuando:** un gerente no puede aprobar su propio gasto, ni siquiera llamando a la API. → **Hecho en servidor y cliente; 30 comprobaciones OK. Falta recorrido manual web/Android.**

> **Primer pase a main:** al terminar la fase 4, Gastos está completo y puede publicarse sin esperar al resto.

### Fase 4.1. Rediseño visual de Finanzas (`/financial`) y Gastos con Google Stitch

**Objetivo:** modernizar la vista de inicio de Finanzas y todo el flujo de Gastos/Salidas de caja con un lenguaje visual más elegante, denso y legible, que funcione igual de bien en web de escritorio y en móvil, sin cambiar los datos, RPC, permisos ni reglas de negocio ya implementadas.

**Diseño base (Stitch):**
- Proyecto Stitch `2838417235159678433`, sistema de diseño **Inventtia Finanzas** (`assets/17011824390508782910`): Manrope/Inter, primario `#194B8C`, fondo `#F8F9FA`, tarjetas blancas, borde `#E5E7EB`, radios 12, sombras suaves, éxito `#10B981`, aviso `#FF6B35`, error `#DC2626`, info `#4A90E2`.
- Pantallas generadas: dashboard `/financial` escritorio y móvil; Gastos escritorio y móvil.
- La clave del MCP de Stitch se configura en el entorno fuera del repositorio; no se guarda en el repo.

**Checklist:**
- [x] Revisar las propuestas de Stitch y quedarse con la versión más elegante y adaptable; conservar los tokens de Inventtia. Se generaron 4 pantallas (dashboard escritorio/móvil y Gastos escritorio/móvil) y se usaron como base; en Gastos se omitió el sidebar duplicado y se adaptó a la navegación real de la app.
- [x] Rediseñar `/financial` (`financial_screen.dart`): barra superior coherente, hero compacto, KPIs de salidas pendientes/actividad/estado, accesos a Dashboard/Reportes/Gastos/Costos y actividad reciente. En escritorio, contenido centrado y grilla amplia; en móvil, una columna, tarjetas compactas y sin overflow. Se mantienen los estados de carga, error visible, permisos (`financial.edit`, `canViewGanancias`), contador único de pendientes y navegación al elegir tienda.
- [x] Rediseñar Gastos (`financial_expenses_screen.dart`, `gastos_tab.dart`, `salidas_caja_tab.dart`): encabezado y pestañas Gastos/Salidas de caja con contador de pendientes, filtros, resumen de totales por moneda, tarjetas de gasto y salida, acciones de editar/anular/aprobar/rechazar/historial, exportación y estados vacíos. En móvil, filtros apilados y tarjetas legibles; en escritorio, mayor densidad y grilla/lista bien alineada.
- [x] Rediseñar los diálogos de alta/edición, filtros, anulación, aprobación, historial, clasificación y la tarjeta de límite en Configuración Financiera con el mismo lenguaje visual (superficie blanca, borde hairline, radio 16, títulos con jerarquía); se conservan validaciones, idempotencia, doble pulsación y errores visibles.
- [x] Corregir errores de layout/overflow detectados en revisión y pruebas: chips de metadatos que podían desbordar en columnas estrechas, fila de KPIs en media columna móvil (ahora `Wrap`), grilla de módulos que pasa a 2 columnas cuando no caben 4, cabecera compacta de Gastos reorganizada y textos con mojibake corregidos.
- [x] Verificar con `flutter analyze`, `app_compile_test`, `gastos_fase2_test`, `gastos_sql_contract_test`, `no_mock_data_contract_test` y el nuevo `finance_ui_layout_test` (KPI/módulos a 320 px). Resultado: análisis sin errores, **30/30 pruebas**.
- [ ] Recorrido visual manual web/móvil en la app real para confirmar acabados (la inspección con CUA de Firefox no se pudo completar por falta de permiso). Anotar hallazgos en `tasks/hallazgos_pruebas_newa.md`.

**Listo cuando:** `/financial` y Gastos se ven consistentes, elegantes y sin desbordes en escritorio y móvil, conservan todas las funciones y reglas actuales y pasan las verificaciones.

### Fase 5. Dashboard, reportes y presupuesto
- [x] Estado de resultados del apartado 5, por función y por naturaleza (R1), y gráfico corregido (R3): `fn_fin_resumen` devuelve las cuatro dimensiones y utilidades; el dashboard muestra el estado de resultados completo y una dona de composición de gastos por función (sin restar dos veces el costo de ventas).
- [x] Análisis de gastos fijos y variables, y de operativos y no operativos: escalares y arreglos por comportamiento/relación en `fn_fin_resumen`, con tarjetas de análisis en el dashboard.
- [x] Tendencias con costo de ventas (R7), margen bruto correcto (R9) y lectura segura de números (R8): `fn_fin_tendencias` y `fn_fin_flujo_caja` usan `_fin_resumen_base`; `gross_margin` usa `margen_bruto_pct`; el dashboard convierte todo con `_num`.
- [x] Quitar la rotación de inventario hasta que haya un cálculo real (R2): se retiró el KPI; el inventario real sigue disponible en la RPC.
- [x] Crear, editar y copiar presupuestos del mes anterior, por categoría (R4): presupuesto por subcategoría, RPC `fn_fin_presupuesto_guardar`/`fn_fin_presupuesto_copiar`, pestaña Presupuesto con agregar/editar/quitar/copiar y comparación con gasto real por categoría.
- [x] Selector de periodo en reportes, filtro del historial (R6) y acceso del auditor (R10): selector de mes en Reportes; `getActivityHistory` aplica el filtro a los datos y a la paginación; `fn_fin_guardia` acepta dueño/gerente/auditor/superadmin y `ProfitGate` usa `financial.view` en dashboard/reportes.

**Listo cuando:** el gasto del periodo coincide en listado, dashboard, reportes y presupuesto, y la suma de cada dimensión da el mismo total. **Verificado en newa:** 100,00 CUP coinciden en `fn_gasto_listar`, `fn_fin_resumen` y `fn_fin_presupuesto_vs_real`; las sumas por naturaleza, función, comportamiento y relación dan el mismo total (script `verify/06` + 3 cruces). **Pendiente:** recorrido visual manual web/Android y script de reversión de la Fase 5 para el pase a main (la base de main sigue sin tocar).

### Fase 6. Clasificación en el TPV
- [x] Preguntar al vendedor «¿es un gasto?» y, si lo es, la subcategoría. No se le piden las cuatro dimensiones: la pantalla de egreso del TPV muestra las opciones «No / clasificar después» y «Sí, es un gasto»; si elige gasto, pide una subcategoría (solo `sale_dinero = true`) y el servidor aplica las cuatro dimensiones del catálogo. Un egreso contabilizado en Fondo de Caja es traslado, no gasto.
- [x] Descargar las categorías en la sincronización para poder usarlas sin conexión: nuevo módulo `SyncModule.expenseSubcategories`, clave `expense_subcategories` en `offline_data`, RLS de lectura para vendedores del TPV y carga desde caché en la pantalla de egreso. Si no hay categorías descargadas, el egreso se puede registrar sin clasificar.
- [x] Los egresos de versiones antiguas o sin clasificar siguen llegando a la bandeja: las funciones v2 no se tocaron y la v3 crea el egreso igualmente si la clasificación falla (`clasificacion_error`), dejándolo pendiente; probado con v2 y con una subcategoría inválida.
- [x] El Admin puede corregir lo que marcó el vendedor: `fn_gasto_clasificar_egresos` edita el gasto existente cuando cambia la categoría de un egreso ya clasificado como gasto (sin anular ni duplicar), `_gasto_egresos` devuelve `id_subcategoria_gasto` y la bandeja ofrece «Clasificar» también en las salidas ya clasificadas; la pestaña Gastos también permite editar el gasto.

**Listo cuando:** funciona con conexión, sin conexión con datos descargados y sin conexión con datos vacíos, sin duplicar al sincronizar. **Verificado en newa:** RPC v3 + reintento idempotente + categoría inválida + v2 antiguo + corrección del dueño (script `verify/07`, ROLLBACK) y pruebas de contrato/compilación del TPV. **Pendiente:** recorrido manual en dispositivo (online, offline con caché y offline sin categorías), script de reversión de la Fase 6 y pase a main.

### Fase 7. Pase final a main y limpieza
- [ ] Pasar las fases 5 y 6 con el procedimiento del apartado 7.
- [ ] Decidir qué hacer con las pantallas sin ruta (auditoría, tasas, costos de restaurante). No se borran sin tu confirmación.
- [ ] Actualizar `AGENTS.md`, el mapa de funcionalidades y la especificación del Admin.

## 7. Cómo pasar cada bloque a main

1. Volver a comparar main y newa: pueden haber cambiado.
2. Resolver las categorías y los tipos de costo **por nombre**, nunca por id.
3. Entregar script, verificación de solo lectura y reversión.
4. Aplicarlo tú en main, fuera del horario de venta. Yo compruebo el resultado.
5. Publicar el Admin **después** de la base de datos.
6. Probar con una tienda de prueba antes de avisar a las demás.

Los scripts irán en `ventiq_admin_app/lib/sql/finanzas/`, numerados. Los fallos encontrados en newa se anotan en `tasks/hallazgos_pruebas_newa.md`.

## 8. Riesgos

| Riesgo | Cómo se evita |
|---|---|
| Descontar dos veces un egreso del TPV | La función de clasificación no toca saldos, y una prueba lo comprueba |
| Contar dos veces un gasto del Fondo de Inversión | Cada gasto guarda su movimiento, con índice único |
| Contar dos veces un flete o material ya incluido en una compra | Aviso en las subcategorías marcadas; no se puede bloquear automáticamente |
| Que RLS en main corte a clientes antiguos | Solo se cierran las tablas de gastos. `app_dat_entregas_parciales_caja` la usa el TPV: va aparte, en el plan de RLS existente |
| Usar dinero de inversores sin querer | La cuenta del Fondo de Inversión se identifica y pide confirmación |
| Fondo es plan Avanzado y Finanzas es Básico | Solo se ofrecen las cuentas que el plan de la tienda permite |

## 9. Pruebas

- **Dart:** permisos, conversión de moneda, dimensiones, sugerencias, formulario y contratos SQL, además de `app_compile_test` y `no_mock_data_contract_test`.
- **PostgreSQL:** pruebas reales en newa con `ROLLBACK`. Las de contrato solo leen el texto del script.
- **Manual:** recorrido con dueño, gerente y auditor en web y Android.

## 10. Siguiente paso

Por indicación del usuario se continuó el plan: fases 0 a 4 implementadas en newa y en el Admin (código + pruebas locales). Pendiente:
1. Completar el recorrido visual manual web/móvil de `/financial` y Gastos; el rediseño de la fase 4.1 ya está implementado y con análisis/pruebas en verde. Revisar acabados finos (iconografía, espaciados) y corregir lo que aparezca.
2. Recorrido manual con dueño, gerente y auditor en web y Android (apartado 9) antes de dar por cerradas las fases 2 a 4.
3. Fase 5 (Dashboard, reportes y presupuesto): implementada en newa y con pruebas locales en verde. Falta el recorrido visual manual web/Android, el script de reversión y el pase a main.
4. Fase 6 (clasificación en el TPV): implementada en newa y con pruebas locales en verde. Falta el recorrido manual en dispositivo (online, offline con categorías descargadas y offline sin datos), el script de reversión y el pase a main.
5. Confirmar o cambiar P1 a P6, P8 y P9 (apartado 3). Lo ya aplicado en newa se ajusta si cambias algo. En particular, la bandeja quedó por defecto en «Todo el historial» (P1 proponía desde el mes de activación).
6. Primer pase a main al terminar las fases 4.1 a 6, con `01` a `07`, `verify/01` a `verify/07` y los scripts de reversión (main sigue sin tocar; el MCP de producción es de solo lectura).
