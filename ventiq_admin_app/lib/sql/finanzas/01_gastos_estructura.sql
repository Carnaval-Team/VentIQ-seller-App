-- Finanzas · Gastos (1/3): catálogo, estructura, permisos y triggers.
-- Plan: docs/planes/finanzas/PLAN.md (fases 0 y 1). Reversión: 99_rollback.sql
-- Idempotente. Resuelve el catálogo por nombre: los id difieren entre main y newa.

BEGIN;

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns
                 WHERE table_schema = 'public' AND table_name = 'app_cont_gastos' AND column_name = 'monto_cup')
     AND EXISTS (SELECT 1 FROM public.app_cont_gastos) THEN
    RAISE EXCEPTION 'app_cont_gastos ya tiene filas: decidir su moneda y clasificación antes de migrar';
  END IF;
END $$;

-- 1. Quién lee y quién escribe ------------------------------------------------

CREATE OR REPLACE FUNCTION public.fn_gasto_puede_leer(p_id_tienda bigint)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public AS $$
  SELECT public.fn_user_can_access_tienda(p_id_tienda)
      OR EXISTS (SELECT 1 FROM public.app_dat_superadmin WHERE uuid = auth.uid() AND activo);
$$;

CREATE OR REPLACE FUNCTION public.fn_gasto_puede_escribir(p_id_tienda bigint)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, public AS $$
  SELECT EXISTS (SELECT 1 FROM public.app_dat_dueno WHERE uuid = auth.uid() AND id_tienda = p_id_tienda)
      OR EXISTS (SELECT 1 FROM public.app_dat_gerente WHERE uuid = auth.uid() AND id_tienda = p_id_tienda)
      OR EXISTS (SELECT 1 FROM public.app_dat_superadmin WHERE uuid = auth.uid() AND activo);
$$;

REVOKE ALL ON FUNCTION public.fn_gasto_puede_leer(bigint), public.fn_gasto_puede_escribir(bigint) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.fn_gasto_puede_leer(bigint), public.fn_gasto_puede_escribir(bigint) TO authenticated, service_role;

-- 2. Catálogo -----------------------------------------------------------------

ALTER TABLE public.app_nom_categoria_gasto
  ADD COLUMN IF NOT EXISTS id_tienda bigint REFERENCES public.app_dat_tienda(id);

ALTER TABLE public.app_nom_subcategoria_gasto
  ADD COLUMN IF NOT EXISTS id_tienda bigint REFERENCES public.app_dat_tienda(id),
  ADD COLUMN IF NOT EXISTS naturaleza text NOT NULL DEFAULT 'otros'
    CHECK (naturaleza IN ('depreciacion', 'materiales', 'personal', 'transporte', 'publicidad', 'otros')),
  ADD COLUMN IF NOT EXISTS funcion text NOT NULL DEFAULT 'administracion'
    CHECK (funcion IN ('costo_ventas', 'venta', 'administracion', 'otros')),
  ADD COLUMN IF NOT EXISTS relacion_operacion text NOT NULL DEFAULT 'operativo'
    CHECK (relacion_operacion IN ('operativo', 'no_operativo')),
  ADD COLUMN IF NOT EXISTS comportamiento text NOT NULL DEFAULT 'fijo'
    CHECK (comportamiento IN ('fijo', 'variable')),
  ADD COLUMN IF NOT EXISTS sale_dinero boolean NOT NULL DEFAULT true,
  ADD COLUMN IF NOT EXISTS aviso text;

