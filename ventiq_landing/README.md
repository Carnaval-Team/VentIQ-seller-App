# ventiq_landing · sitio de Inventtia

Sitio estático (HTML + CSS + JS, sin build step ni framework) que presenta la empresa,
sus siete aplicaciones y todas las descargas.

## Estructura

```
ventiq_landing/
├── index.html               Home editorial (a mano)
├── descargas.html           Todos los APK en un solo lugar        ← generado
├── play/                    Fichas para Google Play (a mano)
│   ├── caja.html            Inventtia Caja
│   ├── gestion.html         Inventtia Gestión
│   ├── caja/                icono 512, feature 1024x500, capturas (PNG para Play + web/ JPG)
│   ├── gestion/             ídem
│   └── tools/
│       └── make-play-assets.py   Genera todos los assets desde las capturas del repo
├── apps/
│   ├── index.html           Índice de todas las apps              ← generado
│   ├── caja.html            Inventtia Caja (TPV)                  ← generado
│   ├── admin.html           Inventtia Gestión                     ← generado
│   ├── catalogo.html        Inventtia Catálogo                    ← generado
│   ├── flow.html            Inventtia GoReserva                   ← generado
│   ├── muevete.html         Muevete (transporte)                  ← generado
│   ├── carnaval.html        Carnaval (cliente · delivery · proveedor) ← generado
│   └── superadmin.html      Super Admin (interno)                 ← generado
├── tutorials.html · sales.html · contact.html · privacy.html
├── data-safety.html · delete-account.html · r.html
├── estadisticas.html       Datos reales del sitio                  ← generado
├── assets/
│   ├── css/
│   │   ├── premium-v3.css   Base de diseño (tokens, nav, botones, mockups)
│   │   ├── responsive.css   Correcciones responsive (móvil real)
│   │   ├── apps.css         Componentes de fichas de app y descargas
│   │   ├── stats.css        Tarjetas, barras y gráfico de estadísticas
│   │   └── fixes.css        Legibilidad de titulares (énfasis sin recortes)
│   ├── js/
│   │   ├── premium-v3.js    Nav, drawer, reveals, stack, tilt
│   │   ├── app-page.js      Barra de descarga fija + acordeón FAQ
│   │   ├── aurora-bg.js     Fondo animado del home
│   │   ├── tracking.js      Métricas del sitio → Supabase
│   │   ├── landing-stats.js Pinta las métricas (home y estadisticas.html)
│   │   └── supabase.min.js
│   └── images/              Logos, capturas y tutoriales
└── scripts/
    ├── apps.data.mjs        ← FUENTE ÚNICA: apps, precios, APK, textos
    ├── build-pages.mjs      Genera apps/*.html, descargas.html, estadisticas.html y sitemap.xml
    └── verify.mjs           Valida enlaces, HTML, CSS y APK
```

## Flujo de trabajo

```bash
# 1. Editar contenido (una sola vez, en un solo sitio)
#    scripts/apps.data.mjs  → nombre, resumen, features, precios, APK, FAQ…

# 2. Regenerar las páginas derivadas
node scripts/build-pages.mjs

# 3. Verificar antes de publicar (0 errores = listo)
node scripts/verify.mjs
```

`index.html` se edita a mano: es la home editorial. Todo lo demás sale del catálogo.
No hay dependencias: solo Node 18+ (`node:fs`, `node:path`).

## Descargas

Los APK se sirven desde el bucket público `apk` del Supabase de producción:

```
https://vsieeihstajlrdvpuooh.supabase.co/storage/v1/object/public/apk/<archivo>.apk
```

`apps.data.mjs` es la lista canónica. Estado verificado de los archivos:

| App | Archivo | Tamaño | Subido |
|---|---|---|---|
| Inventtia Caja | `inventtia caja.apk` | 95,9 MB | 2026-10-27 |
| Inventtia Gestión | `vendedor admin.apk` | 114,4 MB | 2026-10-29 |
| Inventtia Catálogo | `inventtia marketplace.apk` | 23,6 MB | 2025-12-17 |
| GoReserva | `goreservas.apk` | 79,5 MB | 2026-10-30 |
| Muevete | `muevete.apk` | 187,3 MB | 2026-11-14 |
| Carnaval | `carnaval_new.apk` | 93,0 MB | 2026-10-14 |
| Carnaval Delivery | `carnaval-delivery.apk` | 58,5 MB | 2026-10-26 |
| Carnaval Proveedores | `carnaval proveedores.apk` | 85,4 MB | 2026-02-16 |
| Super Admin | `superadmin.apk` | 69,1 MB | 2026-09-23 |

> El enlace histórico `vendedor.apk` **no existe** en el bucket (devuelve 400).
> Se sustituyó por `inventtia caja.apk`. `scripts/verify.mjs` falla si vuelve a aparecer.

Builds alternativas (`flow.apk`, `inventtia catalogo.apk`, `carnaval.apk`) se listan al
final de `descargas.html` por si soporte las pide. El APK antiguo `vendedor cuba.apk` sigue
en el bucket pero ya no se enlaza: era el mismo binario que `inventtia caja.apk`.

## Analítica del sitio

El sitio mide su propio uso y lo guarda en el Supabase de producción. Los datos
se ven en `estadisticas.html` y, resumidos, en el bloque «En números» del home.

