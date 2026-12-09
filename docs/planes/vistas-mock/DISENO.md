# Diseño de referencia — Marketing, CRM y Finanzas

Generado en Stitch el 2026-12-08 para la fase 1 de [`PLAN.md`](./PLAN.md).

- **Proyecto:** `projects/102087088115154037` — https://stitch.withgoogle.com/projects/102087088115154037
- **Design system:** `assets/18343659088526877228` — "Inventtia Gestión — Escritorio"
- **Dispositivo:** DESKTOP. Los mockups se dibujan a 1440 px de ancho sobre lienzo 2560×2048; el
  layout útil es 1440×900.

## Cómo obtener los activos

La única vía de descarga es `download_file` del MCP de Stitch (la URL directa pide credenciales).
Los archivos no se guardan en el repo para no inflar el contexto de las fases siguientes: se
re-descargan con el id cuando se implemente cada pantalla.

| Pantalla | Screen id | Screenshot | HTML |
|---|---|---|---|
| Marketing | `d27bf3cab0194122b8f8fdf175ca0b20` | `files/1b47b7e723204c3780cbfc7151f40773` | `files/aea57946b5a6442ebfdea7c3316e6a61` |
| Campañas | `b41c43623bf8422e8787c6418dc0178e` | `files/8951d55da6d94319bcf567fb1198ae86` | `files/a5d89c369d25485f999cb2b653611e43` |
| CRM Empresarial | `12309811499f4428b1b5525d712f54d7` | `files/24e3904a7fe7467f982d56b05ec51459` | `files/f3e77105c12d4b1e9b36f5d16b952993` |
| Finanzas | `e01fb10614da47deba3f17b126c5bb43` | `files/8c57919f6c2d4845a227fa7de3db3fed` | `files/b2b66d23c722405ca84ca3b55b576d55` |

## Tokens (idénticos a `.dsh/skills/ventiq-dashboard-ui.md` y `app_colors.dart`)

| Rol | Valor |
|---|---|
| Primario | `#194B8C` (`AppColors.primary`) |
| Primario oscuro / hover | `#123A6B` |
| Canvas | `#F8F9FA` (`AppColors.background`) |
| Superficie | `#FFFFFF` |
| Borde hairline | `#E5E7EB` |
| Texto principal / secundario / claro | `#1F2937` / `#6B7280` / `#9CA3AF` |
| Éxito / aviso / error / info | `#10B981` / `#FF6B35` / `#DC2626` / `#4A90E2` |
| Radios | tarjeta 12, control 8-10, chip 6, barra 4 |
| Sombra | `0 1px 3px rgba(31,41,55,0.06)` |

Tipografía: Roboto Flex. Jerarquía usada: título de página 22/600, título de panel 16/600,
cuerpo 13/400, etiqueta 11/600 mayúsculas con `letter-spacing 0.02em`, cifra KPI 24/700 con
`fontFeatures: tabularFigures`.

## Shell común

Barra superior blanca de 64 px, borde inferior hairline: marca "Inventtia Gestión" a la izquierda en
primario, título de la sección al centro, a la derecha selector de tienda y botón de menú. El menú
abre el `endDrawer` existente (`openEndDrawer`), no un drawer izquierdo: el mockup lo dibuja a la
derecha a propósito.

## Componentes Flutter a crear en las fases 2–5

Nada de esto existe hoy como widget reutilizable; se crea una vez en
`lib/widgets/admin_ui/` y se usa en las cuatro pantallas.

