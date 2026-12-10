import 'dart:ui' show FontFeature;

import 'package:flutter/material.dart';

import '../../config/app_colors.dart';
import '../../models/pendientes.dart';
import 'resumen_calculos.dart';

/// Cifra monetaria del resumen: `1,234.50` con separador de miles.
String cifraMoneda(double valor) {
  final negativo = valor < 0;
  final texto = valor.abs().toStringAsFixed(2);
  final partes = texto.split('.');
  final entero = partes.first;
  final buffer = StringBuffer();
  for (var i = 0; i < entero.length; i++) {
    if (i > 0 && (entero.length - i) % 3 == 0) buffer.write(',');
    buffer.write(entero[i]);
  }
  return '${negativo ? '-' : ''}$buffer.${partes.last}';
}

/// Tarjeta de KPI del resumen.
///
/// El acento es un [Container] hijo y no un `Border` asimétrico: un borde no
/// uniforme con `borderRadius` revienta el `BoxDecoration` en runtime.
class ResumenKpiCard extends StatelessWidget {
  const ResumenKpiCard({
    super.key,
    required this.label,
    required this.value,
    required this.icon,
    required this.accent,
    this.subtitle,
    this.valorMoneda,
    this.cargando = false,
    this.error,
    this.onReintentar,
    this.onTap,
    this.compact = false,
  });

  final String label;
  final String value;
  final IconData icon;
  final Color accent;
  final String? subtitle;

  /// Código de moneda que acompaña a la cifra grande (`USD`), si lo hay.
  final String? valorMoneda;
  final bool cargando;
  final String? error;
  final VoidCallback? onReintentar;
  final VoidCallback? onTap;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final contenido = Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.border),
        boxShadow: const [
          BoxShadow(
            color: Color(0x141F2937),
            blurRadius: 6,
            offset: Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(height: 3, color: accent),
          Padding(
            padding: EdgeInsets.fromLTRB(
              compact ? 14 : 18,
              compact ? 12 : 16,
              compact ? 12 : 16,
              compact ? 12 : 16,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        label.toUpperCase(),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                          letterSpacing: 0.5,
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ),
                    Icon(icon, size: compact ? 14 : 16, color: accent),
                  ],
                ),
                const SizedBox(height: 8),
                _valor(compact),
                if (subtitle != null) ...[
                  const SizedBox(height: 4),
                  Text(
                    subtitle!,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 11.5,
                      color: AppColors.textSecondary,
                      height: 1.25,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );

    if (onTap == null) return contenido;
    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: contenido,
      ),
    );
  }

  Widget _valor(bool compact) {
    if (error != null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            kSinDato,
            style: TextStyle(
              fontSize: compact ? 20 : 24,
              fontWeight: FontWeight.w700,
              color: AppColors.textLight,
            ),
          ),
          TextButton(
            onPressed: onReintentar,
            style: TextButton.styleFrom(
              minimumSize: const Size(0, 28),
              padding: EdgeInsets.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: const Text('Reintentar', style: TextStyle(fontSize: 11.5)),
          ),
        ],
      );
    }
    if (cargando) {
      return SizedBox(
        height: compact ? 24 : 30,
        child: const Align(
          alignment: Alignment.centerLeft,
          child: SizedBox(
            width: 14,
            height: 14,
            child: CircularProgressIndicator(strokeWidth: 1.6),
          ),
        ),
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        Flexible(
          child: Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: compact ? 22 : 26,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.6,
              color: AppColors.textPrimary,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
        if (valorMoneda != null && valorMoneda!.isNotEmpty) ...[
          const SizedBox(width: 5),
          Text(
            valorMoneda!,
            style: const TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: AppColors.textSecondary,
            ),
          ),
        ],
      ],
    );
  }
}

/// Acción rápida del resumen (mismo lenguaje que el resumen de inventario).
class ResumenQuickAction extends StatelessWidget {
  const ResumenQuickAction({
    super.key,
    required this.label,
    required this.icon,
    required this.color,
    required this.onTap,
    this.badge,
    this.compact = false,
  });

  final String label;
  final IconData icon;
  final Color color;
  final VoidCallback onTap;

  /// Conteo de apoyo; `null` (o 0) deja la acción sin badge.
  final int? badge;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final muestraBadge = badge != null && badge! > 0;
    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: AppColors.border),
          ),
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 8 : 12,
            vertical: compact ? 8 : 10,
          ),
          child: Row(
            children: [
              SizedBox(
                width: 30,
                height: 30,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Container(
                      width: 30,
                      height: 30,
                      decoration: BoxDecoration(
                        color: color.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Icon(icon, size: 17, color: color),
                    ),
                    if (muestraBadge)
                      Positioned(
                        right: -5,
                        top: -5,
                        child: Container(
                          constraints: const BoxConstraints(minWidth: 16),
                          height: 16,
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          decoration: BoxDecoration(
                            color: color,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: Colors.white, width: 1.5),
                          ),
                          alignment: Alignment.center,
                          child: Text(
                            badge! > 99 ? '99+' : '$badge',
                            style: const TextStyle(
                              fontSize: 9,
                              fontWeight: FontWeight.w700,
                              color: Colors.white,
                              height: 1,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  label,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: compact ? 11 : 11.5,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textPrimary,
                    height: 1.2,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Bloque blanco del resumen: título, subtítulo y contenido.
class ResumenSeccion extends StatelessWidget {
  const ResumenSeccion({
    super.key,
    required this.titulo,
    this.subtitulo,
    this.accion,
    required this.child,
    this.compact = false,
  });

  final String titulo;
  final String? subtitulo;
  final Widget? accion;
  final Widget child;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.border),
      ),
      padding: EdgeInsets.fromLTRB(
        compact ? 12 : 18,
        compact ? 12 : 16,
        compact ? 12 : 18,
        compact ? 10 : 14,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      titulo,
                      style: TextStyle(
                        fontSize: compact ? 13 : 14,
                        fontWeight: FontWeight.w600,
                        letterSpacing: -0.1,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    if (subtitulo != null) ...[
                      const SizedBox(height: 2),
                      Text(
                        subtitulo!,
                        style: const TextStyle(
                          fontSize: 11,
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (accion != null) accion!,
            ],
          ),
          SizedBox(height: compact ? 10 : 14),
          child,
        ],
      ),
    );
  }
}

/// Estado vacío/error homogéneo para un bloque del resumen.
class ResumenEstado extends StatelessWidget {
  const ResumenEstado({
    super.key,
    required this.texto,
    this.onReintentar,
    this.alto = 72,
  });

  final String texto;
  final VoidCallback? onReintentar;
  final double alto;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: alto,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              texto,
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 12,
                color: AppColors.textSecondary,
              ),
            ),
            if (onReintentar != null)
              TextButton(
                onPressed: onReintentar,
                style: TextButton.styleFrom(
                  minimumSize: const Size(0, 28),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: const Text('Reintentar', style: TextStyle(fontSize: 11.5)),
              ),
          ],
        ),
      ),
    );
  }
}

