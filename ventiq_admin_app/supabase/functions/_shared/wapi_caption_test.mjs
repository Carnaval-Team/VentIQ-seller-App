#!/usr/bin/env node
// =============================================================================
//  Pruebas del formato del mensaje de difusión (`_shared/wapi_caption.ts`).
//
//  No hay `deno` en este entorno, así que el módulo se escribió sin `Deno.env`
//  ni supabase-js y se prueba con el type-stripping nativo de Node (v22.18+ ya
//  lo trae activado por defecto; el flag sigue siendo válido y explícito):
//
//    node --experimental-strip-types \
//      ventiq_admin_app/supabase/functions/_shared/wapi_caption_test.mjs
//
//  Cubre: precio normal, promo de porcentaje, promo de monto, promo
//  condicionada, stock desconocido (D8), stock mixto por presentación (D2),
//  fallback legacy sin `stockTexto` y los placeholders (viejos y nuevos).
// =============================================================================

import assert from "node:assert/strict";
import { test } from "node:test";

import {
  buildCaption,
  buildSummaryMessages,
  cantidadAnunciada,
  etiquetaPromo,
  filaCatalogoAProdInfo,
  formatPrice,
  formatQty,
  mapearCatalogoRpc,
  precioAnunciado,
  SUMMARY_MAX_CHARS,
  usaPrecioPromocional,
} from "./wapi_caption.ts";

// ─────────────────────────────────────────────────────────────────────────────
//  Helpers de fixture
// ─────────────────────────────────────────────────────────────────────────────

/** Producto con el camino NUEVO (datos de `fn_wapi_catalogo_tienda`). */
function prod(over = {}) {
  return {
    id: 42,
    denominacion: "Coca Cola 1L",
    descripcion: null,
    imagen: "https://cdn.test/coca.jpg",
    sku: "CC-1L",
    categoria: "Refrescos",
    presentacion: "Caja",
    precio: 250,
    precioUsd: 1.25,
    stock: 24,
    stockTexto: null,
    stockConocido: true,
    promo: null,
    ...over,
  };
}

/** Producto del camino LEGACY (`loadProductInfoLegacy`, sin RPC). */
function prodLegacy(over = {}) {
  // El legacy no tiene precioUsd/stockTexto/promo y deriva stockConocido de si
  // pudo leer el inventario (`stock != null`).
  return prod({ precioUsd: null, stockTexto: null, promo: null, ...over });
}

function promo(over = {}) {
  return {
    id: 7,
    nombre: "10% OFF",
    codigo: "P10",
    tipo: "porcentaje",
    valor: 10,
    minCompra: null,
    requiereMedioPago: false,
    precioCup: 225,
    precioUsd: 1.12,
    incondicional: true,
    ...over,
  };
}

const SEED = 0; // PRODUCT_ICONS[0] = ✨
const lineas = (texto) => texto.split("\n");

// ─────────────────────────────────────────────────────────────────────────────
//  1 · Precio normal (sin promo)
// ─────────────────────────────────────────────────────────────────────────────
test("precio normal: CUP con separador de miles y sin línea de promo", () => {
  const caption = buildCaption(undefined, prod({ precio: 1250 }), SEED);
  assert.equal(
    caption,
    [
      "✨ *Coca Cola 1L*",
      "🟢 24 disponibles",
      "💰 $1,250 CUP",
      "📦 Presentación: Caja",
      "#refrescos",
    ].join("\n"),
  );
  assert.equal(caption.includes("🏷️"), false);
  assert.equal(usaPrecioPromocional(prod({ precio: 1250 })), false);
});

test("precio normal: precio 0 no se anuncia (no se inventa un $0)", () => {
  const caption = buildCaption(undefined, prod({ precio: 0 }), SEED);
  assert.equal(caption.includes("💰"), false);
  assert.equal(formatPrice(0), "");
  assert.equal(formatPrice(NaN), "");
});

