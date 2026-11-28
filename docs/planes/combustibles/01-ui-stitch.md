# UI Combustibles — pantallas Stitch y decisiones de layout

> Proyecto `projects/4232822798385486487` («VentiQ — Compras y Fondo de Inversión»), design system
> `assets/c6b06057a9464b0d89f5593a1f4a8a3b` (light only, primario `#194B8C`, Roboto Flex, radios
> 8/12). Las cuatro pantallas se generaron en `DESKTOP` (2560 px de ancho de render). Los `screenId`
> salen de la respuesta de generación, que es la fuente autoritativa; `list_screens` no es fiable en
> este proyecto (ver `13-ui-compras.md`). No revisé el HTML línea por línea: sí el resumen del
> agente y las dimensiones. El contenido de las tablas (cifras, «T-01», «Descuadre 30 L») es
> **ilustrativo**, no un contrato de datos.

| Pantalla | `screenId` | Título en Stitch | Render |
|---|---|---|---|
| A · Compra con línea de combustible | `c6392e883e324aef8d9c5515bb9da5cc` | Compras · Nueva compra | 2560×2528 |
| B · Recepción con compra | `3b775f4615594b038325cb6e4ce7274d` | Recepción de productos · Compra #A-1042 | 2560×2048 |
| C · Inventario → Combustibles | `bde9cb6f1b9c4c31b83dad214640e017` | Control de Inventario · Combustibles | 2560×2652 |
| D · Modal de isotanque | `b1fcb2a92bb54d6a8fe64936b8d21da0` | Modal Isotanque T-01 · Gasolina Especial 95 | 2560×2048 |

Recurso: `projects/4232822798385486487/screens/<screenId>`.

## Transversal

- **Se reutiliza `compras_widgets.dart`**: `panelCompras`, `tituloSeccionCompras`, `cifraCompra`,
  `chipEstadoCompra`, `pastillaCompras`, `avisoCompras`, `formatearImporteMoneda` y los cortes de
  ancho. No se añaden radios, sombras ni colores: solo `AppColors`/`colorScheme`.
- **Cifras siempre con unidad y moneda pegadas**: `1.800 L`, `2.520,00 USD`. Nunca un número suelto.
  Cantidades de combustible en la unidad base del producto (`L` si el producto está en litros).
- **Signo explícito en el detalle**: `+600 L` en verde suave, `−120 L` en rojo suave. El color no es
  el único portador del dato (regla de `13-ui-compras.md`).
- **Tipos de operación como chip, no como texto plano**: recepción verde `#065F46`, venta azul
  `#194B8C`, merma ámbar `#9A3412`. Mismo patrón que los estados de compra.
- **Un solo CTA primario por pantalla/acción**: en el modal D el primario es «Liquidar»; en C el
  primario por tarjeta es «Liquidar» y las otras tres acciones son outline/texto. Prohibido dos
  botones sólidos compitiendo.
- **El descuadre es advertencia, no error, y nunca se oculta**: recuadro ámbar `#FFFBEB`/`#F59E0B`
  con la cifra y la explicación «existencia real vs. suma de isotanques». Si es 0, no se pinta nada.
- **Nada de jerga de base de datos en la UI**: «Línea», «Recepción», «Merma», «Existencia»,
  «Liquidar». Prohibido «id_ubicacion», «origen_cambio», «FIFO» en el cuerpo; la nota de FIFO solo
  aparece como ayuda al pie del modal D, en lenguaje llano.

## A · Compra con línea de combustible

- **PC (>1024):** misma estructura que la pantalla B de `13-ui-compras.md` (70/30, panel sticky de
  360 px). El campo **Isotanque** vive **dentro de la fila del producto combustible**, debajo del
  nombre, nunca en un diálogo aparte ni en el panel derecho: el usuario asocia el tanque a esa
  línea. Borde primario, helper «Obligatorio para combustibles» y ejemplo `Ej. T-01, tanque norte`.
  Las líneas no combustibles **no** muestran el campo ni un hueco vacío.
- Estados que Stitch no condiciona y Flutter debe resolver: campo vacío con foco, campo con error
  (`Isotanque obligatorio`), y varias líneas de combustible con el mismo isotanque (permitido: es el
  mismo tanque en dos compras).
- **Tablet (600-1024):** la tarjeta compacta por línea ya existe en `compra_form_screen.dart`; el
  campo va debajo de «Costo unitario» a ancho completo. Sin scroll horizontal.
- **Móvil (<600):** una tarjeta por línea con producto, cantidad, costo, costo calculado como texto
  y el isotanque al final. El error se muestra con el texto, no solo con el borde rojo.
- **No copiar de Stitch:** el botón dice «Emitir compra» en la app (no «Emitir compra definitiva») y
  el chip de estado existente es `chipEstadoCompra`; mantener los textos reales.

