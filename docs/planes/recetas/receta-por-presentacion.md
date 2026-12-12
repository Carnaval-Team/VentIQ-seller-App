# Receta por presentación — plan de implementación

## Goal

Que la cantidad de un ingrediente en una receta se interprete en la **presentación
elegida** (gramos, bolsa, bulto…) y se convierta a **unidades base** del ingrediente
antes de comparar o descontar stock. Hoy `fn_obtener_ingredientes_recursivos`
multiplica `cantidad_necesaria` tal cual, así que una receta que dice «30 g de jamón»
se lee como 30 unidades (≈12 kg) y el TPV solo deja preparar 1. Al terminar, esa
receta consume `0.075` unidades base por porción, la disponibilidad que ve el TPV
sale de la receta real y la venta descuenta ingredientes, no el SKU del elaborado.

De paso queda corregida la simetría entre el motor de disponibilidad (v1, mide en
crudo) y el de venta (v2, mide en equivalente base), que hoy pueden discrepar.

**Non-goals:** no se migran automáticamente las recetas existentes a una
presentación; no se recalcula inventario ni ventas históricas; no se toca la UI del
TPV (`ventiq_app`) salvo que consuma columnas nuevas; no se resucita
`fn_calcular_disponibilidad_productos_elaborados` (hoy sin ningún caller SQL ni
Dart).

## Progress

| Fase | Estado |
|---|---|
| 1. Esquema, conversor y motor recursivo | done |
| 2. Devoluciones de estado y costos | done |
| 3. Reportes de consumo | done |
| 4. Admin: capturar y mostrar la presentación | in progress |
| 4-bis. TPV: validación previa con presentación | in progress |
| 5. Datos heredados, canario y cierre | done |

Current phase: 4 y 4-bis (código y pruebas cerrados; falta **desplegar** APK y Admin) ·
Recommended next: desplegar APK → Admin; luego no queda nada del plan

> Executing agent: update this table at the end of your run and note any
> deviation from the plan in one line each, below this block.

### Bitácora

- **2026-12-09 · fase 1 cerrada en producción.** Aplicadas las dos migraciones y
  verificadas: los 5 chequeos de esquema en `ok`, `filas_con_presentacion = 0`,
  canarios `0.075 / 1 / 30`, los 6 privilegios en `true`, y la **prueba madre da
  0 diferencias con 2188 filas por lado** (motor nuevo ≡ fórmula vieja sobre las
  184 recetas). Volatilidad y `search_path` conservados (`v` y `s`).
  Contrato estático: `test/receta_por_presentacion_sql_contract_test.dart`, 13/13.
- **Desvío 1 (importante).** El cuerpo vivo de `fn_obtener_ingredientes_recursivos`
  en producción **no** es el de
  `docs/plan-multimoneda/_cuerpos/main/fn_obtener_ingredientes_recursivos(bigint,numeric).sql`:
  el vivo ya incluye servicios (`p.es_elaborado = true or p.es_servicio = true`) y
  filtra hojas con `es_elaborado = false and es_servicio = false`
  (md5 `666fa0e380e4dbadcb8bc0b4f7fda511`, VOLATILE). La migración parte del cuerpo
  vivo, no del archivo de docs.
- **Desvío 2 (corregido).** En la primera pasada se creyó que
  `fn_ingredientes_con_parada_tanda` no tenía `default` en `p_cantidad_producto`,
  porque `pg_get_function_identity_arguments` **omite los DEFAULT**. La viva sí
  tiene `DEFAULT 1` en las dos funciones (`pg_get_function_arguments`) y la
  migración sin el default falló en producción con `42P13 cannot remove parameter
  defaults from existing function`. El runner revirtió el archivo entero: la
  migración 1 (columna + oráculo) quedó aplicada y el motor no. La migración 2 se
  corrigió y el contrato ahora exige `default 1` en las dos firmas.
  Regla para las próximas: nunca omitir un `default` al re-crear una función
  existente, y no deducir defaults de `pg_get_function_identity_arguments`.