test("formatQty: enteros, fraccionarios y miles", () => {
  assert.equal(formatQty(2.5), "2.5");
  assert.equal(formatQty(2), "2");
  assert.equal(formatQty(1500), "1,500");
  assert.equal(formatQty(null), "");
});

// ─────────────────────────────────────────────────────────────────────────────
//  2 · Promo de porcentaje (incondicional → cambia el precio)
// ─────────────────────────────────────────────────────────────────────────────
test("promo % incondicional: precio promocional + 'antes' con el vigente", () => {
  const p = prod({ promo: promo() });
  assert.equal(usaPrecioPromocional(p), true);
  assert.equal(precioAnunciado(p), 225);
  assert.equal(etiquetaPromo(p), "10% OFF · antes $250");
  const caption = buildCaption(undefined, p, SEED);
  assert.ok(caption.includes("💰 $225 CUP"), caption);
  assert.ok(caption.includes("🏷️ 10% OFF · antes $250"), caption);
  assert.equal(caption.includes("💰 $250"), false);
});

test("promo % sin nombre: la etiqueta deduce '-N%'", () => {
  const p = prod({ promo: promo({ nombre: null, valor: 15, precioCup: 212.5 }) });
  assert.equal(etiquetaPromo(p), "-15% · antes $250");
  assert.ok(buildCaption(undefined, p, SEED).includes("💰 $212.50 CUP"));
});

// ─────────────────────────────────────────────────────────────────────────────
//  3 · Promo de monto (incondicional → cambia el precio)
// ─────────────────────────────────────────────────────────────────────────────
test("promo monto incondicional: precio rebajado + etiqueta '-$N'", () => {
  const p = prod({
    promo: promo({
      nombre: null,
      tipo: "monto",
      valor: 50,
      precioCup: 200,
      precioUsd: 1,
    }),
  });
  assert.equal(precioAnunciado(p), 200);
  assert.equal(etiquetaPromo(p), "-$50 · antes $250");
  const caption = buildCaption(undefined, p, SEED);
  assert.ok(caption.includes("💰 $200 CUP"), caption);
  assert.ok(caption.includes("🏷️ -$50 · antes $250"), caption);
});

test("promo sin precio promocional calculado NO cambia el precio", () => {
  // La RPC solo rellena promo_precio_* para promos de descuento; si viniera
  // null, el caption no debe anunciar $0.
  const p = prod({ promo: promo({ precioCup: null }) });
  assert.equal(usaPrecioPromocional(p), false);
  assert.equal(precioAnunciado(p), 250);
  assert.ok(buildCaption(undefined, p, SEED).includes("💰 $250 CUP"));
});

// ─────────────────────────────────────────────────────────────────────────────
//  4 · Promo condicionada (D3: etiqueta, nunca precio)
// ─────────────────────────────────────────────────────────────────────────────
test("promo condicionada por mínimo: etiqueta con 'mín.' y precio intacto", () => {
  const p = prod({
    promo: promo({
      nombre: "Combo 3x2",
      tipo: "porcentaje",
      valor: 20,
      minCompra: 3,
      precioCup: 200,
      incondicional: false,
    }),
  });
  assert.equal(usaPrecioPromocional(p), false);
  assert.equal(precioAnunciado(p), 250);
  assert.equal(etiquetaPromo(p), "Combo 3x2 (mín. 3)");
  const caption = buildCaption(undefined, p, SEED);
  assert.ok(caption.includes("💰 $250 CUP"), caption);
  assert.ok(caption.includes("🏷️ Combo 3x2 (mín. 3)"), caption);
  assert.equal(caption.includes("$200"), false);
});

test("promo condicionada solo por medio de pago: sin '(mín. 1)'", () => {
  const p = prod({
    promo: promo({
      nombre: "Transferencia",
      minCompra: 1,
      requiereMedioPago: true,
      incondicional: false,
    }),
  });
  assert.equal(etiquetaPromo(p), "Transferencia");
  assert.ok(buildCaption(undefined, p, SEED).includes("💰 $250 CUP"));
});

