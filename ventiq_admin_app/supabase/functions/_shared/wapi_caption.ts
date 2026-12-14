// ============================================================================
//  Formato puro del mensaje de difusión (caption + resumen final)
//
//  POR QUÉ ESTE ARCHIVO
//    `wapi-send-products` mezclaba en un solo archivo de ~2.900 líneas la
//    orquestación del envío (chunking por reloj, reintentos, idempotencia) con
//    el formato del texto. El formato es lo único que necesita probarse sin
//    red, sin Deno y sin base de datos, así que vive aquí: módulo SIN
//    dependencias — ni `Deno.env`, ni supabase-js, ni fetch.
//
//    Se prueba con el type-stripping nativo de Node:
//      node --experimental-strip-types _shared/wapi_caption_test.mjs
//
//  QUÉ CAMBIÓ CON EL CATÁLOGO POR ALMACÉN (plan
//  `docs/planes/notificacion-clientes/PLAN_CATALOGO_ALMACEN.md`, D2/D3/D8)
//    · La cantidad ya no es siempre "N disponibles": la RPC devuelve
//      `stock_texto` mixto por presentación ("2 Cajas + 3 Unidades"). Si no
//      viene (camino legacy) se mantiene el texto de siempre.
//    · `stock_conocido = false` (sin filas de inventario en el alcance) NO es
//      "agotado": se omite el semáforo y la cantidad (D8).
//    · La promo solo altera el precio si es INCONDICIONAL (D3); una promo
//      condicionada se anuncia como etiqueta y el precio no se toca.
// ============================================================================

/** Iconos "elegantes" que acompañan al nombre. Se rotan entre productos. */
export const PRODUCT_ICONS = [
  "✨", "💫", "🌟", "⭐", "💎", "🔹", "🔸", "🏷️",
  "🛍️", "🎁", "🌸", "🍀", "💠", "🎯", "🪄", "🔖",
];

/** Con este stock o menos, la disponibilidad se marca 🟡 en vez de 🟢. */
export const STOCK_BAJO = 5;

/** Tope conservador por mensaje de texto (WhatsApp corta sobre los 4096). */
export const SUMMARY_MAX_CHARS = 3_500;

/**
 * Máximo de mensajes de resumen por destino. Con 6 partes caben ~270
 * productos; el resto se anuncia como "y N más" en vez de desaparecer en
 * silencio. El tope existe por tiempo, no por WhatsApp: cada texto tarda
 * ~3s × destinos. Si no cupiera en el worker, el resumen se delega a una
 * invocación nueva (`summary_only`) en vez de recortarse.
 */
export const SUMMARY_MAX_PARTS = 6;

/** Máximo de caracteres de la cantidad en cada línea del resumen. */
export const SUMMARY_STOCK_MAX = 30;

/**
 * Promoción resuelta por `fn_wapi_catalogo_tienda` para un producto.
 *
 * Solo hay UNA promo por producto (prioridad producto > categoría >
 * subcategoría > global, la más reciente) y solo se aplica al precio si es
 * incondicional: sin mínimo de compra y sin medio de pago exigido.
 */
export interface PromoInfo {
  id: number;
  nombre: string | null;
  codigo: string | null;
  /** "porcentaje" | "monto" | "recargo_porcentaje" | "recargo_monto". */
  tipo: string | null;
  valor: number | null;
  minCompra: number | null;
  requiereMedioPago: boolean;
  /** Precio ya calculado por la RPC (solo para promos de descuento). */
  precioCup: number | null;
  precioUsd: number | null;
  incondicional: boolean;
}

/**
 * Datos de un producto ya resueltos y listos para pintar en el mensaje.
 *
 * El camino legacy (sin la RPC) rellena `precioUsd`, `stockTexto` y `promo`
 * con null/false y deriva `stockConocido` de si pudo leer el inventario; el
 * camino nuevo los trae de `fn_wapi_catalogo_tienda`.
 */
