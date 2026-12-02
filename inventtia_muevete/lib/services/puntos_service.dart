import 'package:supabase_flutter/supabase_flutter.dart';

/// Un movimiento del libro global de puntos (`pts.pts_movimiento`).
class MovimientoBilletera {
  const MovimientoBilletera({
    required this.id,
    required this.puntos,
    required this.tipo,
    required this.origen,
    this.venceEn,
    this.createdAt,
    this.vencido = false,
  });

  final int id;
  final int puntos;
  final String tipo;
  final String origen;
  final DateTime? venceEn;
  final DateTime? createdAt;
  final bool vencido;

  bool get suma => puntos >= 0;

  String get etiquetaPuntos => puntos >= 0 ? '+$puntos' : '$puntos';

  String get etiquetaOrigen {
    switch (origen) {
      case 'ventiq_venta':
        return 'Compra en tienda';
      case 'flow_reserva':
        return 'Reserva completada';
      case 'muevete_viaje':
        return 'Viaje';
      case 'admin':
        return tipo == 'vencimiento' ? 'Caducados' : 'Ajuste';
      case 'migracion_flow':
        return 'Puntos anteriores';
      default:
        return origen;
    }
  }

  factory MovimientoBilletera.fromJson(Map<String, dynamic> json) {
    DateTime? fecha(Object? raw) =>
        raw is String ? DateTime.tryParse(raw) : null;

    return MovimientoBilletera(
      id: (json['id'] as num?)?.toInt() ?? 0,
      puntos: (json['puntos'] as num?)?.toInt() ?? 0,
      tipo: (json['tipo'] as String?) ?? 'ajuste',
      origen: (json['origen'] as String?) ?? '',
      venceEn: fecha(json['vence_en']),
      createdAt: fecha(json['created_at']),
      vencido: json['vencido'] == true,
    );
  }
}

/// La billetera global de puntos (`fn_pts_mi_wallet`), compartida por todas las
/// apps de Inventtia.
class MiBilletera {
  const MiBilletera({
    required this.conSesion,
    required this.saldo,
    this.saldoUsd = 0,
    this.valorPuntoUsd = 0,
    this.vigenciaDias = 0,
    this.activa = true,
    this.movimientos = const <MovimientoBilletera>[],
  });

  final bool conSesion;
  final int saldo;
  final double saldoUsd;
  final double valorPuntoUsd;
  final int vigenciaDias;
  final bool activa;
  final List<MovimientoBilletera> movimientos;

  String get etiquetaPuntos => saldo == 1 ? '1 punto' : '$saldo puntos';

  String get etiquetaValor => '≈ \$${saldoUsd.toStringAsFixed(2)} USD';

  bool get hayAlgo => activa && conSesion && (saldo > 0 || movimientos.isNotEmpty);

  factory MiBilletera.fromJson(Map<String, dynamic> json) {
    final movs = json['movimientos'];
    return MiBilletera(
      conSesion: json['con_sesion'] == true,
      saldo: (json['saldo'] as num?)?.toInt() ?? 0,
      saldoUsd: (json['saldo_usd'] as num?)?.toDouble() ?? 0,
      valorPuntoUsd: (json['valor_punto_usd'] as num?)?.toDouble() ?? 0,
      vigenciaDias: (json['vigencia_dias'] as num?)?.toInt() ?? 0,
      activa: json['activo'] != false,
      movimientos: movs is List
          ? movs
              .whereType<Map>()
              .map((e) => MovimientoBilletera.fromJson(
                    Map<String, dynamic>.from(e),
                  ))
              .toList()
          : const <MovimientoBilletera>[],
    );
  }
}

/// Resultado de escanear un código de reclamo. El servidor decide; aquí solo se
/// traduce el `estado` a un mensaje honesto.
class ResultadoReclamo {
  const ResultadoReclamo({
    required this.estado,
    this.puntos = 0,
    this.saldo,
    this.motivo,
  });

  final String estado;
  final int puntos;
  final int? saldo;
  final String? motivo;

  bool get acreditado => estado == 'acreditado';
  bool get pendiente => estado == 'pendiente';

  String get mensaje {
    switch (estado) {
      case 'acreditado':
        return '¡Listo! Se te acreditaron '
            '${puntos == 1 ? '1 punto' : '$puntos puntos'}';
      case 'pendiente':
        return 'Tus puntos llegarán cuando la tienda sincronice la venta.';
      case 'ya_reclamado':
        return 'Este código ya fue reclamado por otra cuenta.';
      case 'expirado':
        return 'El código caducó. Pídele al vendedor que lo genere de nuevo.';
      case 'sin_puntos':
        return 'Esa venta no otorga puntos.';
      case 'programa_apagado':
        return 'El programa de puntos está pausado.';
      case 'sin_sesion':
        return 'Inicia sesión para recibir tus puntos.';
      case 'codigo_invalido':
        return 'Ese código no es de puntos Inventtia.';
      case 'desconocido':
        return 'El código no pertenece a ninguna venta registrada.';
      default:
        return motivo ?? 'No se pudo reclamar el código.';
    }
  }

  factory ResultadoReclamo.fromJson(Map<String, dynamic> json) {
    return ResultadoReclamo(
      estado: (json['estado'] as String?) ?? 'error',
      puntos: (json['puntos'] as num?)?.toInt() ?? 0,
      saldo: (json['saldo'] as num?)?.toInt(),
      motivo: json['motivo'] as String?,
    );
  }
}

/// Billetera global de puntos: la misma en todas las apps de Inventtia.
///
/// Vive en `public.fn_pts_*` porque PostgREST no expone el schema `pts`. Este
/// archivo se duplica en cada app del monorepo: no hay paquete compartido.
class PuntosService {
  const PuntosService._();

  /// `null` si no hay sesión, si la migración no está aplicada o si falla la
  /// red. La pantalla se pinta sin la sección en vez de inventar cifras.
  static Future<MiBilletera?> miBilletera() async {
    try {
      final res = await Supabase.instance.client.rpc('fn_pts_mi_wallet');
      if (res is! Map) return null;
      return MiBilletera.fromJson(Map<String, dynamic>.from(res));
    } catch (_) {
      return null;
    }
  }

  /// Reclama un código escaneado (`PTS1:<uuid>` o solo el uuid). Nunca lanza.
  static Future<ResultadoReclamo> reclamar(String codigo) async {
    try {
      final res = await Supabase.instance.client.rpc(
        'fn_pts_reclamar',
        params: {'p_codigo': codigo.trim()},
      );
      if (res is Map) {
        return ResultadoReclamo.fromJson(Map<String, dynamic>.from(res));
      }
      return const ResultadoReclamo(estado: 'error');
    } catch (e) {
      return ResultadoReclamo(estado: 'error', motivo: e.toString());
    }
  }
}