// ─────────────────────────────────────────────────────────────────────────────
//  5 · Stock desconocido (D8: sin semáforo, sin cantidad)
// ─────────────────────────────────────────────────────────────────────────────
test("stock desconocido: ni semáforo ni cantidad ni 'Agotado'", () => {
  const p = prod({ stock: null, stockConocido: false, stockTexto: null });
  assert.equal(cantidadAnunciada(p), "");
  const caption = buildCaption(undefined, p, SEED);
  assert.equal(
    caption,
    ["✨ *Coca Cola 1L*", "💰 $250 CUP", "📦 Presentación: Caja", "#refrescos"]
      .join("\n"),
  );
  for (const emoji of ["🟢", "🟡", "🔴", "Agotado"]) {
    assert.equal(caption.includes(emoji), false, `no debe aparecer ${emoji}`);
  }
  // En el resumen queda el marcador neutro "▪️".
  const [msg] = buildSummaryMessages([p]);
  assert.ok(msg.includes("▪️ *Coca Cola 1L*"), msg);
});

test("stock conocido y agotado: 🔴 Agotado (sí se anuncia)", () => {
  const p = prod({ stock: 0, stockConocido: true, stockTexto: "Agotado" });
  const caption = buildCaption(undefined, p, SEED);
  assert.ok(caption.includes("🔴 Agotado"), caption);
});

// ─────────────────────────────────────────────────────────────────────────────
//  6 · Stock mixto por presentación (D2)
// ─────────────────────────────────────────────────────────────────────────────
test("stock mixto: el caption usa el texto de la RPC, no la suma cruda", () => {
  const p = prod({ stock: 15, stockTexto: "2 Cajas + 3 Unidades" });
  assert.equal(cantidadAnunciada(p), "2 Cajas + 3 Unidades");
  const caption = buildCaption(undefined, p, SEED);
  assert.ok(caption.includes("🟢 2 Cajas + 3 Unidades"), caption);
  // No aparece el equivalente base suelto en el caption.
  assert.equal(caption.includes("15 disponibles"), false);
});

test("stock mixto: semáforo por cantidad_base, no por el texto", () => {
  const bajo = prod({ stock: 3, stockTexto: "1 Caja + 1 Unidad" });
  assert.ok(buildCaption(undefined, bajo, SEED).includes("🟡 1 Caja + 1 Unidad"));
  const agotado = prod({ stock: 0, stockTexto: "Agotado" });
  assert.ok(buildCaption(undefined, agotado, SEED).includes("🔴 Agotado"));
});

test("stock mixto: en el resumen se recorta a 30 caracteres", () => {
  const largo = "12 Cajas grandes + 34 Unidades sueltas + 5 Paquetes";
  const [msg] = buildSummaryMessages([prod({ stockTexto: largo })]);
  const linea = msg.split("\n").find((l) => l.includes("Coca Cola 1L"));
  assert.ok(linea, msg);
  const trozo = linea.split(" · ")[1];
  assert.ok(trozo.length <= 30, `recorte: "${trozo}" (${trozo.length})`);
  assert.ok(trozo.endsWith("…"), trozo);
});

// ─────────────────────────────────────────────────────────────────────────────
//  7 · Fallback legacy (sin stockTexto)
// ─────────────────────────────────────────────────────────────────────────────
test("legacy sin stockTexto: conserva 'N disponibles' / 'Agotado'", () => {
  assert.equal(
    cantidadAnunciada(prodLegacy({ stock: 24 })),
    "24 disponibles",
  );
  assert.equal(cantidadAnunciada(prodLegacy({ stock: 3 })), "3 disponibles");
  assert.equal(cantidadAnunciada(prodLegacy({ stock: 0 })), "Agotado");
  assert.equal(cantidadAnunciada(prodLegacy({ stock: null })), "");

  const caption = buildCaption(undefined, prodLegacy({ stock: 24 }), SEED);
  assert.equal(
    caption,
    [
      "✨ *Coca Cola 1L*",
      "🟢 24 disponibles",
      "💰 $250 CUP",
      "📦 Presentación: Caja",
      "#refrescos",
    ].join("\n"),
  );
  assert.equal(buildCaption(undefined, prodLegacy({ stock: 3 }), SEED).includes("🟡"), true);
  assert.equal(buildCaption(undefined, prodLegacy({ stock: 0 }), SEED).includes("🔴 Agotado"), true);
  // legacy sin inventario legible → stock null → sin semáforo (política de siempre)
  const sinStock = buildCaption(undefined, prodLegacy({ stock: null }), SEED);
  // El flag `u` es imprescindible: sin él la clase se parte en sustitutos
  // UTF-16 y "💰" (D83D DCB0) casaría con el sustituto alto de "🟢".
  assert.equal(/[🟢🟡🔴]/u.test(sinStock), false, sinStock);
});

