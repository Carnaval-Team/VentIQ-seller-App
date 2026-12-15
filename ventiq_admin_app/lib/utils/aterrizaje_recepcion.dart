/// Texto del resultado del aterrizaje del costo de una recepción.
///
/// El aterrizaje (`fn_fdi_compra_repartir_aterrizaje`) lo ejecuta el servidor
/// dentro del vínculo compra↔recepción y devuelve su resultado en
/// `aterrizaje`. Vive aquí, fuera de la pantalla, para poder probarlo sin
/// Flutter: es el único sitio que traduce ese jsonb a un mensaje.
library;

/// Resultado ya interpretado de un aterrizaje.
class ResultadoAterrizaje {
  /// Código del servidor: `ok`, `sin_cargo`, `omitido`, `error` o vacío.
  final String estado;

  /// Texto listo para el usuario, empezando por « · » para poder encadenarlo.
  final String texto;

  /// `true` cuando el costo NO quedó aterrizado y hay que corregirlo.
  final bool esError;

  const ResultadoAterrizaje({
    this.estado = '',
    this.texto = '',
    this.esError = false,
  });

  /// No se intentó aterrizar (servidor sin el campo o sin respuesta).
  bool get sinIntentar => estado.isEmpty;
}

String _numero(num? v) => (v ?? 0).toStringAsFixed(2);

num? _asNum(Object? v) {
  if (v == null) return null;
  if (v is num) return v;
  return num.tryParse(v.toString());
}

/// Traduce el jsonb `aterrizaje` (o el de la RPC suelta) a mensaje de pantalla.
///
/// `null`/vacío = no se intentó: el llamador decide si pedirlo aparte.
ResultadoAterrizaje interpretarAterrizaje(Map<String, dynamic>? aterrizaje) {
  if (aterrizaje == null || aterrizaje.isEmpty) {
    return const ResultadoAterrizaje();
  }

  final estado = (aterrizaje['status'] ?? aterrizaje['estado'] ?? '')
      .toString()
      .trim()
      .toLowerCase();

  switch (estado) {
    case 'ok':
      // El reparto puede no tener cargo de importadora y sí ajustes: se
      // nombran los dos para que el número no parezca incompleto.
      final cargo = _asNum(aterrizaje['cargo_suma'] ?? aterrizaje['suma_monto_usd']);
      final ajustes = _asNum(aterrizaje['ajustes_aplicados']);
      final partes = <String>[];
      if ((cargo ?? 0) > 0) partes.add('cargo aterrizado: ${_numero(cargo)} USD');
      if ((ajustes ?? 0) > 0) {
        partes.add('ajustes aplicados: ${_numero(ajustes)} USD');
      }
      if (partes.isEmpty) {
        return const ResultadoAterrizaje(
          estado: 'ok',
          texto: ' · costo aterrizado sin importes (ya estaba aplicado).',
        );
      }
      return ResultadoAterrizaje(
        estado: 'ok',
        texto: ' · ${partes.join(' · ')}.',
      );

    case 'sin_cargo':
      return const ResultadoAterrizaje(
        estado: 'sin_cargo',
        texto: ' · sin cargo de importadora ni ajustes que aterrizar.',
      );

    case 'omitido':
      final origen = (aterrizaje['origen_pago'] ?? '').toString();
      return ResultadoAterrizaje(
        estado: 'omitido',
        texto: origen.isEmpty
            ? ' · el cargo no capitaliza: no se toca el costo.'
            : ' · el cargo lo paga $origen; no se toca el costo.',
      );

    case 'error':
      final detalle = (aterrizaje['message'] ?? aterrizaje['mensaje'] ?? '')
          .toString()
          .trim();
      return ResultadoAterrizaje(
        estado: 'error',
        esError: true,
        texto:
            ' · la recepción quedó vinculada, pero el cargo NO se aterrizó: '
            '${detalle.isEmpty ? 'error desconocido' : detalle}. '
            'Corrígelo desde la compra («Costo aterrizado» → «Aterrizar cargo»).',
      );

    default:
      return ResultadoAterrizaje(
        estado: estado,
        esError: true,
        texto:
            ' · el cargo quedó sin aterrizar (estado: '
            '${estado.isEmpty ? '?' : estado}).',
      );
  }
}
