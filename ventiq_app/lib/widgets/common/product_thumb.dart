import 'package:flutter/material.dart';

import '../../utils/imagen_thumb.dart';

/// Miniatura de producto que **no descarga nada** salvo que esté permitido.
///
/// Con el ahorro de datos activo (o en 2G) pinta un marcador; tocarlo descarga
/// solo esa foto, que es lo que el vendedor pidió. Es la diferencia entre una
/// imagen fija de relleno y una decisión del usuario.
///
/// Se usa en las listas —rejilla del Home, líneas de orden, catálogo y tarjetas
/// de orden—, que es donde una foto se multiplica por fila. Las pantallas de
/// detalle siguen usando `Image.network` directo: ahí la foto es el contenido.
class ProductThumb extends StatefulWidget {
  const ProductThumb({
    super.key,
    this.url,
    this.atenuar = false,
    this.size = 48,
    this.radio = 12,
    this.icono = Icons.fastfood_outlined,
    this.onPedida,
  });

  final String? url;

  /// Ahorro de datos: no descargar hasta que el usuario toque el marcador.
  final bool atenuar;

  /// Lado del cuadrado. `null` = ocupa el espacio que le dé el padre (útil
  /// dentro de un `SizedBox` que ya fija el alto).
  final double? size;
  final double radio;

  /// Icono del marcador cuando no hay foto que enseñar.
  final IconData icono;

  /// Aviso opcional de que el usuario pidió la foto (para métricas o logs).
  final VoidCallback? onPedida;

  @override
  State<ProductThumb> createState() => _ProductThumbState();
}

class _ProductThumbState extends State<ProductThumb> {
  bool _pedida = false;

  /// Si la URL transformada falló (add-on de Storage apagado), se reintenta una
  /// vez con la original antes de rendirse y pintar el marcador.
  bool _usarOriginal = false;

  bool get _hayUrl => widget.url != null && widget.url!.trim().isNotEmpty;

  bool get _descargar => _hayUrl && (!widget.atenuar || _pedida);

  double get _lado => widget.size ?? 24;

  /// Píxeles reales de la miniatura: el doble del lado lógico en pantallas
  /// retina, que es lo que necesita el servidor para no devolver algo borroso.
  int get _px => widget.size == null ? 200 : (widget.size! * 2).round();

  String get _urlFoto {
    final String? original = widget.url;
    if (_usarOriginal || original == null) return original?.trim() ?? '';
    return urlMiniatura(original, px: _px) ?? original.trim();
  }

  void _pedir() {
    if (_pedida) return;
    widget.onPedida?.call();
    setState(() => _pedida = true);
  }

  @override
  Widget build(BuildContext context) {
    final Widget contenido =
        _descargar
            ? Image.network(
              _urlFoto,
              fit: BoxFit.cover,
              width: widget.size,
              height: widget.size,
              cacheWidth:
                  widget.size == null
                      ? null
                      : (widget.size! *
                              MediaQuery.devicePixelRatioOf(context))
                          .round(),
              excludeFromSemantics: true,
              loadingBuilder:
                  (_, Widget child, ImageChunkEvent? progreso) =>
                      progreso == null ? child : _marcador(),
              errorBuilder: (_, __, ___) => _alFallar(),
            )
            : _marcador();

    final Widget recortado = ClipRRect(
      borderRadius: BorderRadius.circular(widget.radio),
      child: _descargar
          ? contenido
          // Ahorro activo con foto disponible: el marcador es un botón.
          : GestureDetector(
            onTap: _hayUrl ? _pedir : null,
            behavior: HitTestBehavior.opaque,
            child: contenido,
          ),
    );

    // Sin tamaño fijo ocupa lo que le dé el padre (p. ej. dentro de un
    // `SizedBox(height: 80)`); con tamaño fijo se acota para que quepa en una
    // fila sin desbordar.
    return widget.size == null
        ? recortado
        : SizedBox.square(dimension: widget.size, child: recortado);
  }

  Widget _marcador() {
    final bool tocable = _hayUrl && widget.atenuar && !_pedida;
    return ColoredBox(
      color: const Color(0xFFF1F5F9),
      child: Center(
        child: Icon(
          tocable ? Icons.photo_camera_back_outlined : widget.icono,
          size: _lado * 0.34,
          color: const Color(0xFF94A3B8),
        ),
      ),
    );
  }

  /// Se llama cuando la imagen no cargó.
  ///
  /// Si estábamos usando la URL transformada, se reintenta una sola vez con la
  /// original: deja la app funcionando en un entorno donde el add-on de
  /// transformaciones de Storage no está activo, en vez de romper todas las
  /// fotos por una optimización.
  Widget _alFallar() {
    if (!_usarOriginal && tieneTransformacion(widget.url)) {
      debugPrint(
        '⚠️ Miniatura transformada falló; se reintenta con la URL original. '
        'Suele significar que el add-on de transformaciones de Storage no está '
        'activo en este proyecto.',
      );
      // En el siguiente frame se reconstruye con la URL original.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() => _usarOriginal = true);
      });
    }
    return _marcador();
  }
}
