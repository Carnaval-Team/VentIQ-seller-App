# Capability Map: Fondo de Caja y preparación offline

| Module id | Responsabilidad | Depende de |
|---|---|---|
| `offline-readiness` | Registrar y validar que cada módulo obligatorio terminó su sincronización, aunque su resultado sea vacío; bloquear la activación manual de modo offline si falta alguno. | — |
| `default-cash-fund` | Configurar una única cuenta predeterminada de Fondo de Caja por tienda y exponerla al cliente para uso online/offline. | — |
| `expense-cash-fund` | Permitir marcar un egreso para generar una recarga idempotente en la cuenta predeterminada, tanto online como mediante sincronización posterior. | `default-cash-fund`, `offline-readiness` |

Orden de construcción: `offline-readiness` y `default-cash-fund` → `expense-cash-fund`.

## Contratos entre módulos

- `default-cash-fund` entrega a `offline-readiness` el estado confirmado de sincronización de la cuenta predeterminada, incluso cuando no existe una cuenta configurada.
- Para permitir modo offline, `offline-readiness` exige que exista una cuenta predeterminada válida; no basta con haber confirmado que no existe.
- `default-cash-fund` entrega a `expense-cash-fund` el identificador de la cuenta receptora correspondiente a la tienda autenticada.
- `expense-cash-fund` identifica cada recarga por el egreso de origen para que los reintentos no dupliquen saldo.

# Capability Map: Fondo de Inversión → Compras → Recepción → Consumo

Plan y estado: [`docs/planes/fondo-inversion/`](docs/planes/fondo-inversion/README.md). SQL:
`ventiq_admin_app/lib/sql/compra/`.

| Module id | Responsabilidad | Depende de |
|---|---|---|
| `fondo-ledger` | Llevar el saldo por (cuenta, medio, moneda) con partida doble, idempotencia y conciliación R1; nada más escribe saldos. | — |
| `compra-documento` | La compra como documento: líneas, ajustes, estados y su historial. Es la única puerta de los montos comprometidos. | `fondo-ledger` |
| `compra-reserva-pago` | Reservar del fondo, pagar consumiendo lo reservado y anular devolviendo. | `compra-documento`, `fondo-ledger` |
| `recepcion-compra` | Vincular recepciones a la compra sin mover dinero y sin sobre-recibir; carril B independiente. | `compra-documento` |
| `costo-aterrizado` | Repartir flete, aduana, seguro e importadora al costo del producto, con reversa marcada al cancelar la recepción. | `recepcion-compra` |
| `aportes-inversores` | Que los inversores cubran una compra al 100 % sin que ese dinero entre al fondo ni se mezcle con su porcentaje de utilidad. | `compra-documento` |
| `reportes-conciliacion` | R1-R7 y la conciliación programada: probar que el saldo es real y que el dinero cuadra. | todos los anteriores |

Orden de construcción: `fondo-ledger` → `compra-documento` → `compra-reserva-pago` y `recepcion-compra` →
`costo-aterrizado` → `aportes-inversores` → `reportes-conciliacion`.

## Contratos entre módulos

- `fondo-ledger` entrega a todos un único aplicador de movimientos (`_fdi_aplicar_movimiento`); ningún
  módulo escribe `fdi_dat_saldo` por su cuenta.
- `compra-reserva-pago` y `aportes-inversores` son **excluyentes por compra** (`modo_liquidacion`): en
  modo `fondo` no existe ningún aporte y en modo `inversores` no existe reserva ni pago del fondo. Se
  impone con triggers, no solo en las RPC.
- `aportes-inversores` no toca `fdi_dat_saldo` ni `fdi_dat_movimiento`: el pago de una compra de
  inversores deja filas en `fdi_dat_compra_pago` con `origen='aporte'`, sin cuenta, sin medio y sin
  movimiento.
- `costo-aterrizado` entrega el costo real al inventario; **no** recalcula ventas, pagos ni liquidaciones
  históricas, y el `precio_promedio` ya ponderado no se reconstruye al cancelar (límite declarado).
- `reportes-conciliacion` solo lee. R1 es la única verdad de la conciliación y corre sola por `pg_cron`;
  si alguna vez no cuadra, el reporte de caja y el de compras no deben «arreglarlo».

# Capability Map: Combustibles por isotanque

Plan y estado: [`docs/planes/combustibles/`](docs/planes/combustibles/README.md). SQL:
`ventiq_admin_app/lib/sql/combustible/`.

| Module id | Responsabilidad | Depende de |
|---|---|---|
| `combustible-subledger` | Llevar, por (tienda, producto, isotanque de texto), lo que entró, se mermó y se vendió asignado FIFO; cuadrar con el inventario real sin sustituirlo. | — |
| `compra-isotanque` | Exigir isotanque en las líneas de producto combustible y arrastrarlo a la recepción. | `compra-documento` |
| `recepcion-isotanque` | Escribir la recepción del tanque al vincular la recepción, en la misma transacción; nunca lo manda el cliente. | `compra-isotanque`, `recepcion-compra` |
| `combustibles-tab` | Mostrar el ciclo por isotanque y ofrecer recibir más, mermar, detalle y existencia inicial; solo escribe por RPC. | `combustible-subledger` |
| `liquidacion-isotanque` | Liquidar fondo/ganancia de un isotanque en un periodo con el mismo motor de la global y sin solaparse. | `combustible-subledger`, `fondo-ledger` |

## Contratos entre módulos

- `combustible-subledger` **no** mueve stock: la recepción y la extracción lo mueven por los caminos
  existentes y el sub-libro solo registra la traza del tanque. Si divergen, se muestra el descuadre;
  nunca se corrige solo.
- `compra-isotanque` entrega a `recepcion-isotanque` el isotanque normalizado de la línea; la
  recepción no lo edita ni lo inventa. Una compra histórica sin tanque se recibe igual y se avisa.
- `combustibles-tab` no calcula cifras: las pide a `fn_combustible_resumen` / `fn_combustible_detalle`.
  Las acciones devuelven el resultado real del servidor, incluido el replay idempotente.
- `liquidacion-isotanque` comparte con la global el motor de reparto y marca sus ventas en
  `fdi_dat_liquidacion_orden` (UNIQUE). La global excluye esas ventas sin cambios propios; si corre
  primero, la de isotanque falla con `NO_HAY_ORDENES` en vez de contar doble.
- Sin retirada de ganancia no se exige dueño ni porcentajes al 100 %: esos requisitos solo aplican
  cuando se reparte dinero (`sql_updates/fix_fdi_reparto_ganancia_retirada_cero.sql`).
