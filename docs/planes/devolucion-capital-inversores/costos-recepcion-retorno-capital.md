# Plan: costos adicionales de recepción en el retorno de capital

**Estado:** pendiente de implementación  
**Relacionado con:**
- `docs/planes/devolucion-capital-inversores/PLAN.md`
- `docs/planes/devolucion-capital-inversores/cobertura-mermas-ganancia.md`
- `docs/planes/fondo-inversion/15-plan-compras-costos.md`  
**Fecha:** 2026-12-14

## 1. Aclaración del retorno de la inversión

Se mantiene el modelo ya cerrado:

1. **Capital de la compra** se devuelve al liquidar, **en proporción a las unidades vendidas** de la línea / isotanque (FIFO).
2. **Combustible:** por isotanque. **Producto normal:** por línea de compra (FIFO virtual).
3. **Mermas (solo combustible):** el costo de la merma se **descuenta de la ganancia** del tanque para completar el capital; ver `cobertura-mermas-ganancia.md`.
4. **Ganancia:** se reparte aparte (porcentajes de inversor o a partes iguales).

Esta pieza añade un capital que hoy no entra en el retorno: los **costos adicionales de la recepción**.

## 2. Problema

Cuando hay una **compra** y en su **recepción** se cargan costos adicionales (transporte, aduana, seguro, cargo de importadora aterrizado, etc.):

- Esos importes **sí capitalizan** el producto (`app_dat_recepcion_producto_costo` → `precio_promedio`).
- **No** quedan registrados como capital a devolver al inversor (o cuenta) que los pagó.
- `fdi_v_aporte_linea` / `fn_fdi_participacion_producto` / `fdi_dat_inversor_devolucion` solo miran el capital de la **compra** (`aporte` o `pago origen = fondo`), no el dinero extra de la recepción.

Resultado: al liquidar se recupera el costo de factura, pero el transporte (u otro costo) que pagó un inversor **no se le retorna**.

Aplica a **cualquier producto**: combustible por isotanque y productos normales por línea.

## 3. Decisiones cerradas

| # | Decisión | Consecuencia |
|---|----------|--------------|
| C1 | Los costos adicionales de una recepción **vinculada a compra** son **capital a devolver**, no ganancia | Entran en el tope de devolución al que los pagó |
| C2 | Se devuelven al **inversor / fuente que los pagó**, no prorrateados entre todos los financiadores de la compra | Quien puso el transporte recupera el transporte |
| C3 | El retorno sigue siendo **proporcional a unidades vendidas** de la línea / tanque de esa recepción | Misma lógica D4/D5: `capital = unidades_vendidas × costo_adicional_unidad` |
| C4 | Vale para **combustible (isotanque)** y **producto normal (línea)** | Una sola regla de atribución; el desglose de liquidación ya bifurca por tipo |
| C5 | Hay que **registrar pagador al momentar el costo** | Hoy `app_dat_recepcion_producto_costo` no guarda `id_inversor` / `id_cuenta` / fuente FDI |
| C6 | Sin compra (recepción suelta) queda fuera de este plan | El combustible ya exige compra; otros productos sin compra no generan retorno FDI de capital |
| C7 | Si hay costo adicional en recepción con compra, es **obligatorio** seleccionar quién lo pagó (inversor / cuenta FDI) | Sin pagador no se guarda el costo ni se completa la recepción/aterrizaje; no existe el atajo «externo sin dueño» para costos adicionales del plan de retorno |
| C8 | Se implementa **junto** con la cobertura de mermas (`cobertura-mermas-ganancia.md`) | Mismo pase de desarrollo; mermas solo combustible; costos de recepción en combustible y producto normal |

## 4. Modelo propuesto

### 4.1 Qué cuenta como “costo adicional de recepción”

Todo importe que:

- se escribe en `app_dat_recepcion_producto_costo` (u origen equivalente: aterrizaje de importadora, ajustes de compra capitalizados en la recepción), y
- pertenece a una recepción con vínculo `fdi_dat_compra_recepcion`.

No incluye el `costo_linea` / `costo_unitario` de la compra (ese ya viaja por `fdi_v_aporte_linea`).

### 4.2 Quién lo pagó

