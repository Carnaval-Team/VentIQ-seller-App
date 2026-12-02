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

  /// De dónde vinieron los puntos, en lenguaje del cliente.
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

/// La billetera global del usuario (`fn_pts_mi_wallet`).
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

  /// Valor de lo que tiene, usando el valor congelado de cada lote. No es
  /// `saldo × tasa actual`: si la tasa cambia, lo ya ganado no se revaloriza.
  final double saldoUsd;
  final double valorPuntoUsd;
  final int vigenciaDias;
  final bool activa;
  final List<MovimientoBilletera> movimientos;

  String get etiquetaPuntos => saldo == 1 ? '1 punto' : '$saldo puntos';

  String get etiquetaValor => '≈ \$${saldoUsd.toStringAsFixed(2)} USD';

  /// Solo se pinta si hay algo real que contar.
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

/// Resultado de escanear un código de reclamo.
///
/// El servidor es quien decide: aquí solo se traduce su `estado` a algo que la
/// pantalla pueda contar sin mentir. Un `pendiente` no es un error: es una venta
/// que todavía no sincronizó.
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
  bool get yaReclamado => estado == 'ya_reclamado';

  /// Mensaje para el cliente, en su idioma.
  String get mensaje {
    switch (estado) {
      case 'acreditado':
        final n = puntos == 1 ? '1 punto' : '$puntos puntos';
        return '¡Listo! Se te acreditaron $n';
      case 'pendiente':
        return 'Tus puntos llegarán cuando la tienda sincronice la venta. '
            'Puedes cerrar: se acreditan solos.';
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
/// Vive en `public.fn_pts_*` (fachadas sobre el schema `pts`), porque PostgREST
/// no expone `pts`. Este archivo se duplica en cada app: no hay paquete
/// compartido entre las 7 apps del monorepo.
class PuntosService {
  const PuntosService._();

  /// Saldo, valor y últimos movimientos. `null` si no hay sesión, si la
  /// migración no está aplicada o si falla la red: la pantalla se pinta sin la
  /// sección en vez de inventar cifras.
  static Future<MiBilletera?> miBilletera() async {
    try {
      final res = await Supabase.instance.client.rpc('fn_pts_mi_wallet');
      if (res is! Map) return null;
      return MiBilletera.fromJson(Map<String, dynamic>.from(res));
    } catch (_) {
      return null;
    }
  }

  /// Reclama un código escaneado (`PTS1:<uuid>` o solo el uuid).
  ///
  /// Nunca lanza: el cliente necesita un mensaje, no un stack trace. Un fallo de
  /// red se devuelve como estado `error` para que la pantalla ofrezca reintentar.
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

  // ── Canje ──────────────────────────────────────────────────────────────────

  /// Productos que se pueden pagar con puntos en cualquier tienda.
  static Future<List<ProductoCanjeable>> catalogo() async {
    try {
      final res = await Supabase.instance.client.rpc('fn_pts_catalogo_canje');
      if (res is! List) return const [];
      return res
          .whereType<Map>()
          .map((e) => ProductoCanjeable.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    } catch (_) {
      return const [];
    }
  }

  /// Genera el código de canje. Devuelve `null` si no se pudo: el llamador
  /// decide qué contar (saldo insuficiente, sin precio, sin sesión...).
  static Future<IntencionCanje?> crearCanje({
    required int idProducto,
    int? idPresentacion,
    double cantidad = 1,
  }) async {
    try {
      final res = await Supabase.instance.client.rpc(
        'fn_pts_crear_canje',
        params: {
          'p_id_producto': idProducto,
          'p_id_presentacion': idPresentacion,
          'p_cantidad': cantidad,
        },
      );
      if (res is! Map) return null;
      final mapa = Map<String, dynamic>.from(res);
      if (mapa['ok'] != true) return null;
      return IntencionCanje.fromJson(mapa);
    } catch (_) {
      return null;
    }
  }
}

/// Un producto del catálogo de canjes (`fn_pts_catalogo_canje`).
class ProductoCanjeable {
  const ProductoCanjeable({
    required this.idProducto,
    this.idPresentacion,
    required this.puntosRequeridos,
    required this.producto,
    this.tienda,
    this.sku,
  });

  final int idProducto;
  final int? idPresentacion;
  final int puntosRequeridos;
  final String producto;
  final String? tienda;
  final String? sku;

  factory ProductoCanjeable.fromJson(Map<String, dynamic> json) {
    return ProductoCanjeable(
      idProducto: (json['id_producto'] as num).toInt(),
      idPresentacion: (json['id_presentacion'] as num?)?.toInt(),
      puntosRequeridos: (json['puntos_requeridos'] as num?)?.toInt() ?? 0,
      producto: (json['producto'] as String?) ?? 'Producto',
      tienda: json['tienda'] as String?,
      sku: json['sku'] as String?,
    );
  }
}

/// Código de canje generado por el cliente. El QR lleva `CNJ1:<token>`; el
/// servidor es quien valida saldo, caducidad y que el vendedor sea de la tienda.
class IntencionCanje {
  const IntencionCanje({
    required this.token,
    required this.puntos,
    required this.producto,
    required this.expiraEn,
  });

  final String token;
  final int puntos;
  final String producto;
  final DateTime? expiraEn;

  /// Lo que viaja en el QR. Sin puntos ni producto: el servidor lo sabe por el
  /// token.
  String get codigo => 'CNJ1:$token';

  factory IntencionCanje.fromJson(Map<String, dynamic> json) {
    final expira = json['expira_en'];
    return IntencionCanje(
      token: json['token'] as String,
      puntos: (json['puntos'] as num?)?.toInt() ?? 0,
      producto: (json['producto'] as String?) ?? '',
      expiraEn: expira is String ? DateTime.tryParse(expira) : null,
    );
  }
}
