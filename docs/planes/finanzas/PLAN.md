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
| `lib/sql/finanzas/02_gastos_funciones.sql` (`fn_gasto_*`, contador) | Aplicado en newa |
| `lib/sql/finanzas/03_gastos_en_reportes.sql` (reportes solo con confirmados, en CUP) | Aplicado en newa |
| `verify/02_pruebas_newa_rollback.sql` | Ejecutado en newa: **54 comprobaciones OK**, todo revertido |
| `verify/01_estructura_solo_lectura.sql` | Escrito, **sin ejecutar** |
| `test/gastos_sql_contract_test.dart` | Escrito, **sin ejecutar** |
| `99_rollback.sql` (reversión) | **Falta**. Se interrumpió al generarlo |
| Pantallas Flutter | Sin tocar |
| Main | Sin tocar |

**Consecuencia ya activa en newa:** la pantalla actual de Gastos no puede guardar, editar ni borrar (se quitaron esos permisos a los clientes). Funcionará de nuevo con la fase 2.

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
- [ ] Guardar los cuerpos anteriores de triggers y funciones en `99_rollback.sql`. **Falta**: la generación se interrumpió.

**Listo cuando:** existe un punto de retorno y newa tiene el catálogo. → **Falta el punto de retorno.**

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
- [ ] Ofrecer solo las cuentas que permite el plan de la tienda (riesgo del apartado 8). **Falta**: `fn_gasto_cuentas` lista todas.
- [ ] Ejecutar `verify/01_estructura_solo_lectura.sql` y el test `gastos_sql_contract_test.dart`. **Falta.**

**Listo cuando:** pasan en newa, con `ROLLBACK`, las pruebas de saldo insuficiente, reintento sin duplicar, otra tienda, rol sin permiso, USD sin tasa, egreso repetido, gasto sin salida de dinero, anulación con devolución y egreso que vuelve a la bandeja. → **Hecho: 54 comprobaciones OK.** Sin probar: dos sesiones a la vez.

> **Ya ocurre en newa:** la pantalla actual de Gastos no puede guardar hasta la fase 2.

### Fase 2. Pantalla de Gastos
- [ ] Alta con descripción, importe, moneda, cuenta con su saldo, subcategoría, fecha, beneficiario y comprobante.
- [ ] Solo se pueden elegir subcategorías (G6). Las cuatro dimensiones aparecen rellenas y se pueden cambiar.
- [ ] Editar y anular desde cada gasto (G2).
- [ ] Filtro «Anulados» e historial de cada gasto: quién lo creó, editó o anuló, y por qué.
- [ ] Buscador, filtros por dimensión, periodo personalizado y totales por moneda con equivalente en CUP.
- [ ] Exportar a Excel y PDF.
- [ ] Permiso `financial.edit`, cambio de tienda, protección contra doble pulsación y errores visibles (G8).
- [ ] Dividir la pantalla actual, de 2.340 líneas, en piezas más pequeñas.

**Listo cuando:** se registra, edita y anula un gasto en CUP y otro en USD, el saldo cuadra y los anulados siguen consultables.

### Fase 3. Bandeja «Salidas de caja»
Sustituye a «Operaciones pendientes».
- [~] Lista de egresos sin clasificar, con turno, vendedor, moneda y sugerencia. Servidor hecho (`fn_gasto_pendientes`); falta la pantalla.
- [~] Clasificación individual y en lote, reversible con historial. Servidor hecho; falta la pantalla.
- [~] Retirar las recepciones y la omisión que no funciona (G4, G5). Servidor hecho (ya no cuenta recepciones); falta la pantalla.
- [~] Un solo contador para inicio y bandeja (G7). `fn_count_pending_operations_optimized` ya usa la bandeja; falta quitar el cálculo alternativo del cliente.
- [ ] Incluir los gastos hechos directamente desde el Fondo de Inversión, para que también cuenten.

**Listo cuando:** marcar un egreso como gasto lo suma una vez, y marcarlo como traslado no cambia la utilidad ni ningún saldo.

### Fase 4. Aprobaciones
- [ ] Límite por tienda en la configuración financiera, editable solo por el dueño.
- [ ] Un gasto manual que supere el límite queda pendiente **sin descontar**. Al aprobarlo se comprueba el saldo y se descuenta.
- [ ] Un egreso que supere el límite queda pendiente de reconocer; su dinero ya salió.
- [ ] Solo el dueño o un superadmin aprueba, comprobado en el servidor (S4, R5).

**Listo cuando:** un gerente no puede aprobar su propio gasto, ni siquiera llamando a la API.

> **Primer pase a main:** al terminar la fase 4, Gastos está completo y puede publicarse sin esperar al resto.

### Fase 5. Dashboard, reportes y presupuesto
- [ ] Estado de resultados del apartado 5, por función y por naturaleza (R1), y gráfico corregido (R3).
- [ ] Análisis de gastos fijos y variables, y de operativos y no operativos.
- [ ] Tendencias con costo de ventas (R7), margen bruto correcto (R9) y lectura segura de números (R8).
- [ ] Quitar la rotación de inventario hasta que haya un cálculo real (R2).
- [ ] Crear, editar y copiar presupuestos del mes anterior, por categoría (R4).
- [ ] Selector de periodo en reportes, filtro del historial (R6) y acceso del auditor (R10).

**Listo cuando:** el gasto del periodo coincide en listado, dashboard, reportes y presupuesto, y la suma de cada dimensión da el mismo total.

### Fase 6. Clasificación en el TPV
- [ ] Preguntar al vendedor «¿es un gasto?» y, si lo es, la subcategoría. No se le piden las cuatro dimensiones.
- [ ] Descargar las categorías en la sincronización para poder usarlas sin conexión.
- [ ] Los egresos de versiones antiguas o sin clasificar siguen llegando a la bandeja.
- [ ] El Admin puede corregir lo que marcó el vendedor.

**Listo cuando:** funciona con conexión, sin conexión con datos descargados y sin conexión con datos vacíos, sin duplicar al sincronizar.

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

No avanzo sin tu indicación. Pendiente de ti:
1. Confirmar o cambiar P1 a P6, P8 y P9 (apartado 3). Lo ya aplicado en newa se ajusta si cambias algo.
2. Decidir si cierro la fase 0 y 1 (reversión, verificación de solo lectura y test de contrato) antes de pasar a la fase 2.
3. Si prefieres dejar newa como estaba hasta aprobar todo, primero hay que generar `99_rollback.sql` y aplicarlo.
