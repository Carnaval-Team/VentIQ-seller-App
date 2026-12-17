# Plan: cobertura de mermas con ganancia en la devolución de capital (combustibles)

> **Estado 2026-12-17:** las liquidaciones **ya no** cubren mermas. Solo manejan
> ventas; las mermas se muestran y gestionan en el detalle del isotanque.
> Queda este documento como diseño histórico. El desenganche está en
> `lib/sql/devolucion_capital/10_liquidacion_sin_merma.sql`.

**Estado:** SQL en newa (cálculo + escritura + preview/crear); UI de desglose pendiente  
**Relacionado con:**
- `docs/planes/devolucion-capital-inversores/PLAN.md`
- `docs/planes/devolucion-capital-inversores/costos-recepcion-retorno-capital.md`
- `docs/planes/combustibles/PLAN.md`  
**Fecha:** 2026-12-11 · **Aclaración:** 2026-12-14

## 1. Problema

La devolución de capital en combustibles se calcula hoy solo sobre lo **vendido**:

```
capital_ventas = cantidad_vendida × aporte_unidad
```

Una **merma** quita producto del tanque sin venta. Ese producto sigue siendo **dinero de inversión** que hay que devolver a los inversores. Si no se trata, al vaciar el tanque queda capital pendiente aunque ya no haya stock.

## 2. Decisión cerrada (aclarada)

1. La merma es **capital de inversión a devolver**, no una pérdida que se ignore.
2. **No** se reparte con el % de ganancia del inversor: esa parte no es utilidad; es retorno de capital al mismo ritmo / proporción del aporte del tanque.
3. Como ese producto **no se vende**, el dinero para devolver ese capital **sale de la ganancia** del periodo liquidado (`ganancia_bruta − capital_merma`).
4. La liquidación **sigue siendo por periodos** (desde / hasta del isotanque), igual que hoy.
5. A medida que se **reportan mermas**, en cada liquidación del periodo correspondiente se cubre lo pendiente (hasta donde alcance la ganancia de ese corte) y el capital / la ganancia neta **van bajando**; lo que no quepa en un periodo queda para el siguiente.

También se mantiene:

- Devolución por **tanque (FIFO)**, no por el % global del producto.
- La ganancia repartible entre socios es solo la **ganancia neta** después de cubrir merma.

## 3. Reglas de cálculo

Para un isotanque en una liquidación del periodo `[desde, hasta]`:

1. **Capital por ventas (sin cambios):**
   - `capital_ventas = cantidad_vendida_periodo × aporte_unidad`
   - Incluye capital de compra y, cuando exista, capital de costos de recepción del plan hermano.
   - Se atribuye a cada financiador del tanque en la proporción de su aporte (`fdi_v_aporte_linea` + fuentes de recepción).

2. **Merma del periodo / pendiente:**
   - Entran las mermas **reportadas** cuya operación no esté cancelada ni devuelta (último estado distinto de 3 y 4).
   - Criterio de periodo: mermas con fecha en el rango liquidado **más** cualquier `merma_pendiente` no cubierta en liquidaciones anteriores del mismo tanque (para que “vaya bajando” al reportarse y liquidarse).
   - `merma_compensada`: unidades ya cubiertas en liquidaciones anteriores (`tipo_origen = 'merma'`).
   - `merma_a_cubrir = GREATEST(merma_en_alcance − merma_compensada, 0)`.

3. **Capital por merma (retorno de inversión, no ganancia):**
   - `capital_merma_objetivo = merma_a_cubrir × aporte_unidad` (más tramo de costos de recepción por unidad, si aplica).
   - Se declara como **devolución de capital** a cada inversor en la proporción de su aporte al tanque / línea — **no** con el % de ganancia.
   - **Tope 1:** no superar `ganancia_bruta` del periodo.
   - **Tope 2:** no superar el capital pendiente por fuente / inversor.
   - Si la ganancia del periodo alcanza → se cubre todo lo reportado pendiente en ese corte.
   - Si no alcanza → se cubre hasta agotar ganancia (ganancia neta = 0) y el resto sigue pendiente para la **siguiente liquidación por periodo**.

