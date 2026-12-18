# Prueba manual — listas de precios por TPV (tienda 9 «65W», newa)

Guía para probar de punta a punta las dos apps con datos reales. Todo lo que
aparece aquí **ya está creado y verificado** en la base de trabajo (newa) el
2026-12-12. Si algo no cuadra, abajo está la sección de diagnóstico con las
consultas exactas.

> Los datos de la tienda 45 que se usaron en una primera versión de esta guía
> **se borraron**: la 45 quedó como estaba (0 productos, 1 TPV, sin lista).

---

## 0. Entorno y cuenta

| Qué | Valor |
|---|---|
| Base de datos | **newa (dev)** — `https://qhprswhhfasrikhawjoz.supabase.co` |
| Cómo garantizarlo | lanzar las apps con `flutter run` (debug). **No** uses `--release`: en release las dos apps apuntan a producción (`vsieeihstajlrdvpuooh`) |
| Cuenta | `aicemaria@gmail.com` — dueña y gerente de la tienda 9, y vendedora del `tpv 1` |
| Tienda | **9 «65W»** (almacén 8 «almacen 1», ubicación de inventario 8 «la zona») |
| TPV | 7 **`tpv 1`** (con lista) y 34 **`tpv 2 (sin lista)`** |

Si dudas de en qué base estás, ejecuta esto por el MCP de debug:

```sql
select (select count(*) from public.app_dat_tienda) as tiendas;  -- newa ~14, main ~154
```

---

## 1. Datos preparados (no hace falta crearlos)

| Producto | id | Categoría | USD general | CUP general | USD en lista | CUP de lista | Stock |
|---|---|---|---|---|---|---|---|
| producto a invertir | 18 | Producto de yoelvis | 15,43 | 6 789 | **14,00** | **6 160** | 6 085 |
| prodcuto gasolina b87 | 161 | Producto de yoelvis | 12,90 | 5 677 | **12,00** | **5 280** | 5 000 |
| Café expreso 250 ml | 162 | Bebidas | — (solo CUP) | 350 | **0,40** | **176** | 24 |
| Refresco cola 500 ml | 163 | Bebidas | — (solo CUP) | 400 | — (no está) | — | 44 |

También existen `Pan de manteca` (164), `Dulce de coco` (165) y `Jabón de baño`
(166): **solo CUP, sin precio en USD y sin lista**. En el TPV se cobran en CUP
con su precio de siempre; en USD no se pueden vender y no reciben precio de lista.

- **Lista «Lista piloto 65W»** con los tres primeros productos, **asignada al TPV 7
  `tpv 1`**. El **TPV 34** está sin lista, para comparar.
- **Tasa USD→CUP fija 440**. No es capricho: es la tasa que reproduce los CUP que
  ya tenía este catálogo (15,43 × 440 = 6 789; 12,90 × 440 ≈ 5 677). Con la tasa
  automática (970) los CUP generales quedarían desfasados y la lista parecería
  más cara que el general.
- Método de redondeo: **`NO_REDONDEAR`** (el de la tienda). Ojo a D20: con este
  método el CUP de la **lista** se redondea al entero, mientras el precio general
  conserva decimales.
- Modo offline completo: **habilitado** (lo estaba en `false`; se activó para poder
  probar B5/B6).
- Categorías visibles en el TPV: **Bebidas** y **Producto de yoelvis**.
- Los productos tienen **subcategoría**; sin ella el catálogo del TPV devuelve 0
  filas aunque haya precio y stock (HL12).

Comprobado con el resolvedor real:

| TPV | producto a invertir | gasolina b87 | Café expreso |
|---|---|---|---|
| **7** `tpv 1` (lista) | 14,00 USD / **6 160 CUP** (`origen = lista`) | 12,00 / **5 280** (`lista`) | 0,40 / **176** (`lista`) |
| **34** `tpv 2` (sin lista) | 15,43 / **6 789** (`general`) | 12,90 / 5 676 (`general`) | sin USD (general CUP 350) |

> El Café es el caso interesante: **no tiene precio general en USD**, solo CUP
> 350, y aun así recibe precio de lista (176 CUP). Es la corrección de HL3: un
> producto que está en la lista sin precio general no se queda sin precio.

---

## 2. App del admin (`ventiq_admin_app`)