Al registrar o aterrizar el costo hay que persistir la fuente, con esta prioridad:

1. **Pago desde cuenta de inversor** (`id_cuenta` → `fdi_dat_cuenta.id_inversor`) cuando el cargo se financia con fondo / cuenta.
2. **Aporte explícito** a la recepción / ajuste si existe.
3. **Sin pagador FDI:** no se admite para costos adicionales de este plan (C7). La UI y el servidor rechazan guardar el costo / cerrar el aterrizaje hasta elegir inversor o cuenta.

Si un mismo costo se reparte entre varias fuentes (varios inversores), cada fuente guarda su tramo.

### 4.3 Cómo se convierte en capital por unidad

Para cada línea recibida (y su isotanque, si es combustible):

```
costo_adicional_linea = Σ montos del costo atribuibles a esa línea (vigentes, no revertidos)
costo_adicional_unidad = costo_adicional_linea / cantidad_recibida_de_esa_recepción
```

Por pagador `P` en esa línea:

```
aporte_adicional_unidad(P) = tramo_pagado_por_P / cantidad_recibida
```

Al liquidar con `q` unidades vendidas atribuidas a esa línea / tanque (misma atribución FIFO que el capital de compra):

```
capital_devolver_adicional(P) = q × aporte_adicional_unidad(P)
```

Tope: acumulado devuelto del tramo adicional ≤ monto pagado por P (misma guarda que aportes / pagos).

### 4.4 Relación con el capital de la compra

En el preview y en la liquidación el capital a devolver por inversor queda:

```
capital_total(P) = capital_compra(P) + capital_costos_recepcion(P)
```

La participación informativa del producto (`fn_fdi_participacion_producto`) debe mostrar, además del equivalente de compra, el **equivalente pendiente de costos adicionales** por inversor (o un desglose `compra` / `recepcion`).

### 4.5 Mermas (combustible)

Sin cambiar `cobertura-mermas-ganancia.md`:

- La merma reduce unidades vendibles.
- El capital de compra + capital de costos adicionales que “viajaba” en esas unidades mermadas se cubre **descontando de la ganancia** del tanque, en proporción a cada fuente (compra y adicional) pendiente, hasta agotar ganancia / capital pendiente.

## 5. Hueco actual en datos

| Pieza | Hoy | Falta |
|-------|-----|--------|
| `app_dat_recepcion_producto_costo` | `id_recepcion_producto`, `id_tipo_costo`, `monto_usd`, vínculo opcional a compra/ajuste | `id_inversor` / `id_cuenta` / `id_pago` o `id_aporte`, moneda nativa, tramo |
| `fdi_dat_compra_recepcion.origen_pago` | `wallet_importadora` / `externo` / … | No identifica inversor cuando el dinero salió de una cuenta FDI |
| `fdi_v_aporte_linea` | Solo compra | Extensión o vista hermana para costos de recepción |
| `fdi_dat_inversor_devolucion` | Compra (`id_aporte` / `id_pago` + línea) | Origen `costo_recepcion` (o fuente nueva) sin romper topes |
| Participación / liquidación UI | Solo capital de compra | Desglose compra vs recepción |

## 6. Cambios técnicos previstos

### 6.1 Esquema (aditivo, `newa` primero)

1. Tabla o columnas de atribución del costo de recepción, por ejemplo:
   - `fdi_dat_recepcion_costo_fuente`  
     `(id_tienda, id_compra_recepcion, id_recepcion_producto, id_tipo_costo, id_inversor, id_cuenta, id_pago, id_aporte, moneda, monto, tasa_a_ref, …)`  
   - RLS por tienda en el mismo script.
2. Alternativa mínima: ampliar `app_dat_recepcion_producto_costo` con columnas de fuente FDI **solo** cuando hay compra vinculada (menos limpio si un costo tiene varios pagadores).
3. Extender `fdi_dat_inversor_devolucion` (o check de fuente) para aceptar origen `costo_recepcion` ligado a esa atribución, con tope ≤ monto de la fuente.
4. **No** cambiar las firmas de 11 parámetros de `fn_fdi_crear_liquidacion` / `fn_fdi_crear_liquidacion_combustible`.

