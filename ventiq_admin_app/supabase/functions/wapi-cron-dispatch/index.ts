// POST /functions/v1/wapi-cron-dispatch
// Body: { id_programacion: number }
//
// Invocada por pg_cron (con service_role en el Authorization header).
// Resuelve productos y destinatarios de la programación y DELEGA el envío
// en `wapi-send-products` mediante una invocación HTTP nueva.
//
// ¿Por qué delegar en vez de llamar a `dispatchProducts` aquí?
// Cada worker de Edge Functions tiene un techo de wall-clock (~400s). Si el
// envío corriera dentro del worker de esta invocación, ese techo se
// consumiría con el tiempo que ya gastó el cron (resolver la programación,
// leer productos y destinos) y —peor— el envío quedaría atado a un worker
// que Supabase puede reciclar en cualquier momento, matando la cadena de
// chunks a mitad de camino. Invocando `wapi-send-products` conseguimos un
// worker limpio con su presupuesto completo, y esa función ya sabe
// encadenarse sola cuando el envío no cabe en un solo chunk.
import { handleOptions, okResponse, errorResponse } from "../_shared/cors.ts";
import { isServiceRoleCall, serviceClient } from "../_shared/auth.ts";
import { invokeEdgeFunction } from "../_shared/invoke.ts";
import { wapi } from "../_shared/wapi_client.ts";
import { isSessionSendable, normalizeWapiStatus } from "../_shared/status.ts";
import { runRecovery } from "../_shared/session_recovery.ts";
import { updateSessionState } from "../_shared/session_store.ts";

// ───────────────────────────────────────────────────────────────────────
//  Select de la programación + BLINDAJE DEL ORDEN DE DESPLIEGUE
//
//  `solo_disponibles` (migración 20261028_wapi_programacion_solo_disponibles)
//  y `id_almacen`/`id_ubicacion` (migración 20261214_wapi_alcance_difusion)
//  son columnas NUEVAS. El usuario aplica los cambios a mano, así que puede
//  desplegar esta función ANTES de las migraciones. Sin blindaje, el `select`
//  fallaría con "column ... does not exist", esta función devolvería 404
//  "Programación no encontrada" y el cron se saltaría la difusión diaria EN
//  SILENCIO ese día — exactamente la clase de fallo silencioso que ya dejó la
//  programación 13 un mes sin enviar.
//
//  Solución: si (y sólo si) el error es "esa columna no existe", se reintenta
//  el `select` SIN ella, se asume el valor por defecto (`solo_disponibles =
//  false`, alcance = toda la tienda = el comportamiento anterior) y se avisa
//  en los logs. Las dos familias se resuelven por separado, así que cualquier
//  orden de despliegue es seguro.
// ───────────────────────────────────────────────────────────────────────

/** Columnas de `app_wapi_programacion` que necesita el dispatcher. */
const COLS_PROG_BASE = `id, id_tienda, id_sesion, activa,
      delay_min_seconds, delay_max_seconds`;

/**
 * ALCANCE de la difusión (migración `20261214_wapi_alcance_difusion`).
 *
 * Van aparte de `COLS_PROG_BASE` a propósito: si la migración no está
 * aplicada, el `select` se reintenta SIN estas dos columnas (ver
 * `cargarProgramacion`). Si estuvieran dentro de la base habría que
 * reconstruirla para poder dejar de pedirlas.
 */
const COLS_PROG_ALCANCE = `id_almacen, id_ubicacion`;

/** Embed de la sesión (FK única → objeto, pero se aceptan las dos formas). */
const COLS_PROG_SESION = `sesion:app_wapi_sesion!app_wapi_programacion_id_sesion_fkey(
        id, wapi_session_id, status
      )`;

/**
 * ¿El error de PostgREST significa "la columna `solo_disponibles` no existe"
 * (migración sin aplicar)?
 *
 * Códigos: `42703` (undefined_column de Postgres) y `PGRST204` (columna no
 * encontrada en el schema cache de PostgREST); también se acepta el mensaje
 * textual, porque según la versión de PostgREST el código varía.
 */
