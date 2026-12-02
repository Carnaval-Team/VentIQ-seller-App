import 'package:supabase_flutter/supabase_flutter.dart';
import 'user_preferences_service.dart';
import 'analytics_service.dart';

class ProductsAnalyticsService {
  static final SupabaseClient _supabase = Supabase.instance.client;

  /// Obtiene KPIs principales del dashboard de productos
  static Future<Map<String, dynamic>> getProductsKPIs() async {
    try {
      final userPrefs = UserPreferencesService();
      final idTienda = await userPrefs.getIdTienda();
      if (idTienda == null) {
        throw Exception('No se encontró ID de tienda');
      }

      print('📊 Obteniendo KPIs de productos para tienda: $idTienda');
      print('📊 buscando el rpc');
      final response = await _supabase.rpc(
        'get_inventario_analisis_tienda_json',
        params: {'p_id_tienda': idTienda},
      );
      print(response);
      print('✅ Respuesta del RPC recibida');

      final metricas = response['metricas_principales'] ?? {};
      final detalles = response['detalles_adicionales'] ?? {};

      print('📊 Métricas principales: $metricas');
      print('📊 Detalles adicionales: $detalles');

      // ✅ OBTENER ALERTAS REALES para calcular stock bajo correctamente
      int productosStockBajo = 0;
      int productosSinStock = 0;
      final alerts = await AnalyticsService.getStockAlerts(storeId: idTienda);
      try {
        for (final alert in alerts) {
          final severity = alert.severity?.toLowerCase() ?? '';
          if (severity == 'critical') {
            productosSinStock++;
          } else if (severity == 'warning') {
            productosStockBajo++;
          }
        }

        print('📊 Alertas procesadas:');
        print('  Sin stock (critical): $productosSinStock');
        print('  Stock bajo (warning): $productosStockBajo');
        print('  Total alertas: ${alerts.length}');
      } catch (alertError) {
        print('⚠️ Error obteniendo alertas: $alertError');
        // Fallback a los valores de la función RPC
        productosStockBajo = metricas['stock_bajo'] ?? 0;
        productosSinStock = detalles['productos_sin_stock'] ?? 0;
      }

      final totalProductos = metricas['total_productos'] ?? 0;
      final productosNoElaborados = detalles['productos_no_elaborados'] ?? 0;
      final productosElaborados = totalProductos - productosNoElaborados;

      // La RPC no devuelve unidades totales ni número de categorías: antes
      // viajaban como 0 fijo. Se calculan desde el inventario actual
      // (`cantidad_final` de la última fila de cada producto) y las categorías
      // con al menos un producto. Todo cliente, sin tocar la RPC.
      var stockTotalUnidades = 0;
      var categoriasPrincipales = 0;
      try {
        final inventario = await _supabase
            .from('app_dat_inventario_productos')
            .select(
              'id, id_producto, cantidad_final, cantidad_inicial, '
              'app_dat_producto!inner(id_tienda, id_categoria)',
            )
            .eq('app_dat_producto.id_tienda', idTienda)
            .order('id', ascending: true);

        final stockPorProducto = <String, double>{};
        final categoriasConProducto = <String>{};

        for (final item in inventario) {
          final idProducto = item['id_producto'].toString();
          final cantidadFinal = (item['cantidad_final'] as num?)?.toDouble();
          final cantidadInicial = (item['cantidad_inicial'] as num?)?.toDouble();
          stockPorProducto[idProducto] = cantidadFinal ?? cantidadInicial ?? 0;

          final idCategoria =
              item['app_dat_producto']?['id_categoria']?.toString();
          if (idCategoria != null) categoriasConProducto.add(idCategoria);
        }

        stockTotalUnidades = stockPorProducto.values
            .fold<double>(0, (total, cantidad) => total + cantidad)
            .round();
        categoriasPrincipales = categoriasConProducto.length;
      } catch (stockError) {
        print('⚠️ No se pudo calcular stock total/categorías: $stockError');
      }

      return {
        'totalProductos': totalProductos,
        'productosActivos': metricas['productos_activos'] ?? 0,
        'productosConStock': metricas['productos_con_stock'] ?? 0,
        'productosSinStock': productosSinStock, // ✅ Desde alertas reales
        'productosElaborados': productosElaborados, // ✅ Calculado
        'valorTotalInventario':
            (metricas['valor_inventario'] ?? 0.0).toDouble(),
        'stockTotalUnidades': stockTotalUnidades,
        'categoriasPrincipales': categoriasPrincipales,
        'productosStockBajo': productosStockBajo, // ✅ Desde alertas reales
        'productosSinMovimiento': metricas['sin_movimiento'] ?? 0,
        'valorPromedioPorProducto':
            (detalles['stock_promedio_por_producto'] ?? 0.0).toDouble(),

        // Nuevos datos con porcentajes
        'porcentajeConStock':
            (metricas['porcentaje_con_stock'] ?? 0.0).toDouble(),
        'porcentajeStockBajo':
            (metricas['porcentaje_stock_bajo'] ?? 0.0).toDouble(),
        'porcentajeSinMovimiento':
            (metricas['porcentaje_sin_movimiento'] ?? 0.0).toDouble(),

        // Detalles adicionales
        'productosNoElaborados': detalles['productos_no_elaborados'] ?? 0,
        'diasSinMovimiento': detalles['dias_sin_movimiento'] ?? 15,

        'fechaGeneracion': response['metadata']?['fecha_generacion'],
      };
    } catch (e) {
      print('❌ Error obteniendo KPIs de productos: $e');
      return _getDefaultKPIs();
    }
  }