CREATE TEMP TABLE _seed_gasto ON COMMIT DROP AS
SELECT * FROM (VALUES
  ('Gastos Administrativos', 'Alquileres', 'Alquiler de oficinas y locales', 'otros', 'administracion', 'operativo', 'fijo', true, NULL),
  ('Gastos Administrativos', 'Servicios Públicos', 'Electricidad, agua, gas y comunicaciones', 'otros', 'administracion', 'operativo', 'variable', true, NULL),
  ('Gastos Administrativos', 'Consultorías', 'Honorarios de consultores externos', 'otros', 'administracion', 'operativo', 'fijo', true, NULL),
  ('Gastos Administrativos', 'Seguros', 'Pólizas de seguro generales', 'otros', 'administracion', 'operativo', 'fijo', true, NULL),
  ('Gastos Administrativos', 'Suministros de Oficina', 'Papelería y consumibles de oficina', 'materiales', 'administracion', 'operativo', 'fijo', true, NULL),
  ('Gastos de Ventas', 'Comisiones', 'Comisiones a vendedores', 'personal', 'venta', 'operativo', 'variable', true, NULL),
  ('Gastos de Ventas', 'Viajes y Viáticos', 'Gastos de viaje del personal comercial', 'transporte', 'venta', 'operativo', 'variable', true, NULL),
  ('Gastos de Ventas', 'Entretenimiento', 'Gastos de entretenimiento con clientes', 'otros', 'venta', 'operativo', 'variable', true, NULL),
  ('Gastos de Marketing', 'Publicidad', 'Campañas publicitarias', 'publicidad', 'venta', 'operativo', 'fijo', true, NULL),
  ('Gastos de Marketing', 'Redes Sociales', 'Publicidad en redes sociales', 'publicidad', 'venta', 'operativo', 'fijo', true, NULL),
  ('Gastos de Marketing', 'Eventos', 'Organización de eventos promocionales', 'publicidad', 'venta', 'operativo', 'fijo', true, NULL),
  ('Gastos Operativos', 'Materiales', 'Materiales para operaciones', 'materiales', 'costo_ventas', 'operativo', 'variable', true, 'Solo materiales que no entraron por inventario: los demás ya están en el costo del producto.'),
  ('Gastos Operativos', 'Embalaje', 'Materiales de embalaje y empaque', 'materiales', 'venta', 'operativo', 'variable', true, 'Solo embalaje que no entró por inventario: el resto ya está en el costo del producto.'),
  ('Gastos Operativos', 'Herramientas', 'Herramientas menores', 'materiales', 'administracion', 'operativo', 'fijo', true, NULL),
  ('Gastos Logísticos', 'Fletes', 'Transporte de mercancías', 'transporte', 'venta', 'operativo', 'variable', true, 'Solo fletes que no se incluyeron en una compra: esos ya están en el costo del producto.'),
  ('Gastos Logísticos', 'Almacenamiento', 'Costos de almacenaje externo', 'otros', 'venta', 'operativo', 'fijo', true, NULL),
  ('Gastos Logísticos', 'Gastos Aduaneros', 'Impuestos y trámites de importación', 'otros', 'costo_ventas', 'operativo', 'variable', true, 'Solo aduanas que no se incluyeron en una compra: esas ya están en el costo del producto.'),
  ('Gastos de Personal', 'Salarios', 'Sueldos base del personal', 'personal', 'administracion', 'operativo', 'fijo', true, NULL),
  ('Gastos de Personal', 'Salarios de Ventas', 'Sueldos del personal de ventas', 'personal', 'venta', 'operativo', 'fijo', true, NULL),
  ('Gastos de Personal', 'Mano de Obra Directa', 'Personal que produce los bienes o servicios vendidos', 'personal', 'costo_ventas', 'operativo', 'variable', true, NULL),
  ('Gastos de Personal', 'Bonificaciones', 'Bonos e incentivos', 'personal', 'administracion', 'operativo', 'variable', true, NULL),
  ('Gastos de Personal', 'Capacitación', 'Cursos y entrenamientos', 'personal', 'administracion', 'operativo', 'fijo', true, NULL),
  ('Gastos de Personal', 'Seguro Social', 'Aportes patronales', 'personal', 'administracion', 'operativo', 'fijo', true, NULL),
  ('Gastos Tecnológicos', 'Software', 'Licencias de software', 'otros', 'administracion', 'operativo', 'fijo', true, NULL),
  ('Gastos Tecnológicos', 'Hardware', 'Equipos tecnológicos', 'otros', 'administracion', 'operativo', 'fijo', true, 'Si el equipo se va a depreciar, no lo registre también como gasto.'),
  ('Gastos Tecnológicos', 'Soporte Técnico', 'Servicios externos de TI', 'otros', 'administracion', 'operativo', 'fijo', true, NULL),
  ('Gastos de Mantenimiento', 'Mantenimiento de Equipos', 'Mantenimiento de equipos productivos', 'otros', 'administracion', 'operativo', 'fijo', true, NULL),
  ('Gastos de Mantenimiento', 'Mantenimiento de Instalaciones', 'Mantenimiento de edificios y espacios', 'otros', 'administracion', 'operativo', 'fijo', true, NULL),
  ('Impuestos y Tasas', 'Impuestos Municipales', 'Impuestos y tasas municipales', 'otros', 'administracion', 'operativo', 'fijo', true, NULL),
  ('Impuestos y Tasas', 'Otros Impuestos', 'Otros impuestos no recuperables', 'otros', 'administracion', 'operativo', 'fijo', true, NULL),
  ('Gastos Financieros', 'Intereses', 'Intereses de préstamos', 'otros', 'otros', 'no_operativo', 'fijo', true, NULL),
  ('Gastos Financieros', 'Comisiones Bancarias', 'Comisiones por servicios financieros', 'otros', 'otros', 'no_operativo', 'fijo', true, NULL),
  ('Depreciación y Amortización', 'Depreciación de Equipos', 'Desgaste de equipos y activos fijos', 'depreciacion', 'administracion', 'operativo', 'fijo', false, 'No descuenta dinero. No la use si el equipo ya se registró como gasto.'),
  ('Depreciación y Amortización', 'Amortización de Intangibles', 'Desgaste de licencias, marcas y otros intangibles', 'depreciacion', 'administracion', 'operativo', 'fijo', false, 'No descuenta dinero.'),
  ('Gastos No Operativos', 'Multas y Sanciones', 'Multas y sanciones', 'otros', 'otros', 'no_operativo', 'variable', true, NULL),
  ('Gastos No Operativos', 'Litigios', 'Gastos por litigios', 'otros', 'otros', 'no_operativo', 'variable', true, NULL),
  ('Gastos No Operativos', 'Pérdidas Cambiarias', 'Pérdidas por variación de la tasa de cambio', 'otros', 'otros', 'no_operativo', 'variable', false, 'No descuenta dinero.'),
  ('Gastos No Operativos', 'Deterioro de Activos', 'Pérdida de valor de activos', 'otros', 'otros', 'no_operativo', 'variable', false, 'No descuenta dinero.')
) AS v(categoria, denominacion, descripcion, naturaleza, funcion, relacion_operacion, comportamiento, sale_dinero, aviso);

