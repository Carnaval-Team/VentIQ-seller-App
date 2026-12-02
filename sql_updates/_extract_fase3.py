# Extrae solo las sentencias de endurecimiento (policies, RLS, REVOKE, GRANT,
# ALTER FUNCTION) de los scripts de propuesta M01 y las agrupa en pasos.
import re, os

ROOT = r"D:\dev\VentIQ-seller-App"
P = os.path.join(ROOT, "docs", "plan-multimoneda")

KEEP_START = re.compile(r'^\s*(DROP\s+POLICY|CREATE\s+POLICY|ALTER\s+TABLE|REVOKE|GRANT|ALTER\s+FUNCTION|DO\s+\$)', re.I)
DROP_STMT = re.compile(r'^\s*(BEGIN|COMMIT|SET\s+LOCAL|SELECT|INSERT|CREATE\s+(OR\s+REPLACE\s+)?(FUNCTION|TABLE|UNIQUE\s+INDEX|INDEX|TRIGGER)|ALTER\s+TABLE\s+\S+\s+ADD)', re.I)
FUNC_START = re.compile(r'^\s*CREATE\s+(OR\s+REPLACE\s+)?FUNCTION', re.I)
TAG = re.compile(r'\$([A-Za-z_]*)\$')

def statements(path):
    text = open(path, encoding='utf-8').read()
    lines = text.splitlines()
    stmts = []
    cur = []
    in_func = False
    in_do = None   # tag de cierre esperado para bloques DO $tag$
    tag = None
    for ln in lines:
        if not in_func and in_do is None and FUNC_START.match(ln):
            in_func = True
            tag = None
        if in_func:
            for tm in TAG.finditer(ln):
                t = '$' + tm.group(1) + '$'
                if tag is None:
                    tag = t
                elif t == tag:
                    in_func = False
                    break
            continue
        cur.append(ln)
        if in_do is not None:
            if ln.rstrip().endswith(in_do + ';'):
                stmts.append('\n'.join(cur))
                cur = []
                in_do = None
            continue
        mdo = re.match(r'^\s*DO\s+(\$[A-Za-z_]*\$)', ln)
        if mdo:
            in_do = mdo.group(1)
            continue
        if ln.rstrip().endswith(';'):
            stmts.append('\n'.join(cur))
            cur = []
            # reset comment buffer: keep comment lines as part of next stmt is fine
    if cur:
        # trailing comments/blank without semicolon: discard
        pass
    return stmts

def keep(stmt):
    # strip leading comment-only/blank lines to find first real line
    first = None
    for ln in stmt.splitlines():
        s = ln.strip()
        if s and not s.startswith('--'):
            first = s
            break
    if first is None:
        return False
    if first.upper().startswith('DO $PREFLIGHT') or first.upper().startswith('DO $POSTFLIGHT'):
        return False
    if DROP_STMT.match(first):
        # allow ALTER TABLE ... ROW LEVEL SECURITY
        if first.upper().startswith('ALTER TABLE') and 'ROW LEVEL SECURITY' in stmt.upper():
            return True
        return False
    return bool(KEEP_START.match(first))

def build(name, title, groups, extra_tail=None):
    out = []
    out.append('-- ' + '='*76)
    for l in title.splitlines():
        out.append('-- ' + l)
    out.append('-- ' + '='*76)
    out.append('BEGIN;')
    out.append('')
    out.append("SET LOCAL lock_timeout = '10s';")
    out.append("SET LOCAL statement_timeout = '120s';")
    out.append('')
    out.append("DO $preflight$")
    out.append("BEGIN")
    out.append("    IF current_user <> 'postgres' THEN")
    out.append("        RAISE EXCEPTION 'Ejecutar como postgres en el SQL Editor de Supabase';")
    out.append("    END IF;")
    out.append("    IF has_schema_privilege('anon', 'public', 'CREATE')")
    out.append("       OR has_schema_privilege('authenticated', 'public', 'CREATE') THEN")
    out.append("        RAISE EXCEPTION 'public permite CREATE a roles no confiables; revisar antes de aplicar';")
    out.append("    END IF;")
    out.append("END;")
    out.append("$preflight$;")
    out.append('')
    for fname in groups:
        path = os.path.join(P, fname)
        kept = [s for s in statements(path) if keep(s)]
        if not kept:
            continue
        out.append('-- ' + '='*76)
        out.append('-- Fuente: ' + fname)
        out.append('-- ' + '='*76)
        for s in kept:
            out.append(s)
            out.append('')
    if extra_tail:
        out.append(extra_tail)
    out.append('COMMIT;')
    dst = os.path.join(ROOT, 'sql_updates', name)
    open(dst, 'w', encoding='utf-8', newline='\n').write('\n'.join(out) + '\n')
    print('WROTE:', name)

VERIFY_A = """
-- Verificacion: estas funciones legacy NO deben ser ejecutables por anon.
SELECT p.proname,
       has_function_privilege('anon', p.oid, 'EXECUTE')        AS anon_exec,
       has_function_privilege('authenticated', p.oid, 'EXECUTE') AS auth_exec
FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname='public' AND p.proname IN (
  'fn_asignar_vendedor','fn_desasignar_vendedor','fn_asignar_supervisor',
  'fn_desasignar_supervisor','fn_asignar_jefe_cocina','create_gerente_from_email',
  'crear_tpv_completo','crear_estructura_tienda','fn_editar_trabajador_basico',
  'fn_agregar_rol_trabajador','fn_actualizar_datos_rol_trabajador',
  'fn_eliminar_rol_trabajador','fn_registrar_venta_offline_v3',
  'fn_registrar_venta_offline_v2','fn_registrar_venta_offline',
  'fn_registrar_pago_venta_offline','fn_registrar_cambio_estado_offline')
ORDER BY 1;
"""