test("legacy: el resumen mantiene el formato de siempre", () => {
  const [msg] = buildSummaryMessages([prodLegacy({ stock: 24 })]);
  assert.ok(msg.includes("🟢 *Coca Cola 1L* · 24 disponibles · 💰 $250"), msg);
});

// ─────────────────────────────────────────────────────────────────────────────
//  8 · Placeholders
// ─────────────────────────────────────────────────────────────────────────────
test("placeholders viejos: conservan su significado", () => {
  const tpl = "{nombre}|{precio}|{categoria}|{sku}|{stock}|{disponibilidad}|{presentacion}";
  const p = prod({ promo: promo() }); // hay promo incondicional
  const out = buildCaption(tpl, p, SEED);
  assert.equal(
    out,
    // {precio} sigue siendo el VIGENTE, no el promocional (aditivo, no cambio).
    "Coca Cola 1L|250|#refrescos|CC-1L|24|🟢 24 disponibles|Caja",
  );
});

test("placeholders nuevos: precio_promocional, promocion, stock_texto, stock_base", () => {
  const tpl = "{nombre}|promo={precio_promocional}|etq={promocion}|txt={stock_texto}|base={stock_base}";
  const p = prod({
    stock: 15,
    stockTexto: "2 Cajas + 3 Unidades",
    promo: promo(),
  });
  assert.equal(
    buildCaption(tpl, p, SEED),
    "Coca Cola 1L|promo=225|etq=10% OFF · antes $250|txt=2 Cajas + 3 Unidades|base=15",
  );
});

test("placeholders nuevos con promo condicionada: precio_promocional vacío", () => {
  const tpl = "{nombre}|promo={precio_promocional}|etq={promocion}|txt={stock_texto}";
  const p = prod({
    promo: promo({ incondicional: false, minCompra: 3, nombre: "Combo" }),
  });
  assert.equal(buildCaption(tpl, p, SEED), "Coca Cola 1L|promo=|etq=Combo (mín. 3)|txt=24 disponibles");
});

test("placeholders sin promo y stock desconocido: quedan vacíos", () => {
  const tpl = "{nombre}|{precio_promocional}|{promocion}|{stock_texto}|{stock_base}|{disponibilidad}";
  const p = prod({ stock: null, stockConocido: false, stockTexto: null, promo: null });
  assert.equal(buildCaption(tpl, p, SEED), "Coca Cola 1L|||||");
});

test("template sin {nombre} se ignora y se usa el caption por defecto", () => {
  const caption = buildCaption("texto suelto sin placeholder", prod(), SEED);
  assert.ok(caption.startsWith("✨ *Coca Cola 1L*"), caption);
});

// ─────────────────────────────────────────────────────────────────────────────
//  Resumen
// ─────────────────────────────────────────────────────────────────────────────
test("resumen con promo incondicional: '(antes $<regular>)'", () => {
  const [msg] = buildSummaryMessages([prod({ promo: promo() })]);
  assert.ok(msg.includes("🟢 *Coca Cola 1L* · 24 disponibles · 💰 $225 (antes $250)"), msg);
});

