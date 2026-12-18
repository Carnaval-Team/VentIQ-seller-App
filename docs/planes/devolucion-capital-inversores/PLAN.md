# Devolución de capital a inversores + participación por producto — plan

**Versión 1.0** · Re-basado contra `newa` (desarrollo) y Main (producción).
Subordinado a `docs/planes/fondo-inversion/PLAN.md` (v6.2, fases 0-10 done) y a
`docs/planes/combustibles/PLAN.md` (isotanques + FIFO, done en newa).

## Contexto y objetivo

Hoy los inversores pueden cubrir una compra al 100 % (`modo_liquidacion =
'inversores'`, `fdi_dat_compra_aporte`) sin que el dinero entre al fondo, y las
liquidaciones reparten **ganancia** por porcentaje o a partes iguales. Lo que
**no** existe: la devolución del **capital** al mismo inversor que lo puso, en
proporción a lo vendido del producto que financió.

**Flujo piloto:** registrar la compra de un isotanque de combustible pagado con
dinero directo de inversores → vender por litro → al liquidar (total o
parcial), devolver a cada inversor su parte del capital en proporción a lo
vendido, y repartir la ganancia por las reglas existentes.

**No-goals:** mover dinero real entre cuentas (la devolución se **declara** en
la liquidación y el dueño entrega el efectivo del recaudo, igual que la
ganancia retirada hoy); intereses de aportes `pasivo` (ya declarados, no
contabilizados — fase 8 del plan FDI); caducidad de aportes; devoluciones
anticipadas fuera de liquidación.

## Decisiones del dueño (cerradas)

| # | Decisión | Consecuencia |
|---|----------|--------------|
| D1 | **El capital se devuelve al liquidar**, total o parcial | La devolución nace dentro de la liquidación por isotanque (y de la general para no-combustible), no es una operación aparte |
| D2 | **El dinero no se gestiona en el libro**: el reporte de liquidación declara la parte de inversión; el dueño saca el efectivo y lo entrega | No hay movimiento `retorno_capital` en `fdi_dat_movimiento`; solo filas declaradas con confirmación de pago (reuso de `pagado_at`/`pagado_por`/`fn_fdi_pagar_inversor`) |
| D3 | **Se devuelve en la moneda del aporte**; si no está disponible, el remanente puede convertirse | La fila declara `moneda` del aporte; la entrega registra `moneda_entregada`/`tasa_entrega` opcional para cubrir la conversión del remanente |
| D4 | **Se devuelve en proporción a las ventas** del periodo liquidado | `capital_devolver = aporte_unidad × cantidad_vendida_en_el_periodo`; el saldo de capital queda pendiente para liquidaciones siguientes hasta agotar el stock |
| D5 | **La participación se gestiona por cantidad**, igual que los costos | `aporte_unidad = aporte_prorrateado_línea / cantidad_línea`; el % de participación es sobre cantidad restante, no sobre valor |
| D6 | **El aporte se prorratea a líneas por costo de línea** | Ningún inversor cobra antes que otro: cada tanque/línea devuelve a todos sus financiadores en proporción. `aporte_línea = monto_eq_total × costo_línea / total_financiado` |
| D7 | **Ganancia: porcentajes de `fdi_dat_inversor`, sobreescribible a partes iguales** | Ya existe `repartir_igual`; la liquidación por isotanque debe exponer la misma opción en UI |
| D8 | **Participación también para no-combustible** | Exige FIFO **virtual por línea de compra**: las ventas del producto consumen las líneas más antiguas con pendiente; "lo que queda de la línea" = comprado − vendido atribuido (misma semántica determinista que D2 de combustibles, calculada al leer y congelada al liquidar) |
| D9 | **Toda cuenta del fondo pertenece a un inversor** (`fdi_dat_cuenta.id_inversor` obligatorio) | No existe dinero sin dueño: el dueño es un inversor más y las ganancias retenidas viven abonadas en cuentas de inversores. El "fondo" deja de ser una entidad anónima: es la suma de las cuentas de los inversores de la tienda |
| D10 | **`id_concepto` muere** | La taxonomía pasa a `inversor + cuenta`: `UNIQUE (id_inversor, nombre)`. "José - Cuenta Cuba - 5.000 USD" |
| D11 | **Dos vías de fondeo coexisten** | El aporte directo a compra (fase 7, sin pasar por el fondo) y el pago desde una cuenta de inversor (modo `fondo`). La atribución de capital une ambas fuentes |
| D12 | **Destino por liquidación y por inversor** | Capital y ganancia se deciden por separado en cada liquidación: efectivo declarado **o** abono a una cuenta del inversor. La cuenta admite monedas nuevas: si solo tenía USD y la liquidación entrega CUP, se crea el saldo CUP en esa cuenta |
| D13 | **Extracciones con motivo y descripción** | Nuevo tipo de movimiento de retiro; lo ejecuta el encargado con rol dueño (los inversores tendrán usuarios con ese rol). El dinero lo maneja una sola persona; el libro registra quién, por qué y con qué descripción |
| D14 | **Limpieza de `newa`** | Los datos FDI de `newa` se resetean antes de la fase 1: no hay backfill. Main sigue sin el módulo |
| D15 | **El pendiente por pagar se acumula** | En cada liquidación todo el dinero decide destino; el remanente del reparto (truncamiento a enteros) y lo declarado-no-pagado se acumulan como **pendiente por pagar por inversor/moneda**, consultable en liquidaciones siguientes para saldarlo. Saldo derivado: `Σ (declarado + remanente) − Σ pagado`, sin tabla de saldo extra |
| D16 | **Saldo a favor con proveedor (wallet)** | Si una compra pagada no se entrega completa, el proveedor retiene lo cobrado de más: se declara crédito por `(id_tienda, id_proveedor)` en la **moneda original del pago**, independiente de cuentas e inversores (no se devuelve a ninguna cuenta, no hereda atribución). Se consume como fuente `wallet_proveedor` en compras posteriores y es visible para no olvidarlo |