VERIFY_B = """
-- Verificacion: policies m01_* por tabla y RLS activo.
SELECT pol.tablename, count(*) AS policies, c.relrowsecurity AS rls
FROM pg_policies pol
JOIN pg_class c ON c.relname = pol.tablename
JOIN pg_namespace n ON n.oid = c.relnamespace AND n.nspname = pol.schemaname
WHERE pol.schemaname='public'
  AND pol.tablename IN ('app_dat_dueno','app_dat_trabajadores','app_dat_vendedor',
    'app_dat_recursos_humanos','app_dat_almacenero','app_dat_gerente',
    'app_dat_supervisor','auditor','app_dat_jefe_cocina','seg_roll')
GROUP BY pol.tablename, c.relrowsecurity
ORDER BY 1;
"""

VERIFY_C = """
-- Verificacion: policies m01_* + RLS en tablas operativas.
SELECT pol.tablename, count(*) AS policies, c.relrowsecurity AS rls
FROM pg_policies pol
JOIN pg_class c ON c.relname = pol.tablename
JOIN pg_namespace n ON n.oid = c.relnamespace AND n.nspname = pol.schemaname
WHERE pol.schemaname='public'
  AND pol.tablename IN ('app_dat_tpv','app_dat_almacen','app_dat_cocina',
    'app_dat_configuracion_tienda')
GROUP BY pol.tablename, c.relrowsecurity
ORDER BY 1;
"""

VERIFY_D = """
-- Verificacion: tienda/operaciones/idempotencia.
SELECT pol.tablename, count(*) AS policies, c.relrowsecurity AS rls
FROM pg_policies pol
JOIN pg_class c ON c.relname = pol.tablename
JOIN pg_namespace n ON n.oid = c.relnamespace AND n.nspname = pol.schemaname
WHERE pol.schemaname='public'
  AND pol.tablename IN ('app_dat_tienda','app_dat_operaciones',
    'app_dat_operacion_offline_idempotencia')
GROUP BY pol.tablename, c.relrowsecurity
ORDER BY 1;
"""

build('m01_fase3a_revokes_definer.sql',
"""M01 FASE 3 PASO A — revocacion y search_path en DEFINER legacy.
 Cierra anon/PUBLIC (y authenticated donde aplica) sobre las entradas
 privilegiadas; los wrappers fn_m01_* quedan como unica via para clientes.
 service_role conserva EXECUTE para llamadas servidor. No toca datos ni
 policies. Riesgo: clientes VIEJOS que llamen las legacy directo fallaran
 con 42501 (los publicados ya van por _m01).""",
['m01_r0d_entradas_protegidas_propuesta.sql',
 'm01_r0f_invoker_roles_propuesta.sql',
 'm01_r0h_vendor_assign_offline_propuesta.sql',
 'm01_r0h_vendor_flags_offline_propuesta.sql',
 'm01_r0i_caja_cocina_propuesta.sql',
 'm01_r0i_venta_offline_v4_propuesta.sql',
 'm01_r0i_pago_offline_propuesta.sql',
 'm01_r0i_estado_offline_propuesta.sql',
 'm01_r0g_offline_definer_propuesta.sql'],
VERIFY_A)

build('m01_fase3b_policies_membresia.sql',
"""M01 FASE 3 PASO B — RLS/policies de membresia (dueno, trabajadores,
 vendedor, RRHH, almacenero, gerente, supervisor, auditor, jefe_cocina,
 seg_roll). Sustituye las policies publicas permisivas; acceso acotado por
 tienda via fn_config_tienda_* y helpers fn_m01_personal_*.""",
['m01_r0a_duenos_propuesta.sql',
 'm01_r0b_policies_personal_propuesta.sql',
 'm01_r0b_policies_recursos_humanos_propuesta.sql',
 'm01_r0c_policies_roles_propuesta.sql'],
VERIFY_B)

build('m01_fase3c_operativas_config.sql',
"""M01 FASE 3 PASO C — RLS/policies en tpv/almacen/cocina y
 configuracion_tienda. ATENCION: config_tienda queda escribible solo por
 gerente/dueno/superadmin; el TPV la lee si tiene acceso a la tienda.
 Incluye la guarda exigir_lectura en sync_bundle / licencia /
 moneda_consolidacion (bloque DO generico del archivo fuente).""",
['m01_r0c_policies_tpv_almacen_cocina_propuesta.sql',
 'configuracion_tienda_rls_propuesta.sql'],
VERIFY_C)

build('m01_fase3d_tienda_operaciones_idempotencia.sql',
"""M01 FASE 3 PASO D — policies de app_dat_tienda / app_dat_operaciones y
 RLS + revocacion total de app_dat_operacion_offline_idempotencia.
 Es el paso de mayor superficie: cualquier lectura/escritura directa de
 operaciones fuera del alcance de tienda queda denegada.""",
['m01_r0e_operaciones_tienda_idempotencia_propuesta.sql',
 'm01_r0e2_idempotencia_revokes_propuesta.sql',
 'm01_r0e_tienda_columnas_propuesta.sql'],
VERIFY_D)
