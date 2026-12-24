-- =============================================================================
-- Tienda demo completa, lista para vender, en UNA llamada.
--
-- Uso (SQL Editor con rol postgres/service_role, o bot con service_role):
--
--   SELECT public.fn_crear_tienda_demo();   -- todo inventado
--   SELECT public.fn_crear_tienda_demo(
--       p_denominacion_tienda => 'Mi Demo',
--       p_email_dueno     => 'demo.dueno@inventtia.com',
--       p_password_dueno  => 'Demo1234!',
--       p_email_vendedor  => 'demo.vendedor@inventtia.com',
--       p_password_vendedor => 'Demo1234!'
--   );
--
-- Que crea (en una sola transaccion):
--   * Usuarios Auth (dueño y vendedor) en auth.users + auth.identities, ya
--     confirmados: entran con email/contraseña en Admin y Caja.
--   * Tienda con nombre/direccion/ubicacion reales, tipo_negocio,
--     estado_onboarding='activa' (sin checklist) y es_prueba=true.
--   * Suscripcion de prueba activa (misma via que el alta: plan 'Gratis').
--   * Almacen + zona, TPV apuntando a ese almacen.
--   * Trabajadores con uuid real: el Dueño (app_dat_dueno + app_dat_gerente,
--     como manda el alta normal) y el Vendedor (app_dat_vendedor con id_tpv,
--     id_trabajador y numero_confirmacion).
--   * app_dat_configuracion_tienda, cuenta de Fondo de Caja en CUP
--     (dep_dat_banco) y tasa USD->CUP en tasa_cambio_extraoficial.
--   * Catalogo demo: categorias (visibles al vendedor) + subcategoria +
--     enlaces en app_dat_categoria_tienda / app_dat_productos_subcategorias,
--     productos con presentacion base 'Unidad', precio vigente en
--     app_dat_precio_venta (misma escritura que fn_guardar_precio_venta_base,
--     que exige auth.uid() y no se puede llamar desde el SQL Editor) y stock
--     en el ledger app_dat_inventario_productos con origen_cambio=1
--     (recepcion) y cantidad_final>0 en la zona del TPV.
--
-- Con eso quedan cubiertos los 4 esenciales de fn_m01_activar_tienda
-- (almacen, tpv, producto, vendedor con caja) y el resto del checklist:
-- nombre/direccion/ubicacion, zona, personal, existencias y tasa de cambio.
-- El vendedor puede entrar a ventiq_app, abrir turno y vender online.
--
-- Notas de diseno:
--   * SECURITY DEFINER a proposito: desde el SQL Editor auth.uid() es NULL y
--     las escrituras en auth.* y app_dat_* tienen que proceder igual. El
--     permiso replica el patron de fn_m01_activar_tienda: si auth.uid() NO es
--     NULL se exige superadmin activo; con NULL (SQL Editor / service_role)
--     la comprobacion no aplica y los GRANTs excluyen a anon/PUBLIC.
--   * No se usan las RPC de alta existentes: fn_m01_crear_estructura_tienda
--     exige auth.uid() del creador, fn_guardar_precio_venta_base exige rol
--     con auth.uid(), y la parte 'dueno' de fn_insertar_trabajador_completo
--     exige fn_user_is_dueno. Todas fallan con auth.uid() = NULL. Se
--     replican sus escrituras, no sus gates.
--   * Todo parametro es opcional: lo que no se pase se inventa con un
--     sufijo aleatorio (emails, nombres, denominaciones, direccion), asi
--     cada corrida genera una tienda y usuarios distintos. Si el email
--     pasado ya existe en auth.users, solo se vincula su uuid cuando la
--     contrasena pasada coincide con la activa (crypt contra
--     encrypted_password); si no coincide, la funcion falla con 23505 en
--     vez de tomar una cuenta ajena.
--   * El catalogo por defecto es pequeño y en CUP+USD; p_productos permite
--     sustituirlo por JSON propio:
--     [{"categoria":"Bebidas","denominacion":"...","sku":"...",
--       "precio_cup":1200,"precio_usd":3.5,"stock":50}, ...]
--   * SQL sin acentos por convencion del repo.
-- =============================================================================

BEGIN;