  /// Obtiene distribución de productos por categoría
  static Future<List<Map<String, dynamic>>> getCategoryDistribution() async {
    try {
      final userPrefs = UserPreferencesService();
      final idTienda = await userPrefs.getIdTienda();

      if (idTienda == null) {
        throw Exception('No se encontró ID de tienda');
      }

      // Consulta con join para obtener categorías y contar productos activos
      final response = await _supabase
          .from('app_dat_producto')
          .select('id_categoria, app_dat_categoria(denominacion)')
          .eq('id_tienda', idTienda);

      // Agrupar por categoría
      final Map<String, int> categoryCounts = {};
      final Map<String, String> categoryNames = {};

      for (final item in response) {
        final categoriaId = item['id_categoria']?.toString() ?? 'sin_categoria';
        final categoriaNombre =
            item['app_dat_categoria']?['denominacion'] ?? 'Sin categoría';

        categoryNames[categoriaId] = categoriaNombre;
        categoryCounts[categoriaId] = (categoryCounts[categoriaId] ?? 0) + 1;
      }

      final total = response.length;

      // Obtener valor de inventario por categoría
      final inventarioResponse = await _supabase
          .from('app_dat_inventario_productos')
          .select('''
            id_producto,
            cantidad_final,
            cantidad_inicial,
            app_dat_producto!inner(id_tienda, id_categoria)
          ''')
          .eq('app_dat_producto.id_tienda', idTienda);

      // Obtener precios vigentes

      final preciosResponse = await _supabase
          .from('app_v_precio_venta_base_vigente')
          .select('''
            precio_venta_cup, 
            id_producto,
            app_dat_producto!inner(id_tienda)
          ''')
          .eq('app_dat_producto.id_tienda', idTienda);

      // Calcular valor por categoría
      final Map<String, double> valorPorCategoria = {};
      final Map<String, double> preciosPorProducto = {};

      // Mapear precios
      for (final precio in preciosResponse) {
        final idProducto = precio['id_producto'].toString();
        preciosPorProducto[idProducto] =
            (precio['precio_venta_cup'] ?? 0.0).toDouble();
      }

      // Calcular stock y valor por categoría
      for (final item in inventarioResponse) {
        final idProducto = item['id_producto'].toString();
        final categoriaId =
            item['app_dat_producto']['id_categoria']?.toString() ??
            'sin_categoria';
        final cantidadFinal = item['cantidad_final'] ?? 0;
        final cantidadInicial = item['cantidad_inicial'] ?? 0;
        final cantidad =
            cantidadFinal != null && cantidadFinal > 0
                ? cantidadFinal
                : cantidadInicial;
        final precio = preciosPorProducto[idProducto] ?? 0.0;

        valorPorCategoria[categoriaId] =
            (valorPorCategoria[categoriaId] ?? 0) +
            (cantidad.toDouble() * precio);
      }

      return categoryCounts.entries.map((entry) {
        final cantidad = entry.value;
        final porcentaje = total > 0 ? (cantidad / total * 100) : 0.0;
        final valorInventario = valorPorCategoria[entry.key] ?? 0.0;

        return {
          'categoria': categoryNames[entry.key] ?? 'Sin categoría',
          'cantidad': cantidad,
          'porcentaje': porcentaje,
          'valorInventario': valorInventario,
          // Valuación de inventario a precio vigente CUP: proyección de
          // catálogo, no venta ni utilidad realizada.
          'valor_moneda': 'CUP',
          'valor_base': 'precio_venta_vigente',
        };
      }).toList();
    } catch (e) {
      print('❌ Error obteniendo distribución por categorías: $e');
      return [];
    }
  }