INSERT INTO public.app_nom_categoria_gasto (denominacion)
SELECT DISTINCT s.categoria FROM _seed_gasto s
WHERE NOT EXISTS (SELECT 1 FROM public.app_nom_categoria_gasto c WHERE c.denominacion = s.categoria AND c.id_tienda IS NULL);

INSERT INTO public.app_nom_subcategoria_gasto (id_categoria_gasto, denominacion, descripcion)
SELECT (SELECT min(c.id) FROM public.app_nom_categoria_gasto c WHERE c.denominacion = s.categoria AND c.id_tienda IS NULL),
       s.denominacion, s.descripcion
FROM _seed_gasto s
WHERE NOT EXISTS (SELECT 1 FROM public.app_nom_subcategoria_gasto x WHERE x.denominacion = s.denominacion AND x.id_tienda IS NULL);

UPDATE public.app_nom_subcategoria_gasto x
SET naturaleza = s.naturaleza, funcion = s.funcion, relacion_operacion = s.relacion_operacion,
    comportamiento = s.comportamiento, sale_dinero = s.sale_dinero, aviso = s.aviso
FROM _seed_gasto s
WHERE x.denominacion = s.denominacion AND x.id_tienda IS NULL;

-- El pago desde Fondo de Caja necesita un estado inicial. Main ya los tiene; newa no.
INSERT INTO public.dep_nom_estado_deposito (denominacion, descripcion, color, orden, activo)
SELECT v.* FROM (VALUES
  ('Registrado', 'Depósito registrado pendiente de confirmación', '#FF9800', 1, true),
  ('Confirmado', 'Depósito confirmado por el banco', '#2196F3', 2, true),
  ('En Proceso', 'Depósito en proceso de acreditación', '#9C27B0', 3, true),
  ('Finalizado', 'Depósito acreditado / finalizado', '#4CAF50', 4, true)
) AS v(denominacion, descripcion, color, orden, activo)
WHERE NOT EXISTS (SELECT 1 FROM public.dep_nom_estado_deposito);