- **Desvío 3.** La prueba madre ya **no** llama al oráculo
  `fn_obtener_ingredientes_recursivos_legacy`: ese oráculo está revocado a clientes
  y el runner de verificación (MCP de administración,
  `supabase_read_only_user`) no es owner, así que daba `42501 permission denied`.
  La fórmula vieja quedó congelada **en línea** dentro del script, con lo que la
  verificación corre con solo SELECT. El oráculo se mantiene para el rollback y
  como referencia legible.
- **Autotest del SQL de verificación.** La primera versión de la referencia en
  línea usaba `with` en vez de `with recursive` y fallaba con
  «relation "rec" does not exist»; el contrato ahora lo comprueba.
- **2026-12-09 · fase 2 escrita.** Cuatro funciones: las tres de cambio de estado
  (`fn_registrar_cambio_estado_operacion_mejorado`, `_v1`, `cambiar_estado_operacion`)
  y `fn_costo_ingredientes_producto`. Contrato 20/20. Pendiente de aplicar.
- **Desvío 4 (método de aplicación).** Los cuatro cuerpos vivos suman 43 KB
  (19 + 10 + 7 + 6). Copiarlos a mano en el archivo era el mayor riesgo de todo
  el plan, así que la migración **no** los transcribe: los parchea sobre
  `pg_get_functiondef(oid)` con `replace`/`regexp_replace` y `execute`, con
  aserciones que abortan si el texto esperado no aparece, y es idempotente.
  Ventaja: se garantiza que el resto del cuerpo es idéntico al vivo. Coste: el
  archivo no muestra el cuerpo resultante; se audita con
  `sql_updates/verificar_devoluciones_costos.sql`. Las expresiones parcheadas
  están verificadas en `prosrc` antes de escribir la migración (la multiplicación
  es idéntica en las tres de estado; el costo tiene dos brazos y se convierten
  los dos). **Limitación conocida:** si alguien edita esos cuerpos a mano entre
  hoy y la aplicación, la migración aborta con `FASE2: ... el cuerpo cambió` en
  vez de aplicar a ciegas. Eso es lo deseado.
- **2026-12-09 · fase 2 cerrada en producción.** Aplicada y verificada por el
  cliente: las cuatro funciones contienen `fn_cantidad_en_base` y conservaron
  volatilidad y SECURITY (`cambiar_estado_operacion` v/invoker,
  `fn_costo_ingredientes_producto` s/definer,
  `fn_registrar_cambio_estado_operacion` v/definer,
  `_mejorado` v/invoker). Contrato 20/20.
- **2026-12-09 · fase 3 escrita.** Siete funciones, todas con **una única**
  ocurrencia del patrón `COALESCE(pi.cantidad_necesaria, 0) *` (verificado en
  `prosrc`): los seis reportes de proveedor/precios más
  `fn_reporte_cronologico_producto`. Contrato 26/26. Pendiente de aplicar.
- **Decisión de la fase 3.** `obtener_productos_que_usan_ingrediente_detallado`
  **no** se toca: devuelve `cantidad_necesaria` junto a `unidad_medida` para el
  listado del Admin «quién usa este ingrediente». Convertirla la dejaría
  diciendo «0.075 g», que es peor que el original; la pantalla mejora sola en la
  fase 4, cuando se empiece a guardar `unidad_medida` de verdad.
- **Efecto visible de la fase 3.** El kardex
  (`fn_reporte_cronologico_producto`) materializa la cantidad de la receta y de
  ella derivan los aportes de costo. Se convierte en el origen, así que el texto
  «Cantidad en receta» pasará a mostrar unidades base (0.075) en cuanto una
  receta tenga presentación. Es coherente con el `cantidad_um` que el mismo
  texto ya muestra, pero conviene avisar al cliente: es un reporte técnico de
  costos, no la ficha de la receta.
- **2026-12-09 · fase 3 cerrada en producción.** Las siete funciones con
  `fn_cantidad_en_base(pi.id_presentacion, ...)`; verificado por el cliente.