  /// Obtiene productos con mejor rendimiento (más vendidos/rotación)
  static Future<List<Map<String, dynamic>>> getTopPerformingProducts({
    int limit = 10,
    String period = '30', // días
  }) async {
    try {
      final userPrefs = UserPreferencesService();
      final idTienda = await userPrefs.getIdTienda();

      if (idTienda == null) {
        throw Exception('No se encontró ID de tienda');
      }

      // Obtener productos con su información básica
      final productosResponse = await _supabase
          .from('app_dat_producto')
          .select('''
            id, denominacion, sku, 
            app_dat_categoria(denominacion)
          ''')
          .eq('id_tienda', idTienda);

      // Obtener stock total por producto
      final inventarioResponse = await _supabase
          .from('app_dat_inventario_productos')
          .select('''
            id_producto,
            cantidad_final,
            cantidad_inicial,
            app_dat_producto!inner(id_tienda)
          ''')
          .eq('app_dat_producto.id_tienda', idTienda);

      // Agrupar stock por producto
      final Map<String, double> stockPorProducto = {};
      for (final item in inventarioResponse) {
        final idProducto = item['id_producto'].toString();
        final cantidadFinal = item['cantidad_final'] ?? 0;
        final cantidadInicial = item['cantidad_inicial'] ?? 0;
        final cantidad =
            cantidadFinal != null && cantidadFinal > 0
                ? cantidadFinal
                : cantidadInicial;

        stockPorProducto[idProducto] =
            (stockPorProducto[idProducto] ?? 0) + cantidad.toDouble();
      }

      // Crear lista de productos con su rendimiento
      final productosConStock =
          productosResponse.map((item) {
            final idProducto = item['id'].toString();
            final stockTotal = stockPorProducto[idProducto] ?? 0.0;

            return {
              'id': item['id'],
              'denominacion': item['denominacion'] ?? 'Producto',
              'sku': item['sku'] ?? '',
              'categoria': item['app_dat_categoria']?['denominacion'] ?? '',
              'stockActual': stockTotal.round(),
              // Este listado ordena por stock, no por rendimiento de ventas:
              // no existen datos de movimientos/valor aquí y fabricarlos
              // (stock×N) presentaba una magnitud que no existe.
              'magnitud': 'stock_actual',
              'movimientos': null,
              'rotacion': null,
              'valorMovido': null,
              'ultimoMovimiento': null,
            };
          }).toList();

      // Ordenar por stock (proxy de rendimiento) y tomar los top
      productosConStock.sort(
        (a, b) => (b['stockActual'] as int).compareTo(a['stockActual'] as int),
      );

      return productosConStock.take(limit).toList();
    } catch (e) {
      print('❌ Error obteniendo productos top: $e');
      return [];
    }
  }