export interface ProdInfo {
  id: number;
  denominacion: string;
  descripcion: string | null;
  imagen: string | null;
  sku: string | null;
  categoria: string | null;
  /** Nombre de la presentación base ("Unidad", "Caja", "Paquete"…) o null. */
  presentacion: string | null;
  /** Precio de venta vigente en CUP. */
  precio: number;
  /** Precio de venta vigente en USD (informativo; el caption va en CUP). */
  precioUsd: number | null;
  /**
   * Existencias en unidad base dentro del alcance.
   * `null` = no se pudo calcular (≠ agotado).
   */
  stock: number | null;
  /** Cantidad mixta por presentación ("2 Cajas + 3 Unidades"), si la hay. */
  stockTexto: string | null;
  /** ¿Se conoce el stock? `false` = sin filas de inventario (política D8). */
  stockConocido: boolean;
  promo: PromoInfo | null;
}

/** Número defensivo: cualquier cosa que no sea finita → `null`. */
function num(value: unknown): number | null {
  if (value === null || value === undefined || value === "") return null;
  const n = Number(value);
  return Number.isFinite(n) ? n : null;
}

/**
 * Mapea UNA fila de `fn_wapi_catalogo_tienda` al `ProdInfo` que pinta el
 * caption. Devuelve `null` si la fila no trae un `id_producto` válido.
 *
 * OJO con el stock: `cantidad_base` solo es un dato cuando `stock_conocido` es
 * true. Sin filas de inventario en el alcance la RPC devuelve
 * `stock_conocido = false` y `stock_texto = null`, y eso NO es "agotado" (D8):
 * se mapea a `stock = null` para que el caption omita el semáforo.
 */
export function filaCatalogoAProdInfo(fila: any): ProdInfo | null {
  const id = num(fila?.id_producto);
  if (id == null) return null;
  const conocido = fila.stock_conocido === true;
  const textoStock = typeof fila.stock_texto === "string"
    ? fila.stock_texto.trim()
    : "";
  const promo = fila.promo_id == null ? null : {
    id: Number(fila.promo_id),
    nombre: fila.promo_nombre ?? null,
    codigo: fila.promo_codigo ?? null,
    tipo: fila.promo_tipo ?? null,
    valor: num(fila.promo_valor),
    minCompra: num(fila.promo_min_compra),
    requiereMedioPago: fila.promo_requiere_medio_pago === true,
    precioCup: num(fila.promo_precio_cup),
    precioUsd: num(fila.promo_precio_usd),
    incondicional: fila.promo_incondicional === true,
  };
  return {
    id: Math.trunc(id),
    denominacion: String(fila.denominacion ?? ""),
    descripcion: fila.descripcion ?? null,
    imagen: fila.imagen ?? null,
    sku: fila.sku ?? null,
    categoria: fila.categoria_nombre ?? null,
    presentacion: fila.presentacion_base ?? null,
    precio: num(fila.precio_cup) ?? 0,
    precioUsd: num(fila.precio_usd),
    stock: conocido ? (num(fila.cantidad_base) ?? 0) : null,
    stockTexto: textoStock.length > 0 ? textoStock : null,
    stockConocido: conocido,
    promo,
  };
}

/** Mapea la respuesta completa de la RPC, deduplicando por producto. */
export function mapearCatalogoRpc(
  filas: any[] | null | undefined,
): Map<number, ProdInfo> {
  const out = new Map<number, ProdInfo>();
  for (const fila of filas ?? []) {
    const info = filaCatalogoAProdInfo(fila);
    if (info) out.set(info.id, info);
  }
  return out;
}

export function pick<T>(arr: T[], seed: number): T {
  return arr[seed % arr.length];
}

/** Separador de miles respetando la parte decimal. */
export function withThousands(s: string): string {
  const [ent, dec] = s.split(".");
  return ent.replace(/\B(?=(\d{3})+(?!\d))/g, ",") + (dec ? `.${dec}` : "");
}

export function formatPrice(n: number): string {
  // Formato con separador de miles y sin decimales innecesarios.
  if (!Number.isFinite(n) || n <= 0) return "";
  return withThousands(n % 1 === 0 ? n.toFixed(0) : n.toFixed(2));
}

/** Cantidades: a diferencia del precio admite el 0 y decimales (fraccionables). */
export function formatQty(n: number): string {
  if (!Number.isFinite(n)) return "";
  // 2.50 → "2.5" · 2.00 → "2"
  const s = Number.isInteger(n)
    ? n.toFixed(0)
    : n.toFixed(2).replace(/0+$/, "").replace(/\.$/, "");
  return withThousands(s);
}