## B · Recepción con compra

- **PC:** banda de contexto de la compra arriba (compra, factura, proveedor) y dos columnas: líneas a
  la izquierda, resumen sticky de 360 px a la derecha. El isotanque se muestra como **etiqueta de
  solo lectura** bajo el nombre del producto, no como input: el almacenero no lo cambia aquí, lo
  heredó de la compra.
- **Caso histórico:** compra anterior a la función → chip ámbar «Sin isotanque · compra anterior».
  No bloquea la recepción; el resumen posterior dirá «sin isotanque» y el card de combustibles lo
  mostrará como pendiente de asignar.
- **Tablet/móvil:** una tarjeta por línea; el resumen baja al final del scroll y el botón
  «Registrar recepción» pasa a barra inferior fija. La etiqueta del isotanque se mantiene en la
  tarjeta, no se colapsa.
- **No copiar de Stitch:** la banda superior de la app ya tiene su propio breadcrumb y el selector de
  compra real (`_seleccionarCompra`); no se inventa una pantalla nueva.

## C · Inventario → Combustibles

- **PC (>1024):** pestañas de Inventario con «Combustibles» al final (icono `local_gas_station`).
  Cabecera: título + selector de periodo tipo pill + «Exportar» (texto). Banda de cuatro cifras
  separadas por divisores de 1 px. Debajo, **una tarjeta por producto combustible** con micro-tabla
  de isotanques (Isotanque · Recibido · Vendido · Mermado · Existencia · Valor) y fila de total.
  Barra de acciones al pie de cada tarjeta, alineada a la derecha: `Detalle` (texto), `Mermar`
  (outline), `Recibir más` (outline), `Liquidar` (primario).
- **Estado vacío por producto:** icono de tanque, «Sin recepciones registradas», helper «Registra una
  compra con isotanque para empezar a controlar este combustible», acciones deshabilitadas con
  candado y motivo escrito al lado. Nunca un botón deshabilitado mudo.
- **Descuadre:** recuadro ámbar bajo la tabla con la cifra y enlace «Ver detalle». Con descuadre 0 no
  aparece. Es el único sitio donde se permite ámbar dentro de la tarjeta.
- **Tablet (600-1024):** se oculta la columna `Valor` de la micro-tabla (pasa al pie del isotanque) y
  las cuatro cifras se agrupan 2×2.
- **Móvil (<600):** una tarjeta por **isotanque** (no por producto), con las cinco cifras en dos
  columnas, y el nombre del producto como cabecera de sección. Las cuatro acciones pasan a `⋯` salvo
  «Liquidar», que se queda visible.
- **No copiar de Stitch:** el render inventa «Liquidado hasta 31/10» en una pastilla; en la app esa
  pastilla solo aparece si hay liquidación real de ese producto.

## D · Modal de isotanque

- **PC:** diálogo de 760 px sobre la pantalla C. Cabecera con icono, título
  «Isotanque <X> · <Producto>», pastilla `Activo`, cuatro mini-cifras y bloque «Liquidación» con
  última liquidación / pendiente y CTA «Liquidar isotanque». Debajo, «Operaciones» con filtro
  segmentado y tabla Fecha · Tipo · Cantidad · Operación · Autor. Pie con `Cerrar`, `Mermar`,
  `Recibir más`, `Liquidar`.
- **Regla de honestidad:** el bloque «Liquidación» **no** muestra una cifra de pendiente inventada;
  si no hay ventas pendientes del isotanque, dice «Nada pendiente de liquidar en este periodo» y el
  CTA queda deshabilitado con esa razón escrita.
- **Nota FIFO:** al pie, en 11 px gris, «Las ventas se asignan por orden de llegada. Lo liquidado
  aquí no vuelve a contarse en la liquidación global.». Es la única frase que explica el modelo y va
  siempre, también en móvil.
- **Móvil:** el modal pasa a `showModalBottomSheet` a pantalla completa; la tabla de operaciones usa
  dos líneas por fila (fecha+tipo / cantidad+operación) para no hacer scroll horizontal.

## Lo que no se generó

- **Recibir más** y **Mermar** como formularios propios: se resolvieron como acciones descritas
  dentro del modal D; sus diálogos concretos se implementan con los componentes existentes
  (`Dialog` + `TextField` + validación), sin pantalla nueva de Stitch.
- **Liquidación por isotanque** reutiliza el asistente de `fdi_liquidacion_dialog.dart`; no se generó
  una pantalla aparte para no duplicar el wizard de reparto.
- **Móvil y tablet** no se generaron por separado: son las decisiones de arriba, a implementar con
  `LayoutBuilder`, como en el resto del módulo.