| Pieza | Qué hace |
|---|---|
| `assets/js/tracking.js` | Registra los eventos. No depende de `supabase.min.js`. |
| `assets/js/landing-stats.js` | Pide los agregados y pinta la página y el home. |
| `assets/css/stats.css` | Estilos de las tarjetas, barras y gráfico. |
| `estadisticas.html` | Generado por `build-pages.mjs` (no editar a mano). |
| `../sql_updates/landing_analytics.sql` | Tabla, RPC de ingesta y RPC de agregados. |

**Requisito antes de desplegar:** aplicar `sql_updates/landing_analytics.sql` en
el proyecto Supabase. Sin eso, `fn_landing_track` responde 404, el home no muestra
el bloque y `estadisticas.html` muestra el aviso de error con reintento. No hay
cifras de relleno en ningún caso.

### Qué se registra

Visitas (`page_view`, una por página y sesión), secciones vistas, descargas de APK
con su app, clics a Google Play / App Store, clics a la versión web, salidas
(WhatsApp, correo, teléfono, redes), envío del formulario de contacto, scroll y
tiempo en página. También la fuente de entrada (host del referrer) y los UTM.

No se guardan IP, nombres, correos ni el texto del mensaje. El `visitante_id` es
un UUID aleatorio del navegador.

### Convenciones al tocar el HTML

- Todo enlace de descarga lleva `data-track-event="apk_download"`.
- Si el archivo del APK no está en el mapa `APK_A_SLUG` de `tracking.js`, añade
  `data-track-app="<slug>"` al enlace. En las páginas generadas lo pone
  `build-pages.mjs` solo, a partir de `APK_SLUG`.
- Las secciones con `id` se cuentan automáticamente; no hay que marcar nada.

### En local

`tracking.js` no envía nada desde `localhost`, `127.0.0.1` ni `file://`, para no
ensuciar las métricas reales. Para probar: `?analytics_debug=1` en la URL.

### Retención

`fn_landing_purgar_eventos(días)` borra lo anterior al periodo indicado (mínimo
30 días). Solo `service_role` puede llamarla; conviene programarla una vez al mes.

## Por qué existe `responsive.css`

`premium-v3.css` está escrito desktop-first y tenía cuatro fallos que rompían el
móvil de verdad, no solo "se veía raro":

1. **`.v2-eyebrow` con `width: max-content`** — el texto del hero no podía
   envolver y desbordaba el viewport a 360–390 px, arrastrando scroll horizontal.
2. **`.v2-nav-inner` sin regla móvil** — marca (132 px) + CTA "Pedir presupuesto"
   (≈170 px) + burger (40 px) + gaps no caben bajo ~700 px. Ahora el CTA vive
   solo en el drawer y la marca se reduce.
3. **`.v2-hero h1 em` con `margin-top: -25px` y `line-height: 1.45`** — pensado
   para 86 px de escritorio; a 33–42 px las líneas del titular se solapaban.
   Ahora el desplazamiento negativo se anula bajo 980 px y el titular baja de
   escala con `clamp()`.
4. **`.v2-stack-visual-phone` con `min-height: 540px`** — dejaba medio metro de
   aire en tablet y móvil; y las listas de dos columnas se apretaban bajo 560 px.

Además se añadieron: `overflow-x: clip` global (sin romper `position: sticky`),
`scroll-margin-top` para que los anchors no queden bajo el nav fijo, áreas
táctiles de 44–50 px y `text-wrap: balance` en titulares.

## Convenciones

- **Idioma**: todo el contenido en español.
- **Precios**: salen de la base de datos de Inventtia (`app_suscripciones_plan`,
  `muevete.configuracion_tarifas`). Si cambian allí, se actualizan en
  `apps.data.mjs` y se regenera.
- **APK**: siempre con `download` y `data-track-event="apk_download"` (más
  `data-track-app` si el nombre del archivo no está en el mapa de `tracking.js`).
- **Accesibilidad**: `alt` en todas las imágenes, skip-link, foco visible,
  `aria-current` en la navegación, FAQ con `<details>`.

## Publicación

Sitio estático: basta con subir la carpeta tal cual (Vercel, Netlify, Nginx,
S3…). Las rutas son relativas, así que funciona en la raíz del dominio o en
cualquier subcarpeta. `sitemap.xml` y `robots.txt` apuntan a `https://inventtia.com`.

## Fichas para Google Play (`play/`)

`play/caja.html` y `play/gestion.html` son las páginas de las dos apps que van a
Google Play. Se escriben a mano (no salen de `apps.data.mjs`) porque su contenido
es el de una ficha de tienda: capturas conformes, icono, imagen destacada y enlace
a Play. Comparten `assets/css/play.css`.

Los assets se regeneran desde las capturas reales del repo:

```bash
python play/tools/make-play-assets.py
```

Qué produce, por app, en `play/<app>/`:

| Archivo | Para qué |
|---|---|
| `icon-512.png` | Icono de la ficha (512x512, opaco) |
| `feature-1024x500.png` | Imagen destacada (sin alfa) |
| `NN-*.png` | Capturas de teléfono 1080x1920 (Play exige ratio <= 2:1; las del repo son 1080x2400) |
| `web/*.jpg` | Versión ligera de esas capturas para las páginas |

El proceso y el checklist de publicación completo están en `../PLAY-STORE.md`.