## Piezas existentes que este plan respeta

| Pieza | Cómo la usa el plan |
|-------|---------------------|
| `fdi_dat_compra_aporte` (fase 7) | Fuente única del capital: inversor, moneda, `monto_eq_total`, naturaleza |
| `fdi_dat_compra_linea` + `isotanque` (combustibles fase 1-3) | Ancla línea→tanque y costo de línea para el prorrateo D6 |
| Sub-libro `fdi_dat_combustible_movimiento`/`_venta` | FIFO por isotanque ya implementado; devuelve cantidad vendida por tanque y periodo |
| `fn_fdi_crear_liquidacion_combustible` (11 args) | Punto de inserción de la devolución de capital para combustible |
| `fdi_dat_inversor_reparto` + `fn_fdi_pagar_inversor` | Molde de filas declaradas + confirmación de pago con referencia |
| `_fdi_combustible_ventas_elegibles` / `_fdi_ops_elegibles` | Definición única de venta elegible; la devolución usa el mismo periodo/líneas |

## Diseño

### 1. Atribución aporte → línea (D6)

Vista (o tabla materializada si se requiere inmutabilidad posterior) por par
`(id_aporte, id_compra_linea)`:

```
aporte_linea = aporte.monto_eq_total × linea.costo / compra.total_financiado
aporte_unidad_linea = aporte_linea / linea.cantidad
```

Una compra 100 % inversores cumple Σ aportes = total_financiado, así que el
prorrateo es exacto al redondeo; el remanente de centavos va al aporte mayor
(regla explícita, nunca silenciosa).

### 2. Atribución de capital por unidad vendida

- **Combustible**: `(producto, isotanque) → línea de compra → aportes`. El
  sub-libro ya da la cantidad vendida del tanque en el periodo.
- **No-combustible**: FIFO virtual por línea (D8): compras del producto
  ordenadas por fecha de recepción (desempate `id_compra_linea`); las ventas
  elegibles consumen de la más antigua. Computable al leer; se congela al
  liquidar (misma regla que `fdi_dat_combustible_venta`).

### 3. Cuentas por inversor (D9-D13)

- `fdi_dat_cuenta` gana `id_inversor bigint NOT NULL → fdi_dat_inversor` y pierde
  `id_concepto` (D10); `UNIQUE (id_inversor, nombre)`. `fdi_dat_concepto` queda
  sin uso nuevo (tabla legada; se decide borrado en la fase de esquema).