- **2026-12-09 · fase 4 con el código listo.** `getPresentacionesCompletas` ahora
  devuelve el `id` de la fila (antes solo el nomenclador, que **no** sirve como
  FK); `getProductIngredients` lee `id_presentacion`; el diálogo de ingrediente lo
  guarda, el alta y la edición lo envían, y la edición lo preselecciona por id.
  Además se arregló el mapeo de la unidad: el alta leía `ingrediente['unidad']`
  cuando el diálogo escribe `unidad_medida`, y por eso la receta quedaba con
  `unidad_medida` NULL. El diálogo muestra la equivalencia a unidades base en el
  `helperText` y avisa cuando la unidad heredada no existe como presentación.
  Tests: 45/45 (`service_inventory_test`, `app_compile_test`, contrato SQL).
  **Pendiente compilar y desplegar** el Admin.
- **Hallazgo bloqueante (fase 4-bis, TPV).** `preorder_screen.dart`
  (`_checkIngredientsAvailability`, ~L3431) valida el stock de los ingredientes
  **antes de vender** comparando `cantidad_necesaria` de la receta contra
  `cantidad_disponible` en unidades base, y su propio comentario afirma que la
  cantidad de receta «también está en base». Tras la fase 4 eso deja de ser cierto:
  una receta de 30 g compararía 30 contra el stock base en vez de 0.075, y con
  menos de 30 unidades bloquearía una venta legítima con «stock insuficiente».
  No corrompe inventario (sobreestima la necesidad: solo bloquea), pero es un
  incidente visible. Corre **también en modo online** cuando la tienda exige
  verificar disponibilidad, no solo offline. Hay que arreglarlo en `ventiq_app`
  (y recompilar el APK) antes de que la fase 5 active una receta con presentación.
- **2026-12-09 · fase 4-bis implementada.** El TPV ya distingue las dos
  cantidades:
  - `cantidad_necesaria` sigue siendo lo capturado (para mostrar «30 Gramo»);
  - `cantidad_en_base` es lo convertido, y es lo único que se compara con el
    stock y lo que se descuenta.
  El origen son tres builders: `ProductDetailService._cargarRecetasOnlineParaExpandir`
  y `ProductRecipeCacheService.syncRecipesForProductIds` (consultan el factor en
  un lote de `app_dat_producto_presentacion`), y el snapshot offline (passthrough).
  `expandirReceta` acumula ambas cantidades y convierte **antes** de multiplicar,
  así que un sub-elaborado comprado en bolsas se expande con sus unidades base.
  Consumidores corregidos: `_checkIngredientsAvailability`, `_decomposeRecursively`
  y el bucle de reserva de servicios en **las dos** pantallas de preorden
  (`preorder_screen.dart` y `preorder_screen_styled.dart`, ambas vivas según el
  flag de `main.dart`), más la comparación del detalle de producto.
  Tests: 31/31 en `ventiq_app`, con dos casos nuevos en
  `elaborado_recipe_expand_test.dart` (hoja con presentación y sub-elaborado
  expandido en base).
  **Limitación conocida:** en hojas anidadas la cantidad de pantalla también sale
  en base (la cadena se multiplica con la del padre); solo afecta a lo que se
  muestra, no a la comparación. Y el snapshot offline solo trae
  `cantidad_en_base` si el sync lo guardó: sin él cae a la cantidad cruda, que es
  el comportamiento anterior.
  **Pendiente compilar y desplegar el APK.**
- **2026-12-09 · fase 5 preparada.** `sql_updates/fase5_receta_presentacion.sql`
  con el estado de partida, la auditoría de heredadas, la corrección de la receta
  del jamón (id `12996`) y el canario de venta con sus números esperados.
  `AGENTS.md` tiene ya la sección «Receta por presentación» con el contrato.
  Medido antes de tocar nada: **0 de 1058** filas con `id_presentacion`, así que
  el motor sigue inerte y la corrección de la receta es lo primero que lo activa.
- **Censo de heredadas (2026-12-09), corregido.** Las 5 filas con unidad `'g'`
  irresoluble son de la **tienda 11** («croqueta» 219 y «pan de la casa» 220; sal
  comun, harina de trigo, azúcar refino), no de la 238. Aparte hay **6
  ingredientes de la tienda 25 sin presentación base** que aparecen en **25
  filas** de receta: sin base no hay factor, así que se quedan midiendo en
  unidades base. Se arreglan creando la presentación base del ingrediente, no
  tocando la receta.