test("resumen respeta SUMMARY_MAX_CHARS y trocea sin partir líneas", () => {
  const items = Array.from({ length: 160 }, (_, i) =>
    prod({
      id: i,
      denominacion: `Producto número ${i} con un nombre razonablemente largo`,
      stockTexto: "2 Cajas + 3 Unidades",
    })
  );
  const mensajes = buildSummaryMessages(items);
  assert.ok(mensajes.length > 1, "con 160 productos no cabe en un mensaje");
  for (const m of mensajes) {
    assert.ok(m.length <= SUMMARY_MAX_CHARS + 200, `bloque de ${m.length} chars`);
    assert.ok(m.startsWith("📋 *RESUMEN DE PRODUCTOS*"), m.slice(0, 40));
  }
  // Ninguna línea queda partida: todas las de cuerpo tienen el separador.
  for (const m of mensajes) {
    for (const l of lineas(m).slice(3)) {
      if (l.trim() === "" || l.startsWith("_… y ")) continue;
      assert.ok(l.includes(" · "), `línea sin formato: ${l}`);
    }
  }
});

test("resumen sin items devuelve vacío", () => {
  assert.deepEqual(buildSummaryMessages([]), []);
});

test("resumen largo: recorta a SUMMARY_MAX_PARTS y avisa de los omitidos", () => {
  const items = Array.from({ length: 900 }, (_, i) =>
    prod({ id: i, denominacion: `Producto ${i}`, stockTexto: "1 Caja" })
  );
  const mensajes = buildSummaryMessages(items);
  assert.equal(mensajes.length, 6);
  assert.ok(mensajes[5].includes("_… y "), mensajes[5].slice(-120));
  assert.ok(mensajes[5].includes("producto(s) más disponibles en tienda."));
});

// ─────────────────────────────────────────────────────────────────────────────
//  9 · Fila de `fn_wapi_catalogo_tienda` → ProdInfo
//
//  Este bloque es el CONTRATO con la fase 1: si una columna de la RPC cambia
//  de nombre, estos tests fallan (los campos quedarían a null/0).
// ─────────────────────────────────────────────────────────────────────────────

/**
 * Fila con TODAS las columnas del contrato de `fn_wapi_catalogo_tienda`,
 * en el orden en que las documenta el plan.
 */
function filaRpc(over = {}) {
  return {
    id_producto: 42,
    sku: "CC-1L",
    denominacion: "Coca Cola 1L",
    descripcion: "Refresco de cola",
    imagen: "https://cdn.test/coca.jpg",
    id_categoria: 3,
    categoria_nombre: "Refrescos",
    id_subcategoria: 9,
    subcategoria_nombre: "Colas",
    presentacion_base: "Caja",
    precio_cup: 250,
    precio_usd: 1.25,
    promo_id: 7,
    promo_nombre: "10% OFF",
    promo_codigo: "P10",
    promo_tipo: "porcentaje",
    promo_valor: 10,
    promo_min_compra: null,
    promo_requiere_medio_pago: false,
    promo_precio_cup: 225,
    promo_precio_usd: 1.12,
    promo_incondicional: true,
    cantidad: 15,
    cantidad_base: 15,
    stock_texto: "2 Cajas + 3 Unidades",
    stock_desglose: [],
    stock_conocido: true,
    tiene_stock: true,
    total_count: 134,
    ...over,
  };
}

test("fila de la RPC: mapea TODAS las columnas del contrato", () => {
  const info = filaCatalogoAProdInfo(filaRpc());
  assert.deepEqual(info, {
    id: 42,
    denominacion: "Coca Cola 1L",
    descripcion: "Refresco de cola",
    imagen: "https://cdn.test/coca.jpg",
    sku: "CC-1L",
    categoria: "Refrescos",
    presentacion: "Caja",
    precio: 250,
    precioUsd: 1.25,
    stock: 15,
    stockTexto: "2 Cajas + 3 Unidades",
    stockConocido: true,
    promo: {
      id: 7,
      nombre: "10% OFF",
      codigo: "P10",
      tipo: "porcentaje",
      valor: 10,
      minCompra: null,
      requiereMedioPago: false,
      precioCup: 225,
      precioUsd: 1.12,
      incondicional: true,
    },
  });
});