-- 3. Gastos -------------------------------------------------------------------

ALTER TABLE public.app_cont_gastos
  ADD COLUMN IF NOT EXISTS descripcion text NOT NULL,
  ADD COLUMN IF NOT EXISTS moneda text NOT NULL,
  ADD COLUMN IF NOT EXISTS tasa_cup numeric(18, 6) NOT NULL CHECK (tasa_cup > 0),
  ADD COLUMN IF NOT EXISTS monto_cup numeric(14, 2) NOT NULL CHECK (monto_cup >= 0),
  ADD COLUMN IF NOT EXISTS id_medio_pago smallint REFERENCES public.app_nom_medio_pago(id),
  ADD COLUMN IF NOT EXISTS beneficiario text,
  ADD COLUMN IF NOT EXISTS comprobante text,
  ADD COLUMN IF NOT EXISTS naturaleza text NOT NULL
    CHECK (naturaleza IN ('depreciacion', 'materiales', 'personal', 'transporte', 'publicidad', 'otros')),
  ADD COLUMN IF NOT EXISTS funcion text NOT NULL
    CHECK (funcion IN ('costo_ventas', 'venta', 'administracion', 'otros')),
  ADD COLUMN IF NOT EXISTS relacion_operacion text NOT NULL
    CHECK (relacion_operacion IN ('operativo', 'no_operativo')),
  ADD COLUMN IF NOT EXISTS comportamiento text NOT NULL
    CHECK (comportamiento IN ('fijo', 'variable')),
  ADD COLUMN IF NOT EXISTS estado text NOT NULL DEFAULT 'confirmado'
    CHECK (estado IN ('confirmado', 'pendiente_aprobacion', 'anulado')),
  ADD COLUMN IF NOT EXISTS origen_dinero text NOT NULL
    CHECK (origen_dinero IN ('egreso_tpv', 'fondo_caja', 'fondo_inversion', 'sin_salida')),
  ADD COLUMN IF NOT EXISTS id_egreso bigint REFERENCES public.app_dat_entregas_parciales_caja(id),
  ADD COLUMN IF NOT EXISTS id_banco bigint REFERENCES public.dep_dat_banco(id),
  ADD COLUMN IF NOT EXISTS id_deposito bigint REFERENCES public.dep_dat_deposito(id),
  ADD COLUMN IF NOT EXISTS id_cuenta_fdi bigint REFERENCES public.fdi_dat_cuenta(id),
  ADD COLUMN IF NOT EXISTS id_movimiento_fdi bigint REFERENCES public.fdi_dat_movimiento(id),
  ADD COLUMN IF NOT EXISTS id_movimiento_devolucion bigint REFERENCES public.fdi_dat_movimiento(id),
  ADD COLUMN IF NOT EXISTS client_uuid uuid,
  ADD COLUMN IF NOT EXISTS anulado_por uuid,
  ADD COLUMN IF NOT EXISTS anulado_at timestamptz,
  ADD COLUMN IF NOT EXISTS motivo_anulacion text,
  ADD COLUMN IF NOT EXISTS updated_at timestamptz NOT NULL DEFAULT now();

