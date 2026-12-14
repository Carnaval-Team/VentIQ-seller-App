-- =============================================================================
-- Listas de precios por TPV — Snapshot del precio en la venta clásica
--
-- Qué hace: parchea `fn_registrar_venta_v3_impl` (el cuerpo real; `_v3` es un
-- envoltorio) para que inserte `snapshot_precio` desde el ítem del payload:
--     {"snapshot_precio": {"origen_precio": "lista", "id_lista": ..., ...}}
--
-- Historia (2026-12-14): la primera versión comparaba un texto literal con saltos
-- de línea y falló en main con «El fragmento de columnas aparece 0 veces» aunque
-- el fragmento estaba (medido: 1 coincidencia): el editor envió el script con
-- otros saltos de línea. Esta versión normaliza CRLF, busca con
-- `[[:space:]]+` y reconstruye con `\n`, sin depender de la sangría.
--
-- Es idempotente: si ya está parcheada, no hace nada. Si el patrón no aparece
-- **exactamente una vez**, aborta sin tocar nada.
--
-- Requiere: el cliente enviando `snapshot_precio` en cada ítem (ya lo hace
-- `ventiq_app` > `OrderService._registerSaleInSupabase`). Sin ese campo, el
-- `NULLIF` guarda NULL y todo queda como hoy.
--
-- `fn_registrar_venta_mesa_v3` delega en `_impl`, así que la mesa queda cubierta.
-- =============================================================================
begin;

do $patch$
declare
    v_def text;
    v_n   int;
begin
    select replace(replace(pg_get_functiondef(p.oid), E'\r\n', E'\n'), E'\r', E'\n')
      into v_def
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

    -- 1) Columna en la lista del INSERT: importe_real, sku_producto,
    v_n := array_length(regexp_split_to_array(v_def,
        $p1$(importe_real,)[[:space:]]+(sku_producto,)$p1$), 1) - 1;
    if v_n <> 1 then
        raise exception 'La lista de columnas del INSERT no coincide (se esperaba 1, hay %)', v_n;
    end if;

    -- 2) Valor correspondiente en el VALUES (importe_real ocupa dos líneas).
    v_n := array_length(regexp_split_to_array(v_def,
        $p2$(\(v_producto->>'precio_unitario'\)::NUMERIC\),)[[:space:]]+(v_producto->>'sku_producto',)$p2$), 1) - 1;
    if v_n <> 1 then
        raise exception 'Los valores del INSERT no coinciden (se esperaba 1, hay %)', v_n;
    end if;

    v_def := regexp_replace(v_def,
        $p1$(importe_real,)[[:space:]]+(sku_producto,)$p1$,
        E'\\1\n        snapshot_precio,\n        sku_producto,',
        'g');

    v_def := regexp_replace(v_def,
        $p2$(\(v_producto->>'precio_unitario'\)::NUMERIC\),)[[:space:]]+(v_producto->>'sku_producto',)$p2$,
        E'\\1\n        NULLIF(v_producto->>''snapshot_precio'', '''')::JSONB,\n        v_producto->>''sku_producto'',',
        'g');

    -- El cuerpo nuevo debe mencionar el campo dos veces (columna y valor).
    v_n := (length(v_def) - length(replace(v_def, 'snapshot_precio', '')))
           / length('snapshot_precio');
    if v_n <> 2 then
        raise exception 'El parche no quedó bien (menciones: %)', v_n;
    end if;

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
