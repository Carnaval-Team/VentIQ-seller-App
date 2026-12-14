// Pantalla de bloqueo por actualización obligatoria del TPV (F5a).
//
// Plan: tasks/plan_listas_precios_tpv.md §4.5 (D16) · casos §7.4 (G1).
// La decide `MandatoryUpdateGate`; aquí solo está la UI.
//
// La pantalla no tiene «Más tarde», no se cierra con el botón atrás
// (`PopScope(canPop: false)`) y su única acción es «Descargar». Las ventas
// pendientes se siguen subiendo: la cola (`AutoSyncService`) no depende de
// esta pantalla.

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../services/update_service.dart';
import '../theme/ventiq_home_theme.dart';

/// Abre la URL de descarga del APK probando los modos de `url_launcher`.
///
/// Devuelve `false` si no se pudo abrir ningún modo; quien llama decide qué
/// mostrar (la pantalla deja la URL visible para copiarla).
Future<bool> abrirDescargaActualizacion({String? urlDescarga}) async {
  final url = Uri.parse(
    (urlDescarga != null && urlDescarga.isNotEmpty)
        ? urlDescarga
        : UpdateService.downloadUrl,
  );

  try {
    if (await launchUrl(url, mode: LaunchMode.externalApplication)) {
      return true;
    }
  } catch (e) {
    print('❌ Descarga (externalApplication) falló: $e');
  }

  try {
    if (await launchUrl(url, mode: LaunchMode.inAppWebView)) {
      return true;
    }
  } catch (e) {
    print('❌ Descarga (inAppWebView) falló: $e');
  }

  try {
    if (await launchUrl(url)) {
      return true;
    }
  } catch (e) {
    print('❌ Descarga (default) falló: $e');
  }

  return false;
}

/// Aviso de una actualización **opcional**: se puede seguir trabajando.
///
/// El intervalo de 3 h lo controla `MandatoryUpdateGate.reclamarAvisoOpcional`,
/// no este diálogo.
Future<void> mostrarDialogoActualizacionOpcional(
  BuildContext context, {
  String? versionActual,
  String? versionDisponible,
  String? urlDescarga,
}) {
  return showDialog<void>(
    context: context,
    barrierDismissible: true,
    builder:
        (dialogContext) => AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.system_update, color: VentiqHomeTheme.primary),
              SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Nueva Versión Disponible',
                  style: TextStyle(fontSize: 16),
                  overflow: TextOverflow.ellipsis,
                  maxLines: 1,
                ),
              ),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (versionDisponible != null)
                Text('Nueva versión disponible: $versionDisponible'),
              if (versionActual != null)
                Text('Versión actual: $versionActual'),
              const SizedBox(height: 16),
              const Text(
                'Se recomienda actualizar para obtener las últimas mejoras y '
                'correcciones.',
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Más tarde'),
            ),
            ElevatedButton(
              onPressed: () async {
                final abierto = await abrirDescargaActualizacion(
                  urlDescarga: urlDescarga,
                );
                if (!dialogContext.mounted) return;
                if (abierto) {
                  Navigator.of(dialogContext).pop();
                  ScaffoldMessenger.of(dialogContext).showSnackBar(
                    const SnackBar(
                      content: Text(
                        '📱 Descarga iniciada - Instala la nueva versión',
                      ),
                      duration: Duration(seconds: 4),
                    ),
                  );
                } else {
                  await mostrarDialogoDescargaManual(
                    dialogContext,
                    urlDescarga: urlDescarga,
                  );
                }
              },
              style: ElevatedButton.styleFrom(
                backgroundColor: VentiqHomeTheme.primary,
                foregroundColor: Colors.white,
              ),
              child: const Text('Descargar'),
            ),
          ],
        ),
  );
}

/// Respaldo cuando el enlace no se pudo abrir: deja la URL para copiarla.
Future<void> mostrarDialogoDescargaManual(
  BuildContext context, {
  String? urlDescarga,
}) {
  final url =
      (urlDescarga != null && urlDescarga.isNotEmpty)
          ? urlDescarga
          : UpdateService.downloadUrl;

  return showDialog<void>(
    context: context,
    builder:
        (dialogContext) => AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.download, color: VentiqHomeTheme.primary),
              SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Descarga Manual',
                  style: TextStyle(fontSize: 16),
                  overflow: TextOverflow.ellipsis,
                  maxLines: 1,
                ),
              ),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('No se pudo abrir automáticamente el enlace.'),
              const SizedBox(height: 16),
              const Text('Copia este enlace y ábrelo en tu navegador:'),
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: VentiqHomeTheme.surface,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: VentiqHomeTheme.border),
                ),
                child: SelectableText(
                  url,
                  style: const TextStyle(fontSize: 12),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Cerrar'),
            ),
          ],
        ),
  );
}

/// Pantalla completa que impide trabajar hasta instalar la versión nueva.
class MandatoryUpdateScreen extends StatefulWidget {
  const MandatoryUpdateScreen({
    super.key,
    this.versionActual,
    this.versionDisponible,
    this.urlDescarga,
    this.sinRed = false,
    this.desdeCache = false,
  });

  /// Construye la pantalla desde los argumentos de la ruta
  /// `/mandatory-update` (la decide el guardián; aquí llegan solo datos).
  factory MandatoryUpdateScreen.desdeArgumentos(Object? argumentos) {
    final mapa =
        argumentos is Map
            ? Map<String, dynamic>.from(argumentos)
            : const <String, dynamic>{};
    return MandatoryUpdateScreen(
      versionActual: mapa['version_actual']?.toString(),
      versionDisponible: mapa['version_disponible']?.toString(),
      urlDescarga: mapa['url_descarga']?.toString(),
      sinRed: mapa['sin_red'] == true,
      desdeCache: mapa['desde_cache'] == true,
    );
  }