- **2026-12-09 · fase 5 cerrada.** Receta del jamón corregida en producción con
  `id_presentacion = 12996`. Verificado en vivo:
  - receta: jamón `30` capturadas → **0.075** en base; pan `1` → `1`;
  - `fn_obtener_ingredientes_recursivos(12726, 1)` → jamón **0.075** (la misma
    función de la que cuelgan la validación y el descuento de la venta v2);
  - `fn_disponibilidad_plato(12726, 186)` → **disponible 50**, con `unidades_posibles`
    666 para el jamón y 50 para el pan (el pan pasa a ser el tope);
  - `fn_resolver_origen_venta(12726, 186)` → `descontar: 'ingredientes'`.
  Antes del cambio: disponible 1, jamón 30, `descontar: 'sku'`.
  **La venta de canario no se ejecutó**: el cliente decidió no usarla como puerta.
  Todo lo que esa venta probaría está verificado por SQL salvo la escritura física
  de los dos movimientos de consumo; el stock de partida quedó registrado
  (jamón 50, pan 50, SKU 1).
- **Auditoría de consumidores (2026-12-09).** Barrido de `prosrc` buscando quien
  lee `cantidad_necesaria` sin `fn_cantidad_en_base`; quedaron siete y ninguna es
  un consumidor vivo sin convertir: `fn_disponibilidad_plato` (usa el helper,
  hereda la conversión), tres `*_plato` que leen el esquema inexistente
  `app_rest_recetas` (código muerto), `fn_calcular_disponibilidad_productos_elaborados`
  (0 callers), el oráculo `_legacy` (revocado) y
  `obtener_productos_que_usan_ingrediente_detallado` (muestra, no calcula). Queda
  como bloque 8 permanente de `sql_updates/fase5_receta_presentacion.sql` para que
  un consumidor nuevo salte a la vista.
- **2026-12-10 · hallazgo bloqueante y arreglo del motor.** Al cobrar un plato con
  ingrediente en gramos, la venta fallaba con `INVALID_PRESENTATION_CHAIN`: los
  validadores del motor v2 exigían que la base fuera **el último nivel** de la
  cadena (base = unidad más pequeña). Con base = paquete y gramo como sub-unidad
  la cadena es `[Paquete 1.0 (base), Gramo 0.002]` y se rechazaba: 4 platos de la
  tienda 200 quedaron sin poder venderse (12726, 12738, 12747, 12750).
  **No lo causó el trabajo de recetas** —es una validación anterior— pero sí lo
  destapó: las presentaciones en gramos las creó el cliente para escribir recetas
  con esta funcionalidad. Arreglo: `supabase/migrations/20261210110000_cadena_base_no_ultima.sql`
  cambia la regla a «existe un único nivel con `factor_rel = 1`» en
  `fn_ingrediente_base_alcanzable` y en `fn_planificar_entrega_fisica_v2`
  (incluidas la comprobación de saldo fraccionario y la rama de empaques exactos,
  que usaban «el último nivel»). Los datos **no** se tocan: el stock sigue en
  paquetes. Se descartó mover `es_base` (`sql_updates/fix_cadena_presentaciones_base_subunidad.sql`,
  marcado NO APLICAR) porque el trigger `trg_congelar_factor_presentacion` congela
  `cantidad` y habría cambiado la unidad de todo el inventario del cliente.
  Contrato: 30/30. La prueba definitiva es cobrar los cuatro platos.

## Decisions & context

### Lo que se midió en producción (2026-12-09)

| hecho | valor |
|---|---|
| `app_dat_producto_ingredientes`: filas con `unidad_medida` NULL | 537 |
| `… = 'und'` | 512 |
| `… = 'un'` | 4 |
| `… = 'g'` | 5 |
| Filas `'und'` cuyo ingrediente tiene base **Gramo** | 74 |
| Filas `'und'` cuyo ingrediente **no tiene** presentación base | 8 |
| Recetas con unidad `'g'` que **no existe** como presentación del ingrediente | 5 (tienda 11: «croqueta» 219 y «pan de la casa» 220) |
| Ingredientes usados en recetas **sin presentación base** | 6 productos / 25 filas, todos de la tienda 25 |
| Baseline `fn_obtener_ingredientes_recursivos` (qty 1 y 10, 184 elaborados) | 2188 filas · `md5 = e48ed9007ebb9e069772d56da8183555` |
| Baseline `fn_ingredientes_con_parada_tanda` (ídem) | 2188 filas · `md5 = a49d28434c860349b0c7a7eddb4bb59d` |

