# Extrae bloques CREATE FUNCTION public.fn_m01_* de los scripts de propuesta
# y genera un SQL solo-funciones (sin RLS/policies/REVOKE de legacy).
import re, glob, os, sys

ROOT = r"D:\dev\VentIQ-seller-App"
FILES = sorted(glob.glob(os.path.join(ROOT, "docs", "plan-multimoneda", "*.sql"))) \
      + sorted(glob.glob(os.path.join(ROOT, "sql_updates", "*.sql")))

ORDER = [
    # helpers de ambito / personal
    'fn_m01_personal_tienda_de_trabajador','fn_m01_personal_tienda_de_almacen',
    'fn_m01_personal_tienda_de_cocina','fn_m01_personal_tienda_para_vinculos',
    'fn_m01_personal_vendedor_id_tienda','fn_m01_personal_es_recursos_humanos',
    'fn_m01_personal_exigir_reasignacion_vendedor','fn_m01_personal_reasignar_vendedor',
    'fn_m01_personal_vincular_usuario_trabajador','fn_m01_personal_desvincular_usuario_trabajador',
    # roles invoker
    'fn_m01_editar_trabajador_basico','fn_m01_agregar_rol_trabajador',
    'fn_m01_actualizar_datos_rol_trabajador','fn_m01_eliminar_rol_trabajador',
    # entradas protegidas
    'fn_m01_asignar_vendedor','fn_m01_desasignar_vendedor',
    'fn_m01_asignar_supervisor','fn_m01_desasignar_supervisor',
    'fn_m01_asignar_jefe_cocina','fn_m01_crear_tpv','fn_m01_crear_gerente',
    # idempotencia / operaciones
    'fn_m01_leer_idempotencia','fn_m01_puede_operar_tienda','fn_m01_operaciones_puede_operar',
    # anotaciones
    'fn_m01_marcar_cierre_solicitado','fn_m01_limpiar_marcador_cierre',
    'fn_m01_marcar_venta_cxc','fn_m01_adjuntar_foto_operacion',
    'fn_m01_quitar_foto_operacion','fn_m01_actualizar_cliente_venta',
    # foto/sms/notificaciones
    'fn_m01_limpiar_pago_sms','fn_m01_reactivar_notificaciones_venta',
    'fn_m01_eliminar_notificacion',
    # descuento/pago/config
    'fn_m01_aplicar_descuento_manual','fn_m01_mover_pago_venta','fn_m01_actualizar_config_tienda',
    # turno/personal operativo
    'fn_m01_recibir_operacion_turno','fn_m01_registrar_trabajador_turno',
    'fn_m01_registrar_salida_trabajador','fn_m01_registrar_cambio_precio',
    'fn_m01_cerrar_turno_residual',
    # tienda (superadmin)
    'fn_m01_vincular_tienda_carnaval','fn_m01_desvincular_tienda_carnaval',
    'fn_m01_validar_tienda_catalogo','fn_m01_marcar_tienda_prueba',
]