Arranca la app y entra con `aicemaria@gmail.com` → tienda **9 «65W»**.

### A1. Dónde está y qué muestra
Menú lateral → **Productos** → pestaña **«Listas de precios»** (la pestaña solo
existe para gerente y dueño; ya no hay entrada en el menú lateral). Debe aparecer
**«Lista piloto 65W»**: activa, **3 productos**, **1 TPV** (`tpv 1`), y **sin** el
aviso de «tienda sin tasa» (la tasa 440 está puesta).

*Si no ves la pestaña:* tu usuario no es gerente/dueño de la 9. El supervisor no la
ve a propósito (D8).

### A2. Editor — precio y CUP de referencia
Abre la lista → pestaña **Productos**. Fila de **«producto a invertir»**: USD
`14,00` y al lado el CUP de referencia `6 160` (solo lectura).

Cambia el USD a **`14,50`** y guarda. El CUP de referencia debe pasar a
**`6 380`** (14,50 × 440). En **Historial** queda un evento `cambiar_precio` con
`14.00 → 14.50`.

### A3. Quitar y volver a agregar
- Selecciona **«prodcuto gasolina b87»** → **Quitar en lote** → desaparece y el
  historial muestra `quitar_producto`.
- Búscalo otra vez en el buscador y agrégalo: entra con su USD general (**12,90**)
  como punto de partida.

### A4. Agregar por categoría (incluye el caso sin precio en USD)
Botón **Agregar por categoría** → categoría **Bebidas** → confirmar.
Esperado: **«Café expreso 250 ml» ya está** en la lista (cuenta como *ya
presente*), y **«Refresco cola 500 ml»** aparece en la lista de
**`sin_precio_usd`** y **no** se agrega (S13 del plan). El resultado del diálogo
lo dice explícitamente.

### A5. Ajuste % masivo con vista previa
Selecciona las tres filas → **Ajuste %** → **+10 %** → mira la vista previa antes
de confirmar.

| Producto | Antes | Debe quedar |
|---|---|---|
| producto a invertir | 14,50 | **15,95** |
| prodcuto gasolina b87 | 12,90 | **14,19** |
| Café expreso | 0,40 | **0,44** |

Confirma. En el historial, los tres eventos `ajuste_masivo` comparten **el mismo
`id_lote`** (se ven agrupados).

Prueba también el error: ajuste **−100 %** → debe **rechazar el lote completo** y
no cambiar nada.

### A6. Excel: exportar → editar → importar
- **Exportar**: genera el archivo con `id_producto`, `sku`, `nombre`,
  `precio_usd`, `precio_cup_referencia` (solo las dos primeras columnas se leen al
  importar).
- Edita el USD de **«producto a invertir»** a `14.00` y guarda.
- **Importar**: la vista previa debe mostrar **1 cambio** (15,95 → 14,00) y el
  **nombre real** de cada producto.
- Prueba los errores, que **no deben bloquear el resto de filas**: una fila con
  `id_producto` **999999** (inexistente), una con **USD 0**, y la misma fila
  repetida.
- Confirma. El historial agrupa la importación por lote (`accion = importar`).

### A7. Detalle del producto y ficha del TPV
- **Productos → «producto a invertir» → detalle**: bloque **«Listas de precios»**
  con la lista, su USD, su CUP y el TPV asignado.
- **Gestión de TPV → `tpv 1`**: chip **«Lista: Lista piloto 65W»** con acceso para
  abrirla o cambiarla.
- Prueba a **eliminar `tpv 1`**: debe **bloquearse** con el motivo «tiene una lista
  de precios asignada».

---

## 3. App del vendedor (`ventiq_app`)

Misma cuenta: `aicemaria@gmail.com`. Entra como **vendedor del `tpv 1`** (la fila
de `app_dat_vendedor` ya existe, con `permitir_customizar_precio_venta = true`).

### B1. Sincronizar y ver el precio
1. Si te pide **abrir turno**, ábrelo con fondo **0** en CUP.
2. **Ajustes → «Sincronizar ahora»**: baja la lista del TPV.
3. **Categorías → Producto de yoelvis → «producto a invertir»**: el detalle debe
   mostrar **«Precio TPV» 14,00 USD / 6 160 CUP** (el que se cobra) y
   **«General» 15,43 USD / 6 789 CUP** como referencia.