  /// Obtiene productos con bajo rendimiento o alertas
  static Future<List<Map<String, dynamic>>> getProductsAlerts() async {
    try {
      final userPrefs = UserPreferencesService();
      final idTienda = await userPrefs.getIdTienda();

      if (idTienda == null) {
        throw Exception('No se encontró ID de tienda');
      }

      // Buscar productos con stock bajo o sin stock
      final response = await _supabase
          .from('app_dat_producto')
          .select('''
            id, denominacion, sku,
            app_dat_inventario_productos(cantidad_final)
          ''')
          .eq('id_tienda', idTienda);

      final alerts = <Map<String, dynamic>>[];

      for (final item in response) {
        final inventario = item['app_dat_inventario_productos'] as List?;
        final stockActual =
            inventario?.fold<int>(0, (sum, inv) {
              final cantidad = inv['cantidad_final'];
              final cantidadInt =
                  cantidad is int ? cantidad : (cantidad as double).round();
              return sum + cantidadInt;
            }) ??
            0;
        final stockMinimo = 10; // Valor por defecto ya que la columna no existe

        if (stockActual == 0) {
          alerts.add({
            'id': item['id'],
            'denominacion': item['denominacion'] ?? 'Producto',
            'sku': item['sku'] ?? '',
            'tipoAlerta': 'sin_stock',
            'descripcionAlerta': 'Producto sin stock disponible',
            'stockActual': stockActual,
            'stockMinimo': stockMinimo,
            'diasSinMovimiento': 0,
            'prioridad': 'alta',
          });
        } else if (stockActual <= stockMinimo) {
          alerts.add({
            'id': item['id'],
            'denominacion': item['denominacion'] ?? 'Producto',
            'sku': item['sku'] ?? '',
            'tipoAlerta': 'stock_bajo',
            'descripcionAlerta': 'Stock por debajo del mínimo requerido',
            'stockActual': stockActual,
            'stockMinimo': stockMinimo,
            'diasSinMovimiento': 0,
            'prioridad': 'media',
          });
        }
      }

      return alerts;
    } catch (e) {
      print('❌ Error obteniendo alertas de productos: $e');
      // Antes devolvía una fila "Sin alertas": enmascaraba el error como
      // estado saludable. Vacío es la respuesta honesta.
      return [];
    }
  }

  /// Obtiene análisis ABC de productos
  static Future<Map<String, dynamic>> getABCAnalysis() async {
    try {
      final userPrefs = UserPreferencesService();
      final idTienda = await userPrefs.getIdTienda();

      if (idTienda == null) {
        throw Exception('No se encontró ID de tienda');
      }

      final response = await _supabase
          .from('app_dat_producto')
          .select('id')
          .eq('id_tienda', idTienda);

      final totalProductos = response.length;

      // Distribución ABC estándar: A=20%, B=30%, C=50%
      final productosA = (totalProductos * 0.2).round();
      final productosB = (totalProductos * 0.3).round();
      final productosC = totalProductos - productosA - productosB;

      return {
        'clasificacionA': {
          'cantidad': productosA,
          'porcentaje': 20.0,
          'valorInventario': 0.0, // TODO: Calcular valor real
        },
        'clasificacionB': {
          'cantidad': productosB,
          'porcentaje': 30.0,
          'valorInventario': 0.0,
        },
        'clasificacionC': {
          'cantidad': productosC,
          'porcentaje': 50.0,
          'valorInventario': 0.0,
        },
        'totalAnalizado': totalProductos,
        'fechaAnalisis': DateTime.now().toIso8601String(),
      };
    } catch (e) {
      print('❌ Error obteniendo análisis ABC: $e');
      return _getDefaultABCAnalysis();
    }
  }

  /// Obtiene tendencias de stock en el tiempo
  static Future<List<Map<String, dynamic>>> getStockTrends({
    int days = 30,
  }) async {
    try {
      final userPrefs = UserPreferencesService();
      final idTienda = await userPrefs.getIdTienda();

      if (idTienda == null) {
        throw Exception('No se encontró ID de tienda');
      }

      // No existe fuente histórica de stock por día en este entorno. Antes
      // se devolvía una serie SIMULADA (variación ±15% sobre el stock
      // actual): dibujaba una tendencia que nunca ocurrió. Vacío es la
      // respuesta honesta hasta que exista historial real.
      return const <Map<String, dynamic>>[];
    } catch (e) {
      print('❌ Error obteniendo tendencias de stock: $e');
      return [];
    }
  }