ALTER TABLE public.app_cont_gastos
  DROP CONSTRAINT IF EXISTS app_cont_gastos_monto_positivo,
  DROP CONSTRAINT IF EXISTS app_cont_gastos_origen_coherente,
  DROP CONSTRAINT IF EXISTS app_cont_gastos_anulacion_coherente;
ALTER TABLE public.app_cont_gastos
  ADD CONSTRAINT app_cont_gastos_monto_positivo CHECK (monto > 0),
  ADD CONSTRAINT app_cont_gastos_origen_coherente CHECK (
    (id_egreso IS NOT NULL) = (origen_dinero = 'egreso_tpv')
    AND (id_banco IS NOT NULL) = (origen_dinero = 'fondo_caja')
    AND (id_cuenta_fdi IS NOT NULL) = (origen_dinero = 'fondo_inversion')),
  ADD CONSTRAINT app_cont_gastos_anulacion_coherente CHECK (
    (estado = 'anulado') = (anulado_at IS NOT NULL AND motivo_anulacion IS NOT NULL));

CREATE UNIQUE INDEX IF NOT EXISTS uq_gasto_egreso_activo
  ON public.app_cont_gastos (id_egreso) WHERE id_egreso IS NOT NULL AND estado <> 'anulado';
CREATE UNIQUE INDEX IF NOT EXISTS uq_gasto_client_uuid
  ON public.app_cont_gastos (id_tienda, client_uuid) WHERE client_uuid IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS uq_gasto_deposito
  ON public.app_cont_gastos (id_deposito) WHERE id_deposito IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS uq_gasto_movimiento_fdi
  ON public.app_cont_gastos (id_movimiento_fdi) WHERE id_movimiento_fdi IS NOT NULL;

ALTER TABLE public.app_cont_historial_gastos ADD COLUMN IF NOT EXISTS detalle jsonb;
CREATE INDEX IF NOT EXISTS idx_historial_gastos_original
  ON public.app_cont_historial_gastos (id_gasto_original, id);

-- 4. Clasificación de los egresos del TPV -------------------------------------

ALTER TABLE public.app_cont_egresos_procesados
  ADD COLUMN IF NOT EXISTS id_tienda bigint REFERENCES public.app_dat_tienda(id),
  ADD COLUMN IF NOT EXISTS clasificacion text
    CHECK (clasificacion IN ('gasto', 'traslado', 'divisa', 'mercancia', 'ajuste_cobro', 'otro')),
  ADD COLUMN IF NOT EXISTS nota text;

UPDATE public.app_cont_egresos_procesados ep
SET id_tienda = t.id_tienda,
    -- «aceptado» sin gasto vuelve a la bandeja: clasificacion NULL = pendiente.
    clasificacion = COALESCE(ep.clasificacion, CASE WHEN ep.estado = 'rechazado' THEN 'otro' END),
    nota = COALESCE(ep.nota, ep.motivo_rechazo)
FROM public.app_dat_entregas_parciales_caja e
JOIN public.app_dat_caja_turno ct ON ct.id = e.id_turno
JOIN public.app_dat_tpv t ON t.id = ct.id_tpv
WHERE e.id = ep.id_egreso AND ep.id_tienda IS NULL;

ALTER TABLE public.app_cont_historial_actividades
  DROP CONSTRAINT IF EXISTS app_cont_historial_actividades_tipo_check;