- Saldo por inversor = Σ saldos de sus cuentas — derivable sin tabla nueva.
- Tipos de movimiento nuevos: `abono_inversor` (depósito a su cuenta),
  `retiro`/`extraccion` con `motivo` + `descripcion` obligatorios (D13), y
  `devolucion_capital`/`reparto_ganancia` cuando la liquidación abona a cuenta
  en vez de declarar efectivo (D12).
- Compra pagada desde cuenta de inversor: `fdi_dat_compra_pago.id_cuenta →
  cuenta.id_inversor` da la atribución gratis (D11); el prorrateo a líneas por
  costo (D6) aplica igual que con aportes.

### 4. Devolución de capital en la liquidación

Nueva tabla `fdi_dat_inversor_devolucion` (hermana de `reparto`, porque el
capital no nace de `monto_ganancia_retirada`):

- `id_detalle` → detalle de liquidación, `id_inversor`, fuente del capital
  (`id_aporte` **o** `id_pago` según la vía D11), `id_compra_linea`/`isotanque`,
  `moneda` (del aporte o del pago), `monto`, `destino` (`efectivo`|`cuenta`),
  `id_cuenta` (si abona), `moneda_entregada`, `tasa_entrega`,
  `pagado_at/pagado_por/referencia_pago`.
- Guardas: acumulado devuelto por fuente ≤ monto (trigger), inmutable con
  liquidación confirmada, idempotencia por clave de la liquidación.
- `fn_fdi_crear_liquidacion_combustible` y la general insertan las filas en la
  misma transacción que el detalle y el reparto de ganancia; el reparto de
  ganancia gana la misma bifurcación de destino (D12): fila declarada o
  abono a cuenta con movimiento `reparto_ganancia`.

### 5. Pendiente por pagar acumulado (D15)

El remanente del reparto deja de "quedar en el fondo" (que ya no es anónimo):
se declara como pendiente por pagar por inversor/moneda junto a lo declarado
y no pagado. Vista/saldo derivado por `(id_inversor, moneda)`: suma de filas
declaradas + remanente, menos pagos confirmados. Las liquidaciones siguientes
muestran el pendiente anterior para saldarlo en la misma operación.

### 6. Saldo a favor con proveedor (D16)

Nueva tabla `fdi_dat_proveedor_credito` por `(id_tienda, id_proveedor,
moneda)`:

- **Alta**: operación "declarar crédito" sobre una compra pagada con faltante
  que no va a llegar; registra `monto = pagado − valor_recibido`, la compra
  queda cerrada con el crédito declarado. Moneda = la del pago original.
- **Consumo**: nueva compra admite fuente `wallet_proveedor` que debita el
  saldo; `fdi_pago_fuente_check` gana la rama (hoy solo `fondo`/`aporte`).
- **Atribución**: independiente — no se devuelve a cuentas de inversor ni
  hereda la proporción de aportes (decisión del dueño).
- **Visibilidad**: saldo en el detalle del proveedor y aviso al liquidar una
  compra nueva del mismo proveedor.

### 7. Participación por producto

RPC/vista `fn_fdi_participacion_producto(p_id_tienda, p_id_producto)`:
cantidad restante por línea/tanque × `aporte_unidad` → por inversor: unidades
atribuidas, % del stock, equivalente monetario informativo. Para combustible el
desglose es por isotanque; para el resto por línea de compra.

**Combustible — dos % de capital/stock (no son % de ganancia):**

1. **Producto** (`por_inversor` / `pct_stock`): sobre todo el stock restante con
   inversor (suma de tanques).
2. **Isotanque** (`filas[].inversores` / `pct_linea`): quién financió ese tanque
   (compras + costos de recepción).

El % de `fdi_dat_inversor.porcentaje` solo reparte **ganancia neta** al liquidar.

## Fases