El conversor ya existe y funciona — **ojo con el orden de argumentos**:

```sql
-- args: (p_id_presentacion bigint, p_cantidad numeric)  ← el ID VA PRIMERO
select fn_cantidad_en_base(12996, 30);   -- 'Gramo' de jamón  → 0.075
select fn_cantidad_en_base(12995, 1);    -- 'Unidad'          → 1
select fn_cantidad_en_base(null,  30);   -- sin presentación → 30 (no-op)
```

`fn_presentaciones_producto(id_producto)` devuelve `id_presentacion` = **`app_dat_producto_presentacion.id`** (la fila del producto, no el nomenclador) y el `factor_rel` listo para multiplicar.

### Decisiones

- **D1 — La presentación elegida se guarda como FK, no como texto.** Columna nueva
  nullable `app_dat_producto_ingredientes.id_presentacion bigint` →
  `app_dat_producto_presentacion(id)`. Rechazado reciclar `unidad_medida`: tiene
  cuatro formatos (`und`, `un`, `g`, y la denominación `Gramo`), un renombrado del
  nomenclador rompería recetas, y resolver `'und'` por nombre multiplicaría ×400 las
  74 filas cuyo ingrediente tiene base Gramo.
- **D2 — `NULL`, `'und'` y `'un'` significan factor 1.** Son marcadores heredados de
  «unidad base»; solo convierte una `id_presentacion` explícita. Esto es lo que
  garantiza que las 1 053 filas actuales no cambien.
- **D3 — Unidad no resoluble se deja como está y se avisa en el Admin** (decisión del
  usuario). No se bloquea la venta: las 5 filas `'g'` seguirán midiendo en unidades
  base hasta que el cliente las corrija, y el editor de receta las marca.
- **D4 — Alcance total** (decisión del usuario): venta, disponibilidad, pendientes,
  producción, costos y reportes.
- **D5 — El SQL va antes que el Admin.** La columna debe existir antes de que el
  Admin escriba; y mientras `id_presentacion` esté toda en NULL el comportamiento es
  idéntico por construcción (`fn_cantidad_en_base(null, x) = x`). Ese es el
  argumento de seguridad de las fases 1–3, y por eso se verifica con un conteo.
- **D6 — Un solo conversor.** `fn_cantidad_en_base`. No crear otro helper que
  duplique la resolución de factor.
- **D7 — Se conserva un oráculo.** `fn_obtener_ingredientes_recursivos_legacy` con el
  cuerpo vivo actual, `REVOKE` a `public/anon/authenticated`, solo para la
  verificación de la fase 1.

### Mapa de callers (verificado en producción)

- `fn_obtener_ingredientes_recursivos` — raíz. Callers reales en producción (9):
  `fn_ingredientes_elaborado_base` (→ `fn_validar_ingredientes_elaborado_v2` → venta v2),
  `fn_validar_ingredientes_elaborado`, `fn_descontar_ingredientes_elaborado(_v2)`,
  `fn_devolver_ingredientes_elaborado(_v2)`, `fn_disponibilidad_plato`,
  `fn_eliminar_producto_orden`, `fn_productos_cocina_tpv`.
  (El carrito pendiente no pasa por aquí: usa `fn_cantidad_en_base` directo en
  `fn_agregar_producto_orden_pendiente`; no confundir.)
- `fn_ingredientes_con_parada_tanda` — duplica la recursión (misma fórmula cruda).
  Lo usan `fn_producir_tanda`, `fn_anular_tanda`, `fn_platos_por_tanda_cocina`.
- `fn_costo_ingredientes_producto` — lee la tabla directo. Caller:
  `get_precios_productos_tienda`.
- Familia de estados de operación — `fn_registrar_cambio_estado_operacion_mejorado`,
  `fn_registrar_cambio_estado_operacion`, `cambiar_estado_operacion`: tienen un bucle
  de devolución `cantidad_necesaria * cantidad` que reintegra stock. Si no se
  convierte, una cancelación devolvería 30 unidades en vez de 0.075.