test("fila de la RPC sin promo: promo null (y no un objeto vacío)", () => {
  const info = filaCatalogoAProdInfo(filaRpc({
    promo_id: null,
    promo_nombre: null,
    promo_codigo: null,
    promo_tipo: null,
    promo_valor: null,
    promo_min_compra: null,
    promo_requiere_medio_pago: null,
    promo_precio_cup: null,
    promo_precio_usd: null,
    promo_incondicional: null,
  }));
  assert.equal(info.promo, null);
  assert.equal(usaPrecioPromocional(info), false);
  assert.equal(etiquetaPromo(info), "");
});

test("fila de la RPC con stock DESCONOCIDO: stock null y sin texto", () => {
  const info = filaCatalogoAProdInfo(filaRpc({
    cantidad: null,
    cantidad_base: null,
    stock_texto: null,
    stock_desglose: [],
    stock_conocido: false,
    tiene_stock: false,
  }));
  assert.equal(info.stock, null);
  assert.equal(info.stockConocido, false);
  assert.equal(info.stockTexto, null);
  assert.equal(cantidadAnunciada(info), "");
  assert.equal(buildCaption(undefined, info, SEED).includes("🔴"), false);
});

test("fila de la RPC con stock 0 conocido: 🔴 Agotado", () => {
  const info = filaCatalogoAProdInfo(filaRpc({
    cantidad: 0,
    cantidad_base: 0,
    stock_texto: "Agotado",
    tiene_stock: false,
  }));
  assert.equal(info.stock, 0);
  assert.ok(buildCaption(undefined, info, SEED).includes("🔴 Agotado"));
});

test("fila de la RPC sin id_producto válido se descarta", () => {
  assert.equal(filaCatalogoAProdInfo(filaRpc({ id_producto: null })), null);
  assert.equal(filaCatalogoAProdInfo(filaRpc({ id_producto: "x" })), null);
});

test("mapearCatalogoRpc: indexa por id y tolera null", () => {
  assert.equal(mapearCatalogoRpc(null).size, 0);
  const mapa = mapearCatalogoRpc([
    filaRpc({ id_producto: 1 }),
    filaRpc({ id_producto: 2 }),
    filaRpc({ id_producto: 2 }),
  ]);
  assert.deepEqual([...mapa.keys()], [1, 2]);
});

test("extremo a extremo: fila de la RPC → caption con cantidad mixta y promo", () => {
  const info = filaCatalogoAProdInfo(filaRpc());
  assert.equal(
    buildCaption(undefined, info, SEED),
    [
      "✨ *Coca Cola 1L*",
      "🟢 2 Cajas + 3 Unidades",
      "💰 $225 CUP",
      "🏷️ 10% OFF · antes $250",
      "📦 Presentación: Caja",
      "#refrescos",
    ].join("\n"),
  );
});

// ─────────────────────────────────────────────────────────────────────────────
//  10 · Fila REAL de newa (tienda 42) — con los tipos que devuelve PostgREST
//
//  Copiada de `select * from fn_wapi_catalogo_tienda(42, null, null,
//  array[27,26], null, null, false, false, 50, 0)` con una promo de porcentaje
//  incondicional (F2-P1) sobre el producto 26. Los NUMERIC llegan como
//  STRINGS ("2000.00", "1.000000"): el mapeo tiene que aguantarlo.
// ─────────────────────────────────────────────────────────────────────────────