*Si solo ves un precio*, no hay lista aplicada: mira la sección 6.

### B2. Venta con precio de lista
Agrega **1 «producto a invertir»** y cobra en **CUP**: carrito y ticket deben decir
**6 160 CUP**. El ticket **no** muestra el precio general ni el ahorro (D30): solo
lo cobrado.

### B3. Productos sin precio general en USD
- **Bebidas → Café expreso 250 ml**: **«Precio TPV» 0,40 USD / 176 CUP**. Como no
  tiene precio general en USD, no hay «General» en USD; su CUP de siempre es 350.
- **Refresco cola 500 ml**: **no está en la lista** → 400 CUP (su precio de
  siempre), sin «Precio TPV».
- **Gasolina b87**: cobra 12,00 USD / 5 280 CUP (lista) en vez de 12,90 / 5 677.

### B4. Precio personalizado (D23)
En «producto a invertir», aplica un **−10 %**: debe quedar **12,60 USD / 5 544
CUP**. Pulsa **Restablecer** → vuelve a **14,00**. En «Alteraciones de precio» el
precio original registrado es el de lista (14,00), no el general.

### B5. Offline con caché fresca
Con la lista ya sincronizada: activa el modo offline (la tienda lo permite) y haz
una venta con «producto a invertir». Debe cobrar **6 160 CUP**: el CUP viene del
servidor y el TPV **no** lo recalcula con su tasa local.

### B6. Bloqueo con caché de otra lista (D11)
Este es el caso que **no** se puede simular solo borrando la app: al entrar de
nuevo, el login sincroniza y la caché vuelve a estar fresca. La forma fiable de
provocar el bloqueo es que la caché del dispositivo **no coincida** con la lista
asignada:

1. Con el TPV sincronizado con la lista A («Lista piloto 65W»), **pon el
   dispositivo en modo avión**.
2. En la base, crea una lista B y asígnala al `tpv 1` (el dispositivo no se entera):
   ```sql
   begin;
   insert into public.app_dat_lista_precio (id_tienda, nombre)
   values (9, 'Lista B (prueba bloqueo)');

   delete from public.app_dat_lista_precio_tpv where id_tpv = 7;
   insert into public.app_dat_lista_precio_tpv (id_tpv, id_lista)
   select 7, id from public.app_dat_lista_precio
    where id_tienda = 9 and nombre = 'Lista B (prueba bloqueo)';
   commit;
   ```
3. En el TPV (todavía offline), intenta **agregar un producto**: debe salir
   **«Sincroniza la lista de precios»** y no dejarte continuar.
4. Vuelve a online y **sincroniza** → se desbloquea y ya cobra con la lista B
   (vacía), es decir, el general.
5. Limpieza:
   ```sql
   begin;
   update public.app_dat_lista_precio set deleted_at = now(), es_activa = false
    where id_tienda = 9 and nombre = 'Lista B (prueba bloqueo)';
   delete from public.app_dat_lista_precio_tpv where id_tpv = 7;
   insert into public.app_dat_lista_precio_tpv (id_tpv, id_lista)
   select 7, id from public.app_dat_lista_precio
    where id_tienda = 9 and nombre = 'Lista piloto 65W';
   commit;
   ```

### B7. TPV sin lista (comparación)
Cambia el vendedor al `tpv 2` y vuelve a entrar (cierra sesión primero):

```sql
-- a tpv 2 (34), sin lista
update public.app_dat_vendedor set id_tpv = 34
 where uuid = '3d7bae51-d5db-4523-a196-522a41b006d9';

-- y para volver a tpv 1 (7)
update public.app_dat_vendedor set id_tpv = 7
 where uuid = '3d7bae51-d5db-4523-a196-522a41b006d9';
```

Entra, sincroniza y abre **«producto a invertir»**: **15,43 USD / 6 789 CUP**
(general), sin «Precio TPV» y sin bloqueo. El **Café** no tiene precio en USD: se
queda con su CUP de siempre.

### B8. Lista inactiva (D19)
En el admin, **desactiva** «Lista piloto 65W». Vuelve al TPV `tpv 1` y sincroniza:
«producto a invertir» debe volver a **15,43 USD / 6 789 CUP**, **sin** aviso ni
bloqueo. Reactívala después.