ALTER TABLE public.app_cont_historial_actividades
  ADD CONSTRAINT app_cont_historial_actividades_tipo_check CHECK (tipo_actividad IN (
    'gasto_registrado', 'gasto_eliminado', 'gasto_actualizado', 'gasto_anulado',
    'egreso_clasificado', 'operacion_procesada', 'operacion_omitida', 'operacion_eliminada',
    'asignacion_creada', 'asignacion_actualizada', 'asignacion_eliminada',
    'categoria_creada', 'categoria_actualizada', 'categoria_eliminada',
    'centro_costo_creado', 'centro_costo_actualizado', 'centro_costo_eliminado',
    'tipo_costo_creado', 'tipo_costo_actualizado', 'tipo_costo_eliminado',
    'sistema_inicializado', 'configuracion_actualizada'));

-- 5. Triggers -----------------------------------------------------------------

-- G1: sin regla de asignación insertaba id_asignacion NULL en app_cont_log_costos
-- y revertía el gasto. Ahora solo registra las asignaciones que existen.
CREATE OR REPLACE FUNCTION public.fn_registrar_asignaciones_gasto()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, public AS $$
DECLARE
  v_asignacion record;
  v_monto numeric;
BEGIN
  FOR v_asignacion IN
    SELECT ac.id, ac.porcentaje_asignacion
    FROM public.app_cont_asignacion_costos ac
    WHERE ac.id_tipo_costo = NEW.id_tipo_costo
      AND (ac.id_tienda = NEW.id_tienda OR ac.id_centro_costo = NEW.id_centro_costo)
  LOOP
    v_monto := NEW.monto * v_asignacion.porcentaje_asignacion / 100.0;
    INSERT INTO public.app_cont_gasto_asignacion (id_gasto, id_asignacion, monto_asignado)
    VALUES (NEW.id, v_asignacion.id, v_monto);
    INSERT INTO public.app_cont_log_costos (id_asignacion, accion, cambios, realizado_por, fecha_operacion)
    VALUES (v_asignacion.id, 'ASIGNACION_AUTOMATICA',
            format('Gasto ID %s: se asignaron %s %s.', NEW.id, v_monto, NEW.moneda), NEW.uuid, now());
  END LOOP;
  RETURN NEW;
END $$;

-- D1: una recepción no es un gasto. Estaba inactivo por buscar el tipo «compra».
DROP TRIGGER IF EXISTS trg_registrar_gasto_post_recepcion ON public.app_dat_estado_operacion;

-- 6. RLS y permisos -----------------------------------------------------------
-- Los gastos solo se escriben con las funciones de 02_gastos_funciones.sql y
-- nadie puede borrarlos desde un cliente.

DO $$
DECLARE r record;
BEGIN
  FOR r IN SELECT tablename, policyname FROM pg_policies
           WHERE schemaname = 'public' AND tablename IN (
             'app_cont_gastos', 'app_cont_gasto_asignacion', 'app_cont_historial_gastos',
             'app_cont_egresos_procesados', 'app_cont_historial_actividades',
             'app_cont_centro_costo', 'app_nom_categoria_gasto', 'app_nom_subcategoria_gasto')
  LOOP
    EXECUTE format('DROP POLICY %I ON public.%I', r.policyname, r.tablename);
  END LOOP;
END $$;

ALTER TABLE public.app_cont_gastos ENABLE ROW LEVEL SECURITY;
CREATE POLICY gastos_select ON public.app_cont_gastos
  FOR SELECT TO authenticated USING (public.fn_gasto_puede_leer(id_tienda));

ALTER TABLE public.app_cont_gasto_asignacion ENABLE ROW LEVEL SECURITY;
CREATE POLICY gasto_asignacion_select ON public.app_cont_gasto_asignacion
  FOR SELECT TO authenticated
  USING (EXISTS (SELECT 1 FROM public.app_cont_gastos g WHERE g.id = id_gasto));

ALTER TABLE public.app_cont_historial_gastos ENABLE ROW LEVEL SECURITY;
CREATE POLICY historial_gastos_select ON public.app_cont_historial_gastos
  FOR SELECT TO authenticated USING (public.fn_gasto_puede_leer(id_tienda));