const FILA_NEWA_26 = {
  id_producto: 26,
  sku: "cable-auxiliar-3-5-mm-de-excelente-calidad",
  denominacion: "🎧 ¡Cable Auxiliar 3.5 mm de Excelente Calidad!",
  descripcion: "\n✅ Compatible con celulares, laptops, bocinas y equipos de audio.",
  imagen:
    "https://img2.elyerromenu.com/images/coca-family-shop/cable-auxiliar/img.webp",
  id_categoria: 17,
  categoria_nombre: "TECNOLOGÍA Y EQUIPOS ELÉCTRICOS",
  id_subcategoria: null,
  subcategoria_nombre: null,
  presentacion_base: "Unidad",
  precio_cup: "2000.00",
  precio_usd: null,
  promo_id: 15,
  promo_nombre: "10% OFF fase2",
  promo_codigo: "F2-P1",
  promo_tipo: "porcentaje",
  promo_valor: "10",
  promo_min_compra: null,
  promo_requiere_medio_pago: false,
  promo_precio_cup: "1800",
  promo_precio_usd: null,
  promo_incondicional: true,
  cantidad: "1",
  cantidad_base: "1.000000",
  stock_texto: "1 Unidad",
  stock_desglose: [
    {
      nivel: 1,
      nombre: "Unidad",
      es_base: true,
      cantidad: 1,
      factor_rel: 1,
      sku_codigo: "UNI",
      id_presentacion: 28,
      equivalente_base: 1,
    },
  ],
  stock_conocido: true,
  tiene_stock: true,
  total_count: 2,
};

test("fila REAL de newa: NUMERIC como string, promo incondicional y 🟡", () => {
  const info = filaCatalogoAProdInfo(FILA_NEWA_26);
  assert.equal(info.precio, 2000);
  assert.equal(info.stock, 1);
  assert.equal(
    buildCaption(undefined, info, SEED),
    [
      "✨ *🎧 ¡Cable Auxiliar 3.5 mm de Excelente Calidad!*",
      "🟡 1 Unidad",
      "💰 $1,800 CUP",
      "🏷️ 10% OFF fase2 · antes $2,000",
      "📦 Presentación: Unidad",
      "#tecnologia_y_equipos_electricos",
    ].join("\n"),
  );
  const [resumen] = buildSummaryMessages([info]);
  assert.ok(
    resumen.includes(
      "🟡 *🎧 ¡Cable Auxiliar 3.5 mm de Excelente Calidad!* · 1 Unidad · " +
        "💰 $1,800 (antes $2,000)",
    ),
    resumen,
  );
});

test("fila REAL de newa sin stock conocido: cantidad_base 0 pero stock_conocido=false", () => {
  // Copiada de la tienda 42 (producto 30): sin filas de inventario la RPC
  // devuelve cantidad_base 0 y stock_texto null. Anunciarlo como "Agotado"
  // sería mentir (D8).
  const info = filaCatalogoAProdInfo({
    id_producto: 30,
    sku: "esponja-rectangular",
    denominacion: "✨ Esponja rectangular para maquillaje ✨⬜️",
    descripcion: null,
    imagen: "https://img2.elyerromenu.com/images/coca-family-shop/esponja.webp",
    id_categoria: 19,
    categoria_nombre: "💄✨ Bases, Rubores & Esponjas Faciales ✨💄",
    id_subcategoria: null,
    subcategoria_nombre: null,
    presentacion_base: "Unidad",
    precio_cup: "150.00",
    precio_usd: null,
    promo_id: null,
    promo_nombre: null,
    promo_codigo: null,
    promo_tipo: null,
    promo_valor: null,
    promo_min_compra: null,
    promo_requiere_medio_pago: null,
    promo_precio_cup: null,
    promo_precio_usd: null,
    promo_incondicional: false,
    cantidad: "0",
    cantidad_base: "0",
    stock_texto: null,
    stock_desglose: [],
    stock_conocido: false,
    tiene_stock: false,
    total_count: 1,
  });
  assert.equal(info.stock, null);
  assert.equal(info.promo, null);
  const caption = buildCaption(undefined, info, SEED);
  assert.equal(
    caption,
    [
      "✨ *✨ Esponja rectangular para maquillaje ✨⬜️*",
      "💰 $150 CUP",
      "📦 Presentación: Unidad",
      "#bases_rubores_esponjas_faciales",
    ].join("\n"),
  );
  assert.equal(/[🟢🟡🔴]/u.test(caption), false, caption);
  assert.equal(caption.includes("Agotado"), false);
});