function esErrorColumnaSoloDisponibles(
  error: { code?: string | null; message?: string | null } | null | undefined,
): boolean {
  if (!error) return false;
  const code = String(error.code ?? "");
  const m = String(error.message ?? "").toLowerCase();
  if (m.includes("solo_disponibles")) {
    return m.includes("does not exist") || m.includes("not found") ||
      m.includes("could not find") || m.includes("no existe") ||
      m.includes("unknown");
  }
  // Sin mención explícita a la columna sólo se acepta el código inequívoco de
  // columna inexistente (`42703`); PGRST204/PGRST100 se reservan al caso con
  // mensaje, para no enmascarar otros errores de consulta.
  return code === "42703";
}

/**
 * ¿El error significa "las columnas del ALCANCE no existen" (migración
 * `20261214_wapi_alcance_difusion` sin aplicar)? Mismo criterio que
 * `esErrorColumnaSoloDisponibles`, pero para `id_almacen`/`id_ubicacion`.
 */
function esErrorColumnaAlcance(
  error: { code?: string | null; message?: string | null } | null | undefined,
): boolean {
  if (!error) return false;
  const code = String(error.code ?? "");
  const m = String(error.message ?? "").toLowerCase();
  if (m.includes("id_almacen") || m.includes("id_ubicacion")) {
    return m.includes("does not exist") || m.includes("not found") ||
      m.includes("could not find") || m.includes("no existe") ||
      m.includes("unknown");
  }
  return code === "42703";
}

/**
 * Carga la programación tolerando que falten las migraciones de
 * `solo_disponibles` y/o del ALCANCE (`id_almacen`, `id_ubicacion`).
 *
 * Las dos familias de columnas se resuelven por separado: el usuario aplica el
 * SQL a mano, así que puede tener una sí y la otra no. Se intenta el select
 * completo y, por cada familia que PostgREST diga que no existe, se reintenta
 * sin ella (avisando). Cualquier otro error se devuelve tal cual.
 */
async function cargarProgramacion(
  admin: ReturnType<typeof serviceClient>,
  idProg: number,
): Promise<{
  prog: any;
  error: { code?: string | null; message?: string | null } | null;
  /** `true` si la columna no existe y se ha caído al select antiguo. */
  columnaSoloDisponiblesAusente: boolean;
  /** `true` si `id_almacen`/`id_ubicacion` no existen (alcance = tienda). */
  columnaAlcanceAusente: boolean;
}> {
  let conSoloDisponibles = true;
  let conAlcance = true;
  let columnaSoloDisponiblesAusente = false;
  let columnaAlcanceAusente = false;

  const consultar = (soloDisponibles: boolean, alcance: boolean) => {
    const cols = [
      COLS_PROG_BASE,
      ...(soloDisponibles ? ["solo_disponibles"] : []),
      ...(alcance ? [COLS_PROG_ALCANCE] : []),
      COLS_PROG_SESION,
    ];
    return admin
      .from("app_wapi_programacion")
      .select(cols.join(", "))
      .eq("id", idProg)
      .maybeSingle();
  };

  // Como máximo dos reintentos: uno por familia de columnas ausente.
  for (let intento = 0; intento < 3; intento++) {
    const res = await consultar(conSoloDisponibles, conAlcance);
    if (!res.error) {
      return {
        prog: res.data,
        error: null,
        columnaSoloDisponiblesAusente,
        columnaAlcanceAusente,
      };
    }
    const faltaSolo = conSoloDisponibles &&
      esErrorColumnaSoloDisponibles(res.error);
    const faltaAlcance = conAlcance && esErrorColumnaAlcance(res.error);
    if (!faltaSolo && !faltaAlcance) {
      return {
        prog: null,
        error: res.error,
        columnaSoloDisponiblesAusente,
        columnaAlcanceAusente,
      };
    }
    if (faltaSolo) {
      conSoloDisponibles = false;
      columnaSoloDisponiblesAusente = true;
      console.warn(
        `[wapi-cron-dispatch] la columna app_wapi_programacion.solo_disponibles ` +
          `NO existe todavía (${res.error?.code ?? "?"}: ` +
          `${res.error?.message ?? ""}). Se reintenta el select SIN ella y se ` +
          `asume solo_disponibles=false: la difusión se envía sin filtro de ` +
          `stock (no se pierde). ACCIÓN: aplica la migración ` +
          `20261028_wapi_programacion_solo_disponibles.`,
      );
    }
    if (faltaAlcance) {
      conAlcance = false;
      columnaAlcanceAusente = true;
      console.warn(
        `[wapi-cron-dispatch] las columnas app_wapi_programacion.id_almacen / ` +
          `id_ubicacion NO existen todavía (${res.error?.code ?? "?"}: ` +
          `${res.error?.message ?? ""}). Se reintenta el select SIN ellas: la ` +
          `programación se envía con alcance = TODA LA TIENDA (no se pierde la ` +
          `difusión). ACCIÓN: aplica la migración ` +
          `20261214_wapi_alcance_difusion.`,
      );
    }
  }

  return {
    prog: null,
    error: {
      code: "COLUMNAS_AUSENTES",
      message:
        "no se pudo cargar la programación ni con ni sin las columnas de " +
        "solo_disponibles/alcance",
    },
    columnaSoloDisponiblesAusente,
    columnaAlcanceAusente,
  };
}