ALTER TABLE public.app_cont_egresos_procesados ENABLE ROW LEVEL SECURITY;
CREATE POLICY egresos_procesados_select ON public.app_cont_egresos_procesados
  FOR SELECT TO authenticated USING (public.fn_gasto_puede_leer(id_tienda));

ALTER TABLE public.app_cont_historial_actividades ENABLE ROW LEVEL SECURITY;
CREATE POLICY historial_actividades_select ON public.app_cont_historial_actividades
  FOR SELECT TO authenticated USING (public.fn_gasto_puede_leer(id_tienda));
CREATE POLICY historial_actividades_insert ON public.app_cont_historial_actividades
  FOR INSERT TO authenticated
  WITH CHECK (usuario_id = auth.uid() AND public.fn_gasto_puede_escribir(id_tienda));

ALTER TABLE public.app_cont_centro_costo ENABLE ROW LEVEL SECURITY;
CREATE POLICY centro_costo_select ON public.app_cont_centro_costo
  FOR SELECT TO authenticated USING (public.fn_gasto_puede_leer(id_tienda));
CREATE POLICY centro_costo_escritura ON public.app_cont_centro_costo
  FOR ALL TO authenticated
  USING (public.fn_gasto_puede_escribir(id_tienda))
  WITH CHECK (public.fn_gasto_puede_escribir(id_tienda));

-- Catálogo común (id_tienda NULL): lo leen todos, lo cambia un superadmin, porque
-- con NULL fn_gasto_puede_escribir solo es verdadera para él.
ALTER TABLE public.app_nom_categoria_gasto ENABLE ROW LEVEL SECURITY;
CREATE POLICY categoria_gasto_select ON public.app_nom_categoria_gasto
  FOR SELECT TO authenticated USING (id_tienda IS NULL OR public.fn_gasto_puede_leer(id_tienda));
CREATE POLICY categoria_gasto_escritura ON public.app_nom_categoria_gasto
  FOR ALL TO authenticated
  USING (public.fn_gasto_puede_escribir(id_tienda))
  WITH CHECK (public.fn_gasto_puede_escribir(id_tienda));

ALTER TABLE public.app_nom_subcategoria_gasto ENABLE ROW LEVEL SECURITY;
CREATE POLICY subcategoria_gasto_select ON public.app_nom_subcategoria_gasto
  FOR SELECT TO authenticated USING (id_tienda IS NULL OR public.fn_gasto_puede_leer(id_tienda));
CREATE POLICY subcategoria_gasto_escritura ON public.app_nom_subcategoria_gasto
  FOR ALL TO authenticated
  USING (public.fn_gasto_puede_escribir(id_tienda))
  WITH CHECK (public.fn_gasto_puede_escribir(id_tienda));

REVOKE ALL ON public.app_cont_gastos, public.app_cont_gasto_asignacion, public.app_cont_historial_gastos,
  public.app_cont_egresos_procesados, public.app_cont_historial_actividades, public.app_cont_centro_costo,
  public.app_nom_categoria_gasto, public.app_nom_subcategoria_gasto FROM anon;
REVOKE INSERT, UPDATE, DELETE, TRUNCATE ON public.app_cont_gastos, public.app_cont_gasto_asignacion,
  public.app_cont_historial_gastos, public.app_cont_egresos_procesados FROM authenticated;
REVOKE UPDATE, DELETE, TRUNCATE ON public.app_cont_historial_actividades FROM authenticated;

-- Funciones antiguas: usan columnas que no existían y una de ellas borra gastos.
DO $$
DECLARE r record;
BEGIN
  FOR r IN SELECT oid::regprocedure AS fn FROM pg_proc
           WHERE pronamespace = 'public'::regnamespace
             AND proname IN ('fn_registrar_gasto', 'fn_modificar_gasto', 'fn_eliminar_gasto')
  LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, authenticated', r.fn);
  END LOOP;
END $$;

COMMIT;