SIGS = {
 'fn_m01_actualizar_cliente_venta':'uuid, bigint, text, text, boolean',
 'fn_m01_actualizar_config_tienda':'uuid, bigint, text, jsonb',
 'fn_m01_actualizar_datos_rol_trabajador':'bigint, text, bigint, bigint, text, bigint, boolean',
 'fn_m01_adjuntar_foto_operacion':'uuid, bigint, text',
 'fn_m01_agregar_rol_trabajador':'bigint, bigint, text, uuid, bigint, bigint, text, bigint, boolean',
 'fn_m01_aplicar_descuento_manual':'uuid, bigint, integer, numeric',
 'fn_m01_asignar_jefe_cocina':'uuid, bigint, bigint, boolean',
 'fn_m01_asignar_supervisor':'uuid, bigint, bigint',
 'fn_m01_asignar_vendedor':'uuid, bigint, bigint, bigint',
 'fn_m01_cerrar_turno_residual':'uuid, bigint, text',
 'fn_m01_crear_gerente':'text, text, text, bigint',
 'fn_m01_crear_tpv':'bigint, bigint, character varying, jsonb, jsonb[], jsonb[]',
 'fn_m01_desasignar_supervisor':'uuid, bigint',
 'fn_m01_desasignar_vendedor':'uuid, bigint',
 'fn_m01_desvincular_tienda_carnaval':'bigint',
 'fn_m01_editar_trabajador_basico':'bigint, text, text, uuid',
 'fn_m01_eliminar_notificacion':'uuid, bigint',
 'fn_m01_eliminar_rol_trabajador':'bigint, text, bigint',
 'fn_m01_leer_idempotencia':'uuid',
 'fn_m01_limpiar_marcador_cierre':'uuid, bigint',
 'fn_m01_limpiar_pago_sms':'uuid, bigint',
 'fn_m01_marcar_cierre_solicitado':'uuid, bigint, timestamp with time zone',
 'fn_m01_marcar_tienda_prueba':'bigint, boolean',
 'fn_m01_marcar_venta_cxc':'uuid, bigint, bigint',
 'fn_m01_mover_pago_venta':'uuid, bigint, bigint, bigint, numeric, text, numeric',
 'fn_m01_operaciones_puede_operar':'bigint',
 'fn_m01_personal_desvincular_usuario_trabajador':'bigint, bigint',
 'fn_m01_personal_es_recursos_humanos':'bigint',
 'fn_m01_personal_exigir_reasignacion_vendedor':'bigint, bigint',
 'fn_m01_personal_reasignar_vendedor':'bigint, bigint',
 'fn_m01_personal_tienda_de_almacen':'bigint',
 'fn_m01_personal_tienda_de_cocina':'bigint',
 'fn_m01_personal_tienda_de_trabajador':'bigint',
 'fn_m01_personal_tienda_para_vinculos':'bigint, bigint',
 'fn_m01_personal_vendedor_id_tienda':'bigint',
 'fn_m01_personal_vincular_usuario_trabajador':'bigint, uuid',
 'fn_m01_puede_operar_tienda':'bigint, bigint',
 'fn_m01_quitar_foto_operacion':'uuid, bigint',
 'fn_m01_reactivar_notificaciones_venta':'uuid, jsonb',
 'fn_m01_recibir_operacion_turno':'uuid, bigint',
 'fn_m01_registrar_cambio_precio':'uuid, bigint, bigint, numeric, numeric, text, bigint',
 'fn_m01_registrar_salida_trabajador':'uuid, bigint, timestamp with time zone',
 'fn_m01_registrar_trabajador_turno':'uuid, bigint, jsonb, timestamp with time zone',
 'fn_m01_validar_tienda_catalogo':'bigint, boolean',
 'fn_m01_vincular_tienda_carnaval':'bigint, bigint',
}

# ACL espejo de newa: 'pub' = PUBLIC/anon pueden ejecutar (sin revoke),
# 'internal' = solo postgres, resto = solo authenticated+service_role.
ACL_PUBLIC = {
 'fn_m01_actualizar_datos_rol_trabajador','fn_m01_agregar_rol_trabajador',
 'fn_m01_editar_trabajador_basico','fn_m01_eliminar_rol_trabajador',
 'fn_m01_operaciones_puede_operar','fn_m01_personal_es_recursos_humanos',
 'fn_m01_personal_tienda_de_almacen','fn_m01_personal_tienda_de_cocina',
 'fn_m01_personal_tienda_de_trabajador','fn_m01_personal_tienda_para_vinculos',
 'fn_m01_personal_vendedor_id_tienda',
}
ACL_INTERNAL = {'fn_m01_personal_exigir_reasignacion_vendedor'}

START = re.compile(r'^\s*CREATE\s+(?:OR\s+REPLACE\s+)?FUNCTION\s+public\.(fn_m01_\w+)\s*\(', re.I)
TAG = re.compile(r'\$([A-Za-z_]*)\$')

found = {}
for path in FILES:
    try:
        text = open(path, encoding='utf-8').read()
    except UnicodeDecodeError:
        text = open(path, encoding='latin-1').read()
    lines = text.splitlines()
    i = 0
    while i < len(lines):
        m = START.match(lines[i])
        if not m:
            i += 1
            continue
        name = m.group(1)
        # localizar el tag de dollar-quote del cuerpo (ultimo tag de la linea AS ...)
        j = i
        block = []
        tag = None
        end = None
        while j < len(lines):
            block.append(lines[j])
            for tm in TAG.finditer(lines[j]):
                t = '$' + tm.group(1) + '$'
                if tag is None:
                    tag = t
                else:
                    if t == tag:
                        rest = lines[j][tm.end():].strip()
                        if rest.startswith(';') or rest == '':
                            end = j
                            break
            if end is not None:
                break
            j += 1
        if end is not None and name not in found:
            found[name] = ('\n'.join(block), os.path.basename(path))
        i = (end or j) + 1