/** Normaliza un id del alcance guardado: no numérico o <= 0 → null. */
function idAlcanceProg(valor: unknown): number | null {
  if (valor === null || valor === undefined || valor === "") return null;
  const n = Number(valor);
  return Number.isFinite(n) && n > 0 ? Math.trunc(n) : null;
}

/**
 * Comprueba que el alcance guardado en la programación SIGUE perteneciendo a
 * la tienda (un almacén puede borrarse o reasignarse después de guardarlo).
 *
 * Política: nunca se salta la difusión por esto — se degrada el alcance y se
 * avisa. Si el almacén ya no es de la tienda, se descarta también la ubicación
 * (colgaría de un almacén ajeno); si solo falla la ubicación, se queda el
 * almacén. Devolver 500 y no enviar nada repetiría el fallo silencioso de la
 * programación 13.
 */
async function validarAlcanceProgramacion(
  admin: ReturnType<typeof serviceClient>,
  idTienda: number,
  idAlmacen: number | null,
  idUbicacion: number | null,
): Promise<{ idAlmacen: number | null; idUbicacion: number | null; aviso?: string }> {
  let almacen = idAlmacen;
  let ubicacion = idUbicacion;
  let aviso: string | undefined;

  if (almacen != null) {
    const { data, error } = await admin
      .from("app_dat_almacen")
      .select("id, id_tienda, deleted_at")
      .eq("id", almacen)
      .maybeSingle();
    const invalido = !!error || !data ||
      Number((data as any)?.id_tienda) !== idTienda ||
      !!(data as any)?.deleted_at;
    if (invalido) {
      aviso = `el almacén ${almacen} de la programación ya no pertenece a la ` +
        `tienda ${idTienda} (o está eliminado): se envía con alcance = toda ` +
        `la tienda`;
      almacen = null;
      ubicacion = null;
    }
  }

  if (ubicacion != null) {
    const { data, error } = await admin
      .from("app_dat_layout_almacen")
      .select("id, id_almacen, deleted_at")
      .eq("id", ubicacion)
      .maybeSingle();
    let invalida = !!error || !data || !!(data as any)?.deleted_at;
    if (!invalida && almacen != null) {
      invalida = Number((data as any).id_almacen) !== almacen;
    }
    if (!invalida && almacen == null) {
      // Sin almacén en la programación: la ubicación debe colgar de un almacén
      // de esta tienda (si no, se anunciaría stock ajeno).
      const { data: alm } = await admin
        .from("app_dat_almacen")
        .select("id, id_tienda")
        .eq("id", Number((data as any)?.id_almacen))
        .maybeSingle();
      invalida = !alm || Number((alm as any).id_tienda) !== idTienda;
    }
    if (invalida) {
      aviso = (aviso ? `${aviso}; ` : "") +
        `la ubicación ${ubicacion} de la programación ya no es válida para la ` +
        `tienda ${idTienda}: se envía sin acotar a esa ubicación`;
      ubicacion = null;
    }
  }

  return { idAlmacen: almacen, idUbicacion: ubicacion, ...(aviso ? { aviso } : {}) };
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return handleOptions();
  if (req.method !== "POST") return errorResponse("Method not allowed", 405);

  if (!isServiceRoleCall(req)) {
    return errorResponse("Solo invocable por service_role", 403);
  }

  const { id_programacion } = await req.json().catch(() => ({}));
  const idProg = Number(id_programacion);
  if (!Number.isFinite(idProg)) return errorResponse("id_programacion requerido", 400);

  const admin = serviceClient();

  const {
    prog,
    error,
    columnaSoloDisponiblesAusente,
    columnaAlcanceAusente,
  } = await cargarProgramacion(admin, idProg);

  // PostgREST devuelve la relación embebida como objeto cuando la FK es única,
  // pero el generador de tipos la infiere como array. Aceptamos las dos formas
  // en vez de asumir una.
  const sesion = (() => {
    const s = (prog as any)?.sesion;
    return (Array.isArray(s) ? s[0] : s) as
      | { id: number; wapi_session_id: string; status: string }
      | undefined;
  })();

  if (error || !prog || !sesion) {
    return errorResponse("Programación no encontrada", 404);
  }
  if (!prog.activa) {
    return okResponse({ enviados: 0, fallidos: 0, skipped: true, reason: "inactive" });
  }
  // ── ¿Está la sesión conectada DE VERDAD? ─────────────────────────────
  // Antes esto se decidía con la copia en BD, que puede estar obsoleta (el
  // webhook llevaba meses registrado sin secret ni eventos `session.*`). El
  // resultado era que la difusión diaria se saltaba EN SILENCIO: la
  // programación 13 de la tienda 177 quedó con last_run_at del 2026-09-07 y
  // nadie se enteró de que llevaba un mes sin enviar.
  // Ahora: se pregunta a OpenWA, se intenta recuperar si hace falta y, si no
  // se puede, se deja constancia en la BD y en los logs (además del 200 con
  // `skipped`, que es lo que espera el cron).
  let sesionLista = sesion.status === "CONNECTED";
  let statusCrudo: string | null = null;
  let recuperacion: string | null = null;

  if (!sesionLista) {
    const live = await wapi.getSession(sesion.wapi_session_id);
    statusCrudo = live.success
      ? ((live.data?.status as string | undefined) ?? null)
      : null;

    if (live.success && isSessionSendable(statusCrudo)) {
      sesionLista = true;
      await updateSessionState(admin, sesion.id, {
        status: normalizeWapiStatus(statusCrudo, "CONNECTED"),
        rawStatus: statusCrudo,
        ...(live.data?.phoneNumber ? { phoneNumber: live.data.phoneNumber } : {}),
        resetRecovery: true,
      });
      console.warn(
        `[wapi-cron-dispatch] programación ${idProg}: la BD decía ` +
          `"${sesion.status}" pero OpenWA responde "${statusCrudo}"`,
      );
    } else {
      const outcome = await runRecovery(
        wapi,
        sesion.wapi_session_id,
        statusCrudo ?? sesion.status,
        {
          lastRecoveryAt: (sesion as any).last_recovery_at ?? null,
          recoveryAttempts: Number((sesion as any).recovery_attempts ?? 0),
          linked: Boolean(live.data?.phoneNumber),
        },
      );
      recuperacion = `${outcome.action}${outcome.ok ? " (ok)" : " (falló)"}`;
      await updateSessionState(admin, sesion.id, {
        status: normalizeWapiStatus(
          outcome.finalRawStatus ?? statusCrudo,
          "DISCONNECTED",
        ),
        rawStatus: outcome.finalRawStatus ?? statusCrudo,
        recoveryAttempt: outcome.action !== "none" && outcome.action !== "cooldown",
        errorCode: outcome.ok ? null : "BROADCAST_SKIPPED_SESSION_DOWN",
        errorMessage: outcome.ok
          ? null
          : `difusión programada saltada: recuperación ${outcome.action} sin éxito`,
      });

      if (!outcome.ok) {
        console.error(
          `[wapi-cron-dispatch] DIFUSIÓN PROGRAMADA SALTADA (prog=${idProg}, ` +
            `tienda=${prog.id_tienda}): la sesión no está conectada ` +
            `(OpenWA="${statusCrudo ?? "?"}", recuperación: ${recuperacion}). ` +
            `Esta programación NO envió nada.`,
        );
        return okResponse({
          enviados: 0,
          fallidos: 0,
          skipped: true,
          reason: "session_not_connected",
          sesion_estado_openwa: statusCrudo,
          recuperacion_intentada: recuperacion,
          alerta: "La difusión programada se saltó por sesión caída. " +
            "Revisa app_wapi_sesion.last_error_code y los logs de OpenWA.",
        });
      }
      sesionLista = true;
      console.warn(
        `[wapi-cron-dispatch] sesión recuperada automáticamente ` +
          `(${recuperacion}) → se envía la difusión programada ${idProg}`,
      );
    }
  }

  // Productos y destinos
  const { data: prods } = await admin
    .from("app_wapi_programacion_producto")
    .select("id_producto, orden")
    .eq("id_programacion", idProg)
    .order("orden", { ascending: true });

  const { data: dests } = await admin
    .from("app_wapi_programacion_destinatario")
    .select(`
      destinatario:app_wapi_destinatario!app_wapi_programacion_destinatario_id_destinatario_fkey(
        id, tipo, chat_id, etiqueta
      )
    `)
    .eq("id_programacion", idProg);

  const productIds = (prods ?? []).map((p: any) => p.id_producto);
  const destinations = (dests ?? [])
    .map((d: any) => d.destinatario)
    .filter(Boolean)
    .map((d: any) => ({ tipo: d.tipo, chat_id: d.chat_id, etiqueta: d.etiqueta }));

  // Sin productos o sin destinos no hay nada que invocar (y
  // `wapi-send-products` respondería 400).
  if (productIds.length === 0 || destinations.length === 0) {
    return okResponse({
      enviados: 0, fallidos: 0, skipped: true,
      reason: productIds.length === 0 ? "no_products" : "no_destinations",
    });
  }

  const delayMinSeg = prog.delay_min_seconds ?? 5;
  const delayMaxSeg = prog.delay_max_seconds ?? 10;
  // `solo_disponibles` (columna añadida en 20261028_wapi_programacion_solo_disponibles):
  // si la programación lo pide, `wapi-send-products` no anuncia productos con
  // stock conocido <= 0. Se reenvía SÓLO cuando es true: así el payload de las
  // programaciones normales queda idéntico al de antes (compatibilidad con
  // versiones viejas de la función, que ignoran el campo de todos modos).
  //
  // Si la columna aún no existe (migración sin aplicar) `cargarProgramacion`
  // ya avisó y devolvió `columnaSoloDisponiblesAusente`: se asume false para
  // no romper la difusión.
  const soloDisponibles = !columnaSoloDisponiblesAusente &&
    (prog as any).solo_disponibles === true;

  // ── ALCANCE de la difusión ───────────────────────────────────────────
  // Se reenvía tal cual lo guardó la app, pero se REVALIDA: el almacén o la
  // ubicación pueden haberse borrado o reasignado desde que se programó. Si el
  // alcance ya no es de la tienda se envían null + aviso, NUNCA se salta la
  // difusión (el fallo silencioso que dejó la programación 13 un mes sin
  // enviar).
  const alcanceGuardado: {
    idAlmacen: number | null;
    idUbicacion: number | null;
    aviso?: string;
  } = columnaAlcanceAusente
    // Sin las columnas no hay nada guardado que revalidar: tienda completa.
    ? { idAlmacen: null, idUbicacion: null }
    : await validarAlcanceProgramacion(
      admin,
      Number(prog.id_tienda),
      idAlcanceProg((prog as any).id_almacen),
      idAlcanceProg((prog as any).id_ubicacion),
    );
  if (alcanceGuardado.aviso) {
    console.warn(
      `[wapi-cron-dispatch] programación ${idProg}: ${alcanceGuardado.aviso}`,
    );
  }
  const idAlmacen = alcanceGuardado.idAlmacen;
  const idUbicacion = alcanceGuardado.idUbicacion;

  // Worker nuevo con 400s frescos. `wapi-send-products` responde en cuanto
  // encola el trabajo, así que esta invocación no espera al envío completo.
  const outcome = await invokeEdgeFunction(
    admin,
    "wapi-send-products",
    {
      id_sesion: prog.id_sesion,
      product_ids: productIds,
      destinations,
      delay_min_seconds: delayMinSeg,
      delay_max_seconds: delayMaxSeg,
      tipo_envio: "programado",
      id_programacion: idProg,
      send_summary: true,
      ...(soloDisponibles ? { solo_disponibles: true } : {}),
      // El alcance viaja al sender: es el que resuelve `fn_wapi_catalogo_tienda`
      // y el que se guarda en cada fila de `app_wapi_envio_log` para reanudar.
      ...(idAlmacen != null ? { id_almacen: idAlmacen } : {}),
      ...(idUbicacion != null ? { id_ubicacion: idUbicacion } : {}),
    },
    "wapi-cron-dispatch",
  );

  const totalMensajes = productIds.length * destinations.length;
  // Nota: los paréntesis importan. Antes era
  // `(prog.delay_min_seconds ?? 5 + prog.delay_max_seconds ?? 10)`, que por
  // precedencia se evalúa como `min ?? (5 + max) ?? 10` — el estimado salía mal.
  const estimadoSeg = Math.round(
    Math.max(0, productIds.length - 1) * ((delayMinSeg + delayMaxSeg) / 2) +
      productIds.length * destinations.length * 7,
  );

  // Si no se pudo encolar hay que decirlo: devolver 200 haría que pg_cron
  // registrara un éxito para un envío que nunca arrancó.
  if (!outcome.ok) {
    return errorResponse(
      `No se pudo encolar el envío programado: ${outcome.error ?? "error desconocido"}`,
      502,
      "ENQUEUE_FAILED",
    );
  }

  // last_run_at ya se actualizó desde fn_wapi_dispatch_diario; el trigger
  // recalculará next_run_at +1 día.
  return okResponse({
    queued: true,
    via: outcome.via,
    solo_disponibles: soloDisponibles,
    alcance: { id_almacen: idAlmacen, id_ubicacion: idUbicacion },
    ...(columnaSoloDisponiblesAusente
      ? {
        aviso: "la columna app_wapi_programacion.solo_disponibles no existe: " +
          "aplica la migración 20261028_wapi_programacion_solo_disponibles. " +
          "La difusión se envió SIN filtro de stock.",
      }
      : {}),
    ...(columnaAlcanceAusente
      ? {
        aviso_alcance:
          "las columnas app_wapi_programacion.id_almacen/id_ubicacion no " +
          "existen: aplica la migración 20261214_wapi_alcance_difusion. La " +
          "difusión se envió con alcance = toda la tienda.",
      }
      : {}),
    ...(alcanceGuardado.aviso ? { aviso_alcance: alcanceGuardado.aviso } : {}),
    total_mensajes_estimados: totalMensajes,
    tiempo_estimado_segundos: estimadoSeg,
    message: `Envío programado encolado en wapi-send-products. ` +
      `${totalMensajes} mensajes (~${Math.max(1, Math.ceil(estimadoSeg / 60))} min).`,
  });
});