CREATE EXTENSION IF NOT EXISTS pgcrypto;

CREATE OR REPLACE FUNCTION public.fn_crear_tienda_demo(
    p_denominacion_tienda text DEFAULT NULL,     -- NULL => se inventa
    p_direccion_tienda text DEFAULT NULL,
    p_ubicacion_tienda text DEFAULT NULL,
    p_tipo_negocio text DEFAULT 'retail',
    p_email_dueno text DEFAULT NULL,
    p_password_dueno text DEFAULT NULL,
    p_nombres_dueno text DEFAULT NULL,
    p_apellidos_dueno text DEFAULT NULL,
    p_email_vendedor text DEFAULT NULL,
    p_password_vendedor text DEFAULT NULL,
    p_nombres_vendedor text DEFAULT NULL,
    p_apellidos_vendedor text DEFAULT NULL,
    p_numero_confirmacion text DEFAULT NULL,
    p_denominacion_almacen text DEFAULT NULL,
    p_denominacion_zona text DEFAULT NULL,
    p_denominacion_tpv text DEFAULT NULL,
    p_tasa_cambio numeric DEFAULT NULL,          -- NULL => usar_precio_toque
    p_stock_inicial numeric DEFAULT 50,
    p_productos jsonb DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = pg_catalog, public, auth, extensions
AS $function$
DECLARE
    v_sufijo text;
    v_denominacion_tienda text;
    v_direccion_tienda text;
    v_ubicacion_tienda text;
    v_email_dueno text;
    v_password_dueno text;
    v_nombres_dueno text;
    v_apellidos_dueno text;
    v_email_vendedor text;
    v_password_vendedor text;
    v_nombres_vendedor text;
    v_apellidos_vendedor text;
    v_numero_confirmacion text;
    v_tienda_id bigint;
    v_almacen_id bigint;
    v_zona_id bigint;
    v_tpv_id bigint;
    v_dueno_uuid uuid;
    v_vendedor_uuid uuid;
    v_trab_dueno bigint;
    v_trab_vendedor bigint;
    v_rol_dueno bigint;
    v_rol_vendedor bigint;
    v_productos jsonb;
    v_item jsonb;
    v_categoria_id bigint;
    v_subcat_id bigint;
    v_producto_id bigint;
    v_presentacion_id bigint;
    v_categorias jsonb := '{}'::jsonb;
    v_n_productos integer := 0;
    v_suscripcion_ok boolean;
BEGIN
    -- -------------------------------------------------------------------
    -- 0. Permiso: llamada con sesion => superadmin activo. SQL Editor /
    --    service_role (auth.uid() NULL) pasa sin comprobacion, igual que
    --    fn_m01_activar_tienda; los GRANTs ya excluyen a anon/PUBLIC.
    -- -------------------------------------------------------------------
    IF auth.uid() IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM public.app_dat_superadmin sa
        WHERE sa.uuid = auth.uid() AND sa.activo = true
    ) THEN
        RAISE EXCEPTION 'Solo un superadmin puede crear tiendas demo'
            USING ERRCODE = '42501';
    END IF;

    -- -------------------------------------------------------------------
    -- 1. Valores efectivos: lo que no se pase se inventa con un sufijo
    --    aleatorio, asi cada corrida crea usuarios y tienda distintos.
    -- -------------------------------------------------------------------
    v_sufijo := lower(substr(md5(random()::text || clock_timestamp()::text), 1, 6));

    v_denominacion_tienda := COALESCE(p_denominacion_tienda,
        'Tienda Demo ' || v_sufijo);
    v_direccion_tienda := COALESCE(p_direccion_tienda,
        'Calle Demo ' || v_sufijo || ' No ' || floor(random() * 900 + 100)::int);
    v_ubicacion_tienda := COALESCE(p_ubicacion_tienda,
        'Reparto Demo ' || v_sufijo);

    v_email_dueno := COALESCE(p_email_dueno,
        'demo.dueno.' || v_sufijo || '@inventtia.com');
    v_password_dueno := COALESCE(p_password_dueno, 'Demo' || v_sufijo || '!');
    v_nombres_dueno := COALESCE(p_nombres_dueno, 'Demo');
    v_apellidos_dueno := COALESCE(p_apellidos_dueno, 'Dueno ' || v_sufijo);

    v_email_vendedor := COALESCE(p_email_vendedor,
        'demo.vendedor.' || v_sufijo || '@inventtia.com');
    v_password_vendedor := COALESCE(p_password_vendedor, 'Demo' || v_sufijo || '!');
    v_nombres_vendedor := COALESCE(p_nombres_vendedor, 'Demo');
    v_apellidos_vendedor := COALESCE(p_apellidos_vendedor, 'Vendedor ' || v_sufijo);

    v_numero_confirmacion := COALESCE(p_numero_confirmacion,
        lpad(floor(random() * 9000 + 1000)::int::text, 4, '0'));

    -- -------------------------------------------------------------------
    -- 2. Usuarios Auth. Insert directo a auth.users/identities (patron de
    --    seed de Supabase): la contrasena va con crypt(). Si el email ya
    --    existe, solo se vincula cuando la contrasena pasada coincide con
    --    la activa (crypt(v_password, encrypted_password) = encrypted_);
    --    si no coincide, error: no se puede crear otro usuario con el
    --    mismo email ni tomar uno ajeno.
    -- -------------------------------------------------------------------
    SELECT u.id INTO v_dueno_uuid
    FROM auth.users u WHERE lower(u.email) = lower(v_email_dueno);

    IF v_dueno_uuid IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM auth.users u2
        WHERE u2.id = v_dueno_uuid
          AND u2.encrypted_password IS NOT NULL
          AND u2.encrypted_password <> ''
          AND u2.encrypted_password = crypt(v_password_dueno, u2.encrypted_password)
    ) THEN
        RAISE EXCEPTION 'El email % ya existe y la contrasena no coincide', v_email_dueno
            USING ERRCODE = '23505';
    END IF;

    IF v_dueno_uuid IS NULL THEN
        v_dueno_uuid := gen_random_uuid();
        INSERT INTO auth.users (
            instance_id, id, aud, role, email, encrypted_password,
            email_confirmed_at, confirmation_token, recovery_token,
            raw_app_meta_data, raw_user_meta_data,
            created_at, updated_at
        ) VALUES (
            '00000000-0000-0000-0000-000000000000',
            v_dueno_uuid, 'authenticated', 'authenticated',
            v_email_dueno,
            crypt(v_password_dueno, gen_salt('bf')),
            now(), '', '',
            jsonb_build_object('provider', 'email', 'providers', jsonb_build_array('email')),
            jsonb_build_object('full_name', v_nombres_dueno || ' ' || v_apellidos_dueno),
            now(), now()
        );
        INSERT INTO auth.identities (
            id, user_id, provider_id, identity_data, provider,
            last_sign_in_at, created_at, updated_at
        ) VALUES (
            gen_random_uuid(), v_dueno_uuid, v_dueno_uuid::text,
            jsonb_build_object('sub', v_dueno_uuid::text, 'email', v_email_dueno),
            'email', now(), now(), now()
        );
    END IF;

    SELECT u.id INTO v_vendedor_uuid
    FROM auth.users u WHERE lower(u.email) = lower(v_email_vendedor);

    IF v_vendedor_uuid IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM auth.users u2
        WHERE u2.id = v_vendedor_uuid
          AND u2.encrypted_password IS NOT NULL
          AND u2.encrypted_password <> ''
          AND u2.encrypted_password = crypt(v_password_vendedor, u2.encrypted_password)
    ) THEN
        RAISE EXCEPTION 'El email % ya existe y la contrasena no coincide', v_email_vendedor
            USING ERRCODE = '23505';
    END IF;

    IF v_vendedor_uuid IS NULL THEN
        v_vendedor_uuid := gen_random_uuid();
        INSERT INTO auth.users (
            instance_id, id, aud, role, email, encrypted_password,
            email_confirmed_at, confirmation_token, recovery_token,
            raw_app_meta_data, raw_user_meta_data,
            created_at, updated_at
        ) VALUES (
            '00000000-0000-0000-0000-000000000000',
            v_vendedor_uuid, 'authenticated', 'authenticated',
            v_email_vendedor,
            crypt(v_password_vendedor, gen_salt('bf')),
            now(), '', '',
            jsonb_build_object('provider', 'email', 'providers', jsonb_build_array('email')),
            jsonb_build_object('full_name', v_nombres_vendedor || ' ' || v_apellidos_vendedor),
            now(), now()
        );
        INSERT INTO auth.identities (
            id, user_id, provider_id, identity_data, provider,
            last_sign_in_at, created_at, updated_at
        ) VALUES (
            gen_random_uuid(), v_vendedor_uuid, v_vendedor_uuid::text,
            jsonb_build_object('sub', v_vendedor_uuid::text, 'email', v_email_vendedor),
            'email', now(), now(), now()
        );
    END IF;

    -- -------------------------------------------------------------------
    -- 3. Tienda activada y de prueba. El trigger trg_seed_tienda_monedas
    --    siembra app_dat_tienda_moneda (CUP/USD) solo.
    -- -------------------------------------------------------------------
    INSERT INTO public.app_dat_tienda (
        denominacion, direccion, ubicacion,
        tipo_negocio, estado_onboarding, activada_en, es_prueba
    ) VALUES (
        v_denominacion_tienda, v_direccion_tienda, v_ubicacion_tienda,
        p_tipo_negocio, 'activa', now(), true
    ) RETURNING id INTO v_tienda_id;

    -- Suscripcion de prueba: la misma funcion del alta. Es INVOKER y no
    -- consulta auth.uid(); desde DEFINER la ejecuta el owner.
    BEGIN
        v_suscripcion_ok := public.fn_asignar_suscripcion_gratuita(
            v_tienda_id, v_dueno_uuid
        );
    EXCEPTION WHEN OTHERS THEN
        v_suscripcion_ok := false;
        RAISE WARNING 'Suscripcion gratuita no creada para tienda %: %',
            v_tienda_id, SQLERRM;
    END;

    -- Configuracion de tienda con todos los defaults de la tabla.
    INSERT INTO public.app_dat_configuracion_tienda (id_tienda, maneja_inventario)
    VALUES (v_tienda_id, true);

    -- -------------------------------------------------------------------
    -- 4. Almacen + zona + TPV.
    -- -------------------------------------------------------------------
    INSERT INTO public.app_dat_almacen (id_tienda, denominacion, direccion, ubicacion)
    VALUES (v_tienda_id, COALESCE(p_denominacion_almacen, 'Almacen principal'),
            v_direccion_tienda, v_ubicacion_tienda)
    RETURNING id INTO v_almacen_id;

    INSERT INTO public.app_dat_layout_almacen (
        id_almacen, id_tipo_layout, denominacion, sku_codigo
    ) VALUES (
        v_almacen_id, 1, COALESCE(p_denominacion_zona, 'Zona A'), 'Z-A'   -- 1 = Pasillo Principal (app_nom_tipo_layout_almacen)
    ) RETURNING id INTO v_zona_id;

    INSERT INTO public.app_dat_tpv (id_tienda, id_almacen, denominacion)
    VALUES (v_tienda_id, v_almacen_id, COALESCE(p_denominacion_tpv, 'Caja 1'))
    RETURNING id INTO v_tpv_id;

    -- -------------------------------------------------------------------
    -- 5. Personal: roles por tienda en seg_roll (patron de
    --    fn_insertar_trabajador_completo), trabajadores con uuid real,
    --    filas de rol. El trg_sync_trabajador_user_mail rellena el correo.
    -- -------------------------------------------------------------------
    INSERT INTO public.seg_roll (denominacion, descripcion, id_tienda)
    SELECT 'dueno', 'Rol dueno creado automaticamente', v_tienda_id
    WHERE NOT EXISTS (
        SELECT 1 FROM public.seg_roll r
        WHERE r.id_tienda = v_tienda_id AND r.denominacion = 'dueno'
    );
    SELECT r.id INTO v_rol_dueno FROM public.seg_roll r
    WHERE r.id_tienda = v_tienda_id AND r.denominacion = 'dueno' LIMIT 1;

    INSERT INTO public.seg_roll (denominacion, descripcion, id_tienda)
    SELECT 'vendedor', 'Rol vendedor creado automaticamente', v_tienda_id
    WHERE NOT EXISTS (
        SELECT 1 FROM public.seg_roll r
        WHERE r.id_tienda = v_tienda_id AND r.denominacion = 'vendedor'
    );
    SELECT r.id INTO v_rol_vendedor FROM public.seg_roll r
    WHERE r.id_tienda = v_tienda_id AND r.denominacion = 'vendedor' LIMIT 1;

    INSERT INTO public.app_dat_trabajadores (
        id_tienda, id_roll, nombres, apellidos, uuid
    ) VALUES (
        v_tienda_id, v_rol_dueno, v_nombres_dueno, v_apellidos_dueno, v_dueno_uuid
    ) RETURNING id INTO v_trab_dueno;

    INSERT INTO public.app_dat_trabajadores (
        id_tienda, id_roll, nombres, apellidos, uuid
    ) VALUES (
        v_tienda_id, v_rol_vendedor, v_nombres_vendedor, v_apellidos_vendedor,
        v_vendedor_uuid
    ) RETURNING id INTO v_trab_vendedor;

    -- El Dueno queda en app_dat_dueno Y app_dat_gerente: las RPC historicas
    -- que comprueban gerente tienen que seguir autorizandolo (misma regla
    -- que fn_m01_crear_estructura_tienda).
    INSERT INTO public.app_dat_dueno (uuid, id_tienda, id_trabajador)
    VALUES (v_dueno_uuid, v_tienda_id, v_trab_dueno);
    INSERT INTO public.app_dat_gerente (uuid, id_tienda, id_trabajador)
    VALUES (v_dueno_uuid, v_tienda_id, v_trab_dueno);

    INSERT INTO public.app_dat_vendedor (
        uuid, id_tpv, id_trabajador, numero_confirmacion
    ) VALUES (
        v_vendedor_uuid, v_tpv_id, v_trab_vendedor, v_numero_confirmacion
    );

    -- -------------------------------------------------------------------
    -- 6. Cuenta de Fondo de Caja en CUP + tasa USD->CUP.
    -- -------------------------------------------------------------------
    INSERT INTO public.dep_dat_banco (
        idtienda, denominacion, id_moneda, activo, observacion,
        es_predeterminada_fondo_caja
    ) VALUES (
        v_tienda_id::int, 'Fondo de caja', 2, true, 'Cuenta CUP del demo', -- 2 = CUP en dep_nom_moneda
        true
    );

    INSERT INTO public.tasa_cambio_extraoficial (
        id_tienda, id_moneda_origen, id_moneda_destino,
        valor_cambio, usar_precio_toque, activo
    ) VALUES (
        v_tienda_id, 2, 1,                         -- USD -> CUP (app_nom_moneda)
        COALESCE(p_tasa_cambio, 0),
        (p_tasa_cambio IS NULL),
        true
    );

    -- -------------------------------------------------------------------
    -- 7. Catalogo demo: categorias visibles al vendedor, subcategoria
    --    'General' por categoria, enlaces tienda/subcategoria, producto +
    --    presentacion base + precio vigente + stock en la zona del TPV.
    --    get_categorias_by_tienda_tpv exige TODO eso para listar la
    --    categoria en ventiq_app.
    -- -------------------------------------------------------------------
    v_productos := COALESCE(p_productos, '[
      {"categoria":"Bebidas","denominacion":"Refresco Cola 355ml","sku":"DEMO-BEB-001","precio_cup":350,"precio_usd":1.0,"stock":60},
      {"categoria":"Bebidas","denominacion":"Cerveza Cristal","sku":"DEMO-BEB-002","precio_cup":900,"precio_usd":2.5,"stock":48},
      {"categoria":"Bebidas","denominacion":"Agua Natural 500ml","sku":"DEMO-BEB-003","precio_cup":150,"precio_usd":0.5,"stock":80},
      {"categoria":"Alimentos","denominacion":"Arroz 1kg","sku":"DEMO-ALI-001","precio_cup":950,"precio_usd":2.6,"stock":40},
      {"categoria":"Alimentos","denominacion":"Frijoles Negros 1kg","sku":"DEMO-ALI-002","precio_cup":1200,"precio_usd":3.3,"stock":35},
      {"categoria":"Alimentos","denominacion":"Aceite 1L","sku":"DEMO-ALI-003","precio_cup":1500,"precio_usd":4.2,"stock":30},
      {"categoria":"Alimentos","denominacion":"Azucar 1kg","sku":"DEMO-ALI-004","precio_cup":800,"precio_usd":2.2,"stock":45},
      {"categoria":"Varios","denominacion":"Servicio de Delivery","sku":"DEMO-SRV-001","precio_cup":500,"precio_usd":1.5,"stock":999}
    ]'::jsonb);

    FOR v_item IN SELECT * FROM jsonb_array_elements(v_productos)
    LOOP
        -- Categoria por nombre dentro de esta tienda (una sola por nombre).
        IF NOT (v_categorias ? (v_item->>'categoria')) THEN
            INSERT INTO public.app_dat_categoria (
                denominacion, descripcion, sku_codigo, visible_vendedor
            ) VALUES (
                v_item->>'categoria',
                'Categoria demo',
                upper(regexp_replace(v_item->>'categoria', '[^A-Za-z]', '', 'g')),
                true
            ) RETURNING id INTO v_categoria_id;

            INSERT INTO public.app_dat_categoria_tienda (id_categoria, id_tienda)
            VALUES (v_categoria_id, v_tienda_id);

            INSERT INTO public.app_dat_subcategorias (
                idcategoria, denominacion, sku_codigo
            ) VALUES (
                v_categoria_id, 'General',
                upper(regexp_replace(v_item->>'categoria', '[^A-Za-z]', '', 'g')) || '-G'
            ) RETURNING id INTO v_subcat_id;

            v_categorias := jsonb_set(
                v_categorias,
                ARRAY[v_item->>'categoria'],
                jsonb_build_object('categoria', v_categoria_id, 'subcategoria', v_subcat_id),
                true
            );
        END IF;

        v_categoria_id := ((v_categorias->(v_item->>'categoria'))->>'categoria')::bigint;
        v_subcat_id := ((v_categorias->(v_item->>'categoria'))->>'subcategoria')::bigint;

        INSERT INTO public.app_dat_producto (
            id_tienda, sku, id_categoria, denominacion, descripcion, um,
            es_vendible, es_comprable, es_inventariable
        ) VALUES (
            v_tienda_id,
            v_item->>'sku',
            v_categoria_id,
            v_item->>'denominacion',
            'Producto demo',
            'und',
            true, true, true
        ) RETURNING id INTO v_producto_id;

        INSERT INTO public.app_dat_productos_subcategorias (id_producto, id_sub_categoria)
        VALUES (v_producto_id, v_subcat_id);

        -- Presentacion base: 'Unidad' (app_nom_presentacion id=1).
        INSERT INTO public.app_dat_producto_presentacion (
            id_producto, id_presentacion, cantidad, es_base
        ) VALUES (
            v_producto_id, 1, 1, true
        ) RETURNING id INTO v_presentacion_id;

        -- Precio vigente: misma escritura que fn_guardar_precio_venta_base
        -- (fecha_desde = CURRENT_DATE, sin variante, sin fecha_hasta). No se
        -- llama a la RPC porque exige auth.uid() con rol.
        INSERT INTO public.app_dat_precio_venta (
            id_producto, id_variante, precio_venta_cup, precio_venta_usd,
            fecha_desde, fecha_hasta
        ) VALUES (
            v_producto_id, NULL,
            (v_item->>'precio_cup')::numeric,
            NULLIF(v_item->>'precio_usd', '')::numeric,
            CURRENT_DATE, NULL
        );

        -- Stock en la zona del TPV: origen_cambio 1 = recepcion/entrada.
        -- get_categorias_by_tienda_tpv solo lista productos con
        -- cantidad_final > 0 en el almacen de la caja.
        INSERT INTO public.app_dat_inventario_productos (
            id_producto, id_ubicacion, id_presentacion, id_tienda,
            cantidad_inicial, cantidad_final, origen_cambio,
            sku_producto, sku_ubicacion
        ) VALUES (
            v_producto_id, v_zona_id, v_presentacion_id, v_tienda_id,
            COALESCE((v_item->>'stock')::numeric, p_stock_inicial),
            COALESCE((v_item->>'stock')::numeric, p_stock_inicial),
            1,
            v_item->>'sku', 'Z-A'
        );

        v_n_productos := v_n_productos + 1;
    END LOOP;

    -- -------------------------------------------------------------------
    -- 8. Resumen: ids y credenciales para entrar a las dos apps.
    -- -------------------------------------------------------------------
    RETURN jsonb_build_object(
        'success', true,
        'mensaje', 'Tienda demo creada y activada',
        'tienda', jsonb_build_object(
            'id', v_tienda_id,
            'denominacion', v_denominacion_tienda,
            'estado_onboarding', 'activa',
            'es_prueba', true,
            'tipo_negocio', p_tipo_negocio
        ),
        'estructura', jsonb_build_object(
            'almacen_id', v_almacen_id,
            'zona_id', v_zona_id,
            'tpv_id', v_tpv_id
        ),
        'usuarios', jsonb_build_object(
            'dueno', jsonb_build_object(
                'uuid', v_dueno_uuid,
                'email', v_email_dueno,
                'password', v_password_dueno,
                'trabajador_id', v_trab_dueno,
                'entra_en', 'admin'
            ),
            'vendedor', jsonb_build_object(
                'uuid', v_vendedor_uuid,
                'email', v_email_vendedor,
                'password', v_password_vendedor,
                'trabajador_id', v_trab_vendedor,
                'tpv_id', v_tpv_id,
                'entra_en', 'caja (ventiq_app)'
            )
        ),
        'catalogo', jsonb_build_object(
            'productos', v_n_productos,
            'categorias', (SELECT count(*) FROM jsonb_object_keys(v_categorias))
        ),
        'suscripcion_creada', v_suscripcion_ok,
        'checklist', jsonb_build_object(
            'almacen', true, 'zona', true, 'tpv', true,
            'producto', (v_n_productos > 0), 'cobro', true,
            'personal', true, 'inventario', true,
            'nombre_tienda', true, 'direccion', true, 'ubicacion', true,
            'moneda', true
        )
    );