/**
 * Semáforo de disponibilidad: 🟢 holgado · 🟡 quedan pocas · 🔴 agotado.
 * `null` significa "no se pudo calcular el stock" → sin semáforo, para no
 * anunciar un agotado que no sabemos si es real.
 */
export function stockEmoji(stock: number | null): string {
  if (stock == null) return "";
  if (stock <= 0) return "🔴";
  if (stock <= STOCK_BAJO) return "🟡";
  return "🟢";
}

/**
 * Semáforo que se anuncia de verdad.
 *
 * D8: `stockConocido === false` (el alcance no tiene filas de inventario, p.
 * ej. un almacén vacío) NO es "agotado": se omite el semáforo. Solo un stock
 * CONOCIDO y a 0 se pinta 🔴.
 */
export function emojiDisponibilidad(p: ProdInfo): string {
  if (p.stockConocido === false) return "";
  return stockEmoji(p.stock);
}

/** Texto de cantidad del camino legacy: "24 disponibles" · "Agotado" · "". */
export function cantidadTexto(stock: number | null): string {
  if (stock == null) return "";
  if (stock <= 0) return "Agotado";
  return `${formatQty(stock)} disponibles`;
}

/**
 * Cantidad que se anuncia: el texto mixto de la RPC si viene
 * ("2 Cajas + 3 Unidades", "Agotado"), y si no el texto del camino legacy.
 * Con stock DESCONOCIDO no se anuncia cantidad (D8).
 */
export function cantidadAnunciada(p: ProdInfo): string {
  const texto = typeof p.stockTexto === "string" ? p.stockTexto.trim() : "";
  if (texto) return texto;
  if (p.stockConocido === false) return "";
  return cantidadTexto(p.stock);
}

/**
 * Recorta nombres largos para el listado del resumen. Además de leerse mejor,
 * acota la longitud de cada línea: sin esto un nombre kilométrico podría
 * empujar un bloque del resumen por encima del límite de WhatsApp (el troceo
 * nunca parte una línea por la mitad).
 */
export function shortName(s: string, max = 60): string {
  const t = String(s ?? "").trim();
  return t.length <= max ? t : `${t.slice(0, max - 1)}…`;
}

/**
 * Convierte el nombre de una categoría en hashtag estilo `#alimentos` o
 * `#aseo_personal`:
 *   - todo a minúsculas
 *   - acentos/diacríticos eliminados
 *   - espacios y separadores → `_`
 *   - todo lo que no sea [a-z0-9_] se descarta
 *   - `_` duplicados se colapsan y se recortan extremos
 * Devuelve cadena vacía si no queda nada útil.
 */
export function categoriaToHashtag(cat: string | null | undefined): string {
  if (!cat) return "";
  const slug = cat
    .normalize("NFD")
    .replace(/[\u0300-\u036f]/g, "") // quitar acentos (combining diacritics)
    .toLowerCase()
    .replace(/[\s\-\/]+/g, "_") // separadores → _
    .replace(/[^a-z0-9_]/g, "") // descartar resto
    .replace(/_+/g, "_") // colapsar __ → _
    .replace(/^_+|_+$/g, ""); // trim _
  return slug ? `#${slug}` : "";
}

// Trunca caption (WhatsApp permite máx 1024 chars en captions de imagen)
export function safeCaption(text: string): string {
  if (text.length <= 1020) return text;
  return text.slice(0, 1017) + "...";
}

/**
 * Nombre corto de la promo para la etiqueta. Si la promo no trae nombre se
 * deduce del tipo y el valor ("-10%", "-$50"); si tampoco se puede, "".
 */
export function nombrePromo(promo: PromoInfo | null | undefined): string {
  if (!promo) return "";
  const nombre = String(promo.nombre ?? "").trim();
  if (nombre) return nombre;
  const valor = promo.valor;
  if (valor == null || !(valor > 0)) return "";
  const tipo = String(promo.tipo ?? "").trim().toLowerCase();
  if (tipo === "porcentaje") return `-${formatQty(valor)}%`;
  if (tipo === "monto") {
    const monto = formatPrice(valor);
    return monto ? `-$${monto}` : "";
  }
  return "";
}

/**
 * ¿Se anuncia el precio promocional? Solo con promo INCONDICIONAL (D3) y con
 * precio promocional calculado por la RPC. Una promo condicionada (mínimo de
 * compra o medio de pago exigido) NUNCA cambia el precio: el catálogo no es
 * una compra.
 */
