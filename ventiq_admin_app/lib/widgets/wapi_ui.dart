import 'dart:ui' show FontFeature;

import 'package:flutter/material.dart';

import '../config/app_colors.dart';

/// ============================================================================
///  Primitivas visuales del módulo "Notificación a Clientes".
///
///  Sale del sistema de diseño que se generó en Stitch
///  (`assets/3909949151734930491`, "Inventtia Gestión · Operaciones") y de la
///  receta de tarjetas del admin: **el acento va como hijo**, nunca como borde
///  no uniforme con `borderRadius` (eso lanza un assert en build y la tarjeta
///  queda en blanco, y `dart analyze` no lo ve).
///
///  Por qué un archivo aparte: la pantalla tiene ~3 200 líneas y repetía la
///  misma decoración de tarjeta catorce veces con tres sombras distintas. Aquí
///  hay una sola fuente de verdad para radio, borde, sombra y jerarquía de
///  texto, y así el portado del resto de vistas de Stitch no vuelve a inventar
///  colores.
/// ============================================================================
class WapiTokens {
  WapiTokens._();

  static const Color primario = AppColors.primary;
  static const Color canvas = AppColors.background;
  static const Color superficie = Colors.white;
  static const Color borde = AppColors.border;

  static const Color textoPrimario = AppColors.textPrimary;
  static const Color textoSecundario = AppColors.textSecondary;
  static const Color textoTenue = AppColors.textLight;

  static const Color exito = AppColors.success;
  static const Color aviso = AppColors.warning;
  static const Color info = AppColors.info;

  /// El rojo de `AppColors.error` es `Colors.red` (muy saturado para texto
  /// pequeño). El diseño usa este.
  static const Color error = Color(0xFFDC2626);

  static const double radioTarjeta = 12;
  static const double radioControl = 10;
  static const double radioChip = 6;
  static const double altoBoton = 44;

  static const EdgeInsets paddingTarjeta = EdgeInsets.fromLTRB(14, 12, 14, 12);
  static const EdgeInsets paddingPagina = EdgeInsets.all(16);

  static BoxShadow get sombra => BoxShadow(
        color: const Color(0xFF1F2937).withValues(alpha: 0.06),
        blurRadius: 3,
        offset: const Offset(0, 1),
      );

  /// Todos los números del módulo van con cifras tabulares: si no, los
  /// contadores de "12 de 40" bailan al actualizarse cada 8 segundos.
  static const List<FontFeature> tabular = [FontFeature.tabularFigures()];
}

/// Tarjeta base. [acento] pinta la barra superior de 2 px del color del estado.
class WapiCard extends StatelessWidget {
  const WapiCard({
    super.key,
    required this.child,
    this.acento,
    this.padding = WapiTokens.paddingTarjeta,
    this.onTap,
  });

  final Widget child;
  final Color? acento;
  final EdgeInsets padding;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final contenido = Container(
      decoration: BoxDecoration(
        color: WapiTokens.superficie,
        borderRadius: BorderRadius.circular(WapiTokens.radioTarjeta),
        border: Border.all(color: WapiTokens.borde),
        boxShadow: [WapiTokens.sombra],
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (acento != null) Container(height: 2, color: acento),
          Padding(padding: padding, child: child),
        ],
      ),
    );
    if (onTap == null) return contenido;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(WapiTokens.radioTarjeta),
      child: contenido,
    );
  }
}

/// Pastilla de estado: punto + texto, con el fondo tintado del estado.
///
/// El texto NO usa el color puro del estado (verde `#10B981` sobre blanco da
/// ~2.5:1 y no pasa AA en 11 px): se oscurece un 25 % manteniendo el tono.
class WapiChip extends StatelessWidget {
  const WapiChip({
    super.key,
    required this.texto,
    required this.color,
    this.icono,
    this.conPunto = true,
  });

  final String texto;
  final Color color;
  final IconData? icono;
  final bool conPunto;

  @override
  Widget build(BuildContext context) {
    final tinta = Color.lerp(color, Colors.black, 0.25) ?? color;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(WapiTokens.radioChip),
        border: Border.all(color: color.withValues(alpha: 0.25)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (conPunto)
            Container(
              width: 6,
              height: 6,
              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            )
          else if (icono != null)
            Icon(icono, size: 12, color: tinta),
          if (conPunto || icono != null) const SizedBox(width: 5),
          Text(
            texto,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: tinta,
              height: 1.2,
            ),
          ),
        ],
      ),
    );
  }
}

/// KPI: etiqueta en mayúsculas, cifra grande tabular y delta opcional.
class WapiKpi extends StatelessWidget {
  const WapiKpi({
    super.key,
    required this.etiqueta,
    required this.valor,
    this.delta,
    this.colorValor,
    this.icono,
  });

  final String etiqueta;
  final String valor;
  final String? delta;
  final Color? colorValor;
  final IconData? icono;