END;
$function$;

COMMENT ON FUNCTION public.fn_crear_tienda_demo(
    text, text, text, text, text, text, text, text, text, text, text, text,
    text, text, text, text, numeric, numeric, jsonb
) IS
  'Crea una tienda demo completa y activada: usuarios Auth (dueno+vendedor), '
  'tienda, suscripcion, almacen/zona/TPV, config, fondo de caja, tasa y '
  'catalogo con precio y stock. Todo parametro es opcional: lo que no se '
  'pase se inventa con sufijo aleatorio. Pensada para el SQL Editor '
  '(auth.uid() NULL) o service_role; con sesion exige superadmin activo.';

REVOKE ALL ON FUNCTION public.fn_crear_tienda_demo(
    text, text, text, text, text, text, text, text, text, text, text, text,
    text, text, text, text, numeric, numeric, jsonb
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.fn_crear_tienda_demo(
    text, text, text, text, text, text, text, text, text, text, text, text,
    text, text, text, text, numeric, numeric, jsonb
) TO service_role;

COMMIT;

-- =============================================================================
-- Verificacion (solo lectura)
-- =============================================================================
-- La funcion existe, es DEFINER y tiene search_path fijo.
SELECT p.proname,
       p.prosecdef AS security_definer,
       p.proconfig
FROM pg_proc p
JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname = 'public' AND p.proname = 'fn_crear_tienda_demo';

-- Permisos: solo service_role ejecuta.
SELECT r.rolname AS rol,
       has_function_privilege(
         r.oid,
         'public.fn_crear_tienda_demo(text,text,text,text,text,text,text,text,text,text,text,text,text,text,text,text,numeric,numeric,jsonb)',
         'EXECUTE'
       ) AS puede_ejecutar
FROM pg_roles r
WHERE r.rolname IN ('anon', 'authenticated', 'service_role')
ORDER BY r.rolname;

-- Tras ejecutarla, la tienda debe quedar activa y con todo el checklist:
--   SELECT public.fn_m01_activar_tienda(<tienda_id>);  -- debe salir 'ya estaba activa'
--   SELECT * FROM public.get_categorias_by_tienda_tpv(<tienda_id>, <tpv_id>);