export function usaPrecioPromocional(p: ProdInfo): boolean {
  const promo = p.promo;
  if (!promo || promo.incondicional !== true) return false;
  return typeof promo.precioCup === "number" &&
    Number.isFinite(promo.precioCup) && promo.precioCup > 0;
}

/** Precio en CUP que se anuncia: el promocional si aplica, el vigente si no. */
export function precioAnunciado(p: ProdInfo): number {
  if (usaPrecioPromocional(p)) return Number(p.promo?.precioCup ?? 0);
  return typeof p.precio === "number" && Number.isFinite(p.precio) ? p.precio : 0;
}

/**
 * Etiqueta de la promoción SIN el icono ni la palabra "Promoción":
 *
 *   · incondicional → `10% OFF · antes $250`   (el precio ya es el promocional)
 *   · condicionada  → `Combo (mín. 3)`         (el precio NO cambia)
 *   · sin promo     → ``
 *
 * El mínimo solo se escribe cuando es un mínimo real (> 1): una promo
 * condicionada únicamente por medio de pago no lleva "(mín. 1)".
 */
export function etiquetaPromo(p: ProdInfo): string {
  const promo = p.promo;
  if (!promo) return "";
  const nombre = nombrePromo(promo);
  if (!nombre) return "";
  if (promo.incondicional === true) {
    const antes = formatPrice(p.precio);
    return antes ? `${nombre} · antes $${antes}` : nombre;
  }
  const min = promo.minCompra;
  const minimo = typeof min === "number" && Number.isFinite(min) && min > 1
    ? ` (mín. ${formatQty(min)})`
    : "";
  return `${nombre}${minimo}`;
}

/**
 * Caption del producto. Sin adornos, en este orden:
 *
 *   ✨ *Coca Cola 1L*
 *   🟢 2 Cajas + 3 Unidades
 *   💰 $225 CUP
 *   🏷️ 10% OFF · antes $250
 *   📦 Presentación: Caja
 *   #refrescos
 *
 * De la presentación se muestra SÓLO el nombre — nunca la cantidad por
 * empaque ("12 x Caja"): al cliente le importa en qué formato lo compra,
 * no cómo se contabiliza en el almacén.
 *
 * Si se pasa un `template`, se respeta y se reemplazan los placeholders
 * `{nombre}`, `{precio}`, `{categoria}`, `{sku}`, `{stock}`,
 * `{disponibilidad}` y `{presentacion}`, más los ADITIVOS del catálogo por
 * almacén: `{precio_promocional}`, `{promocion}`, `{stock_texto}` y
 * `{stock_base}`. Los antiguos conservan su significado: `{precio}` sigue
 * siendo el precio vigente (no el promocional).
 */
export function buildCaption(
  template: string | undefined,
  p: ProdInfo,
  seed: number,
): string {
  const cantidad = cantidadAnunciada(p);
  const emoji = emojiDisponibilidad(p);
  const precioStr = formatPrice(p.precio);
  const precioPromoStr = formatPrice(precioAnunciado(p));
  const tag = categoriaToHashtag(p.categoria);
  const promocion = etiquetaPromo(p);

  if (template && template.includes("{nombre}")) {
    return safeCaption(
      template
        .replaceAll("{nombre}", p.denominacion ?? "")
        // {descripcion} se rellena vacío: la política actual oculta la
        // descripción del producto en los envíos por WhatsApp (ver el
        // formato por defecto). Si el template la pide, queda en blanco.
        .replaceAll("{descripcion}", "")
        .replaceAll("{precio}", precioStr)
        // {categoria} → hashtag (#alimentos, #aseo_personal, …)
        .replaceAll("{categoria}", tag)
        .replaceAll("{sku}", p.sku ?? "")
        .replaceAll("{stock}", p.stock != null ? formatQty(p.stock) : "")
        .replaceAll("{disponibilidad}", cantidad ? `${emoji} ${cantidad}`.trim() : "")
        .replaceAll("{presentacion}", p.presentacion ?? "")
        // ── placeholders nuevos (aditivos) ──────────────────────────────
        .replaceAll(
          "{precio_promocional}",
          usaPrecioPromocional(p) ? precioPromoStr : "",
        )
        .replaceAll("{promocion}", promocion)
        .replaceAll("{stock_texto}", cantidad)
        .replaceAll("{stock_base}", p.stock != null ? formatQty(p.stock) : ""),
    );
  }

  const parts: string[] = [];
  parts.push(`${pick(PRODUCT_ICONS, seed)} *${String(p.denominacion ?? "").trim()}*`);
  if (cantidad) parts.push(emoji ? `${emoji} ${cantidad}` : cantidad);
  // El precio del anuncio es el promocional cuando la promo es incondicional.
  const precioAnuncioStr = formatPrice(precioAnunciado(p));
  if (precioAnuncioStr) parts.push(`💰 $${precioAnuncioStr} CUP`);
  if (promocion) parts.push(`🏷️ ${promocion}`);
  if (p.presentacion) parts.push(`📦 Presentación: ${p.presentacion}`);
  if (tag) parts.push(tag);

  return safeCaption(parts.join("\n"));
}

