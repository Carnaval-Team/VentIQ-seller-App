# SQL de combustibles — orden para producción

> Aplicar **antes** de publicar el cliente (Admin nuevo). Todo es aditivo e idempotente.
> Entorno de referencia: `newa` (`qhprswhhfasrikhawjoz`), donde ya está aplicado y verificado.
> Origen de los archivos: `ventiq_admin_app/lib/sql/combustible/`.

## 0 · Comprobar si ya está

```sql
select
  to_regclass('public.fdi_dat_combustible_movimiento') is not null as fase2,
  to_regclass('public.fdi_dat_liquidacion_combustible') is not null as fase7,
  to_regprocedure('public.fn_combustible_registrar_merma(bigint,bigint,text,numeric,text,bigint,text,uuid)') is not null as fase6,
  to_regprocedure('public.fn_fdi_crear_liquidacion_combustible(bigint,bigint,text,date,date,text,bigint,jsonb,text,uuid,boolean)') is not null as fase7_rpc;
```

Si todo sale `true`, no hay nada que ejecutar (solo el paso 6 de verificación).

## 1 · Requisitos previos en esa base

- Módulo Compras/Fondo aplicado: `fdi_dat_compra_linea`, `fdi_dat_liquidacion*`, `_fdi_ops_elegibles`.
- `app_dat_producto.es_combustible` (viene de `funcionalidad_servicentro/01_schema.sql`).
- Helpers de permisos: `fn_user_can_read_tienda`, `fn_user_is_gerente_or_superadmin`, `fn_user_is_dueno`.
- `app_nom_motivo_extraccion` existe.

Si falta cualquiera, el paso 2 aborta con un mensaje claro y no deja nada a medias.

## 2 · Orden de ejecución

| # | Archivo | Qué hace |
|---|---|---|
| 1 | `lib/sql/combustible/01_esquema.sql` | columna `isotanque` en la línea de compra, tablas del sub-libro, RLS y motivo «Merma» |
| 2 | `lib/sql/combustible/02_funciones.sql` | `fn_combustible_normalizar`, resumen, FIFO y detalle |
| 3 | `lib/sql/combustible/03_compra.sql` | compra exige y devuelve isotanque; el vínculo de recepción escribe el sub-libro |
| 4 | `lib/sql/combustible/04_acciones.sql` | recibir más, mermar y existencia inicial |
| 5 | `lib/sql/combustible/05_liquidacion.sql` | preview y liquidación por isotanque (no toca la global) |
| 6 | `sql_updates/fix_fdi_reparto_ganancia_retirada_cero.sql` | **obligatorio**: sin él, liquidar solo al fondo falla si los socios no suman 100 % (también en la global) |

Ejecutar **uno por uno**, en ese orden, y no seguir si alguno falla. Ninguno borra datos.

## 3 · Antes del paso 3, comparar con lo que hay en producción

`03_compra.sql` reescribe cinco funciones (`fn_fdi_compra_crear`, `_editar`, `_detalle`,
`_recepcion_pendiente`, `_vincular_recepcion`) con los cuerpos que hoy corren en `newa`. Si en
producción esos cuerpos son más nuevos, **no ejecutes el archivo tal cual**: pásale a mano la parte
del isotanque (leer `isotanque` del JSON, normalizar, exigir si `es_combustible`, devolverlo y
escribir el sub-libro al vincular) sobre el cuerpo de producción.

```sql
select p.proname, md5(pg_get_functiondef(p.oid)) as huella
from pg_proc p join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public'
  and p.proname in ('fn_fdi_compra_crear','fn_fdi_compra_editar','fn_fdi_compra_detalle',
                    'fn_fdi_compra_recepcion_pendiente','fn_fdi_compra_vincular_recepcion');
```

Compara esas cinco huellas con `newa`; si coinciden, adelante.

## 4 · Verificación (solo lectura)

Ejecutar `lib/sql/combustible/verify.sql`: **78 filas, todas `ok = true`**. Si alguna falla, no
publiques el cliente.

## 5 · Rollbacks

Hay un `*_rollback.sql` al lado de cada migración. **No** se ejecutan tras desplegar el cliente:
el rollback de `03_compra.sql` devuelve las RPC a «sin isotanque» y el Admin nuevo empezaría a
fallar al guardar compras de combustible.

## 6 · Después

- `es_combustible` ya existía; no hay migración de datos.
- La tienda que ya tenía stock de combustible saldrá con **descuadre** hasta que use «Asignar
  existencia inicial» en la pestaña Combustibles. Es esperado.
- E2E funcional: `docs/planes/combustibles/E2E.md`.