missing = [n for n in ORDER if n not in found]
extra = [n for n in found if n not in ORDER]
print("MISSING:", missing)
print("EXTRA (ignorados):", extra)

out = []
out.append("-- ============================================================================")
out.append("-- M01 LOTE FUNCIONES-ONLY para main (expansion, sin contrato).")
out.append("-- Generado: extrae solo los CREATE FUNCTION de los scripts de propuesta M01")
out.append("-- (misma fuente aplicada en newa). NO toca RLS, policies, triggers, ni")
out.append("-- REVOKE/ALTER de funciones legacy. Es aditivo: solo crea funciones fn_m01_*")
out.append("-- que faltan en main y ajusta sus propios GRANT/REVOKE segun ACL de newa.")
out.append("-- Requiere ejecutar como postgres en el SQL Editor de Supabase.")
out.append("-- ============================================================================")
out.append("BEGIN;")
out.append("")
out.append("SET LOCAL lock_timeout = '5s';")
out.append("SET LOCAL statement_timeout = '120s';")
out.append("")
out.append("DO $preflight$")
out.append("BEGIN")
out.append("    IF current_user <> 'postgres' THEN")
out.append("        RAISE EXCEPTION 'Ejecutar como postgres en el SQL Editor de Supabase';")
out.append("    END IF;")
out.append("    IF to_regprocedure('public.fn_config_tienda_puede_escribir(bigint)') IS NULL")
out.append("       OR to_regprocedure('public.fn_config_tienda_puede_leer(bigint)') IS NULL")
out.append("       OR to_regprocedure('public.fn_is_superadmin_full_access()') IS NULL THEN")
out.append("        RAISE EXCEPTION 'Faltan predicados S01 (fn_config_tienda_* / superadmin)';")
out.append("    END IF;")
out.append("    IF to_regclass('public.app_dat_operacion_offline_idempotencia') IS NULL THEN")
out.append("        RAISE EXCEPTION 'Falta app_dat_operacion_offline_idempotencia';")
out.append("    END IF;")
cols = " AND attname IN ('m01_solicitud','m01_id_tienda')"
out.append("    IF (SELECT count(*) FROM pg_attribute WHERE attrelid='public.app_dat_operacion_offline_idempotencia'::regclass" + cols + ") <> 2 THEN")
out.append("        RAISE EXCEPTION 'Faltan columnas m01_solicitud/m01_id_tienda en idempotencia';")
out.append("    END IF;")
out.append("END;")
out.append("$preflight$;")
out.append("")

for name in ORDER:
    if name in found:
        body, src = found[name]
        out.append(f"-- [{name}] fuente: {src}")
        out.append(body)
        out.append("")

out.append("-- ============================================================================")
out.append("-- GRANT/REVOKE de las funciones _m01 (espejo de newa). Ninguna afecta legacy.")
out.append("-- ============================================================================")
for name in ORDER:
    if name not in found:
        continue
    sig = SIGS[name]
    if name in ACL_INTERNAL:
        out.append(f"REVOKE ALL ON FUNCTION public.{name}({sig}) FROM PUBLIC, anon, authenticated, service_role;")
    elif name in ACL_PUBLIC:
        out.append(f"GRANT EXECUTE ON FUNCTION public.{name}({sig}) TO anon, authenticated, service_role;")
    else:
        out.append(f"REVOKE ALL ON FUNCTION public.{name}({sig}) FROM PUBLIC, anon;")
        out.append(f"GRANT EXECUTE ON FUNCTION public.{name}({sig}) TO authenticated, service_role;")
out.append("")
out.append("-- Verificacion: deben salir " + str(len([n for n in ORDER if n in found])) + " funciones.")
out.append("SELECT p.proname FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace")
out.append("WHERE n.nspname='public' AND p.proname = ANY (ARRAY[")
out.append("    " + ",\n    ".join("'" + n + "'" for n in ORDER if n in found))
out.append("]::text[]) ORDER BY 1;")
out.append("")
out.append("COMMIT;")

dst = os.path.join(ROOT, "sql_updates", "m01_funciones_lote_r0_r0i_solo_funciones.sql")
open(dst, "w", encoding="utf-8", newline="\n").write("\n".join(out) + "\n")
print("WROTE:", dst, "funcs:", len([n for n in ORDER if n in found]))