| Fase | Contenido | Estado |
|------|-----------|--------|
| 0 | Limpieza de `newa` (D14): borrado controlado de datos FDI (movimientos, saldos, compras/aportes, cuentas, inversores) con script reversible y verify | hecha en newa — `lib/sql/devolucion_capital/00_limpieza_newa.sql`; verify 16/16; copia en `fdi_bak_d14` |
| 1 | Cuentas por inversor: `id_inversor` NOT NULL en `fdi_dat_cuenta`, salida de `id_concepto`, UNIQUE por inversor, tipos `abono_inversor`/`retiro` con motivo+descripción, RPC de extracción; verify | hecha en newa — `lib/sql/devolucion_capital/01_cuentas.sql`; verify 13/13 |
| 2 | Vista/prorrateo aporte→línea + unión vía cuenta (D11) + `fn_fdi_participacion_producto` (combustible con isotanque; no-combustible con FIFO virtual) + `verify` | hecha en newa — `lib/sql/devolucion_capital/02_participacion.sql`; verify 7/7 |
| 3 | `fdi_dat_inversor_devolucion` + vistas de pendiente y de lo declarado + rama de capital en `fn_fdi_crear_liquidacion_combustible` con destino efectivo/cuenta (D12) + guardas + `verify` | hecha en newa — `lib/sql/devolucion_capital/03_devolucion_combustible.sql`; verify 9/9 |
| 4 | Devolución en liquidación general (no-combustible, con FIFO virtual congelado) + reparto de ganancia con destino cuenta + pendiente acumulado (D15) + `verify` | hecha en newa — `lib/sql/devolucion_capital/04_liquidacion_general.sql`; verify 8/8 |
| 5 | Wallet de proveedor (D16): tabla de crédito, declarar desde compra pagada con faltante, fuente `wallet_proveedor` en pagos, saldo visible; `verify` | hecha en newa — `lib/sql/devolucion_capital/05_credito_proveedor.sql`; verify 7/7 |
| 6 | UI: gestión de cuentas por inversor, extracciones con motivo, preview con "capital a devolver" y pendiente acumulado, destinos por inversor, checkbox partes iguales en isotanque, crédito de proveedor en detalle/alta de compra, vista de participación en el producto | hecha — cuentas por inversor y extracción en el fondo; participación en el detalle del producto; crédito en el alta y en el detalle de la compra |
| 7 | E2E del dueño: isotanque pagado con aportes/cuenta → ventas → liquidación parcial → devolución a efectivo y a cuenta → segunda liquidación agota capital y salda pendiente → compra con faltante → crédito → consumo en compra nueva | pendiente |

**Entorno**: desarrollo y verificación en `newa`; Main recibe por el pase
formal del equipo (regla heredada del plan FDI).

### Bitácora