  @override
  Widget build(BuildContext context) {
    return WapiCard(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  etiqueta.toUpperCase(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.6,
                    color: WapiTokens.textoTenue,
                  ),
                ),
              ),
              if (icono != null)
                Icon(icono, size: 14, color: WapiTokens.textoTenue),
            ],
          ),
          const SizedBox(height: 6),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              valor,
              maxLines: 1,
              style: TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.w700,
                height: 1.1,
                color: colorValor ?? WapiTokens.textoPrimario,
                fontFeatures: WapiTokens.tabular,
              ),
            ),
          ),
          if (delta != null) ...[
            const SizedBox(height: 4),
            Text(
              delta!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 10.5,
                color: WapiTokens.textoSecundario,
                fontFeatures: WapiTokens.tabular,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Barra de progreso con contador a la derecha ("36 de 40").
class WapiProgreso extends StatelessWidget {
  const WapiProgreso({
    super.key,
    required this.valor,
    required this.color,
    this.etiqueta,
  });

  /// 0..1.
  final double valor;
  final Color color;
  final String? etiqueta;

  @override
  Widget build(BuildContext context) {
    final v = valor.isFinite ? valor.clamp(0.0, 1.0) : 0.0;
    return Row(
      children: [
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: v,
              minHeight: 6,
              backgroundColor: WapiTokens.borde,
              valueColor: AlwaysStoppedAnimation<Color>(color),
            ),
          ),
        ),
        if (etiqueta != null) ...[
          const SizedBox(width: 10),
          Text(
            etiqueta!,
            style: const TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: WapiTokens.textoSecundario,
              fontFeatures: WapiTokens.tabular,
            ),
          ),
        ],
      ],
    );
  }
}

/// Cabecera de sección: icono tintado, título y subtítulo con elipsis.
///
/// La elipsis importa: con dos acciones a la derecha el subtítulo se partía en
/// tres líneas y descolocaba la sección entera.
class WapiSeccionHeader extends StatelessWidget {
  const WapiSeccionHeader({
    super.key,
    required this.titulo,
    this.subtitulo,
    this.icono,
    this.accion,
  });

  final String titulo;
  final String? subtitulo;
  final IconData? icono;
  final Widget? accion;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (icono != null) ...[
          Container(
            width: 28,
            height: 28,
            decoration: BoxDecoration(
              color: WapiTokens.primario.withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(icono, size: 16, color: WapiTokens.primario),
          ),
          const SizedBox(width: 10),
        ],
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                titulo,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: WapiTokens.textoPrimario,
                ),
              ),
              if (subtitulo != null)
                Text(
                  subtitulo!,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 11.5,
                    color: WapiTokens.textoSecundario,
                    height: 1.3,
                  ),
                ),
            ],
          ),
        ),
        if (accion != null) accion!,
      ],
    );
  }
}

/// Estado vacío accionable. Nunca una pantalla en blanco.
class WapiEstadoVacio extends StatelessWidget {
  const WapiEstadoVacio({
    super.key,
    required this.icono,
    required this.titulo,
    required this.cuerpo,
    this.accion,
    this.pasos = const [],
  });

  final IconData icono;
  final String titulo;
  final String cuerpo;
  final Widget? accion;

  /// Pasos numerados opcionales ("1. Abre WhatsApp…").
  final List<String> pasos;

  @override
  Widget build(BuildContext context) {
    return WapiCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: WapiTokens.borde.withValues(alpha: 0.55),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(icono, size: 22, color: WapiTokens.textoSecundario),
          ),
          const SizedBox(height: 12),
          Text(
            titulo,
            style: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: WapiTokens.textoPrimario,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            cuerpo,
            style: const TextStyle(
              fontSize: 12.5,
              height: 1.45,
              color: WapiTokens.textoSecundario,
            ),
          ),
          if (pasos.isNotEmpty) ...[
            const SizedBox(height: 10),
            for (var i = 0; i < pasos.length; i++)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${i + 1}.',
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: WapiTokens.primario,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        pasos[i],
                        style: const TextStyle(
                          fontSize: 12,
                          height: 1.35,
                          color: WapiTokens.textoSecundario,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
          ],
          if (accion != null) ...[
            const SizedBox(height: 12),
            accion!,
          ],
        ],
      ),
    );
  }
}

/// Tira de fallo de UNA sección, con reintentar.
///
/// Sustituye al `_ErrorState` de pantalla completa cuando sólo falló una parte:
/// el resto de la sección sigue mostrando los datos que ya tenía.
class WapiTiraFallo extends StatelessWidget {
  const WapiTiraFallo({
    super.key,
    required this.titulo,
    required this.cuerpo,
    this.onReintentar,
    this.detalle,
    this.color = WapiTokens.aviso,
    this.icono = Icons.cloud_off_rounded,
  });

  final String titulo;
  final String cuerpo;
  final VoidCallback? onReintentar;

  /// Texto técnico. Se muestra en un desplegable para no asustar.
  final String? detalle;
  final Color color;
  final IconData icono;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(WapiTokens.radioTarjeta),
        border: Border.all(color: color.withValues(alpha: 0.25)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icono, size: 18, color: color),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      titulo,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: Color.lerp(color, Colors.black, 0.25),
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      cuerpo,
                      style: const TextStyle(
                        fontSize: 12,
                        height: 1.4,
                        color: WapiTokens.textoSecundario,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (onReintentar != null || detalle != null) ...[
            const SizedBox(height: 6),
            // Wrap y no Row: dos botones de ancho intrínseco desbordan a 320 px
            // con textScale alto.
            Wrap(
              spacing: 4,
              children: [
                if (onReintentar != null)
                  TextButton(
                    onPressed: onReintentar,
                    style: TextButton.styleFrom(
                      minimumSize: const Size(0, 32),
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    child: const Text('Reintentar'),
                  ),
                if (detalle != null)
                  TextButton(
                    onPressed: () => showDialog<void>(
                      context: context,
                      builder: (c) => AlertDialog(
                        title: const Text('Detalle técnico'),
                        content: SingleChildScrollView(
                          child: SelectableText(
                            detalle!,
                            style: const TextStyle(
                              fontSize: 12,
                              fontFamily: 'monospace',
                              color: WapiTokens.textoSecundario,
                            ),
                          ),
                        ),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(c),
                            child: const Text('Cerrar'),
                          ),
                        ],
                      ),
                    ),
                    style: TextButton.styleFrom(
                      minimumSize: const Size(0, 32),
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    child: const Text('Detalle técnico'),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