4. **Ganancia neta repartible:**
   - `ganancia_neta = ganancia_bruta − capital_merma_cubierto`
   - Sobre `ganancia_neta` sí aplica el % de ganancia o partes iguales.

## 4. Ejemplo de referencia (`ISO12345677`)

- Compra: 23.500 u × 2,00 USD = 47.000 USD (Cesar 42,55 %, Odeimys 42,55 %, Yoelvis 14,89 %).
- Periodo 1: se venden 10.000 u y se reportan 200 u de merma.
  - Capital ventas: 20.000 USD.
  - Capital merma: 200 × 2,00 = 400 USD → se descuenta de la ganancia del periodo y se **devuelve como capital** (170,20 Cesar, 170,20 Odeimys, 59,60 Yoelvis).
  - Ganancia neta = ganancia bruta − 400.
- Periodo 2: se reportan otras 300 u de merma y hay más ventas.
  - Las 300 u nuevas (+ cualquier resto no cubierto del periodo 1) bajan otra vez de la ganancia de ese corte y se devuelven como capital.
- Al cerrar el tanque, venta + merma cubierta = 100 % del capital aportado (compra ± costos de recepción).

## 5. Cambios técnicos previstos

### 5.1 Base de datos (aditivo, primero en `newa`)
- **Sin cambiar la firma de 11 parámetros** de `fn_fdi_crear_liquidacion_combustible` ni de `fn_fdi_crear_liquidacion`.
- Registrar el origen de cada devolución en `fdi_dat_inversor_devolucion` (p. ej. `tipo_origen text DEFAULT 'venta' CHECK (tipo_origen IN ('venta', 'merma'))` + `unidades_base numeric`) para saber cuánta merma ya fue compensada por `(id_compra_linea, isotanque)` y no duplicar entre periodos.
- Si se crea tabla nueva: **RLS obligatorio** + policies por tienda en el mismo script.
- Preview y `fn_fdi_crear_liquidacion_combustible`:
  1. Calcular `merma_a_cubrir` (periodo + pendiente anterior).
  2. Insertar devoluciones de capital por merma (destino efectivo / cuenta; tope por fuente).
  3. Descontar `capital_merma_cubierto` de la ganancia **antes** del reparto de utilidad.
- Verify + rollback.

### 5.2 Cliente (`ventiq_admin_app`)
- Diálogo de liquidación por isotanque: en el preview del periodo mostrar
  - Capital por ventas
  - Capital por merma (retorno de inversión; descontado de ganancia)
  - Ganancia neta a repartir
- Dejar claro en copy que la merma **no** usa el % de ganancia: es devolución de capital.

## 6. Casos de prueba antes de cerrar

1. Tanque sin mermas: idéntico al actual.
2. Merma reportada en un periodo con ganancia suficiente: se devuelve el capital de esas unidades en ese corte; la ganancia neta baja exactamente ese monto; el % de ganancia solo aplica al resto.
3. Varios periodos con mermas sucesivas: cada liquidación cubre lo nuevo (+ pendiente) y el capital pendiente del tanque va bajando.
4. Periodo con ganancia menor al capital de merma: se cubre hasta ganancia = 0; el resto espera el siguiente periodo.
5. Merma cancelada / devuelta (estado 3 o 4): no genera cobertura.
6. Segunda liquidación tras cubrir una merma: no la vuelve a cobrar.

## 7. Fuera de alcance

- Cambiar el FIFO de ventas ni el orden de tanques.
- Usar el % de ganancia del inversor para repartir la merma.
- Recalcular liquidaciones históricas ya confirmadas.
- Aplicar esta regla a producto no combustible sin sub-libro de merma por tanque (queda para otro diseño si hace falta).
