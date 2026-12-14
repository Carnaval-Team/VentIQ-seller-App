-- El resumen de combustibles lista cada isotanque en el orden en que se vende:
-- primera recepción, y si empatan el movimiento más antiguo. Sin recepción, al final.
-- Parche del cuerpo vivo de fn_combustible_resumen. No reemplaza el archivo 02.
-- Aplicado en newa. El fuente queda en lib/sql/combustible/02_funciones.sql.

DO $patch$
DECLARE
  v_def text;
  v_antes int;
BEGIN
  v_def := replace(
    pg_get_functiondef('public.fn_combustible_resumen(bigint,date,date)'::regprocedure),
    E'\r', ''
  );
  IF position('AS primera_recepcion' IN v_def) > 0 THEN
    RAISE NOTICE 'fn_combustible_resumen ya ordena por llegada';
    RETURN;
  END IF;

  v_antes := length(v_def);
  v_def := replace(
    v_def,
    E'm.tipo,\n               m.cantidad,',
    E'm.tipo,\n               m.id,\n               m.created_at,\n               m.cantidad,'
  );
  v_def := replace(
    v_def,
    'COALESCE(ft.cantidad, 0) AS vendido_total,',
    E'min(m.created_at) FILTER (WHERE m.tipo = ''recepcion'') AS primera_recepcion,\n               min(m.id) AS primer_id,\n               COALESCE(ft.cantidad, 0) AS vendido_total,'
  );
  v_def := replace(
    v_def,
    E'b.isotanque,\n               b.inicial, b.recibido, b.mermado, b.vendido,',
    E'b.isotanque,\n               b.primera_recepcion,\n               b.primer_id,\n               b.inicial, b.recibido, b.mermado, b.vendido,'
  );
  v_def := replace(
    v_def,
    E'''existencia_teorica'', i.existencia_teorica,\n                   ''valor'',              round(i.existencia_teorica * p.precio_promedio, 2)\n               ) ORDER BY i.isotanque)',
    E'''existencia_teorica'', i.existencia_teorica,\n                   ''primera_recepcion'',  i.primera_recepcion,\n                   ''primer_id'',          i.primer_id,\n                   ''valor'',              round(i.existencia_teorica * p.precio_promedio, 2)\n               ) ORDER BY COALESCE(i.primera_recepcion, ''infinity''::timestamptz), COALESCE(i.primer_id, 9223372036854775807), i.isotanque)'
  );

  IF length(v_def) <= v_antes THEN
    RAISE EXCEPTION 'el parche de orden FIFO no encontró los fragmentos';
  END IF;
  IF position('CREATE OR REPLACE FUNCTION' IN v_def) = 0 THEN
    v_def := regexp_replace(v_def, '^CREATE FUNCTION', 'CREATE OR REPLACE FUNCTION');
  END IF;
  EXECUTE v_def;
END
$patch$;
