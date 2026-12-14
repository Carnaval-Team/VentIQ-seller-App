-- El combustible solo puede recibirse vinculado a una compra con isotanque.
-- Parchea el cuerpo vivo de fn_registrar_recepcion_con_inventario en newa.
-- Si alguna línea es de un producto es_combustible = true, exige id_compra_linea
-- perteneciente a la misma tienda/producto, en una compra recepcionable y con
-- isotanque normalizado no nulo.

DO $patch$
DECLARE
  v_def text;
  v_antes int;
  v_guard text;
BEGIN
  v_def := replace(
    pg_get_functiondef('public.fn_registrar_recepcion_con_inventario(text,bigint,numeric,integer,text,jsonb,text,uuid,text,bigint,numeric,boolean)'::regprocedure),
    E'\r', ''
  );
  IF position('COMBUSTIBLE_REQUIERE_COMPRA' IN v_def) > 0 THEN
    RAISE NOTICE 'fn_registrar_recepcion_con_inventario ya exige compra para combustible';
    RETURN;
  END IF;

  v_guard := $g$  IF EXISTS (
    SELECT 1
      FROM jsonb_array_elements(p_productos) elem
      JOIN public.app_dat_producto pr
        ON pr.id = NULLIF(elem->>'id_producto', '')::bigint
       AND pr.id_tienda = p_id_tienda
     WHERE COALESCE(pr.es_combustible, false) = true
       AND NOT EXISTS (
         SELECT 1
           FROM public.fdi_dat_compra_linea cl
           JOIN public.fdi_dat_compra c ON c.id = cl.id_compra
          WHERE cl.id = NULLIF(elem->>'id_compra_linea', '')::bigint
            AND cl.id_tienda = p_id_tienda
            AND cl.id_producto = pr.id
            AND c.estado IN ('reservada', 'pagada', 'entrega_parcial')
            AND public.fn_combustible_normalizar(cl.isotanque) IS NOT NULL
       )
  ) THEN
    RETURN jsonb_build_object(
      'status',   'error',
      'message',  'COMBUSTIBLE_REQUIERE_COMPRA: el combustible solo se puede recibir vinculado a una compra con isotanque',
      'sqlstate', 'V0006',
      'etapa',    'validacion_combustible_compra'
    );
  END IF;

  INSERT INTO app_dat_operaciones ($g$;

  v_antes := length(v_def);
  v_def := replace(
    v_def,
    '  INSERT INTO app_dat_operaciones (',
    v_guard
  );

  IF length(v_def) <= v_antes THEN
    RAISE EXCEPTION 'No se encontró el punto de inserción en fn_registrar_recepcion_con_inventario';
  END IF;
  IF position('CREATE OR REPLACE FUNCTION' IN v_def) = 0 THEN
    v_def := regexp_replace(v_def, '^CREATE FUNCTION', 'CREATE OR REPLACE FUNCTION');
  END IF;
  EXECUTE v_def;
END
$patch$;