- Reportes que leen la tabla directo: `fn_reporte_ventas_con_proveedor4`,
  `fn_reporte_ventas_con_proveedor_por_turno`, `…_por_turno_v2`,
  `…_precios_actuales`, `fn_reporte_ventas_producto_por_moneda`,
  `fn_reporte_cronologico_producto`, `fn_vista_precios_productos3`,
  `obtener_productos_que_usan_ingrediente_detallado`.

### Primeros auxilios

- Cuerpos de referencia: `funcionalidad_cocina/30_ingredientes_por_equivalente_base.sql`,
  `31_ingredientes_v2_rutas.sql`, `33_ordenes_cocina_cantidad_en_base.sql`,
  `docs/plan-multimoneda/_cuerpos/main/fn_obtener_ingredientes_recursivos(bigint,numeric).sql`.
- `fn_cantidad_en_base` lo usan 16 funciones `*_v2`/`fn_m01_*`: **no** se modifica.
- El TPV decide elaborado por `app_dat_producto.es_elaborado` (ver
  `sql_updates/fix_es_elaborado_productos_con_receta.sql`, ya aplicado por el
  cliente el 2026-12-09).

## Execution rule

At the start of each phase, verify this plan against the live repo and any
deviations recorded above. Do not reopen settled decisions without new evidence.
If an assumption is invalidated, update this file and say so.

Regla de oro de este plan: **toda fase 1–3 termina con
`select count(*) from app_dat_producto_ingredientes where id_presentacion is not null;`
y el resultado debe seguir siendo 0** hasta que el cliente use el Admin nuevo. Con
ese conteo en 0, cualquier función reescrita es equivalente a la anterior por
construcción; si el número es > 0, la fase no está lista para aplicarse en caliente.

## Phase 1 — Esquema, conversor y motor recursivo

**Goal:** la columna existe, el oráculo está en su sitio y las dos recursiones
(disponibilidad y tandas) miden en unidades base cuando hay presentación. Con las
recetas actuales (todas NULL) el resultado tiene que ser byte a byte el mismo.

**Build:**
- (new) `supabase/migrations/20261210100000_receta_id_presentacion.sql`
  - `alter table public.app_dat_producto_ingredientes add column if not exists id_presentacion bigint;`
  - FK a `public.app_dat_producto_presentacion(id)` `on delete set null`
  - índice parcial `where id_presentacion is not null`
  - `comment on column` explicando D1/D2
  - trigger `trg_validar_presentacion_ingrediente` (BEFORE INSERT OR UPDATE OF
    `id_presentacion`): la presentación debe pertenecer a `id_ingrediente`; si no,
    `raise exception 'PRESENTACION_NO_PERTENECE_AL_INGREDIENTE'`.
  - `fn_obtener_ingredientes_recursivos_legacy(bigint, numeric)` = copia literal del
    cuerpo vivo (`md5 666fa0e380e4dbadcb8bc0b4f7fda511`), y
    `revoke all on function … from public, anon, authenticated;`
- (new) `supabase/migrations/20261210101000_receta_por_presentacion_motor.sql`
  - reescribe `fn_obtener_ingredientes_recursivos` cambiando **solo** las dos
    apariciones de la cantidad:
    `pi.cantidad_necesaria` → `public.fn_cantidad_en_base(pi.id_presentacion, pi.cantidad_necesaria)`
    (brazo base y brazo recursivo). Misma firma, mismo `RETURNS TABLE`, mismas
    columnas, `create or replace`.
  - ídem en `fn_ingredientes_con_parada_tanda`.
- (new) `sql_updates/verificar_receta_por_presentacion.sql` — solo lectura:
  - diferencia simétrica nuevo vs `_legacy` para qty 1 y 10 sobre los 184 elaborados;
    **debe devolver 0 filas**.
  - canario: `select fn_cantidad_en_base(12996, 30);` → `0.075`.
  - conteo de `id_presentacion is not null` → 0.