/// Tabla compacta de pendientes de recepción más antiguos.
///
/// Se desplaza en horizontal por debajo de 720 px en vez de comprimir las
/// columnas de cifras hasta hacerlas ilegibles.
class ResumenTablaPendientes extends StatelessWidget {
  const ResumenTablaPendientes({
    super.key,
    required this.filas,
    this.compact = false,
  });

  final List<PendienteCompra> filas;
  final bool compact;

  static const double _anchoMinimo = 720;

  @override
  Widget build(BuildContext context) {
    final tabla = SizedBox(
      width: _anchoMinimo,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          _cabecera(),
          const Divider(height: 1, color: AppColors.border),
          for (var i = 0; i < filas.length; i++) ...[
            _fila(filas[i]),
            if (i != filas.length - 1)
              const Divider(height: 1, color: AppColors.border),
          ],
        ],
      ),
    );

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: tabla,
    );
  }

  Widget _cabecera() {
    const estilo = TextStyle(
      fontSize: 10,
      fontWeight: FontWeight.w600,
      letterSpacing: 0.4,
      color: AppColors.textSecondary,
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: const [
          SizedBox(width: 92, child: Text('COMPRA', style: estilo)),
          Expanded(flex: 3, child: Text('PROVEEDOR', style: estilo)),
          SizedBox(
            width: 82,
            child: Text('ANTIGÜEDAD', style: estilo),
          ),
          SizedBox(
            width: 100,
            child: Text(
              'PEDIDO',
              textAlign: TextAlign.right,
              style: estilo,
            ),
          ),
          SizedBox(
            width: 100,
            child: Text(
              'RECIBIDO',
              textAlign: TextAlign.right,
              style: estilo,
            ),
          ),
          SizedBox(
            width: 110,
            child: Text(
              'PENDIENTE',
              textAlign: TextAlign.right,
              style: estilo,
            ),
          ),
        ],
      ),
    );
  }

  Widget _fila(PendienteCompra c) {
    final moneda = monedaNormalizada(c.moneda);
    const estiloCifra = TextStyle(
      fontSize: 12,
      fontWeight: FontWeight.w600,
      color: AppColors.textPrimary,
      fontFeatures: [FontFeature.tabularFigures()],
    );

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 9),
      child: Row(
        children: [
          SizedBox(
            width: 92,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '#${c.numeroCompra}',
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textPrimary,
                  ),
                ),
                Text(
                  moneda,
                  style: const TextStyle(
                    fontSize: 9.5,
                    color: AppColors.textLight,
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            flex: 3,
            child: Text(
              (c.proveedor ?? '').trim().isEmpty
                  ? kSinDato
                  : c.proveedor!.trim(),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12, color: AppColors.textPrimary),
            ),
          ),
          SizedBox(width: 82, child: _chipAntiguedad(c.diasSinMovimiento)),
          SizedBox(
            width: 100,
            child: Text(
              cifraMoneda(c.montoTotal),
              textAlign: TextAlign.right,
              style: estiloCifra,
            ),
          ),
          SizedBox(
            width: 100,
            child: Text(
              cifraMoneda(c.montoTotal - c.montoPendiente),
              textAlign: TextAlign.right,
              style: estiloCifra.copyWith(color: AppColors.textSecondary),
            ),
          ),
          SizedBox(
            width: 110,
            child: Text(
              cifraMoneda(c.montoPendiente),
              textAlign: TextAlign.right,
              style: estiloCifra,
            ),
          ),
        ],
      ),
    );
  }

  Widget _chipAntiguedad(int dias) {
    final Color fondo;
    final Color texto;
    if (dias >= 30) {
      fondo = const Color(0xFFFEE2E2);
      texto = const Color(0xFFB91C1C);
    } else if (dias >= 7) {
      fondo = const Color(0xFFFFF7ED);
      texto = const Color(0xFF9A3412);
    } else {
      fondo = const Color(0xFFEFF6FF);
      texto = AppColors.primary;
    }

    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
        decoration: BoxDecoration(
          color: fondo,
          borderRadius: BorderRadius.circular(4),
        ),
        child: Text(
          '$dias ${dias == 1 ? 'día' : 'días'}',
          style: TextStyle(
            fontSize: 10.5,
            fontWeight: FontWeight.w600,
            color: texto,
          ),
        ),
      ),
    );
  }
}