  /// Obtiene recomendaciones para gestión de productos
  static Future<List<Map<String, dynamic>>> getRecommendations() async {
    try {
      final userPrefs = UserPreferencesService();
      final idTienda = await userPrefs.getIdTienda();

      if (idTienda == null) {
        throw Exception('No se encontró ID de tienda');
      }

      final recommendations = <Map<String, dynamic>>[];

      // Obtener productos y su stock agrupado
      final productosResponse = await _supabase
          .from('app_dat_producto')
          .select('id, denominacion, es_activo')
          .eq('id_tienda', idTienda);

      final inventarioResponse = await _supabase
          .from('app_dat_inventario_productos')
          .select('''
            id_producto,
            cantidad_final,
            cantidad_inicial,
            app_dat_producto!inner(id_tienda)
          ''')
          .eq('app_dat_producto.id_tienda', idTienda);

      // Agrupar stock por producto
      final Map<String, double> stockPorProducto = {};
      for (final item in inventarioResponse) {
        final idProducto = item['id_producto'].toString();
        final cantidadFinal = item['cantidad_final'] ?? 0;
        final cantidadInicial = item['cantidad_inicial'] ?? 0;
        final cantidad =
            cantidadFinal != null && cantidadFinal > 0
                ? cantidadFinal
                : cantidadInicial;

        stockPorProducto[idProducto] =
            (stockPorProducto[idProducto] ?? 0) + cantidad.toDouble();
      }

      // Contar productos sin stock
      final productosSinStock =
          productosResponse.where((producto) {
            final idProducto = producto['id'].toString();
            final stock = stockPorProducto[idProducto] ?? 0.0;
            return producto['es_activo'] == true && stock == 0;
          }).length;

      if (productosSinStock > 0) {
        recommendations.add({
          'tipo': 'reposicion',
          'titulo': 'Productos sin stock',
          'descripcion':
              'Hay productos activos que requieren reposición inmediata',
          'prioridad': 'alta',
          'accion': 'revisar_stock',
          'productosAfectados': productosSinStock,
          'impactoEstimado': 'alto',
        });
      }

      // Contar productos inactivos
      final productosInactivos =
          productosResponse.where((p) => p['es_activo'] == false).length;

      if (productosInactivos > 0) {
        recommendations.add({
          'tipo': 'optimizacion',
          'titulo': 'Productos inactivos',
          'descripcion':
              'Revisar productos marcados como inactivos para posible reactivación',
          'prioridad': 'media',
          'accion': 'revisar_productos',
          'productosAfectados': productosInactivos,
          'impactoEstimado': 'medio',
        });
      }

      // Contar productos con stock bajo
      final productosStockBajo =
          productosResponse.where((producto) {
            final idProducto = producto['id'].toString();
            final stock = stockPorProducto[idProducto] ?? 0.0;
            return producto['es_activo'] == true && stock > 0 && stock <= 5;
          }).length;

      if (productosStockBajo > 0) {
        recommendations.add({
          'tipo': 'alerta',
          'titulo': 'Stock bajo detectado',
          'descripcion':
              'Varios productos tienen stock por debajo del nivel recomendado',
          'prioridad': 'media',
          'accion': 'planificar_reposicion',
          'productosAfectados': productosStockBajo,
          'impactoEstimado': 'medio',
        });
      }

      return recommendations.isEmpty
          ? _getDefaultRecommendations()
          : recommendations;
    } catch (e) {
      print('❌ Error obteniendo recomendaciones: $e');
      // "Sistema en funcionamiento" enmascararía el fallo como estado
      // saludable; vacío es honesto.
      return [];
    }
  }