**Checklist:**
- [ ] DDL aditiva + trigger de validación aplicada
- [ ] Oráculo `_legacy` creado y revocado a clientes
- [ ] Las dos recursiones convierten por `id_presentacion`
- [ ] Script de verificación con la diferencia simétrica
- [ ] `EXPLAIN ANALYZE` de `fn_disponibilidad_plato(12726, 186)` y de una venta con
      receta **antes y después**: el conversor no debe meter coste apreciable cuando
      `id_presentacion` es NULL

**Exit criteria:**
- `sql_updates/verificar_receta_por_presentacion.sql` → diferencia simétrica 0 filas
- `select fn_cantidad_en_base(12996, 30)` = `0.075`; `fn_cantidad_en_base(null, 30)` = `30`
- `select count(*) from app_dat_producto_ingredientes where id_presentacion is not null` = 0
- `select public.fn_disponibilidad_plato(12726, 186)` sigue devolviendo lo mismo que
  antes de la migración (guardar el JSON previo y comparar). **Ojo:** esa función
  llama a `check_user_has_access_to_tienda` y falla con `Acceso denegado` si
  `auth.uid()` es nulo — probarla dentro de
  `begin; set local role authenticated; select set_config('request.jwt.claim.sub', '<uuid de un usuario de la tienda 200>', true); … rollback;`
- `md5` de referencia (informativo, cambia si el cliente crea recetas):
  `e48ed9007ebb9e069772d56da8183555` · `a49d28434c860349b0c7a7eddb4bb59d`

## Phase 2 — Devoluciones de estado y costos

**Goal:** cancelar/revertir una operación devuelve la misma cantidad base que se
descontó, y el costo del elaborado se calcula con la receta convertida.

**Build:**
- (new) `supabase/migrations/20261210102000_receta_por_presentacion_devoluciones_costos.sql`
  - `fn_registrar_cambio_estado_operacion_mejorado`: bucle de devolución
    `v_ingrediente.cantidad_necesaria * v_productos_extraidos.cantidad` →
    `fn_cantidad_en_base(id_presentacion, cantidad_necesaria) * cantidad`.
  - `fn_registrar_cambio_estado_operacion` y `cambiar_estado_operacion`: mismo patrón
    (verificar el cuerpo real antes de tocar; no asumir que son idénticos).
  - `fn_costo_ingredientes_producto` → misma conversión.
- (new) `sql_updates/verificar_devoluciones_costos.sql` — previsión de qué recetas
  cambiarían y comparación de costos antes/después para las tiendas 200 y 238.

**Checklist:**
- [ ] Los tres caminos de cambio de estado convierten
- [ ] `fn_costo_ingredientes_producto` convierte
- [ ] Ningún `raise` nuevo en el camino de venta

**Exit criteria:**
- diferencia contra `_legacy` sigue 0 filas (motor intacto)
- `count(*) where id_presentacion is not null` = 0
- `get_precios_productos_tienda` devuelve los mismos costos que antes de aplicar
  (capturar salida previa y comparar)

## Phase 3 — Reportes de consumo

**Goal:** ningún reporte muestra «30» donde el inventario movió «0.075».

**Build:**
- (new) `supabase/migrations/20261210103000_receta_por_presentacion_reportes.sql`
  con la misma conversión en las líneas de ingrediente de:
  `fn_reporte_ventas_con_proveedor4`, `fn_reporte_ventas_con_proveedor_por_turno`,
  `_por_turno_v2`, `_precios_actuales`, `fn_reporte_ventas_producto_por_moneda`,
  `fn_reporte_cronologico_producto`, `fn_vista_precios_productos3`,
  `obtener_productos_que_usan_ingrediente_detallado`.
  Si alguna de ellas usa `unidad_medida` para el texto, alinear el número con la
  unidad mostrada.

**Checklist:**
- [ ] Los ocho reportes convierten
- [ ] Revisado que ninguno de ellos alimente el inventario (son lectura)

**Exit criteria:**
- `count(*) where id_presentacion is not null` = 0 y salidas de reporte idénticas a
  las de antes de aplicar (guardar una muestra por tienda)

## Phase 4 — Admin: capturar y mostrar la presentación

**Goal:** al crear o editar una receta, el Admin guarda **cuál** presentación eligió
el usuario, la vuelve a mostrar al editar y avisa cuando no resuelve.