### 6.2 Escritura al recibir

- Al persistir costos en recepción con compra (`fn_fdi_recepcion_con_costos`, `fn_fdi_compra_repartir_aterrizaje`, UI de recepción): **exigir** pagador FDI (inversor / cuenta). Sin él → error explícito, no se guarda el costo.
- Reversiones de costo (`revertido_at`) anulan el capital adicional pendiente no devuelto.

### 6.3 Lectura / liquidación

- Vista o helper: capital adicional pendiente por `(producto, línea|isotanque, inversor)`.
- Preview de liquidación (combustible y general): líneas **Capital compra**, **Capital costos de recepción**, **Capital merma (de ganancia)** si aplica, **Ganancia neta**.
- `fn_fdi_participacion_producto`: incluir equivalentes de costos de recepción en `por_inversor` / detalle por tanque o línea.

### 6.4 Cliente

- Recepción: si hay compra y costos adicionales financiados desde el fondo, el selector de fuente debe dejar claro **quién paga** (cuenta de qué inversor).
- Diálogos de liquidación: desglose visible; no mezclar con ganancia.

## 7. Ejemplo

Compra de 1.000 u a 10 USD = 10.000 USD (inversor A 60 %, B 40 %).  
Recepción: +500 USD de transporte pagados íntegramente desde la cuenta de A.

- Capital compra: A 6.000, B 4.000 → 6 y 4 USD/u.
- Capital recepción: A 500 → 0,50 USD/u; B 0.
- Se venden 400 u:
  - A recupera `400 × 6 + 400 × 0,50 = 2.600`
  - B recupera `400 × 4 = 1.600`
- Quedan 600 u: A 3.900 compra + 300 recepción; B 2.400 compra.

Si además se merman 50 u en un tanque, esos 50 × (6 + 0,50) de A y 50 × 4 de B se intentan cubrir con ganancia del tanque antes de repartir utilidad (`cobertura-mermas-ganancia.md`).

## 8. Fases sugeridas

| Fase | Contenido | Estado |
|------|-----------|--------|
| 0 | Diseño cerrado (este documento) + C7/C8 (2026-12-14) | hecha |
| 1 | Esquema de atribución pagador ↔ costo de recepción + RLS + verify | hecha en newa — `06_*.sql` + vistas `06b_*.sql` |
| 2 | Escritura en recepción / aterrizaje (compra) + rollback | hecha en newa — `07_registrar_costo_fuente.sql` + UI recepción |
| 3 | Extender participación y capital pendiente (combustible + normal) | hecha en newa — `09_*.sql` (participación + capital_a_devolver) |
| 4 | Liquidaciones (preview + insertar devolución) sin tocar firmas de 11 args | parcial — combustible escribe costo_recepcion vía registrar; preview UI desglose recepción pendiente |
| 5 | UI recepción (quién paga) + UI liquidación (desglose) | hecha — recepción C7; liquidación desglosa compra / recepción / merma / ganancia neta; participación producto vs isotanque |
| 6 | Pruebas E2E: compra + transporte + ventas parciales + merma (combustible) + producto normal | pendiente |

## 9. Casos de prueba antes de cerrar

1. Compra sin costos de recepción → idéntico al retorno actual.
2. Compra + transporte pagado por un solo inversor → solo ese inversor recupera el transporte al ritmo de las ventas.
3. Compra + costo adicional sin pagador elegido → la UI/servidor **rechazan**; no se persiste el costo.
4. Combustible: costo atribuido al isotanque de la línea; FIFO del tanque consume primero ese capital adicional junto al de compra.
5. Producto normal: FIFO virtual por línea; mismo criterio.
6. Reversa del costo de recepción → no se puede devolver lo no pagado / se anula pendiente.
7. Merma con costos adicionales → la ganancia cubre compra + adicional pendiente de las unidades mermadas, en ese orden de topes.

## 10. Fuera de alcance

- Recalcular liquidaciones o devoluciones históricas ya confirmadas.
- Recibir combustible sin compra (ya bloqueado).
- Cambiar el % de ganancia de los inversores.
- Hacer que los costos de recepción se prorrateen solos entre todos los aportantes de la compra (C2 lo prohíbe).