  // Agregar este método en la clase ProductsBCGChart
  static Future<Map<String, dynamic>> getProductDetails(int productId) async {
    try {
      final supabase = Supabase.instance.client;
      print('🔍 Obteniendo detalles para producto ID: $productId');

      if (productId == 0) {
        print('⚠️ ID de producto inválido (0)');
        return {
          'precio_venta': 0.0,
          'costo_promedio': 0.0,
          'costo_promedio_cup': 0.0,
          'moneda_costo': 'CUP',
          'tasa_cambio': 1.0,
          'ventas_totales': 0.0,
          'porcentaje_utilidad': 0.0,
          'cantidad_vendida': 0,
        };
      }

      final userPrefs = UserPreferencesService();
      final idTienda = await userPrefs.getIdTienda();

      if (idTienda == null) {
        throw Exception('No se encontró ID de tienda');
      }

      // Obtener tasa de cambio USD -> CUP global (fallback)
      double tasaUSDGlobal = 1.0;
      try {
        final tasasResponse =
            await supabase
                .from('tasas_conversion')
                .select('tasa')
                .eq('moneda_origen', 'USD')
                .eq('moneda_destino', 'CUP')
                .order('fecha_actualizacion', ascending: false)
                .limit(1)
                .maybeSingle();

        tasaUSDGlobal = (tasasResponse?['tasa'] as num?)?.toDouble() ?? 1.0;
        print('💱 Tasa USD->CUP global: $tasaUSDGlobal');
      } catch (e) {
        print('⚠️ Error obteniendo tasa de cambio global: $e');
      }

      // 1. Obtener precio de venta actual (vigente, max id)
      final precioResponse =
          await supabase
              .from('app_v_precio_venta_base_vigente')
              .select('id, precio_venta_cup')
              .eq('id_producto', productId)
              .order('id', ascending: false)
              .limit(1)
              .maybeSingle();

      final precioVenta = (precioResponse?['precio_venta_cup'] ?? 0.0) as num;
      print('💰 Precio de venta: \$${precioVenta.toDouble()} CUP');

      // 2. Obtener costo unitario promedio - LÓGICA CORREGIDA
      print('🔍 Buscando recepciones para producto $productId...');

      final recepcionesResponse = await supabase
          .from('app_dat_recepcion_productos')
          .select('''
          id_producto,
          id_operacion,
          cantidad,
          precio_unitario,
          created_at,
          app_dat_operaciones!inner(
            id,
            id_tienda,
            created_at,
            app_dat_operacion_recepcion!inner(
              id_operacion,
              moneda_factura,
              tasa_cambio_aplicada
            )
          )
        ''')
          .eq('id_producto', productId)
          .eq('app_dat_operaciones.id_tienda', idTienda)
          .gte(
            'app_dat_operaciones.created_at',
            DateTime.now().subtract(const Duration(days: 90)).toIso8601String(),
          )
          .order('created_at', ascending: false)
          .limit(10);

      print('📦 Recepciones encontradas: ${recepcionesResponse.length}');

      double costoPromedio = 0.0;
      double costoPromedioCUP = 0.0;
      String monedaCosto = 'CUP';

      if (recepcionesResponse.isNotEmpty) {
        final costosOriginales = <double>[];
        final costosCUP = <double>[];
        bool hayUSD = false;

        for (final recepcion in recepcionesResponse) {
          final precioUnitario =
              ((recepcion['precio_unitario'] ?? 0.0) as num).toDouble();
          final operacion = recepcion['app_dat_operaciones'];
          final opRecepcion = operacion?['app_dat_operacion_recepcion'];

          if (precioUnitario > 0 && opRecepcion != null) {
            final monedaFactura =
                (opRecepcion['moneda_factura'] ?? 'USD')
                    .toString()
                    .toUpperCase();

            // LÓGICA DE TU SQL: Priorizar tasa_cambio_aplicada
            double tasaCambio = tasaUSDGlobal;
            if (opRecepcion['tasa_cambio_aplicada'] != null) {
              tasaCambio =
                  (opRecepcion['tasa_cambio_aplicada'] as num).toDouble();
            }

            print(
              '  📦 Precio: \$${precioUnitario.toStringAsFixed(2)} $monedaFactura (tasa: $tasaCambio)',
            );

            // LÓGICA DE TU SQL: Calcular costo_real_cup
            double costoRealCUP;
            if (monedaFactura == 'USD') {
              costoRealCUP = precioUnitario * tasaCambio;
              costosOriginales.add(precioUnitario);
              hayUSD = true;
            } else {
              costoRealCUP = precioUnitario;
            }

            costosCUP.add(costoRealCUP);
          }
        }

        // Calcular promedios
        if (hayUSD && costosOriginales.isNotEmpty) {
          costoPromedio =
              costosOriginales.reduce((a, b) => a + b) /
              costosOriginales.length;
          costoPromedioCUP =
              costosCUP.reduce((a, b) => a + b) / costosCUP.length;
          monedaCosto = 'USD';
          print(
            '💵 Costo promedio: \$${costoPromedio.toStringAsFixed(2)} USD (\$${costoPromedioCUP.toStringAsFixed(2)} CUP)',
          );
        } else if (costosCUP.isNotEmpty) {
          costoPromedio = costosCUP.reduce((a, b) => a + b) / costosCUP.length;
          costoPromedioCUP = costoPromedio;
          monedaCosto = 'CUP';
          print('💵 Costo promedio: \$${costoPromedio.toStringAsFixed(2)} CUP');
        }
      } else {
        print('⚠️ No se encontraron recepciones para este producto');
      }

      // 3. Obtener ventas totales (últimos 30 días) - USAR EXTRACCIONES
      final fechaLimite = DateTime.now().subtract(const Duration(days: 30));

      final ventasResponse = await supabase
          .from('app_dat_extraccion_productos')
          .select('''
      cantidad,
      importe,
      app_dat_operaciones!inner(
        id,
        id_tienda,
        id_tipo_operacion,
        created_at
      )
    ''')
          .eq('id_producto', productId)
          .eq('app_dat_operaciones.id_tienda', idTienda)
          .eq('app_dat_operaciones.id_tipo_operacion', 2) // 2 = Venta
          .gte('app_dat_operaciones.created_at', fechaLimite.toIso8601String());

      print('💰 Ventas encontradas: ${ventasResponse.length}');

      double ventasTotales = 0.0;
      int cantidadVendida = 0;

      if (ventasResponse.isNotEmpty) {
        for (final venta in ventasResponse) {
          final cantidad = ((venta['cantidad'] ?? 0.0) as num).toDouble();
          final importe = ((venta['importe'] ?? 0.0) as num).toDouble();

          cantidadVendida += cantidad.toInt();
          ventasTotales += importe; // El importe ya está en CUP
        }
        print('📊 Cantidad vendida: $cantidadVendida unidades');
        print('💸 Ventas totales: \$${ventasTotales.toStringAsFixed(2)} CUP');
      } else {
        print('⚠️ No se encontraron ventas en los últimos 30 días');
      }

      // 4. Calcular porcentaje de utilidad usando costo en CUP
      double porcentajeUtilidad = 0.0;
      if (costoPromedioCUP > 0 && precioVenta > 0) {
        porcentajeUtilidad =
            ((precioVenta.toDouble() - costoPromedioCUP) / costoPromedioCUP) *
            100;
        print(
          '📈 Utilidad: ${porcentajeUtilidad.toStringAsFixed(1)}% (calculada con costo en CUP)',
        );
      }

      final resultado = {
        'precio_venta': precioVenta.toDouble(),
        'costo_promedio': costoPromedio,
        'costo_promedio_cup': costoPromedioCUP,
        'moneda_costo': monedaCosto,
        'tasa_cambio': tasaUSDGlobal,
        'ventas_totales': ventasTotales,
        'porcentaje_utilidad': porcentajeUtilidad,
        'cantidad_vendida': cantidadVendida,
      };

      print('✅ Detalles: $resultado');
      return resultado;
    } catch (e, stackTrace) {
      print('❌ Error: $e');
      print('Stack: $stackTrace');
      return {
        'precio_venta': 0.0,
        'costo_promedio': 0.0,
        'costo_promedio_cup': 0.0,
        'moneda_costo': 'CUP',
        'tasa_cambio': 1.0,
        'ventas_totales': 0.0,
        'porcentaje_utilidad': 0.0,
        'cantidad_vendida': 0,
      };
    }
  }
  // MÉTODOS PRIVADOS PARA DATOS POR DEFECTO