**Build:**
- `ventiq_admin_app/lib/services/product_service.dart` — `insertProductIngredients`
  incluye `id_presentacion` en el payload; arreglar el mapeo de unidad
  (`ingrediente['unidad_medida'] ?? ingrediente['unidad']`, hoy se pierde).
- `ventiq_admin_app/lib/screens/add_product_screen.dart` — al guardar la receta en el
  alta ([~L6363](../../../ventiq_admin_app/lib/screens/add_product_screen.dart)) y en
  la edición ([~L7219](../../../ventiq_admin_app/lib/screens/add_product_screen.dart)),
  enviar el `id_presentacion` de la presentación seleccionada del ingrediente
  (`app_dat_producto_presentacion.id`); al cargar una receta existente, precargarla.
- Diálogo de ingrediente: mostrar la equivalencia («30 g = 0.075 unidad base») y una
  marca de advertencia cuando la unidad guardada no existe como presentación del
  ingrediente (caso «croqueta»/«pan de la casa»).
- Tests: `test/service_inventory_test.dart` (payload con `id_presentacion`, y que sin
  presentación no se envía), más un test de contrato del mapeo de unidad.

**Checklist:**
- [ ] Alta y edición guardan `id_presentacion`
- [ ] Edición lo vuelve a mostrar
- [ ] Aviso de unidad no válida
- [ ] Payload sin `id_presentacion` cuando no hay presentación

**Exit criteria:**
- `flutter test --no-pub test/service_inventory_test.dart test/app_compile_test.dart` pasa
- (manual, store de prueba) crear receta «Pan con jamón» con 30 **Gramo** y ver
  `select id_presentacion, cantidad_necesaria from app_dat_producto_ingredientes where id_producto_elaborado = <id>`
  con `id_presentacion = 12996`-equivalente de esa tienda

## Phase 5 — Datos heredados, canario y cierre

**Goal:** la receta del cliente queda bien, el caso real se prueba de punta a punta y
el criterio queda escrito para que no se vuelva a perder.

**Build:**
- Corregir la receta de «Pan con jamon» (12726 / ingrediente 12724) por el Admin con
  30 **Gramo** (= `id_presentacion` 12996). Alternativa SQL, si el Admin aún no está
  desplegado: `update public.app_dat_producto_ingredientes set id_presentacion = 12996
  where id_producto_elaborado = 12726 and id_ingrediente = 12724;`
- Listar y dejar constancia de las 5 filas `'g'` heredadas (croqueta 219, pan de la
  casa 220) y de las 8 filas sin presentación base; comunicarlas al cliente.
- Canario tienda 200 (TPV 186): vender 1 «Pan con jamon» y comprobar que
  `app_dat_inventario_productos` mueve **pan −1** y **jamón −0.075**, y que el SKU de
  12726 **no se mueve**.
- Actualizar `AGENTS.md` (sección «Servicios e inventario»): la cantidad de una receta
  se mide en la presentación de `id_presentacion` y se convierte con
  `fn_cantidad_en_base`; `NULL/'und'/'un'` = base; el motor es
  `fn_obtener_ingredientes_recursivos` + `fn_ingredientes_con_parada_tanda`.
- Mover a `docs/` lo que sea duradero y cerrar este plan.

**Checklist:**
- [ ] Receta del jamón con presentación Gramo
- [ ] Canario verificado en el TPV
- [ ] Heredadas documentadas y comunicadas
- [ ] `AGENTS.md` actualizado

**Exit criteria:**
- `select public.fn_disponibilidad_plato(12726, 186)` → `disponible = 50` (tope por el pan)
- tras vender 1: jamón `49.925`, pan `49`, SKU de 12726 sin movimiento nuevo
- `select count(*) from app_dat_producto_ingredientes where id_presentacion is null and cantidad_necesaria > 0 and unidad_medida is not null and unidad_medida not in ('und','un')`
  revisado y sin sorpresas nuevas

## Open questions

Ninguna: el alcance (D4) y el tratamiento de las heredadas (D3) los decidió el
usuario el 2026-12-09. Si aparece una receta cuya unidad no resuelve **y** el cliente
quiere que bloquee la venta, eso cambia D3: hay que reabrir el plan, no improvisarlo.