  final String? versionActual;
  final String? versionDisponible;
  final String? urlDescarga;

  /// La consulta no llegó al servidor (bloqueo sostenido por la caché, G3).
  final bool sinRed;

  /// El veredicto viene de la caché, no de esta pasada.
  final bool desdeCache;

  @override
  State<MandatoryUpdateScreen> createState() => _MandatoryUpdateScreenState();
}

class _MandatoryUpdateScreenState extends State<MandatoryUpdateScreen> {
  /// Se pinta solo si el enlace no se pudo abrir, para copiarlo a mano.
  bool _descargaFallida = false;

  String get _urlDescarga =>
      (widget.urlDescarga != null && widget.urlDescarga!.isNotEmpty)
          ? widget.urlDescarga!
          : UpdateService.downloadUrl;

  Future<void> _descargar() async {
    final abierto = await abrirDescargaActualizacion(
      urlDescarga: widget.urlDescarga,
    );
    if (!mounted) return;
    if (abierto) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('📱 Descarga iniciada - Instala la nueva versión'),
          duration: Duration(seconds: 4),
        ),
      );
      return;
    }
    setState(() => _descargaFallida = true);
  }

  @override
  Widget build(BuildContext context) {
    final versionActual = widget.versionActual;
    final versionDisponible = widget.versionDisponible;

    // Sin salida: ni botón atrás del sistema ni gesto pueden cerrar la
    // pantalla, y no hay «Más tarde».
    return PopScope(
      canPop: false,
      child: Scaffold(
        backgroundColor: VentiqHomeTheme.surface,
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 520),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Center(
                      child: Container(
                        width: 72,
                        height: 72,
                        decoration: BoxDecoration(
                          color: VentiqHomeTheme.warning.withValues(
                            alpha: 0.12,
                          ),
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(
                          Icons.system_update,
                          size: 40,
                          color: VentiqHomeTheme.warning,
                        ),
                      ),
                    ),
                    const SizedBox(height: 20),
                    const Text(
                      'Actualización obligatoria',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w800,
                        color: VentiqHomeTheme.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      versionActual != null
                          ? 'La versión instalada ($versionActual) ya no se '
                                'puede usar.'
                          : 'Esta versión de la app ya no se puede usar.',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 15,
                        height: 1.4,
                        color: VentiqHomeTheme.textSecondary,
                      ),
                    ),
                    if (versionDisponible != null) ...[
                      const SizedBox(height: 6),
                      Text(
                        'Instala la versión $versionDisponible para seguir '
                        'trabajando.',
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          fontSize: 15,
                          height: 1.4,
                          fontWeight: FontWeight.w600,
                          color: VentiqHomeTheme.textPrimary,
                        ),
                      ),
                    ],
                    const SizedBox(height: 20),
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: VentiqHomeTheme.card,
                        borderRadius: BorderRadius.circular(
                          VentiqHomeTheme.radiusBlock,
                        ),
                        border: Border.all(color: VentiqHomeTheme.border),
                      ),
                      child: Column(
                        children: [
                          _fila('Versión instalada', versionActual ?? '—'),
                          if (versionDisponible != null) ...[
                            const SizedBox(height: 8),
                            _fila('Versión requerida', versionDisponible),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                    if (widget.sinRed || widget.desdeCache)
                      const _Nota(
                        icono: Icons.cloud_off,
                        texto:
                            'Sin conexión con el servidor. El bloqueo se '
                            'mantiene hasta que instales la nueva versión.',
                      ),
                    const _Nota(
                      icono: Icons.cloud_upload_outlined,
                      texto:
                          'Las ventas pendientes de este dispositivo se siguen '
                          'subiendo mientras se resuelve la actualización.',
                    ),
                    const SizedBox(height: 24),
                    SizedBox(
                      height: 52,
                      child: ElevatedButton.icon(
                        onPressed: _descargar,
                        style: ElevatedButton.styleFrom(
                          backgroundColor: VentiqHomeTheme.warning,
                          foregroundColor: Colors.white,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(
                              VentiqHomeTheme.radiusField,
                            ),
                          ),
                        ),
                        icon: const Icon(Icons.download),
                        label: const Text(
                          'Descargar',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                    if (_descargaFallida) ...[
                      const SizedBox(height: 16),
                      const Text(
                        'No se pudo abrir el enlace. Cópialo y ábrelo en el '
                        'navegador del dispositivo:',
                        style: TextStyle(
                          fontSize: 13,
                          color: VentiqHomeTheme.textSecondary,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: VentiqHomeTheme.card,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: VentiqHomeTheme.border),
                        ),
                        child: SelectableText(
                          _urlDescarga,
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _fila(String etiqueta, String valor) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Text(
            etiqueta,
            style: const TextStyle(
              fontSize: 13,
              color: VentiqHomeTheme.textSecondary,
            ),
          ),
        ),
        Text(
          valor,
          style: const TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w700,
            color: VentiqHomeTheme.textPrimary,
          ),
        ),
      ],
    );
  }
}

class _Nota extends StatelessWidget {
  const _Nota({required this.icono, required this.texto});

  final IconData icono;
  final String texto;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icono, size: 18, color: VentiqHomeTheme.textSecondary),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              texto,
              style: const TextStyle(
                fontSize: 12.5,
                height: 1.35,
                color: VentiqHomeTheme.textSecondary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