  static Map<String, dynamic> _getDefaultKPIs() {
    return {
      'disponible': false,
      'totalProductos': 0,
      'productosActivos': 0,
      'productosConStock': 0,
      'productosElaborados': 0,
      'valorTotalInventario': 0.0,
      'stockTotalUnidades': 0,
      'categoriasPrincipales': 0,
      'productosStockBajo': 0,
      'productosSinMovimiento': 0,
      'valorPromedioPorProducto': 0.0,
    };
  }

  static Map<String, dynamic> _getDefaultABCAnalysis() {
    return {
      'clasificacionA': {
        'cantidad': 0,
        'porcentaje': 0.0,
        'valorInventario': 0.0,
      },
      'clasificacionB': {
        'cantidad': 0,
        'porcentaje': 0.0,
        'valorInventario': 0.0,
      },
      'clasificacionC': {
        'cantidad': 0,
        'porcentaje': 0.0,
        'valorInventario': 0.0,
      },
      'totalAnalizado': 0,
      'fechaAnalisis': DateTime.now().toIso8601String(),
      'disponible': false,
    };
  }

  static List<Map<String, dynamic>> _getDefaultRecommendations() {
    return [
      {
        'tipo': 'info',
        'titulo': 'Sistema en funcionamiento',
        'descripcion': 'No hay recomendaciones específicas en este momento',
        'prioridad': 'baja',
        'accion': 'revisar_periodicamente',
        'productosAfectados': 0,
        'impactoEstimado': 'ninguno',
      },
    ];
  }

