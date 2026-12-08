import 'package:flutter/material.dart';

import '../models/wapi_envio_tanda.dart';
import 'wapi_ui.dart';

/// ============================================================================
///  Bloque "centro de control" del módulo: el veredicto de la pantalla.
///
///  Portado del diseño de Stitch (`Centro de control · Notificación a
///  Clientes`, screen `7a390a1d3ae84195894d318d82335056`). Responde en dos
///  segundos a la única pregunta que trae el usuario: **¿está funcionando?**
///
///  El widget no habla con Supabase: recibe datos ya resueltos. Por eso se puede
///  probar a 390 px sin red y sin mocks.
/// ============================================================================

/// Totales del día. Se calcula desde las tandas que ya están en memoria, así
/// que no añade ni una consulta.
class WapiResumenHoy {
  const WapiResumenHoy({
    required this.mensajes,
    required this.entregados,
    required this.pendientes,
    required this.fallidos,
  });

  final int mensajes;
  final int entregados;
  final int pendientes;
  final int fallidos;

  static const WapiResumenHoy vacio = WapiResumenHoy(
    mensajes: 0,
    entregados: 0,
    pendientes: 0,
    fallidos: 0,
  );

  /// Porcentaje 0..100, o `null` si hoy no se intentó ningún mensaje (evita el
  /// "0 %" engañoso de un día sin actividad).
  int? get porcentajeEntregado =>
      mensajes == 0 ? null : ((entregados / mensajes) * 100).round();

  String get entregadosTexto {
    final p = porcentajeEntregado;
    return p == null ? '—' : '$p %';
  }

  /// Suma las tandas iniciadas el mismo día que [ahora] (hora local).
  factory WapiResumenHoy.desdeTandas(
    List<WapiEnvioTanda> tandas, {
    DateTime? ahora,
  }) {
    final ref = (ahora ?? DateTime.now()).toLocal();
    var msg = 0, ok = 0, pend = 0, fall = 0;
    for (final t in tandas) {
      final inicio = t.inicio.toLocal();
      if (inicio.year != ref.year ||
          inicio.month != ref.month ||
          inicio.day != ref.day) {
        continue;
      }
      msg += t.total;
      ok += t.enviados;
      pend += t.pendientes;
      fall += t.fallidos;
    }
    return WapiResumenHoy(
      mensajes: msg,
      entregados: ok,
      pendientes: pend,
      fallidos: fall,
    );
  }

  /// "hace 2 min" / "hace 3 h" / "hace 2 d". Sin dependencias de intl.
  static String hace(DateTime cuando, {DateTime? ahora}) {
    final ref = ahora ?? DateTime.now();
    final d = ref.difference(cuando);
    if (d.inSeconds < 60) return 'hace un momento';
    if (d.inMinutes < 60) return 'hace ${d.inMinutes} min';
    if (d.inHours < 24) return 'hace ${d.inHours} h';
    return 'hace ${d.inDays} d';
  }
}

/// Tarjeta hero del bot: quién es, si puede enviar y cuándo se supo de él.
class WapiHeroBot extends StatelessWidget {
  const WapiHeroBot({
    super.key,
    required this.nombre,
    required this.estadoLabel,
    required this.estadoColor,
    this.telefono,
    this.ultimaSenal,
    this.vinculado = false,
    this.onSalud,
  });

  final String nombre;
  final String estadoLabel;
  final Color estadoColor;
  final String? telefono;
  final DateTime? ultimaSenal;
  final bool vinculado;
  final VoidCallback? onSalud;

  String get _inicial {
    final t = nombre.trim();
    return t.isEmpty ? '?' : t.characters.first.toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    final cuando = ultimaSenal == null
        ? null
        : 'Última señal ${WapiResumenHoy.hace(ultimaSenal!)}';

    return WapiCard(
      acento: estadoColor,
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 44,
                height: 44,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: estadoColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  _inicial,
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    color: Color.lerp(estadoColor, Colors.black, 0.25),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      nombre,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w600,
                        color: WapiTokens.textoPrimario,
                      ),
                    ),
                    if (telefono != null && telefono!.isNotEmpty) ...[
                      const SizedBox(height: 1),
                      Text(
                        telefono!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12.5,
                          color: WapiTokens.textoSecundario,
                          fontFeatures: WapiTokens.tabular,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (onSalud != null)
                TextButton(
                  onPressed: onSalud,
                  style: TextButton.styleFrom(
                    minimumSize: const Size(0, 32),
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: const Text(
                    'Salud',
                    style: TextStyle(fontSize: 12.5),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 10),
          // Wrap: a 390 px con textScale alto, el chip y la señal no caben en
          // una sola línea y un Row reventaría con overflow.
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              WapiChip(texto: estadoLabel, color: estadoColor),
              if (!vinculado)
                const WapiChip(
                  texto: 'Sin vincular',
                  color: WapiTokens.textoSecundario,
                  conPunto: false,
                  icono: Icons.qr_code_2,
                ),
              if (cuando != null)
                Text(
                  cuando,
                  style: const TextStyle(
                    fontSize: 11.5,
                    color: WapiTokens.textoTenue,
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Cuatro KPIs del día: mensajes, % entregado, en cola y fallidos.
class WapiKpiGrid extends StatelessWidget {
  const WapiKpiGrid({
    super.key,
    required this.resumen,
    this.columnas = 2,
  });

  final WapiResumenHoy resumen;

  /// 2 en móvil (rejilla 2×2), 4 en escritorio.
  final int columnas;

  List<Widget> _kpis() => [
        WapiKpi(
          etiqueta: 'Mensajes hoy',
          valor: '${resumen.mensajes}',
          icono: Icons.send_outlined,
        ),
        WapiKpi(
          etiqueta: 'Entregados',
          valor: resumen.entregadosTexto,
          icono: Icons.check_circle_outline,
          colorValor: resumen.porcentajeEntregado == null
              ? WapiTokens.textoTenue
              : WapiTokens.exito,
        ),
        WapiKpi(
          etiqueta: 'En cola',
          valor: '${resumen.pendientes}',
          icono: Icons.schedule_outlined,
          colorValor: resumen.pendientes > 0
              ? WapiTokens.aviso
              : WapiTokens.textoPrimario,
        ),
        WapiKpi(
          etiqueta: 'Fallidos',
          valor: '${resumen.fallidos}',
          icono: Icons.error_outline,
          colorValor: resumen.fallidos > 0
              ? WapiTokens.error
              : WapiTokens.textoPrimario,
        ),
      ];

  @override
  Widget build(BuildContext context) {
    final items = _kpis();
    const gap = 8.0;

    if (columnas >= 4) {
      return Row(
        children: [
          for (var i = 0; i < items.length; i++) ...[
            Expanded(child: items[i]),
            if (i < items.length - 1) const SizedBox(width: gap),
          ],
        ],
      );
    }

    return Column(
      children: [
        Row(
          children: [
            Expanded(child: items[0]),
            const SizedBox(width: gap),
            Expanded(child: items[1]),
          ],
        ),
        const SizedBox(height: gap),
        Row(
          children: [
            Expanded(child: items[2]),
            const SizedBox(width: gap),
            Expanded(child: items[3]),
          ],
        ),
      ],
    );
  }
}
