-- =============================================================================
-- Listas de precios por TPV — Snapshot del precio en la venta clásica
--
-- Problema (medido en newa el 2026-12-12, operaciones 372/373): la venta clásica
-- (`fn_registrar_venta_v3`) guardaba `precio_unitario`/`importe` pero **no**
-- `app_dat_extraccion_productos.snapshot_precio`. Consecuencia: F7 solo reconocía
-- como «línea de lista» las de producto-v1, y las clásicas se contaban como
-- generales en el IPV y en ganancias.
--
-- Qué hace: parchea `fn_registrar_venta_v3_impl` (el cuerpo real; `_v3` es un
-- envoltorio) para que inserte `snapshot_precio` desde el ítem del payload:
--     {"snapshot_precio": {"origen_precio": "lista", "id_lista": 13, ...}}
-- Se hace sobre la definición viva (`pg_get_functiondef` + reemplazo exacto) para
-- no reenviar 16 KB de cuerpo; si el fragmento no aparece **exactamente una vez**
-- aborta sin tocar nada. Es idempotente: si ya está parcheada, no hace nada.
--
-- Requiere: el cliente envíe `snapshot_precio` en cada ítem (ya lo hace
-- `ventiq_app` > `OrderService._registerSaleInSupabase`). Sin ese campo, el
-- `NULLIF` guarda NULL y todo queda como hoy.
--
-- `fn_registrar_venta_mesa_v3` delega en `_impl`, así que la mesa queda cubierta.
-- =============================================================================
begin;

do $patch$
declare
    v_def       text;
    v_col       text := $f1$        importe_real,
        sku_producto,$f1$;
    v_val       text := $f2$  (v_producto->>'precio_unitario')::NUMERIC),
        v_producto->>'sku_producto',$f2$;
    v_col_new   text := $f3$        importe_real,
        snapshot_precio,
        sku_producto,$f3$;
    v_val_new   text := $f4$  (v_producto->>'precio_unitario')::NUMERIC),
        NULLIF(v_producto->>'snapshot_precio', '')::JSONB,
        v_producto->>'sku_producto',$f4$;
    v_n         int;
begin
    select pg_get_functiondef(p.oid) into v_def
      from pg_proc p
      join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.proname = 'fn_registrar_venta_v3_impl';

    if v_def is null then
        raise exception 'No existe public.fn_registrar_venta_v3_impl';
    end if;

    if position('snapshot_precio' in v_def) > 0 then
        raise notice 'fn_registrar_venta_v3_impl ya guarda snapshot_precio; nada que hacer.';
        return;
    end if;

    v_n := (length(v_def) - length(replace(v_def, v_col, ''))) / length(v_col);
    if v_n <> 1 then
        raise exception 'El fragmento de columnas aparece % veces (se esperaba 1)', v_n;
    end if;

    v_n := (length(v_def) - length(replace(v_def, v_val, ''))) / length(v_val);
    if v_n <> 1 then
        raise exception 'El fragmento de valores aparece % veces (se esperaba 1)', v_n;
    end if;

    v_def := replace(replace(v_def, v_col, v_col_new), v_val, v_val_new);
    execute v_def;
    raise notice 'fn_registrar_venta_v3_impl parcheada: guarda snapshot_precio.';
end
$patch$;

commit;

-- Verificación (debe devolver 2):
--   select (length(prosrc) - length(replace(prosrc,'snapshot_precio','')))
--          / length('snapshot_precio')
--     from pg_proc p join pg_namespace n on n.oid = p.pronamespace
--    where n.nspname='public' and p.proname='fn_registrar_venta_v3_impl';