  /// Obtiene análisis BCG de productos
  static Future<Map<String, dynamic>> getBCGAnalysis() async {
    try {
      final userPrefs = UserPreferencesService();
      final idTienda = await userPrefs.getIdTienda();

      if (idTienda == null) {
        print('⚠️ No se encontró ID de tienda para análisis BCG');
        return _getDefaultBCGAnalysis();
      }

      print('📊 Obteniendo análisis BCG para tienda: $idTienda');

      final response = await _supabase
          .rpc('get_bcg_productos_sin_log', params: {'p_id_tienda': idTienda})
          .timeout(
            const Duration(seconds: 10),
            onTimeout: () {
              print('⏱️ Timeout obteniendo análisis BCG');
              return _getDefaultBCGAnalysis();
            },
          );

      // Validar que la respuesta tenga la estructura esperada
      if (response == null) {
        print('⚠️ Respuesta nula del análisis BCG');
        return _getDefaultBCGAnalysis();
      }

      final data = response as Map<String, dynamic>;

      // Validar campos requeridos
      if (!data.containsKey('productos') ||
          !data.containsKey('resumen') ||
          !data.containsKey('umbrales')) {
        print('⚠️ Respuesta BCG con estructura incompleta');
        return _getDefaultBCGAnalysis();
      }

      print('✅ Análisis BCG obtenido correctamente');
      return data;
    } catch (e) {
      print('❌ Error obteniendo análisis BCG: $e');
      // No lanzar excepción, retornar datos por defecto
      return _getDefaultBCGAnalysis();
    }
  }

  static Map<String, dynamic> _getDefaultBCGAnalysis() {
    return {
      'metadata': {
        'fecha_generacion': DateTime.now().toIso8601String(),
        'id_tienda': 0,
      },
      'umbrales': {'umbral_cuota': 0.0, 'umbral_crecimiento': 0.0},
      'productos': [],
      'resumen': {
        'total_productos': 0,
        'estrellas': 0,
        'vacas_lecheras': 0,
        'interrogantes': 0,
        'perros': 0,
        'ventas_totales': 0.0,
      },
      'disponible': false,
    };
  }
}