- 2026-12-17 · Liquidación combustible **sin merma**: solo ventas. Preview/crear dejan de calcular/registrar `capital_merma` / `ganancia_neta` (`10_liquidacion_sin_merma.sql` en newa). Las mermas se siguen viendo y gestionando en el detalle del isotanque. UI del diálogo ignora campos legado.
- 2026-12-14 · Aclaración UI combustible: hay **dos % de participación de capital/stock**, no de ganancia. (1) **Producto** (`por_inversor` / `pct_stock`): sobre todo el stock restante con inversor (suma de tanques). (2) **Isotanque** (`filas[].pct_linea`): quién financió ese tanque (compras + costos de recepción). El % de `fdi_dat_inversor.porcentaje` solo reparte ganancia al liquidar. Liquidación FIFO de capital: compra → costos de recepción (la merma quedó fuera de liquidación el 2026-12-17).
- 2026-12-14 · Costos de recepción en participación/capital (`newa`): `09_participacion_y_capital_recepcion.sql` — `id_recepcion_costo_fuente` + CHECK, `fn_fdi_participacion_producto` con desglose compra/recepción, `fn_fdi_capital_a_devolver`/`registrar` con `tipo_origen=costo_recepcion`. Verify 5/5. UI de participación muestra «Recepción: …».
- 2026-12-14 · Merma en liquidación combustible (`newa`): `08_merma_liquidacion_combustible.sql` — `fn_fdi_capital_merma_a_devolver` / `fn_fdi_registrar_devolucion_merma` (`tipo_origen=merma`, tope ganancia), preview con `capital_merma`/`ganancia_neta`, crear sin cambiar firma de 11 args. Verify 6/6. UI del diálogo muestra bruta / merma / neta.
- 2026-12-14 · Escritura C7 en `newa`: `07_registrar_costo_fuente.sql` (`fn_fdi_registrar_recepcion_costo_fuentes`) + UI de recepción (selector inversor/cuenta obligatorio con compra + costos). Verify 4/4.
- 2026-12-14 · Fase esquema+vistas en `newa`: `06_merma_y_costos_recepcion.sql` (`tipo_origen`, `fdi_dat_recepcion_costo_fuente` + RLS) y `06b_vistas_merma_costos_recepcion.sql` (`fdi_v_devolucion_capital.tipo_origen`, `fdi_v_capital_pendiente` resta solo venta/merma, `fdi_v_recepcion_costo_pendiente`, `fdi_v_merma_capital_pendiente`). Verify 10/10.
- 2026-12-14 · Cierre para implementar: (1) mermas + costos de recepción en el mismo pase; (2) costo adicional de recepción con compra → **obligatorio** elegir quién pagó (inversor/cuenta); (3) mermas solo combustible; costos de recepción en combustible y normal. Planes: `cobertura-mermas-ganancia.md`, `costos-recepcion-retorno-capital.md`.
- 2026-12-14 · Aclaración de mermas: el producto mermado es **capital a devolver** (no usa el % de ganancia); como no se vende, ese capital se cubre **descontando de la ganancia** del periodo liquidado; las liquidaciones siguen por periodos y el pendiente baja al ir reportando mermas. Plan actualizado: `cobertura-mermas-ganancia.md`.
- 2026-12-14 · Aclaración de retorno: los **costos adicionales de recepción** (transporte, aterrizaje, etc.) en una recepción vinculada a compra son capital a devolver al inversor que los pagó, en proporción a lo vendido, para combustible por isotanque y producto normal por línea. Plan: `costos-recepcion-retorno-capital.md`. Pendiente de implementar.
- 2026-12-03 · Fase 6 cerrada en el admin. La cuenta se crea con `id_inversor` y el alta ya no envía `id_concepto`. En el saldo, Extraer llama a `fn_fdi_extraer` con motivo y descripción. El detalle del producto abre la participación (`fn_fdi_participacion_producto`). El alta de compra ofrece el crédito del proveedor cuando hay saldo; el detalle ya lo declaraba y lo usaba. El preview de capital, los destinos y «Repartir a partes iguales» del isotanque ya estaban en los diálogos de las fases 3 y 4. No se abrió la app.
- 2026-12-03 · Fase 5 cerrada en `newa`. `fdi_dat_proveedor_credito` anota el alta y el consumo; `fdi_v_proveedor_credito` es el saldo (security invoker). Declarar no marca la compra `completada`: pone `cierre_credito` y un disparador impide otra recepción, porque `completada` exige pendiente 0. El pago `wallet_proveedor` no mueve el fondo. La reserva y el pago, con la misma firma, descuentan lo ya cubierto por ese origen. El detalle de la compra muestra el saldo y deja declarar el faltante o usarlo. Prueba con rollback: compra de 1.000 con 400 recibidos → crédito 600; una recepción más se rechaza; la compra siguiente de 600 queda pagada y el saldo en 0. Verify 7/7. Las `fdi_*` siguen vacías.
- 2026-12-03 · Fase 0 cerrada en `newa`. `00_limpieza_newa.sql` copia todas las `fdi_*` a `fdi_bak_d14` y las vacía en una transacción; el rollback las restaura. Los triggers de usuario se apagan dentro de esa transacción porque `fn_fdi_aporte_validar` rechaza el DELETE. También se desligaron 11 costos de recepción y 5 huellas `fdi_idempotency_key`/`fdi_solicitud` (van en el respaldo). No se tocaron productos, inventario ni operaciones, ni el `precio_promedio` ya escrito. `verify/00_limpieza.sql` 16/16. Contrato: `test/devolucion_capital_limpieza_sql_contract_test.dart`.
- 2026-12-03 · Fase 1 cerrada en `newa`. La cuenta exige `id_inversor` de la misma tienda y `UNIQUE (id_inversor, nombre)`; `id_concepto` salió de la cuenta y `fdi_dat_concepto` sigue como tabla legada. Las seis lecturas que joinaban el concepto ahora leen al inversor y conservan la firma (`p_id_concepto` ya no filtra; el texto `concepto` es el nombre del inversor). `fn_fdi_extraer` es solo del dueño, descuenta saldo y es idempotente. Postgres no admite un CHECK diferible, así que la exigencia de motivo y descripción es el constraint trigger `trg_fdi_retiro_texto`, que lee la fila vigente. `abono_inversor` entra en el check de tipos y todavía no tiene RPC. Prueba con rollback: sin dueño `42501`, retiro sin texto rechazado, 100−40 = 60, reintento duplicado no vuelve a descontar. Verify 13/13. El alta de cuentas del admin sigue enviando `id_concepto` hasta la fase 6.
- 2026-12-03 · Fase 2 cerrada en `newa`. `fdi_v_aporte_linea` (security invoker) reparte cada aporte vigente y cada pago `origen = fondo` sobre las líneas: `monto_eq × costo_linea / total_financiado`, a centavos. El residuo queda en `remanente_centavos` del aporte mayor (monto, vía `aporte` antes que `cuenta`, id menor) y `fn_fdi_aplicar_remanente` lo suma ahí. `fn_fdi_participacion_producto` lee eso sobre lo recibido y no congelado: combustible consume primero la existencia inicial y después las líneas del tanque (FIFO del sub-libro más merma); el resto consume las ventas pagadas en estado 2, de la recepción más antigua. Prueba con rollback: 300.000/200.000 exactos (unidad 300 y 200); línea de 10 contra total 30 → 3,34 + 3,33 + 3,33 y el centavo en el primer inversor; 1.000 recibidos sin ventas → 600/400, 60 %/40 %. Verify 7/7. No se escribió nada: las `fdi_*` siguen vacías.
- 2026-12-03 · Fase 4 cerrada en `newa`. La liquidación general, con la misma firma de 11 argumentos, devuelve el capital de lo que no es combustible y congela el FIFO en `fdi_dat_venta_linea` antes de marcar las órdenes. La ganancia elige efectivo o abono `reparto_ganancia`. `fdi_v_pendiente_pagar` junta lo declarado sin confirmar (capital y ganancia) y el remanente, si el reparto no absorbió el centavo. El diálogo muestra `capital_a_devolver` y `pendiente_anterior`. Prueba con rollback: 40 unidades → 24 y 16; la venta siguiente de 60, ya descontadas las 40, → 36 y 24; el pendiente de A queda en 60,60 (capital en efectivo más 0,60 de ganancia) y la cuenta de B en 40,40. Verify 8/8. Las `fdi_*` siguen vacías.
- 2026-12-03 · Fase 3 cerrada en `newa`. `fdi_dat_inversor_devolucion` guarda el capital (RLS, tope por línea y por fuente, inmutable salvo confirmar el pago en efectivo). La lectura no se quedó atrás: `fdi_v_capital_pendiente` es lo que falta y `fdi_v_devolucion_capital` es lo ya declarado. El preview del isotanque incluye `capital_a_devolver` y la liquidación, con la misma firma de 11 argumentos, escribe esas filas: efectivo declarado o abono `devolucion_capital` (crea el saldo de la moneda si la cuenta no lo tenía). El diálogo muestra ese capital y el destino por inversor. Prueba con rollback: 400 L → 120.000 y 80.000; congelados esos litros, pedir 700 solo atribuye los 600 que quedan y el pendiente cierra en 0; la cuenta del segundo inversor queda en 200.000; un peso de más y cambiar el monto se rechazan. Verify 9/9. Las `fdi_*` siguen vacías. `reparto_ganancia` queda para la fase 4.

## E2E del piloto (fase 5)

1. Tienda con 2 inversores (60/40). Compra `inversores` de un isotanque T-01:
   1.000 L a 500 = 500.000, aportes 300.000 + 200.000.
2. Vender 400 L. Liquidar T-01 parcial → devuelve a A `300.000 × 0,4 = 120.000`
   y a B `200.000 × 0,4 = 80.000` (misma moneda de sus aportes); ganancia
   repartida por porcentaje o partes iguales.
3. Vender 600 L restantes. Liquidar → devuelve los 180.000 + 120.000 restantes;
   acumulado por aporte = monto total, guarda impide excederlo.
4. `fn_fdi_participacion_producto` entre ambas liquidaciones muestra 60/40 del
   stock restante; al agotar, participación 0.

## Deuda / abierto

- Interés de aportes `pasivo`: sigue siendo declarado, no contabilizado
  (herencia fase 7/8 del plan FDI).
- Conversión del remanente (D3): definir en fase 4 cómo la pantalla de pago
  registra `moneda_entregada`/`tasa_entrega` cuando se entrega en otra moneda.