### B9. Sin tasa USD→CUP (D15, opcional y con cuidado)
Ojo: `fn_tasa_cambio` prueba **tres** fuentes (tasa de la tienda → tabla global
`tasas_conversion` → tasa automática de `flow`). Desactivar solo la de la tienda
**no** deja la tienda sin tasa: seguiría cogiendo la automática (970). Para
simular D15 de verdad hay que apagar las tres, y eso afecta a todas las tiendas de
newa mientras dure la prueba. Si no quieres tocar `flow`, salta este paso: el caso
ya está cubierto por el arnés SQL (S6) y por las pruebas del cliente.

```sql
-- 1) respaldo y apagado de la tasa automática (global)
create table if not exists public._tmp_flow_tasa_backup as select * from flow.tasa_cambio;
delete from flow.tasa_cambio;

-- 2) apagar la tasa de la tienda 9
update public.tasa_cambio_extraoficial set activo = false where id_tienda = 9;

-- 3) comprobar que de verdad no hay tasa (debe salir NULL)
select public.fn_lista_precio_tasa(9);
```

Sincroniza y abre «producto a invertir»: al cobrar en **CUP** debe avisar **«La
tienda no tiene tasa USD→CUP vigente»**; en **USD** la venta sigue permitida.
**Restaura siempre al terminar:**

```sql
insert into flow.tasa_cambio select * from public._tmp_flow_tasa_backup;
drop table public._tmp_flow_tasa_backup;
update public.tasa_cambio_extraoficial set valor_cambio = 440, activo = true
 where id_tienda = 9;
select public.fn_lista_precio_tasa(9);   -- debe volver a 440
```

---

## 4. Verificación en la base (solo lectura)

```sql
-- 1. Cómo resuelve el servidor ahora mismo (lo que debe cobrar cada TPV)
begin;
select set_config('request.jwt.claim.sub','3d7bae51-d5db-4523-a196-522a41b006d9',true);
select t.denominacion,
       jsonb_pretty(public.fn_resolver_precio_tpv(t.id, array[18,161,162,163])) as precios
from public.app_dat_tpv t where t.id_tienda = 9 order by t.id;
rollback;

-- 2. Historial de la lista (lo que hiciste en el admin)
select e.accion, e.id_producto, e.valor_anterior, e.valor_nuevo,
       e.id_lote, e.created_at
from public.app_dat_lista_precio_evento e
join public.app_dat_lista_precio lp on lp.id = e.id_lista
where lp.id_tienda = 9
order by e.id desc limit 20;

-- 3. Snapshot de la línea vendida (D30 / F7): el origen y la lista que se cobró
select ep.id_operacion, ep.id_producto, ep.cantidad, ep.importe_neto_nativo,
       ep.snapshot_precio
from public.app_dat_extraccion_productos ep
join public.app_dat_producto pr on pr.id = ep.id_producto
where pr.id_tienda = 9 and ep.id_producto = 18
order by ep.id desc limit 5;

-- 4. Idempotencia de la cola de Admin Lite (si probaste Admin Lite)
select tipo, client_uuid, created_at
from public.app_dat_operacion_offline_idempotencia
where tipo like 'lista_precio_%'
order by created_at desc limit 10;
```

Si el estado de la base no cuadra con lo que esperas, pasa
`sql_updates/listas_precio_tpv/12_verificar_aplicado.sql`: debe dar las 12 filas
en `ok = true`.

---

## 5. Limpieza / vuelta atrás

```sql
-- Dejar la tienda 9 como estaba: lista inactiva (D19) => vuelve el general al sincronizar
begin;
update public.app_dat_lista_precio set es_activa = false where id_tienda = 9;

-- Opcional: borrarla del todo (el historial se conserva aparte)
-- update public.app_dat_lista_precio set deleted_at = now() where id_tienda = 9;

-- Opcional: quitar la tasa fija de prueba (vuelve a la automática, 970)
-- delete from public.tasa_cambio_extraoficial where id_tienda = 9;

-- Opcional: quitar el TPV de comparación
-- delete from public.app_dat_lista_precio_tpv where id_tpv = 34;
-- delete from public.app_dat_tpv where id_tienda = 9 and denominacion = 'tpv 2 (sin lista)';
commit;
```