/**
 * Mensaje(s) de resumen que se manda al final de la tanda: un listado
 * compacto de nombre · cantidad/disponibilidad · precio.
 *
 *   📋 *RESUMEN DE PRODUCTOS*
 *   _12 productos · precios en CUP_
 *
 *   🟢 *Coca Cola 1L* · 2 Cajas + 3 Unidades · 💰 $225 (antes $250)
 *   🟡 *Pan Suave* · 3 disponibles · 💰 $80
 *   🔴 *Cerveza Cristal* · Agotado · 💰 $200
 *   ▪️ *Agua 5L* · 💰 $120            (stock desconocido: sin semáforo)
 *
 * Devuelve varios mensajes si el listado no cabe en uno solo (WhatsApp corta
 * los textos largos, así que troceamos por debajo de SUMMARY_MAX_CHARS).
 */
export function buildSummaryMessages(items: ProdInfo[]): string[] {
  if (items.length === 0) return [];

  const lineas = items.map((p) => {
    // "▪️" cuando no hay dato de stock: mantiene la columna alineada sin
    // afirmar una disponibilidad que no conocemos.
    const campos = [
      `${emojiDisponibilidad(p) || "▪️"} *${shortName(p.denominacion)}*`,
    ];
    // La cantidad mixta se recorta para que cada línea quepa holgada.
    const cantidad = cantidadAnunciada(p);
    if (cantidad) campos.push(shortName(cantidad, SUMMARY_STOCK_MAX));
    const precioStr = formatPrice(precioAnunciado(p));
    if (precioStr) {
      const antes = usaPrecioPromocional(p) ? formatPrice(p.precio) : "";
      campos.push(
        antes ? `💰 $${precioStr} (antes $${antes})` : `💰 $${precioStr}`,
      );
    }
    return campos.join(" · ");
  });

  const bloques: string[] = [];
  let buf: string[] = [];
  let len = 0;
  for (const linea of lineas) {
    if (buf.length > 0 && len + linea.length + 1 > SUMMARY_MAX_CHARS) {
      bloques.push(buf.join("\n"));
      buf = [];
      len = 0;
    }
    buf.push(linea);
    len += linea.length + 1;
  }
  if (buf.length > 0) bloques.push(buf.join("\n"));

  // Tope de partes: preferimos un resumen recortado y honesto a uno completo
  // que el worker no alcance a mandar entero.
  let omitidos = 0;
  if (bloques.length > SUMMARY_MAX_PARTS) {
    omitidos = bloques
      .slice(SUMMARY_MAX_PARTS)
      .reduce((acc, b) => acc + b.split("\n").length, 0);
    bloques.length = SUMMARY_MAX_PARTS;
    console.warn(
      `[wapi-caption] resumen recortado a ${SUMMARY_MAX_PARTS} mensaje(s): ` +
        `${omitidos} de ${items.length} producto(s) no se listan`,
    );
  }

  return bloques.map((cuerpo, i) => {
    const titulo = bloques.length > 1
      ? `📋 *RESUMEN DE PRODUCTOS* (${i + 1}/${bloques.length})`
      : "📋 *RESUMEN DE PRODUCTOS*";
    const pie = omitidos > 0 && i === bloques.length - 1
      ? `\n\n_… y ${omitidos} producto(s) más disponibles en tienda._`
      : "";
    return `${titulo}\n_${items.length} producto(s) · precios en CUP_\n\n${cuerpo}${pie}`;
  });
}
