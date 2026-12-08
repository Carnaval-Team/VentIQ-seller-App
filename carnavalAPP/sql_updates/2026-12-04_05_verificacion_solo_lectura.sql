-- ============================================================================
-- Verificación (SOLO LECTURA) — no modifica nada
-- ============================================================================
-- Ejecutar antes y después de aplicar 2026-12-04_01 / _02 / _04.
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1) Estado de las funciones del flujo (SECURITY DEFINER + search_path)
--    Esperado tras el fix: prosecdef = true y proconfig con search_path.
-- ----------------------------------------------------------------------------
SELECT p.proname,
       p.prosecdef                       AS security_definer,
       pg_get_userbyid(p.proowner)       AS owner,
       p.proconfig                       AS config,
       EXISTS (SELECT 1 FROM pg_trigger t
                WHERE t.tgfoid = p.oid AND NOT t.tgisinternal) AS es_trigger
  FROM pg_proc p
  JOIN pg_namespace n ON n.oid = p.pronamespace
 WHERE n.nspname = 'carnavalapp'
   AND p.proname IN ('fn_crear_operacion_desde_orden2',
                     'fn_crear_operacion_desde_orden',
                     'fn_actualizar_estado_operacion',
                     'fn_orderdetails_ajustar_erp',
                     'fn_orderdetails_topar_cantidad')
 ORDER BY p.proname;

-- ----------------------------------------------------------------------------
-- 2) Órdenes sin operación de venta (las que hay que reprocesar)
-- ----------------------------------------------------------------------------
SELECT o.id,
       o.created_at,
       o.created_time,
       o.status,
       o.proveedores,
       o.user_id,
       (SELECT count(*) FROM carnavalapp."OrderDetails" d WHERE d.order_id = o.id) AS lineas
  FROM carnavalapp."Orders" o
 WHERE (o.created_at + o.created_time) >= timestamp '2026-12-02 14:45:00'
   AND NOT EXISTS (
         SELECT 1 FROM public.app_dat_operaciones x
          WHERE x.id_carnaval_order = o.id
            AND x.id_tipo_operacion = 2)
 ORDER BY o.id;

-- ----------------------------------------------------------------------------
-- 3) Mapeo proveedor Carnaval -> tienda Inventtia (debe existir para 38 y 42)
-- ----------------------------------------------------------------------------
SELECT t.id AS tienda, t.denominacion, t.id_tienda_carnaval
  FROM public.app_dat_tienda t
 WHERE t.id_tienda_carnaval IS NOT NULL
 ORDER BY t.id_tienda_carnaval;

-- ----------------------------------------------------------------------------
-- 4) Policies que gobiernan el trigger
-- ----------------------------------------------------------------------------
SELECT tablename, policyname, cmd::text AS cmd, roles::text AS roles,
       qual AS using_expr, with_check
  FROM pg_policies
 WHERE schemaname = 'public'
   AND tablename IN ('app_dat_tienda', 'app_dat_operaciones',
                     'app_dat_operacion_venta', 'app_dat_pago_venta',
                     'app_dat_estado_operacion', 'app_dat_clientes',
                     'app_dat_extraccion_productos',
                     'app_dat_inventario_productos',
                     'app_dat_configuracion_tienda', 'app_dat_tpv',
                     'app_dat_almacen')
 ORDER BY tablename, cmd;

-- ----------------------------------------------------------------------------
-- 5) Efecto colateral conocido: el trigger crea un cliente por LÍNEA
--    (la reparación reutiliza cliente y no lo multiplica).
-- ----------------------------------------------------------------------------
SELECT c.nombre_completo,
       c.telefono,
       count(*) AS clientes_duplicados,
       min(c.fecha_registro) AS primero,
       max(c.fecha_registro) AS ultimo
  FROM public.app_dat_clientes c
 WHERE c.fecha_registro >= timestamp '2026-12-01'
 GROUP BY c.nombre_completo, c.telefono
HAVING count(*) > 1
 ORDER BY count(*) DESC
 LIMIT 20;