No borres los productos ni el vendedor salvo que quieras dejar la tienda limpia;
no molestan y permiten repetir la prueba.

---

## 6. Si algo no cuadra — diagnóstico rápido

| Síntoma | Comprobación |
|---|---|
| El admin no muestra «Listas de precios» | Tu usuario debe ser **gerente o dueño** de la 9 (el supervisor no la ve a propósito) |
| El TPV no me deja entrar y dice «debe ser vendedor» | `app_dat_vendedor` no tiene fila para tu uuid, o `id_trabajador` apunta a un trabajador borrado |
| **No veo los productos en el TPV** | Su categoría no está vinculada a la tienda, o el producto no tiene **subcategoría** (HL12). Mira las dos consultas de abajo |
| El TPV cobra el general aunque hay lista | 1) la lista está **inactiva**; 2) el TPV no tiene la lista **asignada**; 3) no ha **sincronizado**; 4) estás en el `tpv 2` |
| El TPV se bloquea con «Sincroniza la lista de precios» | Es D11: hay lista activa y la caché está vacía, es de otro TPV o su `version` no coincide. Sincroniza |
| El CUP no coincide con el esperado | Mira la **tasa** y el **método**: `select public.fn_lista_precio_tasa(9), public.fn_lista_precio_metodo(9);` |
| `metodo_redondeo_precio_venta` sale NULL | La tienda **no tiene fila** en `app_dat_configuracion_tienda`. El helper ya devuelve `NO_REDONDEAR`, pero conviene que la fila exista (HL11) |
| La app habla con producción | La lanzaste con `--release`. Usa `flutter run` (debug) |

Consultas de apoyo:

```sql
-- ¿La lista está asignada y activa?
select t.denominacion as tpv, lp.nombre, lp.es_activa, a.id_lista
from public.app_dat_tpv t
left join public.app_dat_lista_precio_tpv a on a.id_tpv = t.id
left join public.app_dat_lista_precio lp on lp.id = a.id_lista
where t.id_tienda = 9 order by t.id;

-- ¿Qué categorías ve el TPV y qué productos hay en cada una?
select ct.id_categoria, c.denominacion
from public.app_dat_categoria_tienda ct
join public.app_dat_categoria c on c.id = ct.id_categoria
where ct.id_tienda = 9 order by ct.orden_home;

select pr.sku, pr.denominacion,
       (select count(*) from public.app_dat_productos_subcategorias ps
         where ps.id_producto = pr.id) as subcategorias
from public.app_dat_producto pr where pr.id_tienda = 9 and pr.deleted_at is null
order by pr.id;

-- ¿Qué vendedor soy y a qué TPV apunto?
select v.uuid, v.id_tpv, t.denominacion, v.id_trabajador,
       v.permitir_customizar_precio_venta
from public.app_dat_vendedor v join public.app_dat_tpv t on t.id = v.id_tpv
where v.uuid = '3d7bae51-d5db-4523-a196-522a41b006d9';
```

---

## 7. Lo que esta prueba **no** cubre

- **Impresión física** (Bluetooth, WiFi, Sunmi): el ticket se comprueba en pantalla;
  la impresora real es otra puerta.
- **Actualización obligatoria** (F5a): se prueba publicando una versión en
  `app_versiones`; hay un script preparado en
  `sql_updates/listas_precio_tpv/10_publicar_version_obligatoria.sql` con el
  `-- TODO` de versión.
- **Importación con más de 50 filas**: va en lotes, cada uno con su propio
  `id_lote` (documentado en `tasks/hallazgos_pruebas_newa.md`, HL8).
- **Reportes (F7)**: `obtener_ipv` y `fn_reporte_ventas_ganancias` solo cambian en
  líneas con snapshot de lista; se miran en el admin, no en el TPV.
- **Tiempo real (`fn_reporte_ventas_producto_por_moneda`)**: el mismo producto
  vendido a precio general y a precio de lista debe salir en **dos filas**
  (etiqueta «· Lista» en la de lista), sin promediar el precio unitario.
  Ver `tasks/plan_listas_precios_tpv.md` §5 y
  `sql_updates/fn_reporte_ventas_producto_por_moneda.sql`.
