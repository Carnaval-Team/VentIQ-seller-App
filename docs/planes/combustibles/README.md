# Combustibles por isotanque

Módulo de control de combustible en el admin: producto combustible, isotanque por línea de compra,
recepción, pestaña de inventario con el ciclo recibido / vendido / mermado y liquidación por
isotanque que no se solapa con la liquidación global.

- **Plan vivo:** [`PLAN.md`](PLAN.md) — decisiones D1-D10, reglas de cálculo y fases.
- **Producción:** [`SQL-PRODUCCION.md`](SQL-PRODUCCION.md) — orden exacto de los scripts y comprobaciones.
- **Diseño:** [`01-ui-stitch.md`](01-ui-stitch.md) — cuatro pantallas en Stitch y sus reglas por ancho.
- **E2E manual:** [`E2E.md`](E2E.md) — guion de 8 pasos con cifras esperadas.
- **SQL:** `ventiq_admin_app/lib/sql/combustible/` (`01_esquema` … `05_liquidacion`, `verify.sql`,
  rollbacks). El arreglo del trigger de reparto vive en
  `sql_updates/fix_fdi_reparto_ganancia_retirada_cero.sql`.
- **Cliente:** `lib/models/combustible*.dart`, `lib/services/combustible_service.dart`,
  `lib/utils/combustible_*.dart`, `lib/screens/inventario/combustibles_tab.dart`,
  `lib/widgets/combustible/`.

## Estado

Aplicado y verificado en **`newa`** (`qhprswhhfasrikhawjoz`). **No está en `main`.**
`verify.sql`: 76/76. Pruebas Flutter del módulo: 168 en verde (incluye compilación de la app).

| Pieza | Dónde | Estado |
|---|---|---|
| `es_combustible` exclusivo en el alta | `add_product_screen.dart` + `ReglasCombustible` | hecho |
| Isotanque obligatorio en la compra | `compra_form_screen.dart` + RPC de compra | hecho |
| Isotanque en la recepción | `inventory_reception_screen.dart` + `vincular_recepcion` | hecho |
| Pestaña Combustibles | `inventory_screen.dart` + `combustibles_tab.dart` | hecho |
| Recibir más / mermar / detalle / inicial | `fn_combustible_*` + diálogos | hecho |
| Liquidación por isotanque | `05_liquidacion.sql` + diálogo | hecho |
| E2E manual en la app | [`E2E.md`](E2E.md) | pendiente del dueño |
| Pase a `main` | `sql_updates/` + `lib/sql/combustible/` | pendiente |

## Reglas que no se deben romper

1. El isotanque es **texto libre normalizado** (mayúsculas, espacios colapsados). No es catálogo ni
   ubicación de almacén (D1).
2. El «vendido» por isotanque es una **asignación FIFO** del servidor, congelada al liquidar (D2).
3. La merma es una **extracción** con motivo «Merma» resuelto por denominación, nunca por id fijo
   (D3). No se usan ajustes de motivo libre.
4. La liquidación por isotanque usa `fn_fdi_crear_liquidacion_combustible`; **la global sigue con 11
   parámetros** y no se toca (D5). El no-solape lo garantiza `fdi_dat_liquidacion_orden` (D6).
5. Sin retirada de ganancia, la liquidación no exige dueño ni porcentajes al 100 %: eso solo aplica
   cuando se reparte dinero (`fix_fdi_reparto_ganancia_retirada_cero.sql`).
6. Una tienda con stock de combustible antiguo saldrá con **descuadre** hasta que se use «Asignar
   existencia inicial». Es información, no un error; no se corrige sola.