| Componente | Contrato | Se usa en |
|---|---|---|
| `AdminPageHeader` | título 22, subtítulo 13 gris, acciones a la derecha | las 4 |
| `PanelSeccion` | tarjeta blanca, borde hairline, radio 12, cabecera 16 + subtítulo + acciones, **separador de 1px** antes del contenido | las 4 |
| `KpiCard` | acento de 2 px como hijo (nunca borde de color), etiqueta 11 mayúsculas, valor 24 tabular, nota 11 gris | Marketing, Campañas, CRM, Finanzas |
| `EstadoVacio` | icono 26 gris, título 13 semibold, texto 12 gris, acción opcional | Campañas, CRM, Finanzas |
| `TablaDensa` | cabecera 11 mayúsculas gris, filas 48 px, separadores hairline, columna de acciones fija | Campañas, Finanzas |
| `ChipEstado` | punto 8 px + texto 11, fondo al 12 % del color del estado | Campañas, Finanzas |
| `SelectorPeriodo` / `SelectorMoneda` | pastillas 8-10 px con `minimumSize: Size(0,28)` (nunca `Container(alignment:)` dentro de `Wrap`) | Finanzas |

## Marketing (`d27bf3…`)

- 3 KPI con valor `—` y nota "Sin datos del periodo". No se inventan cifras.
- Panel **Módulos**: grid 3×2 con Promociones, Campañas, Comunicaciones, Segmentos, Fidelización,
  Análisis. Icono en cuadro tintado al 12 %, título 14, descripción 12, chevron. **Sin métricas
  dentro**: el grid es navegación, no un dashboard.
- Panel **Actividad reciente**: 3 filas esqueleto + "Sin actividad todavía" + enlace "Ver todo".
- La tarjeta "Análisis" navega a `/analytics` (no a `/marketing-analytics`, que no existe).

## Campañas (`b41c43…`)

- 4 KPI: Total, Activas, Programadas, Finalizadas; el valor se calcula sobre la lista cargada.
- Barra de filtros: búsqueda, tipo, estado, rango, Limpiar/Aplicar.
- Tabla: NOMBRE, TIPO, INICIO, FIN, PRESUPUESTO, ESTADO, acciones. Estado vacío con CTA.
- Nunca pintar `presupuesto_usado`, `alcance`, `conversiones` ni `roi`: no existen en
  `app_mkt_campanas`. Si se quieren, salen de `metricas` y se etiquetan como tales.

## CRM Empresarial (`123098…`)

- 4 KPI: clientes totales, clientes activos, proveedores activos, ticket promedio.
- Columna izquierda 2/3: **Últimas interacciones** desde `InteraccionesService`; estado vacío real.
- Columna derecha 1/3: **Accesos rápidos** a Clientes, Proveedores, Relaciones, Interacciones.
  Relaciones → `/relationships`; Interacciones → `/interacciones-clientes`.
- Panel inferior **Salud de relaciones**: 3 métricas con barra al 0 % y nota "Se calcula con las
  compras y ventas del periodo". Nada de "+12 %" decorativo.
- **Fuera**: pestaña "Oportunidades" y cualquier feed inventado.

## Finanzas (`e01fb1…`)

- Cabecera: periodo, moneda (CUP/USD **nunca sumados**) y "Nuevo gasto".
- **Estado de resultados**: 5 columnas — Ingresos, Costo de ventas, Gastos, Utilidad neta, Margen.
  Cada una con su nota "Sin movimientos" cuando no hay dato.
- **Ventas y gastos por día**: ejes dibujados, sin línea si no hay serie. Prohibido inventar una
  curva de ejemplo.
- **Alertas**: contador 0 y estado vacío explicativo.
- **Gastos por centro de costo**: tabla con presupuesto/real/variación/estado; fila vacía honesta.
- La pestaña de proyecciones (fase 5) mantiene la separación hecho/estimado que fija el plan.

## Lo que se descartó de las propuestas de Stitch

- Cifras y nombres de ejemplo ("Black Friday 2024", "Cliente Premium SA", "+12 %"): el mockup se
  diseñó en estado vacío para que implementarlo con datos reales no obligue a rediseñar.
- Sección "Oportunidades" del CRM (no hay tabla).
- Serie de gráfico decorativa y donas con datos ficticios.
- Ilustraciones y fondos: el admin es denso y sobrio, no una landing.

## Aprobación pendiente

Este archivo y los 4 mockups están listos para revisión. La fase 2 no empieza hasta que se apruebe
(o se pidan cambios) el lenguaje visual de Marketing; CRM y Finanzas lo reutilizan.
