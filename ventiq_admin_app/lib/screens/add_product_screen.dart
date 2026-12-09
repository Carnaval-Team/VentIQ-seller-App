import 'dart:convert';

import 'package:flutter/material.dart';

import 'package:supabase_flutter/supabase_flutter.dart';

import '../config/app_colors.dart';

import '../models/product.dart';

import '../services/product_service.dart';

import '../services/user_preferences_service.dart';

import '../services/openfoodfacts_service.dart';

import '../services/currency_service.dart';

import '../services/supplier_service.dart';

import '../services/barcode_service.dart';

import '../services/presentacion_editable_service.dart';

import '../services/image_picker_service.dart';

import 'barcode_scanner_screen.dart';

import '../utils/reglas_producto_combustible.dart';

import '../utils/number_formatter.dart';



final _supabase = Supabase.instance.client;



class AddProductScreen extends StatefulWidget {

  final Product? product;

  final VoidCallback? onProductSaved;



  /// Cuando se monta dentro de otra pantalla (versión web), no pinta su
  /// propio Scaffold ni AppBar.
  final bool embedded;

  /// Layout de dos columnas para escritorio: formulario a la izquierda y
  /// resumen fijo a la derecha. En móvil se mantiene la lista de siempre.
  final bool webLayout;

  const AddProductScreen({
    Key? key,
    this.product,
    this.onProductSaved,
    this.embedded = false,
    this.webLayout = false,
  })

    : super(key: key);



  @override

  State<AddProductScreen> createState() => _AddProductScreenState();

}



class _IngredientDialog extends StatefulWidget {

  final Map<String, dynamic>? ingrediente;

  final List<Map<String, dynamic>>? ingredientesExistentes;

  final Function(Map<String, dynamic>) onSave;



  const _IngredientDialog({

    this.ingrediente,

    this.ingredientesExistentes,

    required this.onSave,

  });



  @override

  State<_IngredientDialog> createState() => _IngredientDialogState();

}



class _AddProductScreenState extends State<AddProductScreen> {

  final _formKey = GlobalKey<FormState>();

  final _scrollController = ScrollController();



  // Controladores de texto

  final _skuController = TextEditingController();

  final _denominacionController = TextEditingController();

  final _nombreComercialController = TextEditingController();

  final _denominacionCortaController = TextEditingController();

  final _descripcionController = TextEditingController();

  final _descripcionCortaController = TextEditingController();

  final _unidadMedidaController =

      TextEditingController(); // New controller for unit of measure

  final _diasAlertController = TextEditingController();

  final _codigoBarrasController = TextEditingController();

  final _precioVentaController = TextEditingController();

  final _precioVentaUsdController = TextEditingController();

  double _usdRate = 0.0;

  final _cantidadPresentacionController = TextEditingController(

    text: '1',

  ); // Controller for presentation quantity

  final _cantidadUnidadMedidaController = TextEditingController(

    text: '1',

  ); // NUEVO CONTROLLER



  // Variables de estado

  bool _isLoading = false;

  bool _isLoadingData = true;

  bool _isLoadingOpenFoodFacts = false;

  String? _scannedBarcodeFormat;

  bool _isLoadingSubcategorias = false; // Estado de carga de subcategorías

  bool _isLoadingProveedores = false; // Estado de carga de proveedores

  bool _showAdvancedConfig =

      false; // Nueva variable para mostrar/ocultar configuración avanzada



  // Datos para dropdowns

  List<Map<String, dynamic>> _categorias = [];

  List<Map<String, dynamic>> _subcategorias = [];

  List<Map<String, dynamic>> _presentaciones = [];

  List<Map<String, dynamic>> _atributos = [];

  List<Map<String, dynamic>> _proveedores = [];



  // Selecciones

  int? _selectedCategoryId;

  List<int> _selectedSubcategorias = [];

  int? _selectedBasePresentationId; // Changed to single base presentation ID

  String _unidadMedida = ''; // New field for unit of measure

  int? _selectedSupplierId; // Proveedor seleccionado



  // Presentation management - Removed complex presentation management

  // Unidad de medida seleccionada

  int? _selectedUnidadMedidaId;



  // Checkboxes

  bool _esRefrigerado = false;

  bool _esFragil = false;

  bool _esPeligroso = false;

  bool _esVendible = true;

  bool _esComprable = true;

  bool _esInventariable = true;

  bool _esPorLotes = false;



  // Control de SKU manual

  bool _skuManual = false;



  // Campos para productos elaborados

  bool _esElaborado = false;

  bool _esServicio = false;

  bool _esCombustible = false;

  List<Map<String, dynamic>> _ingredientes = [];

  double _costoProduccionCalculado = 0.0;



  // Es paquete y datos recolectados en el diálogo post-creación

  bool _esPaquete = false;

  int? _paqueteUbicacionId;

  double? _paquetePrecioCosto;

  int? _paquetePresentacionId;



  // Listas dinámicas

  List<String> _etiquetas = [];

  List<Map<String, dynamic>> _multimedias = [];

  // URL de la imagen principal del producto (columna app_dat_producto.imagen).
  // La primera imagen que se sube en multimedia se usa como principal.
  String? _imagenPrincipalUrl;

  // Indica si se está subiendo una imagen a storage en este momento.
  bool _subiendoMultimedia = false;

  List<Map<String, dynamic>> _presentacionesAdicionales =

      []; // Additional presentations list

  List<Map<String, dynamic>> _selectedPresentaciones =

      []; // Selected presentations list



  /// FASE 2.0 presentaciones: que se puede editar y que no, por
  /// `app_dat_producto_presentacion.id`. Lo llena `_loadPresentacionesEditables`
  /// desde la RPC `fn_presentaciones_producto_editable`.
  ///
  /// Vacio = todavia no se sabe (producto nuevo, o la RPC fallo). En ese caso la
  /// UI NO bloquea: el trigger de la base es la red de seguridad real.
  Map<int, PresentacionEditable> _presentacionesEditables = {};



  // Variantes

  List<Map<String, dynamic>> _selectedVariantes = [];



  // New controllers for variantes

  int? _selectedAtributoId;

  final _variantePrecioController = TextEditingController();

  /// Estado actual de los checks de tipo, tal como lo consumen las reglas del
  /// combustible (`ReglasCombustible`).
  EstadoFlagsProducto get _estadoFlags => EstadoFlagsProducto(
    esCombustible: _esCombustible,
    esElaborado: _esElaborado,
    esServicio: _esServicio,
    esPaquete: _esPaquete,
    esInventariable: _esInventariable,
  );

  /// Vuelca el estado que devuelven las reglas en los campos del formulario.
  /// La decisión de qué se apaga y qué se limpia no se escribe aquí.
  void _aplicarEstadoFlags(EstadoFlagsProducto estado) {
    _esCombustible = estado.esCombustible;
    _esElaborado = estado.esElaborado;
    _esServicio = estado.esServicio;
    _esPaquete = estado.esPaquete;
    _esInventariable = estado.esInventariable;
    if (estado.limpiarIngredientes) {
      _ingredientes.clear();
      _costoProduccionCalculado = 0.0;
    }
  }



  @override

  void initState() {

    super.initState();

    if (widget.product != null) {

      print('🔄 ===== MODO EDICIÓN - CARGANDO DATOS DEL PRODUCTO =====');

      print('🔍 Producto ID: ${widget.product!.id}');

      print('🔍 Producto nombre: ${widget.product!.denominacion}');



      // Cargar datos básicos del producto

      _skuController.text = widget.product!.sku ?? '';

      _denominacionController.text = widget.product!.denominacion ?? '';

      _nombreComercialController.text = widget.product!.nombreComercial ?? '';

      _denominacionCortaController.text =

          widget.product!.denominacionCorta ?? '';

      _descripcionController.text = widget.product!.description ?? '';

      _descripcionCortaController.text = widget.product!.descripcionCorta ?? '';

      _unidadMedidaController.text = widget.product!.um ?? '';

      _diasAlertController.text =

          widget.product!.diasAlertCaducidad?.toString() ?? '';

      _codigoBarrasController.text = widget.product!.codigoBarras ?? '';



      // Debug: Verificar valores del modelo Product

      print('🔍 Valores del modelo Product:');

      print('  • denominacionCorta: "${widget.product!.denominacionCorta}"');

      print('  • descripcionCorta: "${widget.product!.descripcionCorta}"');

      print('  • codigoBarras: "${widget.product!.codigoBarras}"');

      print('  • nombreComercial: "${widget.product!.nombreComercial}"');



      // Debug: Verificar carga de campos específicos en controladores

      print('📝 Campos cargados en controladores:');

      print('  • Nombre comercial: "${_nombreComercialController.text}"');

      print('  • Denominación corta: "${_denominacionCortaController.text}"');

      print('  • Descripción corta: "${_descripcionCortaController.text}"');

      print('  • Código de barras: "${_codigoBarrasController.text}"');



      // Cargar precio de venta desde el modelo Product (0 es válido)

      _precioVentaController.text = widget.product!.basePrice.toString();

      print('✅ Precio base cargado: ${widget.product!.basePrice}');



      if (widget.product!.precioVentaUsd != null) {

        _precioVentaUsdController.text =

            widget.product!.precioVentaUsd!.toStringAsFixed(2);

      }



      // Cargar propiedades booleanas

      _esRefrigerado = widget.product!.esRefrigerado ?? false;

      _esFragil = widget.product!.esFragil ?? false;

      _esPeligroso = widget.product!.esPeligroso ?? false;

      _esVendible = widget.product!.esVendible ?? true;

      _esComprable = widget.product!.esComprable ?? true;

      _esInventariable = widget.product!.esInventariable ?? true;

      _esPorLotes = widget.product!.esPorLotes ?? false;

      _esElaborado = widget.product!.esElaborado ?? false;

      _esServicio = widget.product!.esServicio ?? false;

      _esCombustible = widget.product!.esCombustible;

      _esPaquete = widget.product!.esPaquete ?? false;



      // ✅ AGREGADO: Cargar categoría en modo edición

      final categoryId = int.tryParse(widget.product!.categoryId);

      if (categoryId != null) {

        _selectedCategoryId = categoryId;

        print('✅ Categoría cargada en initState: ID $categoryId');

      }



      // ✅ AGREGADO: Cargar proveedor en modo edición

      if (widget.product!.idProveedor != null) {

        _selectedSupplierId = widget.product!.idProveedor;

        print('✅ Proveedor cargado en initState: ID $_selectedSupplierId');

      }



      // Cargar listas

      _etiquetas = widget.product!.etiquetas ?? [];

      // Normalizar multimedias existentes a {'media': url}. El backend guarda la
      // columna `media`; versiones viejas de esta pantalla usaban {'url': ...}.
      _multimedias = (widget.product!.multimedias ?? [])
          .map<Map<String, dynamic>>((m) {
            final url = (m['media'] ?? m['url'] ?? '').toString();
            return {'media': url};
          })
          .where((m) => (m['media'] as String).isNotEmpty)
          .toList();

      // La imagen principal es la del producto (columna imagen).
      _imagenPrincipalUrl = (widget.product!.imageUrl.isNotEmpty)
          ? widget.product!.imageUrl
          : null;



      // Cargar presentaciones existentes

      if (widget.product!.presentaciones.isNotEmpty) {

        print(

          '🔍 Cargando presentaciones existentes: ${widget.product!.presentaciones.length}',

        );



        // Buscar la presentación base (es_base = true)

        final presentacionBase = widget.product!.presentaciones.firstWhere(

          (p) => p['es_base'] == true,

          orElse: () => widget.product!.presentaciones.first,

        );



        if (presentacionBase.isNotEmpty) {

          _selectedBasePresentationId = presentacionBase['id_presentacion'];

          _cantidadPresentacionController.text =

              presentacionBase['cantidad']?.toString() ?? '1';

          print(

            '✅ Presentación base cargada: ID ${_selectedBasePresentationId}, cantidad ${presentacionBase['cantidad']}',

          );

        }



        // Cargar presentaciones adicionales (es_base = false)

        _presentacionesAdicionales =

            widget.product!.presentaciones

                .where((p) => p['es_base'] != true)

                .map(

                  (p) => {

                    'id_presentacion': p['id_presentacion'],

                    'denominacion':

                        p['presentacion'] ??

                        p['denominacion'] ??

                        'Presentación',

                    'cantidad': p['cantidad'],

                  },

                )

                .toList();



        print(

          '✅ Presentaciones adicionales cargadas: ${_presentacionesAdicionales.length}',

        );

      }



      print('🔍 Es elaborado: $_esElaborado');

    } else {

      // MODO CREACIÓN - Inicializar valores por defecto para nuevo producto

      print('🆕 ===== MODO CREACIÓN DE NUEVO PRODUCTO =====');

      // Los controladores ya están inicializados con valores por defecto

      // Solo establecer valores por defecto para campos específicos

      _cantidadPresentacionController.text = '1';

      _cantidadUnidadMedidaController.text = '1';

    }

    _loadInitialData();

  }



  @override

  void dispose() {

    _skuController.dispose();

    _denominacionController.dispose();

    _nombreComercialController.dispose();

    _denominacionCortaController.dispose();

    _descripcionController.dispose();

    _descripcionCortaController.dispose();

    _unidadMedidaController.dispose(); // New controller for unit of measure

    _diasAlertController.dispose();

    _codigoBarrasController.dispose();

    _precioVentaController.dispose();

    _cantidadPresentacionController.dispose();

    _cantidadUnidadMedidaController.dispose(); // Dispose del nuevo controller

    _scrollController.dispose();

    _variantePrecioController.dispose();

    super.dispose();

  }



  Future<void> _loadInitialData() async {

    try {

      setState(() => _isLoadingData = true);



      // Cargar tasa USD y datos iniciales en paralelo

      final usdRateFuture = CurrencyService.getEffectiveUsdToCupRate();

      final futures = await Future.wait([

        ProductService.getCategorias(),

        ProductService.getPresentaciones(),

        ProductService.getAtributos(),

        _loadProveedoresFromService(),

      ]);

      _usdRate = await usdRateFuture;



      // ✅ NUEVO: En modo edición, cargar categoría y subcategorías ANTES del setState

      List<Map<String, dynamic>> subcategoriasParaEdicion = [];

      bool categoriaExisteEnTienda =

          true; // ✅ NUEVO: Flag para verificar si la categoría existe

      if (widget.product != null) {

        print('🏷️ Precargando categoría y subcategorías para edición...');

        final categoryId = int.tryParse(widget.product!.categoryId);

        if (categoryId != null) {

          // Asignar categorías temporalmente para poder buscar

          _categorias = futures[0];



          // ✅ NUEVO: Verificar si la categoría existe en la tienda

          final categoriaEncontrada = _categorias.any(

            (cat) => cat['id'] == categoryId,

          );

          categoriaExisteEnTienda = categoriaEncontrada;



          if (!categoriaEncontrada) {

            print('⚠️ La categoría ID $categoryId no existe en esta tienda');

            print('ℹ️ El usuario deberá seleccionar manualmente la categoría');

          } else {

            subcategoriasParaEdicion = _loadSubcategoriasSyncDirect(categoryId);

            print(

              '✅ Subcategorías precargadas: ${subcategoriasParaEdicion.length}',

            );



            // ✅ NUEVO: Si no hay subcategorías en la categoría, cargar desde API

            if (subcategoriasParaEdicion.isEmpty &&

                widget.product!.subcategorias.isNotEmpty) {

              print(

                '⚠️ No hay subcategorías en categoría pero el producto tiene subcategorías asignadas',

              );

              print('🔄 Cargando subcategorías desde API...');

              try {

                subcategoriasParaEdicion =

                    await _cargarSubcategoriasFormulario(categoryId);

                print(

                  '✅ Subcategorías cargadas desde API: ${subcategoriasParaEdicion.length}',

                );

              } catch (e) {

                print('❌ Error cargando subcategorías desde API: $e');

              }

            }

          }

        }

      }



      setState(() {

        _categorias = futures[0];

        _presentaciones = futures[1];

        _atributos = futures[2];

        _proveedores = futures[3];



        // Configurar valores por defecto solo para productos nuevos

        if (widget.product == null) {

          _setDefaultValues();

          _setDefaultUnidadMedida(); // Establecer unidad de medida por defecto

        } else {

          // MODO EDICIÓN: Cargar presentación base después de tener las presentaciones disponibles

          _loadBasePresentationForEditing();

          _loadExistingIngredients();

          // ✅ AGREGADO: Cargar unidad de medida en modo edición

          _loadUnidadMedidaForEditing();



          // ✅ NUEVO: Cargar categoría y subcategorías directamente

          _loadCategoryAndSubcategoriesForEditingDirect();



          // ✅ IMPORTANTE: Asignar las subcategorías precargadas

          _subcategorias = subcategoriasParaEdicion;

          print(

            '📌 Subcategorías asignadas en setState: ${_subcategorias.length}',

          );

          print(

            '📌 Subcategorías seleccionadas en setState: ${_selectedSubcategorias.length}',

          );

        }



        _isLoadingData = false;

      });



      // FASE 2.0 presentaciones: saber que se puede editar ANTES de que el
      // usuario escriba. El trigger trg_congelar_factor_presentacion rechaza en
      // la base el cambio de factor de una presentacion con movimientos
      // (SQLSTATE 23001); sin esto el usuario escribiria y recien al guardar
      // veria un error de Postgres.
      if (widget.product != null) {

        await _loadPresentacionesEditables();

      }

    } catch (e) {

      setState(() => _isLoadingData = false);

      _showErrorSnackBar('Error al cargar datos iniciales: $e');

    }

  }



  /// Carga las banderas de edicion de las presentaciones del producto.
  ///
  /// UNA sola llamada (`fn_presentaciones_producto_editable`) que devuelve la
  /// cadena completa con `factorEditable`, `puedeBorrarse` y el motivo. Si la
  /// RPC falla el mapa queda vacio: eso se interpreta como "no se pudo saber" y
  /// la UI NO bloquea nada — el trigger sigue siendo la red de seguridad real.
  Future<void> _loadPresentacionesEditables() async {

    final id = int.tryParse(widget.product!.id);

    if (id == null) return;

    final mapa = await PresentacionEditableService.mapaPorId(id);

    if (!mounted) return;

    setState(() => _presentacionesEditables = mapa);

  }



  /// Banderas de la presentacion base actualmente seleccionada, si se conocen.
  PresentacionEditable? get _basePresentacionEditable {

    if (_presentacionesEditables.isEmpty) return null;

    // El dropdown guarda el id del CATALOGO (app_nom_presentacion.id), no el del
    // vinculo, asi que hay que buscar por ahi.
    for (final p in _presentacionesEditables.values) {

      if (p.esBase && p.idNomPresentacion == _selectedBasePresentationId) {

        return p;

      }

    }

    return null;

  }



  /// Banderas de una presentacion adicional por su id de catalogo.
  PresentacionEditable? _editablePorIdNom(int? idNomPresentacion) {

    if (idNomPresentacion == null || _presentacionesEditables.isEmpty) {

      return null;

    }

    for (final p in _presentacionesEditables.values) {

      if (!p.esBase && p.idNomPresentacion == idNomPresentacion) return p;

    }

    return null;

  }



  /// Explica por que el factor esta bloqueado. El texto lo escribe el SQL para
  /// que coincida con lo que dice el trigger al rechazar.
  void _mostrarMotivoBloqueo(PresentacionEditable p) {

    showDialog<void>(

      context: context,

      builder: (ctx) => AlertDialog(

        title: Row(

          children: [

            const Icon(Icons.lock_outline, color: AppColors.primary),

            const SizedBox(width: 8),

            Expanded(child: Text('${p.nombre}: factor bloqueado')),

          ],

        ),

        content: Text(

          p.motivoBloqueo ??

              'Esta presentación ya tiene movimientos de inventario, '

                  'el factor no se puede cambiar.',

        ),

        actions: [

          TextButton(

            onPressed: () => Navigator.of(ctx).pop(),

            child: const Text('Entendido'),

          ),

        ],

      ),

    );

  }



  /// Carga la presentación base correcta en modo edición

  void _loadBasePresentationForEditing() {

    if (widget.product!.presentaciones.isNotEmpty &&

        _presentaciones.isNotEmpty) {

      print('🔍 Cargando presentación base para edición...');



      // Buscar la presentación base del producto

      final presentacionBase = widget.product!.presentaciones.firstWhere(

        (p) => p['es_base'] == true,

        orElse: () => widget.product!.presentaciones.first,

      );



      if (presentacionBase.isNotEmpty) {

        final idPresentacionProducto = presentacionBase['id_presentacion'];

        print('🔍 ID presentación del producto: $idPresentacionProducto');



        // Buscar la presentación correspondiente en la lista de presentaciones disponibles

        final presentacionDisponible = _presentaciones.firstWhere(

          (p) => p['id'] == idPresentacionProducto,

          orElse: () => <String, dynamic>{},

        );



        if (presentacionDisponible.isNotEmpty) {

          setState(() {

            _selectedBasePresentationId = presentacionDisponible['id'];

            _cantidadPresentacionController.text =

                presentacionBase['cantidad']?.toString() ?? '1';

          });



          print('✅ Presentación base cargada correctamente:');

          print('   - ID: ${_selectedBasePresentationId}');

          print('   - Denominación: ${presentacionDisponible['denominacion']}');

          print('   - Cantidad: ${presentacionBase['cantidad']}');

        } else {

          print(

            '⚠️ No se encontró presentación disponible con ID: $idPresentacionProducto',

          );

          // Fallback: usar la primera presentación disponible

          if (_presentaciones.isNotEmpty) {

            setState(() {

              _selectedBasePresentationId = _presentaciones.first['id'];

              _cantidadPresentacionController.text = '1';

            });

            print(

              '🔄 Usando presentación por defecto: ${_presentaciones.first['denominacion']}',

            );

          }

        }

      }

    }

  }



  /// Carga los ingredientes existentes para productos elaborados en modo edición

  Future<void> _loadExistingIngredients() async {

    if (widget.product == null) return;



    try {

      print('🍽️ Cargando ingredientes existentes para producto elaborado...');



      final ingredientesExistentes = await ProductService.getProductIngredients(

        widget.product!.id,

      );



      if (ingredientesExistentes.isNotEmpty) {

        print('✅ Ingredientes cargados: ${ingredientesExistentes.length}');



        // Convertir los ingredientes al formato esperado por la UI

        final ingredientesFormateados =

            ingredientesExistentes.map((ingrediente) {

              return {

                'id_producto': ingrediente['producto_id'],

                'nombre': ingrediente['producto_nombre'],

                'nombre_producto': ingrediente['producto_nombre'],

                'sku': ingrediente['producto_sku'],

                'imagen': ingrediente['producto_imagen'],

                'cantidad': ingrediente['cantidad_necesaria'],

                'unidad_medida': ingrediente['unidad_medida'],

                'unidad':
                    ingrediente['unidad_medida'], // ✅ Agregar para compatibilidad

                // Presentación guardada (filas nuevas). La usa el diálogo para
                // preseleccionar y el guardado para no perderla.
                'id_presentacion': ingrediente['id_presentacion'],

                'costo_unitario': 0.0,

                'stock_disponible': 0,

              };

            }).toList();



        setState(() {

          _ingredientes = ingredientesFormateados;

        });



        // Calcular el costo de producción

        _calcularCostoProduccion();



        print('✅ Ingredientes cargados en la UI: ${_ingredientes.length}');

        for (final ingrediente in _ingredientes) {

          print(

            '   - ${ingrediente['nombre_producto']}: ${ingrediente['cantidad']} ${ingrediente['unidad_medida']}',

          );

        }

      } else {

        print('ℹ️ No se encontraron ingredientes para este producto elaborado');

      }

    } catch (e) {

      print('❌ Error cargando ingredientes existentes: $e');

      _showErrorSnackBar('Error al cargar ingredientes: $e');

    }

  }



  /// ✅ NUEVO: Carga categoría y subcategorías directamente sin setState adicional

  void _loadCategoryAndSubcategoriesForEditingDirect() {

    if (widget.product == null) return;



    try {

      print('🏷️ Cargando categoría y subcategorías existentes (directo)...');



      // Cargar categoría usando categoryId del producto

      print('🔍 Product categoryId string: "${widget.product!.categoryId}"');

      final categoryId = int.tryParse(widget.product!.categoryId);

      print('🔍 Parsed categoryId: $categoryId');



      if (categoryId != null) {

        // ✅ NUEVO: Verificar si la categoría existe en la tienda

        final categoriaExiste = _categorias.any(

          (cat) => cat['id'] == categoryId,

        );



        if (!categoriaExiste) {

          print('⚠️ La categoría ID $categoryId no existe en esta tienda');

          print(

            'ℹ️ No se seleccionará automáticamente. Usuario debe elegir manualmente.',

          );

          // ✅ IMPORTANTE: Limpiar _selectedCategoryId y _selectedSubcategorias

          _selectedCategoryId = null;

          _selectedSubcategorias.clear();

          print('🧹 _selectedCategoryId y _selectedSubcategorias limpiados');

          return;

        }



        _selectedCategoryId = categoryId;

        print('✅ Categoría cargada: ID $categoryId');



        // Después de cargar las subcategorías, seleccionar las del producto

        if (widget.product!.subcategorias.isNotEmpty) {

          final subcategoriasIds =

              widget.product!.subcategorias

                  .map((sub) => sub['id'] as int?)

                  .where((id) => id != null)

                  .cast<int>()

                  .toList();



          _selectedSubcategorias = subcategoriasIds;



          print('✅ Subcategorías seleccionadas: ${subcategoriasIds.length}');

          for (final subcat in widget.product!.subcategorias) {

            print('   - ${subcat['denominacion']} (ID: ${subcat['id']})');

          }

        } else {

          print('⚠️ El producto no tiene subcategorías asignadas');

        }

      } else {

        print('⚠️ ID de categoría inválido: ${widget.product!.categoryId}');

      }

    } catch (e) {

      print('❌ Error cargando categoría y subcategorías: $e');

      // ✅ MODIFICADO: No mostrar error al usuario, solo log

      print('ℹ️ El usuario deberá seleccionar la categoría manualmente');

      // ✅ IMPORTANTE: Limpiar selecciones en caso de error

      _selectedCategoryId = null;

      _selectedSubcategorias.clear();

    }

  }



  /// ✅ NUEVO: Carga proveedores desde el servicio

  Future<List<Map<String, dynamic>>> _loadProveedoresFromService() async {

    try {

      print('🔄 Cargando proveedores de la tienda activa...');

      final suppliers = await SupplierService.getAllSuppliers();

      final proveedoresMap = suppliers

          .map((supplier) => {

                'id': supplier.id,

                'denominacion': supplier.denominacion,

                'sku_codigo': supplier.skuCodigo,

              })

          .toList();

      print('✅ Proveedores cargados: ${proveedoresMap.length}');

      return proveedoresMap;

    } catch (e) {

      print('❌ Error cargando proveedores: $e');

      return [];

    }

  }



  /// ✅ NUEVO: Carga subcategorías sin setState (retorna la lista)

  List<Map<String, dynamic>> _loadSubcategoriasSyncDirect(int categoryId) {

    try {

      print(

        '📂 Cargando subcategorías para categoría $categoryId (sync directo)...',

      );

      print('📊 Total de categorías disponibles: ${_categorias.length}');



      // Buscar la categoría

      final categoria = _categorias.firstWhere(

        (cat) {

          final catId = cat['id'];

          print('🔍 Comparando: cat[id]=$catId vs categoryId=$categoryId');

          return catId == categoryId;

        },

        orElse: () {

          print('⚠️ No se encontró categoría con ID $categoryId en la tienda');

          return <String, dynamic>{};

        },

      );



      if (categoria.isEmpty) {

        print('ℹ️ Categoría no encontrada en esta tienda');

        print('ℹ️ El usuario deberá seleccionar la categoría manualmente');

        return [];

      }



      print('✅ Categoría encontrada: ${categoria['denominacion']}');



      final subcategorias = categoria['subcategorias'] as List<dynamic>? ?? [];

      print('📋 Subcategorías en categoría: ${subcategorias.length}');



      final nuevasSubcategorias =

          subcategorias

              .map((subcat) {

                print(

                  '  - Subcategoría: ${subcat['denominacion']} (ID: ${subcat['id']})',

                );

                return {

                  'id': subcat['id'],

                  'denominacion': subcat['denominacion'],

                };

              })

              .cast<Map<String, dynamic>>()

              .toList();



      print(

        '✅ Subcategorías cargadas (sync directo): ${nuevasSubcategorias.length}',

      );

      return nuevasSubcategorias;

    } catch (e) {

      print('❌ Error cargando subcategorías (sync directo): $e');

      return [];

    }

  }



  /// Carga la categoría y subcategorías en modo edición (versión async para llamadas posteriores)

  Future<void> _loadCategoryAndSubcategoriesForEditing() async {

    if (widget.product == null) return;



    try {

      print('🏷️ Cargando categoría y subcategorías existentes...');



      // Cargar categoría usando categoryId del producto

      print('🔍 Product categoryId string: "${widget.product!.categoryId}"');

      final categoryId = int.tryParse(widget.product!.categoryId);

      print('🔍 Parsed categoryId: $categoryId');



      if (categoryId != null) {

        setState(() {

          _selectedCategoryId = categoryId;

        });



        print('✅ Categoría cargada: ID $categoryId');



        // Cargar subcategorías de esta categoría

        await _loadSubcategorias(categoryId);



        // Después de cargar las subcategorías, seleccionar las del producto

        if (widget.product!.subcategorias.isNotEmpty) {

          final subcategoriasIds =

              widget.product!.subcategorias

                  .map((sub) => sub['id'] as int?)

                  .where((id) => id != null)

                  .cast<int>()

                  .toList();



          setState(() {

            _selectedSubcategorias = subcategoriasIds;

          });



          print('✅ Subcategorías cargadas: ${subcategoriasIds.length}');

          for (final subcat in widget.product!.subcategorias) {

            print('   - ${subcat['denominacion']} (ID: ${subcat['id']})');

          }

        }

      } else {

        print('⚠️ ID de categoría inválido: ${widget.product!.categoryId}');

      }

    } catch (e) {

      print('❌ Error cargando categoría y subcategorías: $e');

      _showErrorSnackBar('Error al cargar categoría y subcategorías: $e');

    }

  }



  /// ✅ NUEVO: Carga subcategorías de forma síncrona para modo edición

  void _loadSubcategoriasSync(int categoryId) {

    try {

      print('📂 Cargando subcategorías para categoría $categoryId (sync)...');

      print('📊 Total de categorías disponibles: ${_categorias.length}');



      // Buscar la categoría

      final categoria = _categorias.firstWhere(

        (cat) {

          final catId = cat['id'];

          print('🔍 Comparando: cat[id]=$catId vs categoryId=$categoryId');

          return catId == categoryId;

        },

        orElse: () {

          print('⚠️ No se encontró categoría con ID $categoryId');

          return <String, dynamic>{};

        },

      );



      if (categoria.isEmpty) {

        print('❌ Categoría no encontrada');

        return;

      }



      print('✅ Categoría encontrada: ${categoria['denominacion']}');



      final subcategorias = categoria['subcategorias'] as List<dynamic>? ?? [];

      print('📋 Subcategorías en categoría: ${subcategorias.length}');



      final nuevasSubcategorias =

          subcategorias

              .map((subcat) {

                print(

                  '  - Subcategoría: ${subcat['denominacion']} (ID: ${subcat['id']})',

                );

                return {

                  'id': subcat['id'],

                  'denominacion': subcat['denominacion'],

                };

              })

              .cast<Map<String, dynamic>>()

              .toList();



      print('✅ Subcategorías cargadas (sync): ${nuevasSubcategorias.length}');

      print('📌 Subcategorías seleccionadas antes: $_selectedSubcategorias');



      // ✅ IMPORTANTE: Usar setState para actualizar la UI

      setState(() {

        _subcategorias = nuevasSubcategorias;

      });



      print('📌 Subcategorías seleccionadas después: $_selectedSubcategorias');

    } catch (e) {

      print('❌ Error cargando subcategorías (sync): $e');

    }

  }



  /// ✅ NUEVO: Carga la unidad de medida en modo edición

  Future<void> _loadUnidadMedidaForEditing() async {

    if (widget.product == null) return;



    try {

      print('📏 Cargando unidad de medida existente...');



      // Obtener unidades de medida disponibles

      final unidades = await ProductService.getUnidadesMedida();



      if (unidades.isEmpty) {

        print('⚠️ No hay unidades de medida disponibles');

        return;

      }



      // Buscar la unidad de medida del producto por su texto (widget.product!.um)

      final umProducto = widget.product!.um ?? '';

      print('🔍 Buscando unidad de medida: "$umProducto"');



      final unidadEncontrada = unidades.firstWhere((unidad) {

        final denominacion =

            (unidad['denominacion'] ?? '').toString().toLowerCase();

        final abreviatura =

            (unidad['abreviatura'] ?? '').toString().toLowerCase();

        return denominacion == umProducto.toLowerCase() ||

            abreviatura == umProducto.toLowerCase();

      }, orElse: () => <String, dynamic>{});



      if (unidadEncontrada.isNotEmpty) {

        setState(() {

          _selectedUnidadMedidaId = unidadEncontrada['id'];

        });

        print(

          '✅ Unidad de medida cargada: ID ${unidadEncontrada['id']}, ${unidadEncontrada['denominacion']}',

        );

      } else {

        print('⚠️ No se encontró unidad de medida: "$umProducto"');

        // Usar la primera unidad disponible como fallback

        if (unidades.isNotEmpty) {

          setState(() {

            _selectedUnidadMedidaId = unidades.first['id'];

          });

          print(

            '🔄 Usando unidad por defecto: ${unidades.first['denominacion']}',

          );

        }

      }

    } catch (e) {

      print('❌ Error cargando unidad de medida: $e');

      _showErrorSnackBar('Error al cargar unidad de medida: $e');

    }

  }



  /// Establece valores por defecto para productos nuevos

  void _setDefaultValues() {

    print('🔧 Estableciendo valores por defecto para nuevo producto...');



    // Establecer presentación base por defecto (primera disponible)

    if (_presentaciones.isNotEmpty) {

      _selectedBasePresentationId = _presentaciones.first['id'];

      print(

        '✅ Presentación base por defecto: ${_presentaciones.first['denominacion']}',

      );

    }



    // Establecer unidad de medida por defecto

    _unidadMedidaController.text = 'und'; // Unidad por defecto

    _selectedUnidadMedidaId = 1; // ID por defecto para "unidad"



    // Establecer cantidades por defecto

    _cantidadPresentacionController.text = '1';

    _cantidadUnidadMedidaController.text = '1';



    // Establecer valores booleanos por defecto

    _esVendible = true;

    _esComprable = true;

    _esInventariable = true;

    _esElaborado = false;

    _esServicio = false;

    _esCombustible = false;

    _esRefrigerado = false;

    _esFragil = false;

    _esPeligroso = false;

    _esPorLotes = false;

    _esPaquete = false;



    print('✅ Valores por defecto establecidos correctamente');

  }



  /// Establece la unidad de medida "Unidad" por defecto

  Future<void> _setDefaultUnidadMedida() async {

    try {

      print('🔧 Estableciendo unidad de medida por defecto...');



      // Cargar unidades de medida

      final unidades = await ProductService.getUnidadesMedida();



      // Buscar "Unidad" en la lista (puede ser "Unidad", "unidad", "und", etc.)

      final unidadDefecto = unidades.firstWhere(

        (unidad) {

          final denominacion =

              (unidad['denominacion'] ?? '').toString().toLowerCase();

          final abreviatura =

              (unidad['abreviatura'] ?? '').toString().toLowerCase();

          return denominacion.contains('unidad') ||

              abreviatura == 'und' ||

              abreviatura == 'unidad' ||

              denominacion == 'unidad';

        },

        orElse:

            () => unidades.isNotEmpty ? unidades.first : <String, dynamic>{},

      );



      if (unidadDefecto.isNotEmpty) {

        setState(() {

          _selectedUnidadMedidaId = unidadDefecto['id'];

          _unidadMedidaController.text = unidadDefecto['abreviatura'] ?? 'und';

        });

        print(

          '✅ Unidad de medida por defecto establecida: ${unidadDefecto['denominacion']} (${unidadDefecto['abreviatura']})',

        );

      } else {

        print(

          '⚠️ No se encontró unidad de medida por defecto, usando valores hardcoded',

        );

        setState(() {

          _selectedUnidadMedidaId = 1;

          _unidadMedidaController.text = 'und';

        });

      }

    } catch (e) {

      print('❌ Error estableciendo unidad de medida por defecto: $e');

      // Fallback a valores hardcoded

      setState(() {

        _selectedUnidadMedidaId = 1;

        _unidadMedidaController.text = 'und';

      });

    }

  }



  /// Subcategorías que el formulario puede ofrecer para [categoryId].

  ///

  /// Regla única del fichero: primero las visibles, que son las de gestión. Si

  /// la categoría no tiene ninguna —caso de una categoría *especial*, donde un

  /// trigger de la base creó solo la «General» con `oculta = true`— se piden

  /// también las ocultas. Esa «General» es un cajón del sistema, no una

  /// subcategoría de gestión: no se lista para no ensuciar la gestión, pero sí

  /// es un destino válido para el producto, así que sin ella el alta quedaría

  /// bloqueada pidiendo crear una subcategoría a mano.

  ///

  /// En edición se conservan además las subcategorías que el producto ya tiene

  /// en su categoría, aunque estén ocultas, para que sigan apareciendo

  /// seleccionadas. Para una categoría normal (sin ocultas) nada cambia.

  Future<List<Map<String, dynamic>>> _cargarSubcategoriasFormulario(

    int categoryId,

  ) async {

    var subcategorias = await ProductService.getSubcategorias(categoryId);

    if (subcategorias.isEmpty) {

      subcategorias = await ProductService.getSubcategorias(

        categoryId,

        soloVisibles: false,

      );

    }

    final producto = widget.product;

    if (producto == null || producto.subcategorias.isEmpty) {

      return subcategorias;

    }

    // Solo cuando se está cargando la categoría del propio producto: si el

    // usuario cambia de categoría en edición, las subcategorías anteriores no

    // pintan nada en la lista nueva (serían un enlace a una subcategoría ajena).

    if (int.tryParse(producto.categoryId) != categoryId) {

      return subcategorias;

    }

    final ids = subcategorias.map((subcat) => subcat['id']).toSet();

    final resultado = [...subcategorias];

    for (final asignada in producto.subcategorias) {

      final id = asignada['id'];

      if (id == null || ids.contains(id)) continue;

      resultado.add({'id': id, 'denominacion': asignada['denominacion']});

    }

    return resultado;

  }

  Future<void> _loadSubcategorias(int categoryId) async {

    try {

      setState(() {

        _isLoadingSubcategorias = true;

        _subcategorias = [];

        // ✅ ACTUALIZADO: Solo limpiar selecciones en modo creación, no en edición

        if (widget.product == null) {

          _selectedSubcategorias

              .clear(); // Limpiar selecciones previas solo en creación

        }

      });



      final subcategorias = await _cargarSubcategoriasFormulario(categoryId);



      setState(() {

        _subcategorias = subcategorias;

        _isLoadingSubcategorias = false;



        // ✅ NUEVO: Selección automática si hay una sola subcategoría.

        // Cubre la «General» oculta de las categorías especiales: es la única

        // opción del cajón del sistema y el usuario no debe elegir nada ni crear

        // una subcategoría a mano.

        if (subcategorias.length == 1 && widget.product == null) {

          _selectedSubcategorias.add(subcategorias.first['id']);

          print(

            '✅ Subcategoría única seleccionada automáticamente: ${subcategorias.first['denominacion']}',

          );

        }

      });



      // Solo generar SKU en modo creación, no en edición

      if (widget.product == null) {

        _generateSKU(); // Generar SKU cuando cambia la categoría

      }



      print('✅ Subcategorías cargadas: ${subcategorias.length}');

      if (subcategorias.length == 1) {

        print('🎯 Subcategoría única seleccionada automáticamente');

      }

    } catch (e) {

      print('❌ Error cargando subcategorías: $e');

      setState(() {

        _subcategorias = [];

        _isLoadingSubcategorias = false;

      });

    }

  }



  void _generateSKU() {

    // No generar SKU en modo edición - preservar el SKU original

    if (widget.product != null) {

      print('🔒 Modo edición: SKU no se regenera, se preserva el original');

      return;

    }



    // No generar SKU si está en modo manual

    if (_skuManual) {

      print('✋ SKU manual activado: no se genera automáticamente');

      return;

    }



    String sku = '';



    // Agregar código de categoría

    if (_selectedCategoryId != null) {

      final categoria = _categorias.firstWhere(

        (cat) => cat['id'] == _selectedCategoryId,

        orElse: () => {'denominacion': 'CAT'},

      );

      final catCode = categoria['denominacion']

          .toString()

          .toUpperCase()

          .replaceAll(RegExp(r'[^A-Z0-9]'), '')

          .substring(

            0,

            categoria['denominacion'].toString().length >= 3

                ? 3

                : categoria['denominacion'].toString().length,

          );

      sku += catCode;

    }



    // Agregar código de subcategoría

    if (_selectedSubcategorias.isNotEmpty) {

      final subcategoria = _subcategorias.firstWhere(

        (subcat) => subcat['id'] == _selectedSubcategorias.first,

        orElse: () => {'denominacion': 'SUB'},

      );

      final subCode = subcategoria['denominacion']

          .toString()

          .toUpperCase()

          .replaceAll(RegExp(r'[^A-Z0-9]'), '')

          .substring(

            0,

            subcategoria['denominacion'].toString().length >= 2

                ? 2

                : subcategoria['denominacion'].toString().length,

          );

      sku += '-$subCode';

    }



    // Agregar códigos de variantes

    for (var variante in _selectedVariantes) {

      final opciones =

          variante['opciones'] as List<Map<String, dynamic>>? ?? [];

      for (var opcion in opciones.take(1)) {

        // Solo la primera opción

        final varCode = opcion['valor']

            .toString()

            .toUpperCase()

            .replaceAll(RegExp(r'[^A-Z0-9]'), '')

            .substring(

              0,

              opcion['valor'].toString().length >= 2

                  ? 2

                  : opcion['valor'].toString().length,

            );

        sku += '-$varCode';

      }

    }



    // Agregar timestamp para unicidad

    final timestamp = DateTime.now().millisecondsSinceEpoch

        .toString()

        .substring(8);

    sku += '-$timestamp';



    // Actualizar el campo SKU

    setState(() {

      _skuController.text =

          sku.isNotEmpty

              ? sku

              : 'PROD-${DateTime.now().millisecondsSinceEpoch.toString().substring(8)}';

    });

  }



  @override

  Widget build(BuildContext context) {

    return Scaffold(

      appBar: widget.embedded ? null : AppBar(

        title: Text(

          widget.product != null ? 'Editar Producto' : 'Agregar Producto',

          style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600),

        ),

        backgroundColor: AppColors.primary,

        foregroundColor: Colors.white,

        elevation: 0,

        actions: [

          IconButton(

            onPressed: _isLoading || _isLoadingOpenFoodFacts ? null : _openBarcodeScanner,

            icon: _isLoadingOpenFoodFacts

                ? const SizedBox(

                    width: 20,

                    height: 20,

                    child: CircularProgressIndicator(

                      strokeWidth: 2,

                      color: Colors.white,

                    ),

                  )

                : const Icon(Icons.qr_code_scanner),

            tooltip: 'Escanear código de barras',

          ),

          TextButton(

            onPressed: _isLoading ? null : _saveProduct,

            child:

                _isLoading

                    ? const Row(

                      mainAxisSize: MainAxisSize.min,

                      children: [

                        SizedBox(

                          width: 16,

                          height: 16,

                          child: CircularProgressIndicator(

                            strokeWidth: 2,

                            color: Colors.white,

                          ),

                        ),

                        SizedBox(width: 8),

                        Text(

                          'GUARDANDO...',

                          style: TextStyle(

                            color: Colors.white54,

                            fontWeight: FontWeight.w600,

                          ),

                        ),

                      ],

                    )

                    : Text(

                      widget.product != null ? 'ACTUALIZAR' : 'GUARDAR',

                      style: const TextStyle(

                        color: Colors.white,

                        fontWeight: FontWeight.w600,

                      ),

                    ),

          ),

        ],

      ),

      body:

          _isLoadingData

              ? const Center(

                child: Column(

                  mainAxisAlignment: MainAxisAlignment.center,

                  children: [

                    CircularProgressIndicator(),

                    SizedBox(height: 16),

                    Text('Cargando datos...'),

                  ],

                ),

              )

              : Form(

                key: _formKey,

                child: widget.webLayout

                    ? _buildWebBody()

                    : ListView(

                  controller: _scrollController,

                  padding: const EdgeInsets.all(16),

                  children: [

                    _buildEssentialFieldsSection(),

                    const SizedBox(height: 32),

                    _buildPresentacionesAdicionalesSection(),

                    const SizedBox(height: 32),

                    _buildAdvancedFieldsSection(),

                  ],

                ),

              ),

    );

  }



  /// Cuerpo de dos columnas para escritorio: formulario a la izquierda y
  /// resumen fijo a la derecha. Reutiliza las mismas secciones del layout
  /// móvil, así que la lógica de guardado no se duplica.
  Widget _buildWebBody() {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          flex: 8,
          child: ListView(
            controller: _scrollController,
            padding: const EdgeInsets.fromLTRB(4, 4, 16, 24),
            children: [
              _buildEssentialFieldsSection(),
              const SizedBox(height: 16),
              _buildPresentacionesAdicionalesSection(),
              const SizedBox(height: 16),
              _buildAdvancedFieldsSection(),
            ],
          ),
        ),
        Expanded(
          flex: 4,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(0, 4, 4, 24),
            child: _buildWebSummary(),
          ),
        ),
      ],
    );
  }

  String _resumenCategoriaNombre() {
    if (_selectedCategoryId == null) return 'Sin categoría';
    for (final categoria in _categorias) {
      if ((categoria['id'] as num?)?.toInt() == _selectedCategoryId) {
        return categoria['denominacion']?.toString() ?? 'Sin categoría';
      }
    }
    return 'Sin categoría';
  }

  String _resumenTipo() {
    if (_esCombustible) return 'Combustible';
    if (_esServicio) return 'Servicio';
    if (_esPaquete) return 'Paquete';
    if (_esElaborado) return 'Elaborado';
    return 'Físico';
  }

  Color _resumenTipoColor() {
    if (_esCombustible) return AppColors.success;
    if (_esServicio) return const Color(0xFF7C3AED);
    if (_esPaquete) return AppColors.textSecondary;
    if (_esElaborado) return AppColors.warning;
    return AppColors.info;
  }

  Widget _resumenChip(String label, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withOpacity(0.10),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withOpacity(0.28)),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }

  Widget _requisitoRow(bool cumple, String label) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Icon(
            cumple ? Icons.check_circle : Icons.radio_button_unchecked,
            size: 15,
            color: cumple ? AppColors.success : AppColors.textLight,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: cumple ? AppColors.textPrimary : AppColors.textSecondary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildWebSummary() {
    final tipoColor = _resumenTipoColor();

    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: AppColors.border),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(
                  Icons.description_outlined,
                  size: 18,
                  color: AppColors.primary,
                ),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    'Resumen del producto',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: AppColors.textPrimary,
                    ),
                  ),
                ),
                _resumenChip(
                  widget.product == null ? 'Nuevo' : 'Editar',
                  AppColors.primary,
                ),
              ],
            ),
            const SizedBox(height: 12),
            Container(height: 1, color: AppColors.border),
            const SizedBox(height: 14),
            Center(
              child: Container(
                width: 96,
                height: 96,
                decoration: BoxDecoration(
                  color: AppColors.background,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: AppColors.border),
                ),
                clipBehavior: Clip.antiAlias,
                child: (_imagenPrincipalUrl ?? '').isEmpty
                    ? const Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          Icons.image_outlined,
                          size: 22,
                          color: AppColors.textLight,
                        ),
                        SizedBox(height: 4),
                        Text(
                          'Sin imagen',
                          style: TextStyle(
                            fontSize: 10.5,
                            color: AppColors.textLight,
                          ),
                        ),
                      ],
                    )
                    : Image.network(
                      _imagenPrincipalUrl!,
                      fit: BoxFit.cover,
                      errorBuilder: (_, __, ___) => const Icon(
                        Icons.image_not_supported_outlined,
                        size: 22,
                        color: AppColors.textLight,
                      ),
                    ),
              ),
            ),
            const SizedBox(height: 12),
            // El campo que usa el formulario es "Nombre del Producto"
            // (`_denominacionController`); `_nombreComercialController` ya no se
            // edita a mano, así que el resumen no lo usa.
            ValueListenableBuilder<TextEditingValue>(
              valueListenable: _denominacionController,
              builder: (context, value, _) {
                final nombre = value.text.trim();
                return Text(
                  nombre.isEmpty ? 'Producto sin nombre' : nombre,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: nombre.isEmpty
                        ? AppColors.textLight
                        : AppColors.textPrimary,
                  ),
                );
              },
            ),
            const SizedBox(height: 2),
            Center(
              child: Text(
                _resumenCategoriaNombre(),
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 11.5,
                  color: AppColors.textSecondary,
                ),
              ),
            ),
            const SizedBox(height: 8),
            Center(
              child: Wrap(
                spacing: 6,
                children: [
                  _resumenChip(_resumenTipo(), tipoColor),
                  ValueListenableBuilder<TextEditingValue>(
                    valueListenable: _skuController,
                    builder: (context, value, _) {
                      final sku = value.text.trim();
                      if (sku.isEmpty) return const SizedBox.shrink();
                      return _resumenChip(sku, AppColors.textSecondary);
                    },
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            ValueListenableBuilder<TextEditingValue>(
              valueListenable: _precioVentaController,
              builder: (context, value, _) {
                final cup = double.tryParse(
                      value.text.replaceAll(',', '.').trim(),
                    ) ??
                    0;
                final equivalente =
                    (_usdRate > 0 && cup > 0) ? cup / _usdRate : 0.0;
                return Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.background,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: AppColors.border),
                  ),
                  child: Column(
                    children: [
                      Text(
                        cup > 0
                            ? '${NumberFormatter.formatCurrency(cup)} CUP'
                            : 'Sin precio',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w700,
                          color: cup > 0
                              ? AppColors.textPrimary
                              : AppColors.textLight,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                      if (equivalente > 0)
                        Text(
                          '≈ ${equivalente.toStringAsFixed(2)} USD',
                          style: const TextStyle(
                            fontSize: 11,
                            color: AppColors.textSecondary,
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                    ],
                  ),
                );
              },
            ),
            const SizedBox(height: 14),
            Container(height: 1, color: AppColors.border),
            const SizedBox(height: 12),
            const Text(
              'REQUISITOS',
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.5,
                color: AppColors.textSecondary,
              ),
            ),
            const SizedBox(height: 6),
            ValueListenableBuilder<TextEditingValue>(
              valueListenable: _denominacionController,
              builder: (context, value, _) => _requisitoRow(
                value.text.trim().isNotEmpty,
                'Nombre del producto',
              ),
            ),
            // Requisitos alineados con lo que `_saveProduct` valida de verdad:
            // nombre, categoría, subcategoría, precio y presentación base.
            _requisitoRow(_selectedCategoryId != null, 'Categoría'),
            _requisitoRow(
              _selectedSubcategorias.isNotEmpty,
              'Subcategoría',
            ),
            ValueListenableBuilder<TextEditingValue>(
              valueListenable: _precioVentaController,
              builder: (context, value, _) => _requisitoRow(
                (double.tryParse(
                          value.text.replaceAll(',', '.').trim(),
                        ) ??
                        0) >
                    0,
                'Precio de venta',
              ),
            ),
            ValueListenableBuilder<TextEditingValue>(
              valueListenable: _unidadMedidaController,
              builder: (context, value, _) => _requisitoRow(
                _selectedBasePresentationId != null ||
                    value.text.trim().isNotEmpty,
                'Presentación base',
              ),
            ),
            const SizedBox(height: 14),
            Container(height: 1, color: AppColors.border),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              height: 38,
              child: FilledButton(
                onPressed: _isLoading ? null : _saveProduct,
                style: FilledButton.styleFrom(
                  backgroundColor: AppColors.primary,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(9),
                  ),
                ),
                child:
                    _isLoading
                        ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                        : const Text(
                          'Guardar producto',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
              ),
            ),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              height: 36,
              child: OutlinedButton(
                onPressed: () => Navigator.of(context).maybePop(),
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppColors.textPrimary,
                  side: const BorderSide(color: AppColors.border),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(9),
                  ),
                ),
                child: const Text(
                  'Cancelar',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEssentialFieldsSection() {

    return Card(

      child: Padding(

        padding: const EdgeInsets.all(16),

        child: Column(

          crossAxisAlignment: CrossAxisAlignment.start,

          children: [

            const Text(

              'Información Esencial',

              style: TextStyle(

                fontSize: 18,

                fontWeight: FontWeight.w600,

                color: AppColors.primary,

              ),

            ),

            const SizedBox(height: 24),



            // Subsección: Información Básica

            _buildBasicInfoSubsection(),

            const SizedBox(height: 24),



            // Subsección: Precio de Venta

            _buildPriceSubsection(),

            const SizedBox(height: 24),



            // Subsección: Presentación Base

            _buildBasePresentationSubsection(),

            const SizedBox(height: 16),

          ],

        ),

      ),

    );

  }



  Widget _buildBasicInfoSubsection() {

    return Column(

      crossAxisAlignment: CrossAxisAlignment.start,

      children: [

        Row(

          children: [

            Icon(Icons.info_outline, color: AppColors.primary, size: 20),

            const SizedBox(width: 8),

            const Text(

              'Información Básica',

              style: TextStyle(

                fontSize: 16,

                fontWeight: FontWeight.w600,

                color: AppColors.textPrimary,

              ),

            ),

          ],

        ),

        const SizedBox(height: 16),

        // SKU - Editable en creación y edición

        TextFormField(

          controller: _skuController,

          decoration: InputDecoration(

            labelText: 'SKU *',

            hintText:

                _skuManual || widget.product != null

                    ? 'Ingrese el SKU manualmente'

                    : 'Se genera automáticamente',

            border: const OutlineInputBorder(),

            suffixIcon: Icon(

              _skuManual || widget.product != null

                  ? Icons.edit

                  : Icons.auto_awesome,

              color: AppColors.primary,

            ),

          ),

          readOnly:

              widget.product != null

                  ? !_skuManual // En modo edición: solo editable si _skuManual está activado

                  : !_skuManual, // En modo creación: solo editable si _skuManual está activado

          validator: (value) {

            if (value == null || value.isEmpty) {

              return 'El SKU es requerido';

            }

            return null;

          },

        ),

        // Switch para SKU manual (solo en modo creación)

        if (widget.product == null) ...[

          const SizedBox(height: 8),

          Row(

            children: [

              Switch(

                value: _skuManual,

                onChanged: (value) {

                  setState(() {

                    _skuManual = value;

                    if (!_skuManual) {

                      // Si se desactiva el modo manual, generar SKU automáticamente

                      _generateSKU();

                    } else {

                      // Si se activa el modo manual, limpiar el campo para que el usuario lo llene

                      _skuController.clear();

                    }

                  });

                },

                activeColor: AppColors.primary,

              ),

              const SizedBox(width: 8),

              Expanded(

                child: Text(

                  'SKU Manual',

                  style: TextStyle(

                    fontSize: 14,

                    color: _skuManual ? AppColors.primary : Colors.grey[600],

                    fontWeight:

                        _skuManual ? FontWeight.w500 : FontWeight.normal,

                  ),

                ),

              ),

              if (_skuManual)

                Icon(Icons.info_outline, size: 16, color: Colors.grey[600]),

            ],

          ),

        ]

        // ✅ NUEVO: Switch para editar SKU en modo edición

        else if (widget.product != null) ...[

          const SizedBox(height: 8),

          Row(

            children: [

              Switch(

                value: _skuManual,

                onChanged: (value) {

                  setState(() {

                    _skuManual = value;

                  });

                },

                activeColor: AppColors.primary,

              ),

              const SizedBox(width: 8),

              Expanded(

                child: Text(

                  'Editar SKU',

                  style: TextStyle(

                    fontSize: 14,

                    color: _skuManual ? AppColors.primary : Colors.grey[600],

                    fontWeight:

                        _skuManual ? FontWeight.w500 : FontWeight.normal,

                  ),

                ),

              ),

              if (_skuManual)

                Icon(Icons.info_outline, size: 16, color: Colors.grey[600]),

            ],

          ),

          if (_skuManual)

            Padding(

              padding: const EdgeInsets.only(left: 56, top: 4),

              child: Text(

                'Ingrese un SKU único para el producto',

                style: TextStyle(fontSize: 12, color: Colors.grey[600]),

              ),

            ),

        ],

        const SizedBox(height: 16),

        // Denominación

        TextFormField(

          controller: _denominacionController,

          decoration: const InputDecoration(

            labelText: 'Nombre del Producto *',

            hintText: 'Nombre completo del producto',

            border: OutlineInputBorder(),

          ),

          validator: (value) {

            if (value == null || value.isEmpty) {

              return 'El nombre del producto es requerido';

            }

            return null;

          },

        ),

        const SizedBox(height: 16),

        // Descripción

        TextFormField(

          controller: _descripcionController,

          decoration: const InputDecoration(

            labelText: 'Descripción',

            hintText: 'Descripción del producto',

            border: OutlineInputBorder(),

          ),

          maxLines: 3,

        ),

        const SizedBox(height: 16),

        // Categoría

        if (_categorias.isEmpty) ...[

          Container(

            padding: const EdgeInsets.all(16),

            decoration: BoxDecoration(

              color: Colors.orange.shade50,

              borderRadius: BorderRadius.circular(8),

              border: Border.all(color: Colors.orange.shade200),

            ),

            child: Column(

              crossAxisAlignment: CrossAxisAlignment.start,

              children: [

                Row(

                  children: [

                    Icon(Icons.info_outline, color: Colors.orange.shade700),

                    const SizedBox(width: 8),

                    const Text(

                      'No hay categorías disponibles',

                      style: TextStyle(

                        fontWeight: FontWeight.w600,

                        fontSize: 16,

                      ),

                    ),

                  ],

                ),

                const SizedBox(height: 8),

                const Text(

                  'Para crear un producto necesitas al menos una categoría con una subcategoría.',

                  style: TextStyle(fontSize: 14),

                ),

                const SizedBox(height: 12),

                SizedBox(

                  width: double.infinity,

                  child: ElevatedButton.icon(

                    onPressed: _showCreateCategoryDialog,

                    icon: const Icon(Icons.add),

                    label: const Text('Crear Primera Categoría'),

                    style: ElevatedButton.styleFrom(

                      backgroundColor: AppColors.primary,

                      foregroundColor: Colors.white,

                    ),

                  ),

                ),

              ],

            ),

          ),

        ] else ...[

          DropdownButtonFormField<int>(

            value: _selectedCategoryId,

            decoration: InputDecoration(

              labelText: 'Categoría *',

              border: const OutlineInputBorder(),

              suffixIcon: IconButton(

                icon: const Icon(Icons.add_circle_outline),

                onPressed: _showCreateCategoryDialog,

                tooltip: 'Crear nueva categoría',

              ),

            ),

            items:

                _categorias.map((categoria) {

                  return DropdownMenuItem<int>(

                    value: categoria['id'],

                    child: Text(categoria['denominacion']),

                  );

                }).toList(),

            onChanged: (value) {

              print('🏷️ Categoría cambiada de $_selectedCategoryId a $value');

              setState(() {

                _selectedCategoryId = value;

                _selectedSubcategorias.clear();

              });

              if (value != null) {

                _loadSubcategorias(value);

              }

            },

            validator: (value) {

              if (value == null) {

                return 'Selecciona una categoría';

              }

              return null;

            },

          ),

        ],

        // Subcategorías - Siempre visible con estados mejorados

        const SizedBox(height: 16),

        _buildSubcategoriasSection(),

        const SizedBox(height: 16),

        // Proveedor - Nuevo campo

        _buildProveedorSection(),

      ],

    );

  }



  /// Construye la sección de subcategorías con estados mejorados

  Widget _buildSubcategoriasSection() {

    // ✅ DEBUG: Logs para verificar estado al renderizar

    print('🎨 Renderizando subcategorías:');

    print('  • _selectedCategoryId: $_selectedCategoryId');

    print('  • _subcategorias.length: ${_subcategorias.length}');

    print(

      '  • _selectedSubcategorias.length: ${_selectedSubcategorias.length}',

    );

    print('  • _isLoadingSubcategorias: $_isLoadingSubcategorias');



    return Column(

      crossAxisAlignment: CrossAxisAlignment.start,

      children: [

        Row(

          children: [

            const Text(

              'Subcategorías',

              style: TextStyle(

                fontSize: 16,

                fontWeight: FontWeight.w500,

                color: AppColors.textPrimary,

              ),

            ),

            const SizedBox(width: 8),

            if (_isLoadingSubcategorias)

              const SizedBox(

                width: 16,

                height: 16,

                child: CircularProgressIndicator(

                  strokeWidth: 2,

                  color: AppColors.primary,

                ),

              ),

          ],

        ),

        const SizedBox(height: 8),



        // Estado: Sin categoría seleccionada

        if (_selectedCategoryId == null) ...[

          Container(

            padding: const EdgeInsets.all(16),

            decoration: BoxDecoration(

              color: Colors.blue.shade50,

              borderRadius: BorderRadius.circular(8),

              border: Border.all(color: Colors.blue.shade200),

            ),

            child: Row(

              children: [

                Icon(Icons.info_outline, color: Colors.blue.shade700),

                const SizedBox(width: 12),

                const Expanded(

                  child: Text(

                    'Selecciona una categoría para ver las subcategorías disponibles',

                    style: TextStyle(fontSize: 14, color: Colors.blue),

                  ),

                ),

              ],

            ),

          ),

        ]

        // Estado: Categoría seleccionada pero sin subcategorías

        else if (_subcategorias.isEmpty && !_isLoadingSubcategorias) ...[

          Container(

            padding: const EdgeInsets.all(16),

            decoration: BoxDecoration(

              color: Colors.orange.shade50,

              borderRadius: BorderRadius.circular(8),

              border: Border.all(color: Colors.orange.shade200),

            ),

            child: Column(

              crossAxisAlignment: CrossAxisAlignment.start,

              children: [

                Row(

                  children: [

                    Icon(Icons.warning_outlined, color: Colors.orange.shade700),

                    const SizedBox(width: 12),

                    const Expanded(

                      child: Text(

                        'No hay subcategorías disponibles para esta categoría',

                        style: TextStyle(

                          fontSize: 14,

                          fontWeight: FontWeight.w500,

                        ),

                      ),

                    ),

                  ],

                ),

                const SizedBox(height: 12),

                SizedBox(

                  width: double.infinity,

                  child: OutlinedButton.icon(

                    onPressed: () => _showCreateSubcategoryDialog(),

                    icon: const Icon(Icons.add),

                    label: const Text('Crear Subcategoría'),

                    style: OutlinedButton.styleFrom(

                      foregroundColor: AppColors.primary,

                      side: const BorderSide(color: AppColors.primary),

                    ),

                  ),

                ),

              ],

            ),

          ),

        ]

        // Estado: Subcategorías disponibles

        else if (_subcategorias.isNotEmpty) ...[

          Wrap(

            spacing: 8,

            runSpacing: 8,

            children:

                _subcategorias.map((subcat) {

                  final isSelected = _selectedSubcategorias.contains(

                    subcat['id'],

                  );

                  return FilterChip(

                    label: Text(subcat['denominacion']),

                    selected: isSelected,

                    onSelected: (selected) {

                      setState(() {

                        if (selected) {

                          _selectedSubcategorias.add(subcat['id']);

                        } else {

                          _selectedSubcategorias.remove(subcat['id']);

                        }

                      });

                      // Solo generar SKU en modo creación, no en edición

                      if (widget.product == null) {

                        _generateSKU();

                      }

                    },

                    selectedColor: AppColors.primary.withOpacity(0.2),

                    checkmarkColor: AppColors.primary,

                  );

                }).toList(),

          ),

          const SizedBox(height: 8),

          OutlinedButton.icon(

            onPressed: () => _showCreateSubcategoryDialog(),

            icon: const Icon(Icons.add, size: 16),

            label: const Text('Agregar Subcategoría'),

            style: OutlinedButton.styleFrom(

              foregroundColor: AppColors.primary,

              side: const BorderSide(color: AppColors.primary),

              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),

              minimumSize: const Size(0, 32),

            ),

          ),

        ],

      ],

    );

  }



  /// Construye la sección de proveedor

  Widget _buildProveedorSection() {

    print('🎨 Renderizando proveedor:');

    print('  • _selectedSupplierId: $_selectedSupplierId');

    print('  • _proveedores.length: ${_proveedores.length}');



    return Column(

      crossAxisAlignment: CrossAxisAlignment.start,

      children: [

        Row(

          children: [

            Icon(Icons.local_shipping, color: AppColors.primary, size: 20),

            const SizedBox(width: 8),

            const Text(

              'Proveedor',

              style: TextStyle(

                fontSize: 16,

                fontWeight: FontWeight.w500,

                color: AppColors.textPrimary,

              ),

            ),

          ],

        ),

        const SizedBox(height: 8),

        // Dropdown de proveedor

        DropdownButtonFormField<int?>(

          value: _selectedSupplierId,

          decoration: InputDecoration(

            labelText: 'Proveedor',

            hintText: 'Selecciona un proveedor (opcional)',

            border: const OutlineInputBorder(),

            suffixIcon: _selectedSupplierId != null

                ? IconButton(

                    icon: const Icon(Icons.clear),

                    onPressed: () {

                      setState(() {

                        _selectedSupplierId = null;

                      });

                    },

                  )

                : null,

          ),

          items: [

            const DropdownMenuItem<int?>(

              value: null,

              child: Text('Sin proveedor'),

            ),

            ..._proveedores.map((proveedor) {

              return DropdownMenuItem<int?>(

                value: proveedor['id'],

                child: Text(

                  '${proveedor['denominacion']} (${proveedor['sku_codigo']})',

                ),

              );

            }).toList(),

          ],

          onChanged: (value) {

            setState(() {

              _selectedSupplierId = value;

            });

            print('✅ Proveedor seleccionado: $_selectedSupplierId');

          },

        ),

      ],

    );

  }



  Widget _buildPriceSubsection() {

    return Column(

      crossAxisAlignment: CrossAxisAlignment.start,

      children: [

        Row(

          children: [

            Icon(Icons.attach_money, color: AppColors.primary, size: 20),

            const SizedBox(width: 8),

            const Text(

              'Precio de Venta',

              style: TextStyle(

                fontSize: 16,

                fontWeight: FontWeight.w600,

                color: AppColors.textPrimary,

              ),

            ),

          ],

        ),

        const SizedBox(height: 16),

        TextFormField(

          controller: _precioVentaController,

          decoration: const InputDecoration(

            labelText: 'Precio de Venta CUP *',

            hintText: '0.00',

            prefixText: '₱ ',

            border: OutlineInputBorder(),

            helperText: 'Precio base en Pesos Cubanos',

          ),

          keyboardType: const TextInputType.numberWithOptions(decimal: true),

          onChanged: (value) {

            if (_usdRate > 0) {

              final cup = double.tryParse(value);

              if (cup != null && cup >= 0) {

                final usdText = (cup / _usdRate).toStringAsFixed(2);

                if (_precioVentaUsdController.text != usdText) {

                  _precioVentaUsdController.text = usdText;

                }

              } else if (value.isEmpty) {

                _precioVentaUsdController.clear();

              }

              setState(() {});

            }

          },

          validator: (value) {

            if (value == null || value.isEmpty) {

              return 'El precio de venta CUP es requerido';

            }

            final price = double.tryParse(value);

            if (price == null || price < 0) {

              return 'Ingresa un precio válido (0 o mayor)';

            }

            return null;

          },

        ),

        const SizedBox(height: 12),

        TextFormField(

          controller: _precioVentaUsdController,

          decoration: InputDecoration(

            labelText: 'Precio de Venta USD',

            hintText: '0.00',

            prefixText: '\$ ',

            border: const OutlineInputBorder(),

            helperText: _usdRate > 0

                ? 'Tasa actual: ${_usdRate.toStringAsFixed(0)} CUP/USD'

                : 'Cargando tasa de cambio...',

          ),

          keyboardType: const TextInputType.numberWithOptions(decimal: true),

          onChanged: (value) {

            if (_usdRate > 0) {

              final usd = double.tryParse(value);

              if (usd != null && usd >= 0) {

                final cupText = (usd * _usdRate).toStringAsFixed(2);

                if (_precioVentaController.text != cupText) {

                  _precioVentaController.text = cupText;

                }

              } else if (value.isEmpty) {

                _precioVentaController.clear();

              }

              setState(() {});

            }

          },

        ),

      ],

    );

  }



  Widget _buildBasePresentationSubsection() {

    return Column(

      crossAxisAlignment: CrossAxisAlignment.start,

      children: [

        Row(

          children: [

            Icon(Icons.inventory_2, color: AppColors.primary, size: 20),

            const SizedBox(width: 8),

            const Text(

              'Presentación Base',

              style: TextStyle(

                fontSize: 16,

                fontWeight: FontWeight.w600,

                color: AppColors.textPrimary,

              ),

            ),

          ],

        ),

        const SizedBox(height: 16),

        if (_presentaciones.isEmpty)

          const Text(

            'Cargando presentaciones...',

            style: TextStyle(color: AppColors.textSecondary),

          )

        else

          Column(

            crossAxisAlignment: CrossAxisAlignment.start,

            children: [

              const Text(

                'Configuración de Presentación Base',

                style: TextStyle(

                  fontSize: 16,

                  fontWeight: FontWeight.w600,

                  color: AppColors.primary,

                ),

              ),

              const SizedBox(height: 12),

              Row(

                children: [

                  // Dropdown de presentación

                  Expanded(

                    flex: 3,

                    child: DropdownButtonFormField<int>(

                      value: _selectedBasePresentationId,

                      decoration: const InputDecoration(

                        labelText: 'Tipo de Presentación *',

                        border: OutlineInputBorder(),

                        helperText: '',

                      ),

                      items:

                          _presentaciones.map((presentacion) {

                            return DropdownMenuItem<int>(

                              value: presentacion['id'],

                              child: Text(presentacion['denominacion']),

                            );

                          }).toList(),

                      onChanged: (value) {

                        setState(() => _selectedBasePresentationId = value);

                      },

                      validator:

                          (value) =>

                              value == null

                                  ? 'Seleccione una presentación'

                                  : null,

                    ),

                  ),

                  const SizedBox(width: 12),

                  // Campo de cantidad

                  Expanded(

                    flex: 2,

                    child: TextFormField(

                      controller: _cantidadPresentacionController,

                      // FASE 2.0: si la presentacion base ya tiene movimientos,
                      // el factor esta congelado en la base por
                      // trg_congelar_factor_presentacion. Se bloquea aca para
                      // que el usuario no escriba en vano.
                      readOnly: _basePresentacionEditable?.factorEditable == false,

                      decoration: InputDecoration(

                        labelText: 'Cantidad *',

                        border: const OutlineInputBorder(),

                        helperText:
                            _basePresentacionEditable?.factorEditable == false
                                ? 'Bloqueado: ya tiene movimientos'
                                : 'Unidades por presentación',

                        helperMaxLines: 2,

                        suffixIcon:
                            _basePresentacionEditable?.factorEditable == false
                                ? IconButton(
                                    icon: const Icon(Icons.lock_outline,
                                        size: 18),
                                    tooltip: 'Por qué está bloqueado',
                                    onPressed: () => _mostrarMotivoBloqueo(
                                        _basePresentacionEditable!),
                                  )
                                : null,

                        filled: _basePresentacionEditable?.factorEditable == false,

                        fillColor: Colors.grey.shade100,

                      ),

                      keyboardType: const TextInputType.numberWithOptions(

                        decimal: true,

                      ),

                      validator: (value) {

                        if (value == null || value.isEmpty) return 'Requerido';

                        final cantidad = double.tryParse(value);

                        if (cantidad == null || cantidad <= 0)

                          return 'Cantidad inválida';

                        return null;

                      },

                    ),

                  ),

                ],

              ),

              const SizedBox(height: 12),

              // Segunda fila: Unidad de medida y cantidad por unidad

              Row(

                children: [

                  // Dropdown de unidad de medida

                  Expanded(

                    flex: 2,

                    child: FutureBuilder<List<Map<String, dynamic>>>(

                      future: ProductService.getUnidadesMedida(),

                      builder: (context, snapshot) {

                        if (snapshot.connectionState ==

                            ConnectionState.waiting) {

                          return const SizedBox(

                            height: 56,

                            child: Center(child: CircularProgressIndicator()),

                          );

                        }



                        // DESPUÉS - Código corregido:

                        final unidades = snapshot.data ?? [];

                        if (unidades.isEmpty) {

                          return TextFormField(

                            controller: _unidadMedidaController,

                            decoration: const InputDecoration(

                              labelText: 'Unidad de Medida *',

                              border: OutlineInputBorder(),

                              helperText: '',

                            ),

                            validator:

                                (value) =>

                                    value?.isEmpty == true ? 'Requerido' : null,

                          );

                        }



                        // ✅ DEDUPLICAR POR 'abreviatura' PARA EVITAR DUPLICADOS

                        final uniqueUnidades = <String, Map<String, dynamic>>{};

                        for (final unidad in unidades) {

                          final abreviatura =

                              unidad['abreviatura']?.toString() ?? '';

                          if (abreviatura.isNotEmpty) {

                            uniqueUnidades[abreviatura] = unidad;

                          }

                        }

                        final unidadesLimpias = uniqueUnidades.values.toList();



                        // ✅ VALIDAR QUE EL VALOR ACTUAL EXISTE EN LA LISTA

                        String? currentValue =

                            _unidadMedidaController.text.isNotEmpty

                                ? _unidadMedidaController.text

                                : null;



                        if (currentValue != null &&

                            !unidadesLimpias.any(

                              (u) => u['abreviatura'] == currentValue,

                            )) {

                          currentValue = null;

                          _unidadMedidaController.text = '';

                        }



                        return DropdownButtonFormField<String>(

                          value: currentValue,

                          decoration: const InputDecoration(

                            labelText: 'Unidad de Medida *',

                            helperText: '',

                            border: OutlineInputBorder(),

                          ),

                          items:

                              unidadesLimpias.map((unidad) {

                                return DropdownMenuItem<String>(

                                  value: unidad['abreviatura'],

                                  child: Text(

                                    '${unidad['denominacion']} (${unidad['abreviatura']})',

                                  ),

                                );

                              }).toList(),

                          onChanged: (value) {

                            setState(() {

                              _unidadMedidaController.text = value ?? '';

                              final unidadSeleccionada = unidadesLimpias

                                  .firstWhere(

                                    (unidad) => unidad['abreviatura'] == value,

                                    orElse: () => {'id': 1},

                                  );

                              _selectedUnidadMedidaId =

                                  unidadSeleccionada['id'];

                            });

                          },

                          validator:

                              (value) =>

                                  value == null || value.isEmpty

                                      ? 'Seleccione una unidad'

                                      : null,

                        );

                      },

                    ),

                  ),

                  const SizedBox(width: 12),

                  // Campo de cantidad de unidad de medida

                  Expanded(

                    flex: 1,

                    child: TextFormField(

                      controller: _cantidadUnidadMedidaController,

                      decoration: const InputDecoration(

                        labelText: 'Cantidad UM *',

                        border: OutlineInputBorder(),

                        helperText: 'Cantidad de UM por presentación',

                      ),

                      keyboardType: const TextInputType.numberWithOptions(

                        decimal: true,

                      ),

                      validator: (value) {

                        if (value == null || value.isEmpty) return 'Requerido';

                        final cantidad = double.tryParse(value);

                        if (cantidad == null || cantidad <= 0)

                          return 'Cantidad inválida';

                        return null;

                      },

                    ),

                  ),

                ],

              ),

              const SizedBox(height: 12),

              // Información adicional

              Container(

                padding: const EdgeInsets.all(12),

                decoration: BoxDecoration(

                  color: Colors.blue[50],

                  borderRadius: BorderRadius.circular(8),

                  border: Border.all(color: Colors.blue[200]!),

                ),

                child: Row(

                  children: [

                    Icon(Icons.info_outline, color: Colors.blue[700], size: 20),

                    const SizedBox(width: 8),

                    Expanded(

                      child: Text(

                        'La presentación base define la unidad mínima de venta. Ejemplo: 1 Unidad = 1 und, 1 Caja = 24 und',

                        style: TextStyle(fontSize: 12, color: Colors.blue[700]),

                      ),

                    ),

                  ],

                ),

              ),

            ],

          ),

        const SizedBox(height: 8),

        Container(

          padding: const EdgeInsets.all(12),

          decoration: BoxDecoration(

            color: AppColors.primary.withOpacity(0.1),

            borderRadius: BorderRadius.circular(8),

            border: Border.all(color: AppColors.primary.withOpacity(0.3)),

          ),

          child: Row(

            children: [

              Icon(Icons.info_outline, color: AppColors.primary, size: 16),

              const SizedBox(width: 8),

              Expanded(

                child: Text(

                  'La presentación base define la unidad mínima de venta y será usada como referencia para presentaciones adicionales.',

                  style: TextStyle(fontSize: 12, color: AppColors.primary),

                ),

              ),

            ],

          ),

        ),

      ],

    );

  }



  Widget _buildPresentacionesAdicionalesSection() {

    return Card(

      child: Padding(

        padding: const EdgeInsets.all(16),

        child: Column(

          crossAxisAlignment: CrossAxisAlignment.start,

          children: [

            Row(

              mainAxisAlignment: MainAxisAlignment.spaceBetween,

              children: [

                const Expanded(

                  child: Text(

                    'Presentaciones Adicionales',

                    style: TextStyle(

                      fontSize: 18,

                      fontWeight: FontWeight.w600,

                      color: AppColors.textPrimary,

                    ),

                  ),

                ),

                TextButton.icon(

                  onPressed:

                      _selectedBasePresentationId != null

                          ? _addPresentacionAdicional

                          : null,

                  icon: const Icon(Icons.add, size: 18),

                  label: const Text('Agregar', style: TextStyle(fontSize: 14)),

                  style: TextButton.styleFrom(

                    padding: const EdgeInsets.symmetric(

                      horizontal: 8,

                      vertical: 4,

                    ),

                  ),

                ),

              ],

            ),

            const SizedBox(height: 16),

            if (_presentacionesAdicionales.isEmpty)

              const Text(

                'No hay presentaciones adicionales configuradas.\nEjemplo: Blister 6 unidades, Caja 24 unidades, Pallet 2479 unidades.',

                style: TextStyle(color: AppColors.textSecondary),

                textAlign: TextAlign.center,

              )

            else

              ListView.builder(

                shrinkWrap: true,

                physics: const NeverScrollableScrollPhysics(),

                itemCount: _presentacionesAdicionales.length,

                itemBuilder: (context, index) {

                  final presentacion = _presentacionesAdicionales[index];

                  final basePresentacion = _presentaciones.firstWhere(

                    (p) => p['id'] == _selectedBasePresentationId,

                    orElse: () => {'denominacion': 'unidad'},

                  );



                  // FASE 2.0: candados que vienen de la base.
                  // `editable` null = todavia no se sabe (producto nuevo o la RPC
                  // fallo): no se bloquea nada, el trigger es la red real.
                  final editable = _editablePorIdNom(

                    presentacion['id_presentacion'] as int?,

                  );

                  final factorCongelado = editable?.factorEditable == false;

                  final noSePuedeBorrar = editable?.puedeBorrarse == false;



                  return Card(

                    margin: const EdgeInsets.only(bottom: 8),

                    child: ListTile(

                      leading: Container(

                        padding: const EdgeInsets.all(8),

                        decoration: BoxDecoration(

                          color: AppColors.primary.withOpacity(0.1),

                          borderRadius: BorderRadius.circular(8),

                        ),

                        child: const Icon(

                          Icons.inventory_2,

                          color: AppColors.primary,

                          size: 20,

                        ),

                      ),

                      title: Text(presentacion['denominacion']),

                      subtitle: Column(

                        crossAxisAlignment: CrossAxisAlignment.start,

                        children: [

                          Text(

                            '1 ${presentacion['denominacion']} = ${presentacion['cantidad']} ${basePresentacion['denominacion']}',

                            style: const TextStyle(

                              color: AppColors.textSecondary,

                            ),

                          ),

                          if (presentacion['precio'] != null)

                            Text(

                              'Precio: \$${presentacion['precio'].toStringAsFixed(2)}',

                              style: const TextStyle(

                                color: AppColors.primary,

                                fontWeight: FontWeight.w500,

                              ),

                            ),

                          // FASE 2.0: decirlo en la fila, no recien al guardar.
                          if (factorCongelado)

                            Padding(

                              padding: const EdgeInsets.only(top: 4),

                              child: Row(

                                children: [

                                  const Icon(

                                    Icons.lock_outline,

                                    size: 14,

                                    color: AppColors.textSecondary,

                                  ),

                                  const SizedBox(width: 4),

                                  Expanded(

                                    child: Text(

                                      'Factor bloqueado: ya tiene movimientos',

                                      style: TextStyle(

                                        fontSize: 11,

                                        color: Colors.orange.shade800,

                                      ),

                                    ),

                                  ),

                                ],

                              ),

                            ),

                        ],

                      ),

                      trailing: Row(

                        mainAxisSize: MainAxisSize.min,

                        children: [

                          IconButton(

                            icon: Icon(

                              factorCongelado ? Icons.lock_outline : Icons.edit,

                              size: 20,

                            ),

                            // El factor esta congelado en la base: abrir el
                            // dialogo de edicion solo llevaria a un 23001 al
                            // guardar. Se explica en vez de dejar intentar.
                            onPressed: factorCongelado

                                ? () => _mostrarMotivoBloqueo(editable!)

                                : () => _editPresentacionAdicional(index),

                            tooltip: factorCongelado

                                ? 'Por qué no se puede editar'

                                : 'Editar',

                          ),

                          IconButton(

                            icon: Icon(

                              Icons.delete,

                              color: noSePuedeBorrar

                                  ? Colors.grey

                                  : Colors.red,

                              size: 20,

                            ),

                            onPressed: noSePuedeBorrar

                                ? () => _mostrarMotivoBloqueo(editable!)

                                : () => _removePresentacionAdicional(index),

                            tooltip: noSePuedeBorrar

                                ? 'No se puede eliminar'

                                : 'Eliminar',

                          ),

                        ],

                      ),

                    ),

                  );

                },

              ),

          ],

        ),

      ),

    );

  }



  Widget _buildAdvancedFieldsSection() {

    return Column(

      children: [

        // Propiedades del producto

        Card(

          child: Padding(

            padding: const EdgeInsets.all(16),

            child: Column(

              crossAxisAlignment: CrossAxisAlignment.start,

              children: [

                const Text(

                  'Propiedades del Producto',

                  style: TextStyle(

                    fontSize: 18,

                    fontWeight: FontWeight.w600,

                    color: AppColors.textPrimary,

                  ),

                ),

                const SizedBox(height: 16),

                CheckboxListTile(

                  title: const Text('Es Refrigerado'),

                  subtitle: const Text('Requiere refrigeración'),

                  value: _esRefrigerado,

                  onChanged:

                      (value) =>

                          setState(() => _esRefrigerado = value ?? false),

                ),

                CheckboxListTile(

                  title: const Text('Es Frágil'),

                  subtitle: const Text('Requiere manejo especial'),

                  value: _esFragil,

                  onChanged:

                      (value) => setState(() => _esFragil = value ?? false),

                ),

                CheckboxListTile(

                  title: const Text('Es Peligroso'),

                  subtitle: const Text('Producto peligroso o tóxico'),

                  value: _esPeligroso,

                  onChanged:

                      (value) => setState(() => _esPeligroso = value ?? false),

                ),

                CheckboxListTile(

                  title: const Text('Es Vendible'),

                  subtitle: const Text('Disponible para venta'),

                  value: _esVendible,

                  onChanged:

                      (value) => setState(() => _esVendible = value ?? true),

                ),

                CheckboxListTile(

                  title: const Text('Es Comprable'),

                  subtitle: const Text('Se puede comprar a proveedores'),

                  value: _esComprable,

                  onChanged:

                      (value) => setState(() => _esComprable = value ?? true),

                ),

                CheckboxListTile(

                  title: const Text('Es Inventariable'),

                  subtitle: const Text('Se controla en inventario'),

                  value: _esInventariable,

                  onChanged:

                      (value) =>

                          setState(() => _esInventariable = value ?? true),

                ),

                CheckboxListTile(

                  title: const Text('Es Elaborado'),

                  subtitle: Text(

                    _esCombustible

                        ? ReglasCombustible.subtituloBloqueado

                        : 'Producto elaborado con ingredientes',

                  ),

                  value: _esElaborado,

                  onChanged: _esCombustible

                      ? null

                      : (value) => setState(() {

                          _aplicarEstadoFlags(

                            ReglasCombustible.aplicarTipo(

                              actual: _estadoFlags,

                              tipo: TipoProductoExcluido.elaborado,

                              valor: value ?? false,

                            ),

                          );

                        }),

                ),

                CheckboxListTile(

                  title: const Text('Es Servicio'),

                  subtitle: Text(

                    _esCombustible

                        ? ReglasCombustible.subtituloBloqueado

                        : 'Servicio a clientes, puede necesitar productos',

                  ),

                  value: _esServicio,

                  onChanged: _esCombustible

                      ? null

                      : (value) => setState(() {

                          _aplicarEstadoFlags(

                            ReglasCombustible.aplicarTipo(

                              actual: _estadoFlags,

                              tipo: TipoProductoExcluido.servicio,

                              valor: value ?? false,

                            ),

                          );

                        }),

                ),

                CheckboxListTile(

                  title: const Text('Es combustible'),

                  subtitle: const Text(

                    'Puede usarse en modo servicentro (gasolina, diesel, etc.)',

                  ),

                  value: _esCombustible,

                  onChanged:

                      (value) => setState(() {

                        _aplicarEstadoFlags(

                          ReglasCombustible.aplicar(

                            esCombustible: value ?? false,

                            esElaborado: _esElaborado,

                            esServicio: _esServicio,

                            esPaquete: _esPaquete,

                            esInventariable: _esInventariable,

                          ),

                        );

                      }),

                ),

                // Sección de ingredientes para productos elaborados

                if (_esElaborado || _esServicio) ...[

                  const SizedBox(height: 16),

                  Card(

                    child: Padding(

                      padding: const EdgeInsets.all(16),

                      child: Column(

                        crossAxisAlignment: CrossAxisAlignment.start,

                        children: [

                          Row(

                            mainAxisAlignment: MainAxisAlignment.spaceBetween,

                            children: [

                              Text(

                                _esServicio ? 'Productos' : 'Ingredientes',

                                style: TextStyle(

                                  fontSize: 18,

                                  fontWeight: FontWeight.bold,

                                ),

                              ),

                              ElevatedButton.icon(

                                onPressed: _agregarIngrediente,

                                icon: const Icon(Icons.add),

                                label: const Text('Agregar'),

                                style: ElevatedButton.styleFrom(

                                  backgroundColor: AppColors.primary,

                                  foregroundColor: Colors.white,

                                ),

                              ),

                            ],

                          ),

                          const SizedBox(height: 12),

                          if (_ingredientes.isEmpty)

                            const Text(

                              'No hay ingredientes agregados',

                              style: TextStyle(

                                color: Colors.grey,

                                fontStyle: FontStyle.italic,

                              ),

                            )

                          else

                            ListView.builder(

                              shrinkWrap: true,

                              physics: const NeverScrollableScrollPhysics(),

                              itemCount: _ingredientes.length,

                              itemBuilder: (context, index) {

                                final ingrediente = _ingredientes[index];

                                return Card(

                                  margin: const EdgeInsets.only(bottom: 8),

                                  child: ListTile(

                                    leading: CircleAvatar(

                                      backgroundColor: AppColors.primary

                                          .withOpacity(0.1),

                                      child: Text(

                                        (ingrediente['nombre'] ?? 'I')[0]

                                            .toUpperCase(),

                                        style: TextStyle(

                                          color: AppColors.primary,

                                        ),

                                      ),

                                    ),

                                    title: Text(

                                      ingrediente['nombre'] ?? 'Ingrediente',

                                    ),

                                    subtitle: Column(

                                      crossAxisAlignment:

                                          CrossAxisAlignment.start,

                                      children: [

                                        Text(

                                          'Cantidad: ${ingrediente['cantidad']} '
                                          '${ingrediente['unidad_medida'] ?? ingrediente['unidad'] ?? 'und'}',

                                        ),

                                        // Mostrar insignia de elaborado en el texto también

                                        if (ingrediente['es_elaborado'] == true)

                                          const Text(

                                            '🍽️ Producto Elaborado',

                                            style: TextStyle(

                                              color: Colors.orange,

                                              fontWeight: FontWeight.bold,

                                              fontSize: 12,

                                            ),

                                          ),

                                      ],

                                    ),

                                    trailing: Row(

                                      mainAxisSize: MainAxisSize.min,

                                      children: [

                                        IconButton(

                                          icon: const Icon(

                                            Icons.edit,

                                            color: Colors.blue,

                                          ),

                                          onPressed:

                                              () => _editarIngrediente(index),

                                        ),

                                        IconButton(

                                          icon: const Icon(

                                            Icons.delete,

                                            color: Colors.red,

                                          ),

                                          onPressed:

                                              () => _eliminarIngrediente(index),

                                        ),

                                      ],

                                    ),

                                  ),

                                );

                              },

                            ),

                          const SizedBox(height: 12),

                        ],

                      ),

                    ),

                  ),

                ],

                CheckboxListTile(

                  title: const Text('Es por Lotes'),

                  subtitle: const Text('Se maneja por lotes con fechas'),

                  value: _esPorLotes,

                  onChanged:

                      (value) => setState(() => _esPorLotes = value ?? false),

                ),

                CheckboxListTile(

                  title: const Text('Es Paquete'),

                  subtitle: Text(

                    _esCombustible

                        ? ReglasCombustible.subtituloBloqueado

                        : 'Al crear el producto se pedirá ubicación y costo del paquete',

                  ),

                  value: _esPaquete,

                  onChanged: _esCombustible

                      ? null

                      : (value) => setState(() {

                          _aplicarEstadoFlags(

                            ReglasCombustible.aplicarTipo(

                              actual: _estadoFlags,

                              tipo: TipoProductoExcluido.paquete,

                              valor: value ?? false,

                            ),

                          );

                        }),

                ),

                const SizedBox(height: 16),

                TextFormField(

                  controller: _diasAlertController,

                  decoration: const InputDecoration(

                    labelText: 'Días de Alerta de Caducidad',

                    hintText: 'Días antes del vencimiento para alertar',

                    border: OutlineInputBorder(),

                  ),

                  keyboardType: TextInputType.number,

                ),

              ],

            ),

          ),

        ),

        const SizedBox(height: 16),

        // Variantes

        _buildVariantesStep(),

        const SizedBox(height: 16),

        // Información Adicional

        Card(

          child: Padding(

            padding: const EdgeInsets.all(16),

            child: Column(

              crossAxisAlignment: CrossAxisAlignment.start,

              children: [

                const Text(

                  'Información Adicional',

                  style: TextStyle(

                    fontSize: 18,

                    fontWeight: FontWeight.w600,

                    color: AppColors.textPrimary,

                  ),

                ),

                const SizedBox(height: 16),

                TextFormField(

                  controller: _nombreComercialController,

                  decoration: const InputDecoration(

                    labelText: 'Nombre Comercial',

                    hintText: 'Nombre comercial o marca',

                    border: OutlineInputBorder(),

                  ),

                ),

                const SizedBox(height: 16),

                Row(

                  children: [

                    Expanded(

                      child: TextFormField(

                        controller: _denominacionCortaController,

                        decoration: const InputDecoration(

                          labelText: 'Denominación Corta',

                          border: OutlineInputBorder(),

                        ),

                      ),

                    ),

                    const SizedBox(width: 16),

                    Expanded(

                      child: TextFormField(

                        controller: _descripcionCortaController,

                        decoration: const InputDecoration(

                          labelText: 'Descripción Corta',

                          hintText: 'Descripción breve',

                          border: OutlineInputBorder(),

                        ),

                        maxLines: 2,

                      ),

                    ),

                  ],

                ),

                const SizedBox(height: 16),

                TextFormField(

                  controller: _codigoBarrasController,

                  decoration: InputDecoration(

                    labelText: 'Código de Barras',

                    hintText: 'Código de barras del producto',

                    border: const OutlineInputBorder(),

                    suffixIcon:

                        _isLoadingOpenFoodFacts

                            ? const Padding(

                              padding: EdgeInsets.all(12.0),

                              child: SizedBox(

                                width: 16,

                                height: 16,

                                child: CircularProgressIndicator(

                                  strokeWidth: 2,

                                  valueColor:

                                      AlwaysStoppedAnimation<Color>(

                                        AppColors.primary,

                                      ),

                                ),

                              ),

                            )

                            : null,

                  ),

                ),

              ],

            ),

          ),

        ),

        const SizedBox(height: 16),

        // Etiquetas

        _buildTagsSection(),

        const SizedBox(height: 16),

        // Multimedia

        _buildMultimediaSection(),

        const SizedBox(height: 16),

      ],

    );

  }



  Future<void> _saveProduct() async {

    if (!_formKey.currentState!.validate()) {

      _showErrorSnackBar('Por favor corrija los errores en el formulario');

      return;

    }



    // Validaciones específicas para datos relacionados

    if (_selectedCategoryId == null) {

      _showErrorSnackBar('Debe seleccionar una categoría');

      return;

    }



    if (_selectedSubcategorias.isEmpty) {

      _showErrorSnackBar('Debe seleccionar al menos una subcategoría');

      return;

    }



    if (_selectedBasePresentationId == null) {

      _showErrorSnackBar('Debe seleccionar una presentación base');

      return;

    }



    if (_cantidadPresentacionController.text.isEmpty ||

        double.tryParse(_cantidadPresentacionController.text) == null ||

        double.parse(_cantidadPresentacionController.text) <= 0) {

      _showErrorSnackBar(

        'La cantidad de presentación debe ser un número válido mayor a 0',

      );

      return;

    }



    final precioVentaCup = double.tryParse(_precioVentaController.text);

    if (_precioVentaController.text.isEmpty || precioVentaCup == null) {

      _showErrorSnackBar(

        'El precio de venta CUP debe ser un número válido (0 o mayor)',

      );

      return;

    }

    if (precioVentaCup < 0) {

      _showErrorSnackBar('El precio de venta CUP no puede ser negativo');

      return;

    }

    final precioVentaUsd = double.tryParse(_precioVentaUsdController.text);

    if (_precioVentaUsdController.text.isNotEmpty &&

        (precioVentaUsd == null || precioVentaUsd < 0)) {

      _showErrorSnackBar(

        'El precio de venta USD debe ser un número válido (0 o mayor)',

      );

      return;

    }



    setState(() => _isLoading = true);



    try {

      final isEditing = widget.product != null;



      if (isEditing) {

        print('🔄 ===== MODO EDICIÓN =====');

        await _updateProduct();

      } else {

        print('🆕 ===== MODO CREACIÓN =====');

        await _createProduct();

      }

    } catch (e) {

      print('❌ Error en _saveProduct: $e');

      _showErrorSnackBar(

        'Error al ${widget.product != null ? 'actualizar' : 'crear'} producto: $e',

      );

    } finally {

      setState(() => _isLoading = false);

    }

  }



  Future<void> _createProduct() async {

    // Obtener ID de tienda

    final userPrefs = UserPreferencesService();

    final idTienda = await userPrefs.getIdTienda();



    if (idTienda == null) {

      throw Exception('No se encontró ID de tienda');

    }



    // Preparar datos del producto

    final productoData = {

      'id_tienda': idTienda,

      'sku': _skuController.text,

      'id_categoria': _selectedCategoryId,

      'denominacion': _denominacionController.text,

      'nombre_comercial':

          _nombreComercialController.text.isNotEmpty

              ? _nombreComercialController.text

              : _denominacionController.text,

      'denominacion_corta':

          _denominacionCortaController.text.isNotEmpty

              ? _denominacionCortaController.text

              : _denominacionController.text.substring(

                0,

                _denominacionController.text.length > 20

                    ? 20

                    : _denominacionController.text.length,

              ),

      'descripcion': _descripcionController.text,

      'descripcion_corta': _descripcionCortaController.text,

      'um':

          _unidadMedidaController.text.isNotEmpty

              ? _unidadMedidaController.text

              : 'und',

      'es_refrigerado': _esRefrigerado,

      'es_fragil': _esFragil,

      'es_peligroso': _esPeligroso,

      'es_vendible': _esVendible,

      'es_comprable': _esComprable,

      'es_inventariable': _esInventariable,

      'es_elaborado': _esElaborado,

      'es_servicio': _esServicio,

      'es_combustible': _esCombustible,

      'es_por_lotes': _esPorLotes,

      'es_paquete': _esPaquete,

      'dias_alert_caducidad':

          _diasAlertController.text.isNotEmpty

              ? int.tryParse(_diasAlertController.text)

              : null,

      'codigo_barras': _codigoBarrasController.text,

      if (_selectedSupplierId != null) 'id_proveedor': _selectedSupplierId,

    };



    // Preparar subcategorías

    List<Map<String, dynamic>>? subcategoriasData;

    if (_selectedSubcategorias.isNotEmpty) {

      subcategoriasData =

          _selectedSubcategorias.map((id) => {'id_sub_categoria': id}).toList();

    } else {

      throw Exception('Debe seleccionar al menos una subcategoría');

    }



    // Preparar etiquetas

    List<Map<String, dynamic>>? etiquetasData;

    if (_etiquetas.isNotEmpty) {

      etiquetasData =

          _etiquetas.map((etiqueta) => {'etiqueta': etiqueta}).toList();

    }



    // Preparar multimedia

    List<Map<String, dynamic>>? multimediasData;

    if (_multimedias.isNotEmpty) {

      // La RPC espera [{'media': '<url>'}]. Cada item ya guarda la URL en 'media'.
      multimediasData = _multimedias
          .map((m) => {'media': (m['media'] ?? m['url'] ?? '').toString()})
          .where((m) => (m['media'] as String).isNotEmpty)
          .toList();

    }



    // Preparar presentaciones (OBLIGATORIO)

    final presentacionesData = [

      {

        'id_presentacion': _selectedBasePresentationId!,

        'cantidad': double.parse(_cantidadPresentacionController.text),

        'es_base': true,

      },

    ];



    // Agregar presentaciones adicionales

    if (_presentacionesAdicionales.isNotEmpty) {

      for (final presentacion in _presentacionesAdicionales) {

        presentacionesData.add({

          'id_presentacion': presentacion['id_presentacion'],

          'cantidad': presentacion['cantidad'],

          'es_base': false,

        });

      }

    }



    // Preparar datos de unidades de medida por presentación

    final presentacionUnidadMedidaData = <Map<String, dynamic>>[];



    print('🔧 ===== PREPARANDO DATOS DE UNIDADES DE MEDIDA =====');

    print('🔧 Presentación base: $_selectedBasePresentationId');

    print('🔧 Unidad de medida: $_selectedUnidadMedidaId');

    print('🔧 Cantidad UM: ${_cantidadUnidadMedidaController.text}');



    if (_selectedUnidadMedidaId != null) {

      final umData = {

        'id_presentacion': _selectedBasePresentationId!,

        'id_unidad_medida': _selectedUnidadMedidaId!,

        'cantidad_um': double.parse(_cantidadUnidadMedidaController.text),

      };

      presentacionUnidadMedidaData.add(umData);

      print('✅ Datos de UM preparados: $umData');

    } else {

      print('⚠️ ADVERTENCIA: No se seleccionó unidad de medida');

    }



    // Preparar precios

    final precioUsd = double.tryParse(_precioVentaUsdController.text);

    final preciosData = [

      {

        'precio_venta_cup': double.parse(_precioVentaController.text),

        if (precioUsd != null && precioUsd >= 0) 'precio_venta_usd': precioUsd,

        'fecha_desde': DateTime.now().toIso8601String().substring(0, 10),

        'id_variante': null,

      },

    ];



    // Agregar precios por variantes

    if (_selectedVariantes.isNotEmpty) {

      for (final variante in _selectedVariantes) {

        final precioVariante = (variante['precio'] as num?)?.toDouble() ?? 0;

        double? precioVarianteUsd;

        if (precioVariante > 0) {

          final rate = await CurrencyService.getEffectiveUsdToCupRate();

          if (rate > 0) {

            precioVarianteUsd = (precioVariante / rate).roundToDouble();

          }

        }

        final priceEntry = {

          'precio_venta_cup': precioVariante,

          'fecha_desde': DateTime.now().toIso8601String().substring(0, 10),

          'id_atributo': variante['id_atributo'],

        };

        if (precioVarianteUsd != null && precioVarianteUsd > 0) {

          priceEntry['precio_venta_usd'] = precioVarianteUsd;

        }

        preciosData.add(priceEntry);

      }

    }



    // DEBUG: Imprimir datos

    print('=== DATOS COMPLETOS ENVIADOS A RPC ===');

    print('PRODUCTO DATA: ${jsonEncode(productoData)}');

    print('PRESENTACIONES DATA: ${jsonEncode(presentacionesData)}');

    print(

      'PRESENTACION UNIDAD MEDIDA DATA: ${jsonEncode(presentacionUnidadMedidaData)}',

    );

    print('=====================================');



    // Insertar producto

    final result = await ProductService.insertProductoCompleto(

      productoData: productoData,

      subcategoriasData: subcategoriasData,

      presentacionesData: presentacionesData,

      etiquetasData: etiquetasData,

      multimediasData: multimediasData,

      preciosData: preciosData,

    );



    if (result == null) {

      throw Exception('No se recibió respuesta del servidor');

    }



    // DEBUG: Imprimir respuesta completa para entender estructura

    print('🔍 RESPUESTA COMPLETA DEL RPC: ${jsonEncode(result)}');

    print('🔍 TIPO DE RESPUESTA: ${result.runtimeType}');

    print('🔍 CLAVES DISPONIBLES: ${result.keys.toList()}');



    // Intentar obtener el ID del producto de diferentes ubicaciones posibles

    int? productId;



    // Opción 1: Directamente en la raíz

    productId = result['producto_id'] as int?;



    // Opción 2: En data

    if (productId == null) {

      final data = result['data'];

      if (data != null && data is Map<String, dynamic>) {

        productId =

            data['producto_id'] as int? ??

            data['id_producto'] as int? ??

            data['id'] as int?;

      }

    }



    // Opción 3: En result

    if (productId == null) {

      final resultData = result['result'];

      if (resultData != null && resultData is Map<String, dynamic>) {

        productId =

            resultData['producto_id'] as int? ??

            resultData['id_producto'] as int? ??

            resultData['id'] as int?;

      }

    }



    // Opción 4: Directamente como id

    if (productId == null) {

      productId = result['id'] as int? ?? result['id_producto'] as int?;

    }



    print('🔍 ID DEL PRODUCTO EXTRAÍDO: $productId');



    if (productId == null) {

      print('❌ ESTRUCTURA DE RESPUESTA NO RECONOCIDA');

      print('❌ Respuesta completa: ${jsonEncode(result)}');

      throw Exception(

        'No se pudo obtener el ID del producto creado. Estructura de respuesta: ${result.keys.toList()}',

      );

    }



    print('✅ Producto creado exitosamente con ID: $productId');



    // Imagen principal: la primera imagen de multimedia (o la marcada) se guarda
    // en app_dat_producto.imagen, que es la que se usa para listar productos.

    if (_imagenPrincipalUrl != null && _imagenPrincipalUrl!.isNotEmpty) {

      try {

        await _supabase
            .from('app_dat_producto')
            .update({'imagen': _imagenPrincipalUrl})
            .eq('id', productId);

        print('✅ Imagen principal guardada: $_imagenPrincipalUrl');

      } catch (e) {

        print('❌ ERROR al guardar imagen principal: $e');

      }

    }



    // insert_producto_completo_v3 no persiste es_combustible: actualizar aparte.

    if (_esCombustible) {

      try {

        await _supabase

            .from('app_dat_producto')

            .update({'es_combustible': true})

            .eq('id', productId);

        print('✅ Campo es_combustible actualizado a TRUE');

      } catch (e) {

        print('❌ ERROR al actualizar es_combustible: $e');

      }

    }



    // insert_producto_completo_v3 tampoco persiste `es_elaborado` ni
    // `es_paquete`: sin este update el producto con receta queda como producto
    // físico normal y su venta descuenta el SKU en vez de los ingredientes.
    // Solo se marca elaborado si trae receta: un elaborado sin ingredientes no
    // se puede preparar y `fn_resolver_origen_venta` lo rechazaría al vender.
    final Map<String, dynamic> flagsFueraDeLaRpc = <String, dynamic>{
      if (_esElaborado && _ingredientes.isNotEmpty) 'es_elaborado': true,
      if (_esPaquete) 'es_paquete': true,
    };

    if (flagsFueraDeLaRpc.isNotEmpty) {
      try {
        await _supabase
            .from('app_dat_producto')
            .update(flagsFueraDeLaRpc)
            .eq('id', productId);

        print('✅ Flags persistidos tras el alta: $flagsFueraDeLaRpc');
      } catch (e) {
        print('❌ ERROR al persistir flags del producto: $e');
      }
    }

    // Insertar unidades de medida por presentación

    if (presentacionUnidadMedidaData.isNotEmpty) {

      print('🔧 Insertando unidades de medida por presentación...');

      try {

        await ProductService.insertPresentacionUnidadMedida(

          productId: productId,

          presentacionUnidadMedidaData: presentacionUnidadMedidaData,

        );

        print('✅ Unidades de medida insertadas exitosamente');

      } catch (e) {

        print('❌ ERROR insertando unidades de medida: $e');

      }

    }



    // Insertar ingredientes si es elaborado

    if ((_esElaborado || _esServicio) && _ingredientes.isNotEmpty) {

      print('🍽️ Insertando ingredientes...');

      final ingredientesData =

          _ingredientes

              .map(

                (ingrediente) => {

                  'id_producto': ingrediente['id_producto'],

                  'cantidad': ingrediente['cantidad'],

                  // El diálogo guarda la unidad en `unidad_medida`; leer
                  // `unidad` la perdía (quedaba NULL en BD) y la receta no
                  // decía en qué unidad se capturó.
                  'unidad_medida':
                      ingrediente['unidad_medida'] ?? ingrediente['unidad'],

                  'id_presentacion': ingrediente['id_presentacion'],

                },

              )

              .toList();



      try {

        final ingredientesGuardados = await ProductService.insertProductIngredients(

          productId: productId,

          ingredientes: ingredientesData,

          esServicio: _esServicio,
          guardarAtomico: true,

        );

        if (!ingredientesGuardados) {
          throw StateError('No se pudo guardar la receta del producto');
        }

        print('✅ Ingredientes insertados exitosamente');

      } catch (e) {

        print('❌ ERROR insertando ingredientes: $e');
        if (_esServicio || _esElaborado) {
          _showErrorSnackBar('Producto creado sin habilitar inventario: falló el guardado de sus ingredientes. $e');
          widget.onProductSaved?.call();
          if (mounted) Navigator.of(context).pop();
          return;
        }

      }

    }



    // Guardar datos de código de barras

    if (_codigoBarrasController.text.isNotEmpty) {

      try {

        await BarcodeService.saveBarcodeData(

          idProducto: productId,

          codigoBarras: _codigoBarrasController.text,

          tipoCodigoBarras: _scannedBarcodeFormat ?? 'unknown',

          fabricante: _nombreComercialController.text.isNotEmpty

              ? _nombreComercialController.text

              : null,

        );

        print('✅ Datos de código de barras guardados');

      } catch (e) {

        print('❌ Error guardando datos de código de barras: $e');

      }

    }



    // Si es paquete: pedir ubicación y precio de costo, luego registrar inventario

    if (_esServicio || _esElaborado) {
      try {
        await ProductService.crearInventarioInicialProducto(
          productId: productId,
          idTienda: idTienda,
          sku: _skuController.text,
          esServicio: _esServicio,
          esElaborado: _esElaborado,
        );
      } catch (e) {
        _showErrorSnackBar(
          'Producto creado, pero no se pudo habilitar en todos los almacenes: $e',
        );
        widget.onProductSaved?.call();
        if (mounted) Navigator.of(context).pop();
        return;
      }
    }

    if (_esPaquete && !_esServicio && !_esElaborado) {

      try {

        // Extraer la presentación base insertada de la respuesta del RPC

        int? idPresentacionBase;

        final dataResp = result['data'];

        if (dataResp is Map<String, dynamic>) {

          final presentacionesInsertadas = dataResp['presentaciones_insertadas'];

          if (presentacionesInsertadas is List &&

              presentacionesInsertadas.isNotEmpty) {

            Map<String, dynamic>? base;

            for (final p in presentacionesInsertadas) {

              if (p is Map<String, dynamic> && p['es_base'] == true) {

                base = p;

                break;

              }

            }

            base ??= presentacionesInsertadas.first as Map<String, dynamic>?;

            if (base != null) {

              idPresentacionBase = (base['id'] as num?)?.toInt();

            }

          }

        }

        idPresentacionBase ??= _selectedBasePresentationId;



        final packageInfo = await _showPackageLocationDialog(idTienda);

        if (packageInfo != null) {

          final idUbicacion = packageInfo['id_ubicacion'] as int;

          final precioCosto = packageInfo['precio_costo'] as double?;



          await _supabase.from('app_dat_inventario_productos').insert({

            'id_producto': productId,

            'id_ubicacion': idUbicacion,

            if (idPresentacionBase != null) 'id_presentacion': idPresentacionBase,

            'cantidad_inicial': 0,

            'cantidad_final': 1,

            'sku_producto': _skuController.text,

            'origen_cambio': 2,

            'created_at': DateTime.now().toIso8601String(),

          });



          // Si se ingresó precio de costo, actualizarlo en la presentación

          if (precioCosto != null && idPresentacionBase != null) {

            try {

              await _supabase

                  .from('app_dat_producto_presentacion')

                  .update({'precio_promedio': precioCosto})

                  .eq('id', idPresentacionBase);

              print('✅ Precio de costo del paquete actualizado: \$${precioCosto.toStringAsFixed(2)}');

            } catch (e) {

              print('⚠️ No se pudo actualizar precio_promedio: $e');

            }

          }

          print('✅ Inventario de paquete registrado en ubicación $idUbicacion (presentación $idPresentacionBase)');

        } else {

          print('ℹ️ Diálogo de paquete cancelado');

        }

      } catch (e) {

        print('❌ Error registrando inventario de paquete: $e');

        _showErrorSnackBar('Producto creado, pero falló el registro del paquete: $e');

      }

    }



    _showSuccessSnackBar('Producto creado exitosamente');

    if (widget.onProductSaved != null) {

      widget.onProductSaved!();

    }

    Navigator.of(context).pop();

  }



  /// Muestra un diálogo para seleccionar ubicación y precio de costo del paquete.

  /// Devuelve {'id_ubicacion': int, 'precio_costo': double?} o null si se cancela.

  Future<Map<String, dynamic>?> _showPackageLocationDialog(int idTienda) async {

    // Cargar ubicaciones (layouts) de todos los almacenes de la tienda

    List<Map<String, dynamic>> ubicaciones = [];

    try {

      final almacenes = await _supabase

          .from('app_dat_almacen')

          .select('id, denominacion')

          .eq('id_tienda', idTienda);



      final ids = (almacenes as List)

          .map((a) => a['id'] as int)

          .toList();



      if (ids.isNotEmpty) {

        final layouts = await _supabase

            .from('app_dat_layout_almacen')

            .select('id, denominacion, sku_codigo, id_almacen')

            .inFilter('id_almacen', ids)

            .order('denominacion');



        final almacenNombres = {

          for (final a in almacenes) a['id'] as int: a['denominacion'] as String,

        };



        ubicaciones = (layouts as List).map((l) {

          return {

            'id': l['id'] as int,

            'denominacion': l['denominacion'] as String? ?? '',

            'sku_codigo': l['sku_codigo'] as String? ?? '',

            'almacen': almacenNombres[l['id_almacen']] ?? '',

          };

        }).toList();

      }

    } catch (e) {

      print('❌ Error cargando ubicaciones para paquete: $e');

    }



    if (!mounted) return null;



    if (ubicaciones.isEmpty) {

      await showDialog(

        context: context,

        builder: (ctx) => AlertDialog(

          title: const Text('Sin ubicaciones'),

          content: const Text(

            'No hay ubicaciones (zonas de almacén) disponibles. Crea al menos una zona antes de registrar un paquete.',

          ),

          actions: [

            TextButton(

              onPressed: () => Navigator.pop(ctx),

              child: const Text('Cerrar'),

            ),

          ],

        ),

      );

      return null;

    }



    int? selectedId;

    final precioController = TextEditingController();



    return await showDialog<Map<String, dynamic>>(

      context: context,

      builder: (ctx) {

        return StatefulBuilder(

          builder: (ctx, setStateDialog) {

            return AlertDialog(

              title: const Text('¿Dónde se almacenarán los paquetes?'),

              content: SizedBox(

                width: 420,

                child: Column(

                  mainAxisSize: MainAxisSize.min,

                  crossAxisAlignment: CrossAxisAlignment.start,

                  children: [

                    const Text(

                      'Selecciona la ubicación disponible:',

                      style: TextStyle(fontWeight: FontWeight.w600),

                    ),

                    const SizedBox(height: 8),

                    DropdownButtonFormField<int>(

                      value: selectedId,

                      isExpanded: true,

                      decoration: const InputDecoration(

                        border: OutlineInputBorder(),

                        labelText: 'Ubicación',

                      ),

                      items: ubicaciones.map((u) {

                        final label = [

                          u['almacen'],

                          u['denominacion'],

                          if ((u['sku_codigo'] as String).isNotEmpty)

                            '(${u['sku_codigo']})',

                        ].where((s) => s.toString().isNotEmpty).join(' · ');

                        return DropdownMenuItem<int>(

                          value: u['id'] as int,

                          child: Text(label, overflow: TextOverflow.ellipsis),

                        );

                      }).toList(),

                      onChanged: (v) => setStateDialog(() => selectedId = v),

                    ),

                    const SizedBox(height: 16),

                    TextFormField(

                      controller: precioController,

                      keyboardType: const TextInputType.numberWithOptions(

                        decimal: true,

                      ),

                      decoration: const InputDecoration(

                        border: OutlineInputBorder(),

                        labelText: 'Precio de costo del paquete (opcional)',

                        prefixText: '\$ ',

                      ),

                    ),

                  ],

                ),

              ),

              actions: [

                TextButton(

                  onPressed: () => Navigator.pop(ctx, null),

                  child: const Text('Cancelar'),

                ),

                ElevatedButton(

                  onPressed: selectedId == null

                      ? null

                      : () {

                          final precio = double.tryParse(

                            precioController.text.replaceAll(',', '.'),

                          );

                          Navigator.pop(ctx, {

                            'id_ubicacion': selectedId,

                            'precio_costo': precio,

                          });

                        },

                  child: const Text('Guardar'),

                ),

              ],

            );

          },

        );

      },

    );

  }



  Future<void> _updateProduct() async {

    final productId = int.tryParse(widget.product!.id);

    if (productId == null) {

      throw Exception('ID de producto inválido');

    }



    print('🔄 ===== ACTUALIZANDO PRODUCTO ID: $productId =====');



    // Obtener ID de tienda

    final userPrefs = UserPreferencesService();

    final idTienda = await userPrefs.getIdTienda();



    if (idTienda == null) {

      throw Exception('No se encontró ID de tienda');

    }



    // Validar campos requeridos antes de actualizar

    if (_denominacionController.text.trim().isEmpty) {

      throw Exception('La denominación del producto es requerida');

    }

    if (_selectedCategoryId == null) {

      throw Exception('Debe seleccionar una categoría');

    }



    // Preparar datos del producto para actualización

    final productoData = {

      'id_tienda': idTienda,

      // ✅ SKU solo se actualiza si el switch "Editar SKU" está activado

      if (_skuManual) 'sku': _skuController.text.trim(),

      'id_categoria': _selectedCategoryId,

      'denominacion': _denominacionController.text.trim(),

      'nombre_comercial': _nombreComercialController.text,

      'denominacion_corta': _denominacionCortaController.text,

      'descripcion': _descripcionController.text,

      'descripcion_corta': _descripcionCortaController.text,

      'um':

          _unidadMedidaController.text.isNotEmpty

              ? _unidadMedidaController.text

              : 'und',

      'es_refrigerado': _esRefrigerado,

      'es_fragil': _esFragil,

      'es_peligroso': _esPeligroso,

      'es_vendible': _esVendible,

      'es_comprable': _esComprable,

      'es_inventariable': _esInventariable,

      'es_elaborado': _esElaborado,

      'es_servicio': _esServicio,

      'es_combustible': _esCombustible,

      'es_por_lotes': _esPorLotes,

      'es_paquete': _esPaquete,

      'dias_alert_caducidad':

          _diasAlertController.text.isNotEmpty

              ? int.tryParse(_diasAlertController.text)

              : null,

      'codigo_barras': _codigoBarrasController.text,

      if (_selectedSupplierId != null) 'id_proveedor': _selectedSupplierId,

    };



    print('🔄 Datos del producto a actualizar: ${jsonEncode(productoData)}');

    print('🏷️ Categoría seleccionada: $_selectedCategoryId');

    print('🏷️ Subcategorías seleccionadas: $_selectedSubcategorias');



    // Debug: Verificar campos específicos antes de enviar

    print('📤 Campos específicos a actualizar:');

    print('  • ID Tienda: ${productoData['id_tienda']}');

    print(

      '  • SKU: ${_skuManual ? "\"${productoData['sku']}\" (SE ACTUALIZARÁ)" : "NO SE ACTUALIZA (switch desactivado)"}',

    );

    print('  • ID Categoría: ${productoData['id_categoria']}');

    print('  • Denominación: "${productoData['denominacion']}"');

    print('  • Nombre comercial: "${productoData['nombre_comercial']}"');

    print('  • Denominación corta: "${productoData['denominacion_corta']}"');

    print('  • Descripción corta: "${productoData['descripcion_corta']}"');

    print('  • Código de barras: "${productoData['codigo_barras']}"');

    print('  • UM: "${productoData['um']}"');

    print('  • Es elaborado: ${productoData['es_elaborado']}');

    print('  • Es servicio: ${productoData['es_servicio']}');



    try {

      // Actualizar datos básicos del producto

      print('🔄 Ejecutando actualización en app_dat_producto...');

      final updateResult = await _supabase

          .from('app_dat_producto')

          .update(productoData)

          .eq('id', productId);



      print('✅ Resultado de actualización: $updateResult');

      print('✅ Datos básicos del producto actualizados exitosamente');



      // Actualizar subcategorías

      await _updateSubcategorias(productId);



      // Actualizar etiquetas y multimedia (reemplazo completo).

      await _updateEtiquetas(productId);

      await _updateMultimedias(productId);



      // Actualizar precio de venta

      await _updatePrecioVenta(productId);



      // Actualizar unidades de medida por presentación

      await _updatePresentacionUnidadMedida(productId);



      // Actualizar presentación base si cambió

      if (_selectedBasePresentationId != null) {

        print('🔄 Actualizando presentación base...');



        // FASE 2.0 — CUIDADO: estos UPDATE tienen que tocar SOLO las filas que
        // realmente cambian de valor.
        //
        // La version anterior hacia `update({'es_base': false})` sobre TODAS las
        // presentaciones del producto y despues reafirmaba la base. Con el
        // trigger trg_congelar_factor_presentacion aplicado eso rompe el
        // guardado de cualquier producto cuya base tenga movimientos —medido:
        // 7.454 de 8.779 productos— porque apagar es_base en la base es
        // exactamente lo que el trigger prohibe, aunque el usuario no haya
        // cambiado nada.
        //
        // Postgres dispara el trigger por FILA AFECTADA, asi que con estos
        // WHERE extra las filas que no cambian no se tocan y no hay rechazo.
        // Verificado contra produccion: el patron viejo daba 23001 y el nuevo
        // afecta 0 filas cuando no hay cambio real, pero sigue rechazando
        // (23001) cuando el cambio es genuino.

        // 1. Apagar es_base SOLO en las que hoy son base y dejan de serlo.
        await _supabase

            .from('app_dat_producto_presentacion')

            .update({'es_base': false})

            .eq('id_producto', productId)

            .eq('es_base', true)

            .neq('id_presentacion', _selectedBasePresentationId!);



        // 2. Encender es_base SOLO si esa fila todavia no lo es.
        await _supabase

            .from('app_dat_producto_presentacion')

            .update({'es_base': true})

            .eq('id_producto', productId)

            .eq('id_presentacion', _selectedBasePresentationId!)

            .eq('es_base', false);



        // 3. El factor, aparte y solo si el valor cambia.
        //    Si la presentacion tiene movimientos el trigger lo va a rechazar, y
        //    esta bien: la UI ya lo muestra en readOnly (ver
        //    _basePresentacionEditable), asi que llegar aca con un valor
        //    distinto significa que alguien lo forzo.
        final nuevaCantidad = double.parse(
          _cantidadPresentacionController.text,
        );

        await _supabase

            .from('app_dat_producto_presentacion')

            .update({'cantidad': nuevaCantidad})

            .eq('id_producto', productId)

            .eq('id_presentacion', _selectedBasePresentationId!)

            .neq('cantidad', nuevaCantidad);



        print('✅ Presentación base actualizada');

      }



      // Actualizar presentaciones adicionales

      await _updatePresentacionesAdicionales(productId);



      // Actualizar ingredientes si es producto elaborado

      if ((_esElaborado || _esServicio) && _ingredientes.isNotEmpty) {

        print('🍽️ Actualizando ingredientes...');



        // Eliminar ingredientes existentes

        await _supabase

            .from('app_dat_producto_ingredientes')

            .delete()

            .eq('id_producto_elaborado', productId);



        // Insertar nuevos ingredientes

        final ingredientesData =

            _ingredientes

                .map(

                  (ingrediente) => {

                    'id_producto_elaborado': productId,

                    'id_ingrediente': ingrediente['id_producto'],

                    'cantidad_necesaria': ingrediente['cantidad'],

                    'unidad_medida':
                        ingrediente['unidad_medida'] ?? ingrediente['unidad'],

                    'id_presentacion': ingrediente['id_presentacion'],

                  },

                )

                .toList();



        if (ingredientesData.isNotEmpty) {

          await _supabase

              .from('app_dat_producto_ingredientes')

              .insert(ingredientesData);



          print('✅ Ingredientes actualizados exitosamente');

        }

      } else if (!(_esElaborado || _esServicio)) {

        // Si ya no es elaborado, eliminar todos los ingredientes

        await _supabase

            .from('app_dat_producto_ingredientes')

            .delete()

            .eq('id_producto_elaborado', productId);



        print('✅ Ingredientes eliminados (producto ya no es elaborado)');

      }



      print('✅ Producto actualizado exitosamente');

    } catch (e, stackTrace) {

      print('❌ Error actualizando producto: $e');

      print('📍 StackTrace: $stackTrace');



      // Verificar si es un error específico de Supabase

      if (e.toString().contains('PostgrestException')) {

        print('🔍 Error de PostgreSQL detectado');

        print('🔍 Detalles del error: ${e.toString()}');

      }



      throw Exception('Error actualizando producto: $e');

    }



    // Guardar datos de código de barras

    if (_codigoBarrasController.text.isNotEmpty) {

      try {

        await BarcodeService.saveBarcodeData(

          idProducto: productId,

          codigoBarras: _codigoBarrasController.text,

          tipoCodigoBarras: _scannedBarcodeFormat ?? 'unknown',

          fabricante: _nombreComercialController.text.isNotEmpty

              ? _nombreComercialController.text

              : null,

        );

        print('✅ Datos de código de barras guardados');

      } catch (e) {

        print('❌ Error guardando datos de código de barras: $e');

      }

    }



    _showSuccessSnackBar('Producto actualizado exitosamente');

    if (widget.onProductSaved != null) {

      widget.onProductSaved!();

    }

    Navigator.of(context).pop();

  }



  Future<void> _updatePresentacionUnidadMedida(int productId) async {

    try {

      print('🔧 Actualizando unidades de medida por presentación...');



      // Preparar datos de unidades de medida por presentación

      final presentacionUnidadMedidaData = <Map<String, dynamic>>[];



      print('🔧 ===== PREPARANDO DATOS DE UNIDADES DE MEDIDA =====');

      print('🔧 Presentación base: $_selectedBasePresentationId');

      print('🔧 Unidad de medida: $_selectedUnidadMedidaId');

      print('🔧 Cantidad UM: ${_cantidadUnidadMedidaController.text}');



      if (_selectedUnidadMedidaId != null &&

          _selectedBasePresentationId != null) {

        final umData = {

          'id_presentacion': _selectedBasePresentationId!,

          'id_unidad_medida': _selectedUnidadMedidaId!,

          'cantidad_um': double.parse(_cantidadUnidadMedidaController.text),

        };

        presentacionUnidadMedidaData.add(umData);

        print('✅ Datos de UM preparados: $umData');

      } else {

        print(

          '⚠️ ADVERTENCIA: No se seleccionó unidad de medida o presentación base',

        );

        return;

      }



      // Eliminar registros existentes de unidades de medida por presentación

      await _supabase

          .from('app_dat_presentacion_unidad_medida')

          .delete()

          .eq('id_producto', productId);



      print('🗑️ Registros anteriores de unidades de medida eliminados');



      // Insertar nuevos registros

      if (presentacionUnidadMedidaData.isNotEmpty) {

        // Agregar el id_producto a cada registro

        final dataWithProductId =

            presentacionUnidadMedidaData.map((data) {

              return {...data, 'id_producto': productId};

            }).toList();



        await _supabase

            .from('app_dat_presentacion_unidad_medida')

            .insert(dataWithProductId);



        print(

          '✅ Unidades de medida por presentación actualizadas exitosamente',

        );

      }

    } catch (e, stackTrace) {

      print('❌ Error al actualizar unidades de medida por presentación: $e');

      print('📍 StackTrace: $stackTrace');

      throw Exception(

        'Error al actualizar unidades de medida por presentación: $e',

      );

    }

  }



  Future<void> _updatePresentacionesAdicionales(int productId) async {

    try {

      print('📦 Actualizando presentaciones adicionales...');



      // 1. Obtener presentaciones existentes de la base de datos

      final existingPresentations = await _supabase

          .from('app_dat_producto_presentacion')

          .select('id, id_presentacion, cantidad, es_base')

          .eq('id_producto', productId);



      print('📊 Presentaciones existentes en BD: ${existingPresentations.length}');

      print('📊 Presentaciones adicionales en UI: ${_presentacionesAdicionales.length}');



      // 2. Construir lista de IDs de presentaciones que deben existir

      final desiredPresentationIds = <int>{};



      // Agregar presentación base

      if (_selectedBasePresentationId != null) {

        desiredPresentationIds.add(_selectedBasePresentationId!);

      }



      // Agregar presentaciones adicionales

      for (final presentacion in _presentacionesAdicionales) {

        desiredPresentationIds.add(presentacion['id_presentacion'] as int);

      }



      print('🎯 IDs de presentaciones deseadas: $desiredPresentationIds');



      // 3. Eliminar presentaciones que ya no son necesarias
      //
      // FASE 2.0: una presentacion con movimientos NO se puede borrar (el
      // trigger lo rechaza con 23001) y una con historial de precio de costo
      // tampoco (la FK de app_dat_precio_costo, 23503). En vez de intentar y
      // reventar todo el guardado, se saltan y se avisa al final: el resto de
      // los cambios del producto si se guardan.

      final noBorradas = <String>[];

      for (final existing in existingPresentations) {

        final idPresentacion = existing['id_presentacion'] as int;

        if (!desiredPresentationIds.contains(idPresentacion)) {

          final flags = _editablePorIdNom(idPresentacion);

          if (flags != null && !flags.puedeBorrarse) {

            noBorradas.add(flags.nombre);

            print(

              '⏭️ Presentación NO eliminada (tiene historial): ID $idPresentacion',

            );

            continue;

          }

          await _supabase

              .from('app_dat_producto_presentacion')

              .delete()

              .eq('id', existing['id']);

          print('🗑️ Presentación eliminada: ID $idPresentacion');

        }

      }



      // 4. Insertar o actualizar presentaciones adicionales

      for (final presentacion in _presentacionesAdicionales) {

        final idPresentacion = presentacion['id_presentacion'] as int;

        final cantidad = presentacion['cantidad'] as num;



        // Verificar si esta presentación ya existe (y no es base)

        final existingRecord = existingPresentations.firstWhere(

          (p) =>

              p['id_presentacion'] == idPresentacion &&

              !(p['es_base'] as bool),

          orElse: () => <String, dynamic>{},

        );



        if (existingRecord.isNotEmpty) {

          // FASE 2.0: `.neq('cantidad', cantidad)` es lo que evita disparar el
          // trigger cuando el usuario no cambio el factor. Sin ese filtro,
          // guardar un producto sin tocar nada intentaba reescribir la misma
          // cantidad, la fila contaba como afectada y el trigger la rechazaba.

          await _supabase

              .from('app_dat_producto_presentacion')

              .update({'cantidad': cantidad})

              .eq('id_producto', productId)

              .eq('id_presentacion', idPresentacion)

              .eq('es_base', false)

              .neq('cantidad', cantidad);

          print('✏️ Presentación actualizada: ID $idPresentacion, cantidad: $cantidad');

        } else {

          // Insertar nueva

          await _supabase.from('app_dat_producto_presentacion').insert({

            'id_producto': productId,

            'id_presentacion': idPresentacion,

            'cantidad': cantidad,

            'es_base': false,

          });

          print('➕ Presentación creada: ID $idPresentacion, cantidad: $cantidad');

        }

      }



      print('✅ Presentaciones adicionales actualizadas exitosamente');



      if (noBorradas.isNotEmpty && mounted) {

        _showErrorSnackBar(

          'No se pudieron eliminar ${noBorradas.join(', ')}: ya tienen '

          'movimientos o historial de costo. El resto de los cambios se guardó.',

        );

      }

    } catch (e, stackTrace) {

      print('❌ Error al actualizar presentaciones adicionales: $e');

      print('📍 StackTrace: $stackTrace');

      // Traduce 23001 (trigger del factor) y 23503 (FK de precio_costo) a algo
      // legible; el resto pasa tal cual.
      throw Exception(PresentacionEditableService.mensajeDeError(e));

    }

  }





  // Reemplaza por completo las etiquetas del producto (borra e inserta).
  Future<void> _updateEtiquetas(int productId) async {
    try {
      await _supabase
          .from('app_dat_producto_etiquetas')
          .delete()
          .eq('id_producto', productId);

      if (_etiquetas.isNotEmpty) {
        final data = _etiquetas
            .map((e) => {'id_producto': productId, 'etiqueta': e})
            .toList();
        await _supabase.from('app_dat_producto_etiquetas').insert(data);
      }
      print('✅ Etiquetas actualizadas: ${_etiquetas.length}');
    } catch (e) {
      print('❌ Error actualizando etiquetas: $e');
    }
  }

  // Reemplaza por completo las multimedias del producto y sincroniza la imagen
  // principal (app_dat_producto.imagen).
  Future<void> _updateMultimedias(int productId) async {
    try {
      await _supabase
          .from('app_dat_producto_multimedias')
          .delete()
          .eq('id_producto', productId);

      if (_multimedias.isNotEmpty) {
        final data = _multimedias
            .map((m) => {
                  'id_producto': productId,
                  'media': (m['media'] ?? m['url'] ?? '').toString(),
                })
            .where((m) => (m['media'] as String).isNotEmpty)
            .toList();
        if (data.isNotEmpty) {
          await _supabase.from('app_dat_producto_multimedias').insert(data);
        }
      }

      // Sincronizar imagen principal.
      await _supabase
          .from('app_dat_producto')
          .update({'imagen': _imagenPrincipalUrl ?? ''})
          .eq('id', productId);

      print('✅ Multimedia actualizada: ${_multimedias.length}, '
          'principal: $_imagenPrincipalUrl');
    } catch (e) {
      print('❌ Error actualizando multimedia: $e');
    }
  }

  Future<void> _updateSubcategorias(int productId) async {

    try {

      print('🏷️ Actualizando subcategorías del producto...');



      // Eliminar subcategorías existentes

      await _supabase

          .from('app_dat_productos_subcategorias')

          .delete()

          .eq('id_producto', productId);



      print('🗑️ Subcategorías anteriores eliminadas');



      // Insertar nuevas subcategorías si hay seleccionadas

      if (_selectedSubcategorias.isNotEmpty) {

        final subcategoriasData =

            _selectedSubcategorias

                .map((id) => {'id_producto': productId, 'id_sub_categoria': id})

                .toList();



        await _supabase

            .from('app_dat_productos_subcategorias')

            .insert(subcategoriasData);



        print(

          '✅ Subcategorías actualizadas exitosamente: ${_selectedSubcategorias.length}',

        );

        for (final subId in _selectedSubcategorias) {

          final subcat = _subcategorias.firstWhere(

            (s) => s['id'] == subId,

            orElse: () => {'denominacion': 'Desconocida'},

          );

          print('   - ${subcat['denominacion']} (ID: $subId)');

        }

      } else {

        print('ℹ️ No hay subcategorías seleccionadas para actualizar');

      }

    } catch (e, stackTrace) {

      print('❌ Error al actualizar subcategorías: $e');

      print('📍 StackTrace: $stackTrace');

      throw Exception('Error al actualizar subcategorías: $e');

    }

  }



  Future<void> _updatePrecioVenta(int productId) async {

    try {

      print('💰 Actualizando precio de venta del producto...');



      if (_precioVentaController.text.isEmpty) {

        print('⚠️ No hay precio de venta para actualizar');

        return;

      }



      final precioVenta = double.parse(_precioVentaController.text);

      print('💰 Nuevo precio: $precioVenta CUP');



      // Verificar si ya existe un precio para este producto

      final existingPrice =

          await _supabase

              .from('app_v_precio_venta_base_vigente')

              .select('id')

              .eq('id_producto', productId)

              .order('created_at', ascending: false)

              .limit(1)

              .maybeSingle();



      final precioUsd = double.tryParse(_precioVentaUsdController.text);

      final usdMap = (precioUsd != null && precioUsd >= 0)

          ? {'precio_venta_usd': precioUsd}

          : {};



      if (existingPrice != null) {

        // Actualizar precio existente

        await _supabase.rpc('fn_guardar_precio_venta_base', params: {
          'p_id_producto': productId,
          'p_precio_venta_cup': precioVenta,
          'p_precio_venta_usd': usdMap['precio_venta_usd'],
        });



        print('✅ Precio de venta actualizado');

      } else {

        // Insertar nuevo precio

        await _supabase.rpc('fn_guardar_precio_venta_base', params: {
          'p_id_producto': productId,
          'p_precio_venta_cup': precioVenta,
          'p_precio_venta_usd': usdMap['precio_venta_usd'],
        });



        print('✅ Precio de venta insertado');

      }

    } catch (e, stackTrace) {

      print('❌ Error al actualizar precio de venta: $e');

      print('📍 StackTrace: $stackTrace');

      throw Exception('Error al actualizar precio de venta: $e');

    }

  }



  void _showErrorSnackBar(String message) {

    ScaffoldMessenger.of(context).showSnackBar(

      SnackBar(

        content: Text(message),

        backgroundColor: Colors.red,

        duration: const Duration(seconds: 3),

      ),

    );

  }



  void _showCreateCategoryDialog() {

    final categoriaController = TextEditingController();

    final categoriaDescController = TextEditingController();

    final subcategoriaController = TextEditingController();

    final subcategoriaDescController = TextEditingController();

    bool categoriaEspecial = false;
    bool isLoading = false;



    showDialog(

      context: context,

      barrierDismissible: false,

      builder:

          (context) => StatefulBuilder(

            builder:

                (context, setDialogState) => AlertDialog(

                  title: const Row(

                    children: [

                      Icon(Icons.category, color: AppColors.primary),

                      SizedBox(width: 8),

                      Expanded(

                        child: Text(

                          'Crear Categoría y Subcategoría',

                          overflow: TextOverflow.ellipsis,

                          maxLines: 1,

                        ),

                      ),

                    ],

                  ),

                  content: SingleChildScrollView(

                    child: Column(

                      mainAxisSize: MainAxisSize.min,

                      crossAxisAlignment: CrossAxisAlignment.start,

                      children: [

                        const Text(

                          'Para crear un producto necesitas al menos una categoría con una subcategoría.',

                          style: TextStyle(

                            fontSize: 14,

                            color: AppColors.textSecondary,

                          ),

                        ),

                        const SizedBox(height: 20),



                        // Categoría

                        const Text(

                          'Categoría Principal',

                          style: TextStyle(

                            fontSize: 16,

                            fontWeight: FontWeight.w600,

                            color: AppColors.textPrimary,

                          ),

                        ),

                        const SizedBox(height: 8),

                        TextField(

                          controller: categoriaController,

                          decoration: const InputDecoration(

                            labelText: 'Nombre de la categoría *',

                            hintText: 'Ej: Bebidas, Comida, Postres',

                            prefixIcon: Icon(Icons.category),

                            border: OutlineInputBorder(),

                          ),

                        ),

                        const SizedBox(height: 12),

                        TextField(

                          controller: categoriaDescController,

                          decoration: const InputDecoration(

                            labelText: 'Descripción de la categoría',

                            hintText: 'Descripción opcional',

                            prefixIcon: Icon(Icons.description),

                            border: OutlineInputBorder(),

                          ),

                          maxLines: 2,

                        ),

                        const SizedBox(height: 20),



                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: const Text('Categoría especial'),
                          subtitle: Text(
                            categoriaEspecial
                                ? 'Se mostrará como tarjeta destacada en el Home del TPV'
                                : 'Se agrupará bajo “Tienda” en el Home del TPV',
                          ),
                          value: categoriaEspecial,
                          onChanged: isLoading
                              ? null
                              : (value) => setDialogState(() => categoriaEspecial = value),
                        ),
                        const SizedBox(height: 12),
                        // Subcategoría

                        const Text(

                          'Subcategoría (Requerida)',

                          style: TextStyle(

                            fontSize: 16,

                            fontWeight: FontWeight.w600,

                            color: AppColors.textPrimary,

                          ),

                        ),

                        const SizedBox(height: 8),

                        TextField(

                          controller: subcategoriaController,

                          decoration: const InputDecoration(

                            labelText: 'Nombre de la subcategoría *',

                            hintText: 'Ej: Gaseosas, Jugos, Cervezas',

                            prefixIcon: Icon(Icons.subdirectory_arrow_right),

                            border: OutlineInputBorder(),

                          ),

                        ),

                        const SizedBox(height: 12),

                        TextField(

                          controller: subcategoriaDescController,

                          decoration: const InputDecoration(

                            labelText: 'Descripción de la subcategoría',

                            hintText: 'Descripción opcional',

                            prefixIcon: Icon(Icons.description),

                            border: OutlineInputBorder(),

                          ),

                          maxLines: 2,

                        ),

                      ],

                    ),

                  ),

                  actions: [

                    TextButton(

                      onPressed:

                          isLoading ? null : () => Navigator.pop(context),

                      child: const Text('Cancelar'),

                    ),

                    ElevatedButton(

                      onPressed:

                          isLoading

                              ? null

                              : () async {

                                if (categoriaController.text.trim().isEmpty ||

                                    subcategoriaController.text

                                        .trim()

                                        .isEmpty) {

                                  ScaffoldMessenger.of(context).showSnackBar(

                                    const SnackBar(

                                      content: Text(

                                        'El nombre de la categoría y subcategoría son obligatorios',

                                      ),

                                      backgroundColor: Colors.red,

                                    ),

                                  );

                                  return;

                                }



                                setDialogState(() => isLoading = true);



                                try {

                                  // Crear categoría

                                  final categoriaResult =

                                      await ProductService.createCategoria(
                                        especial: categoriaEspecial,

                                        denominacion:

                                            categoriaController.text.trim(),

                                        descripcion:

                                            categoriaDescController.text

                                                    .trim()

                                                    .isEmpty

                                                ? categoriaController.text

                                                    .trim()

                                                : categoriaDescController.text

                                                    .trim(),

                                        // SKU se genera automáticamente

                                      );



                                  if (categoriaResult['success']) {

                                    final categoriaId =

                                        categoriaResult['id'] as int;



                                    // Crear subcategoría

                                    final subcategoriaResult =

                                        await ProductService.createSubcategoria(

                                          idCategoria: categoriaId,

                                          denominacion:

                                              subcategoriaController.text

                                                  .trim(),

                                        );



                                    if (subcategoriaResult['success']) {

                                      final subcategoriaId =

                                          subcategoriaResult['id'] as int;



                                      // Recargar categorías

                                      await _reloadCategorias();



                                      // Seleccionar la nueva categoría

                                      setState(() {

                                        _selectedCategoryId = categoriaId;

                                      });



                                      // Cargar subcategorías de la nueva categoría y seleccionar la nueva subcategoría

                                      await _loadSubcategorias(categoriaId);



                                      // Seleccionar automáticamente la subcategoría recién creada

                                      setState(() {

                                        _selectedSubcategorias = [

                                          subcategoriaId,

                                        ];

                                      });



                                      Navigator.pop(context);



                                      ScaffoldMessenger.of(

                                        context,

                                      ).showSnackBar(

                                        SnackBar(

                                          content: Text(

                                            'Categoría "${categoriaController.text.trim()}" y subcategoría "${subcategoriaController.text.trim()}" creadas exitosamente',

                                          ),

                                          backgroundColor: Colors.green,

                                          duration: const Duration(seconds: 4),

                                        ),

                                      );

                                    }

                                  }

                                } catch (e) {

                                  ScaffoldMessenger.of(context).showSnackBar(

                                    SnackBar(

                                      content: Text(

                                        'Error al crear categoría: $e',

                                      ),

                                      backgroundColor: Colors.red,

                                    ),

                                  );

                                } finally {

                                  setDialogState(() => isLoading = false);

                                }

                              },

                      style: ElevatedButton.styleFrom(

                        backgroundColor: AppColors.primary,

                        foregroundColor: Colors.white,

                      ),

                      child:

                          isLoading

                              ? const SizedBox(

                                width: 20,

                                height: 20,

                                child: CircularProgressIndicator(

                                  strokeWidth: 2,

                                  color: Colors.white,

                                ),

                              )

                              : const Text('Crear Categoría y Subcategoría'),

                    ),

                  ],

                ),

          ),

    );

  }



  Future<void> _reloadCategorias() async {

    try {

      final categorias = await ProductService.getCategorias();

      setState(() {

        _categorias = categorias;

      });

      print('✅ Categorías recargadas: ${_categorias.length}');

    } catch (e) {

      print('❌ Error recargando categorías: $e');

    }

  }



  /// Muestra el diálogo para crear una nueva subcategoría

  void _showCreateSubcategoryDialog() {

    if (_selectedCategoryId == null) {

      ScaffoldMessenger.of(context).showSnackBar(

        const SnackBar(

          content: Text('Primero selecciona una categoría'),

          backgroundColor: Colors.red,

        ),

      );

      return;

    }



    final subcategoriaController = TextEditingController();

    bool isLoading = false;



    showDialog(

      context: context,

      barrierDismissible: false,

      builder:

          (context) => StatefulBuilder(

            builder:

                (context, setDialogState) => AlertDialog(

                  title: const Row(

                    children: [

                      Icon(

                        Icons.subdirectory_arrow_right,

                        color: AppColors.primary,

                      ),

                      SizedBox(width: 8),

                      Expanded(

                        child: Text(

                          'Crear Subcategoría',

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

                      Text(

                        'Crear una nueva subcategoría para la categoría seleccionada.',

                        style: TextStyle(

                          fontSize: 14,

                          color: AppColors.textSecondary,

                        ),

                      ),

                      const SizedBox(height: 16),

                      TextField(

                        controller: subcategoriaController,

                        decoration: const InputDecoration(

                          labelText: 'Nombre de la subcategoría *',

                          hintText: 'Ej: Gaseosas, Jugos, Cervezas',

                          prefixIcon: Icon(Icons.subdirectory_arrow_right),

                          border: OutlineInputBorder(),

                        ),

                        autofocus: true,

                      ),

                    ],

                  ),

                  actions: [

                    TextButton(

                      onPressed:

                          isLoading ? null : () => Navigator.pop(context),

                      child: const Text('Cancelar'),

                    ),

                    ElevatedButton(

                      onPressed:

                          isLoading

                              ? null

                              : () async {

                                if (subcategoriaController.text

                                    .trim()

                                    .isEmpty) {

                                  ScaffoldMessenger.of(context).showSnackBar(

                                    const SnackBar(

                                      content: Text(

                                        'El nombre de la subcategoría es obligatorio',

                                      ),

                                      backgroundColor: Colors.red,

                                    ),

                                  );

                                  return;

                                }



                                setDialogState(() => isLoading = true);



                                try {

                                  // Crear subcategoría

                                  final subcategoriaResult =

                                      await ProductService.createSubcategoria(

                                        idCategoria: _selectedCategoryId!,

                                        denominacion:

                                            subcategoriaController.text.trim(),

                                      );



                                  if (subcategoriaResult['success']) {

                                    final subcategoriaId =

                                        subcategoriaResult['id'] as int;



                                    // Recargar subcategorías de la categoría actual

                                    await _loadSubcategorias(

                                      _selectedCategoryId!,

                                    );



                                    // Seleccionar automáticamente la nueva subcategoría

                                    setState(() {

                                      if (!_selectedSubcategorias.contains(

                                        subcategoriaId,

                                      )) {

                                        _selectedSubcategorias.add(

                                          subcategoriaId,

                                        );

                                      }

                                    });



                                    Navigator.pop(context);



                                    ScaffoldMessenger.of(context).showSnackBar(

                                      SnackBar(

                                        content: Text(

                                          'Subcategoría "${subcategoriaController.text.trim()}" creada exitosamente',

                                        ),

                                        backgroundColor: Colors.green,

                                        duration: const Duration(seconds: 3),

                                      ),

                                    );

                                  }

                                } catch (e) {

                                  ScaffoldMessenger.of(context).showSnackBar(

                                    SnackBar(

                                      content: Text(

                                        'Error al crear subcategoría: $e',

                                      ),

                                      backgroundColor: Colors.red,

                                    ),

                                  );

                                } finally {

                                  setDialogState(() => isLoading = false);

                                }

                              },

                      style: ElevatedButton.styleFrom(

                        backgroundColor: AppColors.primary,

                        foregroundColor: Colors.white,

                      ),

                      child:

                          isLoading

                              ? const SizedBox(

                                width: 20,

                                height: 20,

                                child: CircularProgressIndicator(

                                  strokeWidth: 2,

                                  color: Colors.white,

                                ),

                              )

                              : const Text('Crear Subcategoría'),

                    ),

                  ],

                ),

          ),

    );

  }



  void _showSuccessSnackBar(String message) {

    ScaffoldMessenger.of(context).showSnackBar(

      SnackBar(content: Text(message), backgroundColor: AppColors.success),

    );

  }



  Future<void> _openBarcodeScanner() async {

    try {

      setState(() => _isLoadingOpenFoodFacts = true);



      final result = await Navigator.push(

        context,

        MaterialPageRoute(builder: (context) => const BarcodeScannerScreen()),

      );



      if (result != null && result is Map<String, dynamic>) {

        final barcode = result['barcode'] as String?;

        final format = result['format'] as String? ?? 'unknown';



        if (barcode == null || barcode.isEmpty) return;



        _codigoBarrasController.text = barcode;

        _scannedBarcodeFormat = format;



        // 1. Buscar primero en BD local

        final localResult = await BarcodeService.lookupBarcode(barcode);



        if (localResult != null) {

          // Encontrado en BD → mostrar diálogo

          _showLocalProductFoundDialog(localResult);

          return;

        }



        // 2. Si no existe en BD, buscar en OpenFoodFacts

        try {

          final response = await OpenFoodFactsService.getProductByBarcode(

            barcode,

          );

          if (response.isSuccess && response.product != null) {

            _showProductInfoDialog(response.product!.toJson());

          }

        } catch (e) {

          print('Error al obtener información de OpenFoodFacts: $e');

        }

      }

    } catch (e) {

      _showErrorSnackBar('Error al escanear código de barras: $e');

    } finally {

      setState(() => _isLoadingOpenFoodFacts = false);

    }

  }



  void _showLocalProductFoundDialog(Map<String, dynamic> data) {

    final denominacion = data['denominacion'] ?? 'Sin nombre';

    final nombreComercial = data['nombre_comercial'] ?? '';



    showDialog(

      context: context,

      builder: (context) => AlertDialog(

        title: const Text('Producto Encontrado en BD'),

        content: Column(

          mainAxisSize: MainAxisSize.min,

          crossAxisAlignment: CrossAxisAlignment.start,

          children: [

            Text('Este código de barras ya está asociado a un producto existente:'),

            const SizedBox(height: 12),

            Text('Denominación: $denominacion',

                style: const TextStyle(fontWeight: FontWeight.bold)),

            if (nombreComercial.isNotEmpty)

              Text('Nombre Comercial: $nombreComercial'),

            const SizedBox(height: 12),

            const Text('¿Desea usar esta información para auto-completar?'),

          ],

        ),

        actions: [

          TextButton(

            onPressed: () => Navigator.pop(context),

            child: const Text('Cancelar'),

          ),

          ElevatedButton(

            onPressed: () {

              if (data['denominacion'] != null) {

                _denominacionController.text = data['denominacion'];

              }

              if (data['nombre_comercial'] != null && data['nombre_comercial'].toString().isNotEmpty) {

                _nombreComercialController.text = data['nombre_comercial'];

              }

              Navigator.pop(context);

              setState(() {});

              _showSuccessSnackBar('Información auto-completada desde BD');

            },

            style: ElevatedButton.styleFrom(

              backgroundColor: AppColors.primary,

              foregroundColor: Colors.white,

            ),

            child: const Text('Usar Información'),

          ),

        ],

      ),

    );

  }



  void _showProductInfoDialog(Map<String, dynamic> productInfo) {

    showDialog(

      context: context,

      builder:

          (context) => AlertDialog(

            title: const Text('Información del Producto'),

            content: Column(

              mainAxisSize: MainAxisSize.min,

              crossAxisAlignment: CrossAxisAlignment.start,

              children: [

                if (productInfo['product_name'] != null)

                  Text('Nombre: ${productInfo['product_name']}'),

                if (productInfo['brands'] != null)

                  Text('Marca: ${productInfo['brands']}'),

                if (productInfo['categories'] != null)

                  Text('Categorías: ${productInfo['categories']}'),

              ],

            ),

            actions: [

              TextButton(

                onPressed: () => Navigator.pop(context),

                child: const Text('Cancelar'),

              ),

              ElevatedButton(

                onPressed: () {

                  // Llenar campos con la información obtenida

                  if (productInfo['product_name'] != null) {

                    _denominacionController.text = productInfo['product_name'];

                  }

                  if (productInfo['brands'] != null) {

                    _nombreComercialController.text = productInfo['brands'];

                  }

                  Navigator.pop(context);

                },

                child: const Text('Usar Información'),

              ),

            ],

          ),

    );

  }



  // Paleta estable para las etiquetas: el mismo texto siempre da el mismo color.
  static const List<Color> _tagPalette = [
    Color(0xFF194B8C), // azul
    Color(0xFF10B981), // verde
    Color(0xFFFF6B35), // naranja
    Color(0xFF8B5CF6), // violeta
    Color(0xFFEC4899), // rosa
    Color(0xFF0EA5E9), // celeste
    Color(0xFFF59E0B), // ambar
    Color(0xFF14B8A6), // teal
  ];

  Color _colorForTag(String tag) {
    if (tag.isEmpty) return _tagPalette.first;
    final hash = tag.codeUnits.fold<int>(0, (prev, c) => prev + c);
    return _tagPalette[hash % _tagPalette.length];
  }

  Widget _buildTagsSection() {

    return Card(

      child: Padding(

        padding: const EdgeInsets.all(16),

        child: Column(

          crossAxisAlignment: CrossAxisAlignment.start,

          children: [

            Row(

              mainAxisAlignment: MainAxisAlignment.spaceBetween,

              children: [

                const Expanded(

                  child: Text(

                    'Etiquetas',

                    style: TextStyle(

                      fontSize: 18,

                      fontWeight: FontWeight.w600,

                      color: AppColors.textPrimary,

                    ),

                  ),

                ),

                TextButton.icon(

                  onPressed: _addEtiqueta,

                  icon: const Icon(Icons.add),

                  label: const Text('Agregar'),

                ),

              ],

            ),

            const SizedBox(height: 8),

            if (_etiquetas.isEmpty)

              const Text(

                'No hay etiquetas agregadas',

                style: TextStyle(color: AppColors.textSecondary),

              )

            else

              Wrap(

                spacing: 8,

                runSpacing: 8,

                children:

                    _etiquetas.map((etiqueta) {

                      final color = _colorForTag(etiqueta);

                      return Container(
                        decoration: BoxDecoration(
                          color: color.withOpacity(0.12),
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(color: color.withOpacity(0.5)),
                        ),
                        padding: const EdgeInsets.only(
                          left: 12,
                          right: 4,
                          top: 4,
                          bottom: 4,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.label, size: 16, color: color),
                            const SizedBox(width: 6),
                            Text(
                              etiqueta,
                              style: TextStyle(
                                color: color,
                                fontWeight: FontWeight.w600,
                                fontSize: 13,
                              ),
                            ),
                            const SizedBox(width: 2),
                            InkWell(
                              borderRadius: BorderRadius.circular(20),
                              onTap: () {
                                setState(() => _etiquetas.remove(etiqueta));
                              },
                              child: Padding(
                                padding: const EdgeInsets.all(4),
                                child: Icon(
                                  Icons.close,
                                  size: 15,
                                  color: color.withOpacity(0.8),
                                ),
                              ),
                            ),
                          ],
                        ),
                      );

                    }).toList(),

              ),

          ],

        ),

      ),

    );

  }



  Widget _buildMultimediaSection() {

    return Card(

      child: Padding(

        padding: const EdgeInsets.all(16),

        child: Column(

          crossAxisAlignment: CrossAxisAlignment.start,

          children: [

            Row(

              mainAxisAlignment: MainAxisAlignment.spaceBetween,

              children: [

                const Text(

                  'Multimedia',

                  style: TextStyle(

                    fontSize: 18,

                    fontWeight: FontWeight.w600,

                    color: AppColors.textPrimary,

                  ),

                ),

                TextButton.icon(

                  onPressed: _subiendoMultimedia ? null : _addMultimedia,

                  icon: _subiendoMultimedia
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.add_photo_alternate),

                  label: Text(_subiendoMultimedia ? 'Subiendo...' : 'Agregar'),

                ),

              ],

            ),

            const SizedBox(height: 8),

            if (_multimedias.isEmpty)

              const Text(

                'No hay multimedia agregada',

                style: TextStyle(color: AppColors.textSecondary),

              )

            else

              Wrap(
                spacing: 12,
                runSpacing: 12,
                children: List.generate(_multimedias.length, (index) {
                  final media = _multimedias[index];
                  final url = (media['media'] ?? media['url'] ?? '').toString();
                  final esPrincipal = url == _imagenPrincipalUrl;

                  return Stack(
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(10),
                        child: Container(
                          width: 110,
                          height: 110,
                          color: AppColors.surfaceVariant,
                          child: url.isEmpty
                              ? const Icon(Icons.broken_image,
                                  color: AppColors.textLight)
                              : Image.network(
                                  url,
                                  fit: BoxFit.cover,
                                  errorBuilder: (_, __, ___) => const Icon(
                                    Icons.broken_image,
                                    color: AppColors.textLight,
                                  ),
                                  loadingBuilder: (ctx, child, progress) {
                                    if (progress == null) return child;
                                    return const Center(
                                      child: SizedBox(
                                        width: 22,
                                        height: 22,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                        ),
                                      ),
                                    );
                                  },
                                ),
                        ),
                      ),

                      // Badge de imagen principal.
                      if (esPrincipal)
                        Positioned(
                          left: 4,
                          top: 4,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: AppColors.primary,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: const Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.star, size: 12, color: Colors.white),
                                SizedBox(width: 2),
                                Text(
                                  'Principal',
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 10,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),

                      // Acciones: marcar principal / eliminar.
                      Positioned(
                        right: 2,
                        top: 2,
                        child: Column(
                          children: [
                            _mediaActionButton(
                              icon: Icons.delete,
                              color: Colors.red,
                              onTap: () => _removeMultimedia(index),
                            ),
                            if (!esPrincipal) ...[
                              const SizedBox(height: 4),
                              _mediaActionButton(
                                icon: Icons.star_border,
                                color: AppColors.primary,
                                onTap: () => setState(
                                  () => _imagenPrincipalUrl = url,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  );
                }),
              ),

          ],

        ),

      ),

    );

  }



  Widget _buildVariantesStep() {

    return Card(

      child: Padding(

        padding: const EdgeInsets.all(16.0),

        child: Column(

          crossAxisAlignment: CrossAxisAlignment.start,

          children: [

            Row(

              children: [

                Icon(Icons.tune, color: AppColors.primary),

                const SizedBox(width: 8),

                const Text(

                  'Variantes del Producto',

                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),

                ),

              ],

            ),

            const SizedBox(height: 16),



            // Formulario para agregar variante

            Container(

              padding: const EdgeInsets.all(16),

              decoration: BoxDecoration(

                color: Colors.grey[50],

                borderRadius: BorderRadius.circular(8),

                border: Border.all(color: Colors.grey[300]!),

              ),

              child: Column(

                crossAxisAlignment: CrossAxisAlignment.start,

                children: [

                  const Text(

                    'Agregar Variante',

                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),

                  ),

                  const SizedBox(height: 12),



                  // Usamos LayoutBuilder para adaptarnos al ancho disponible

                  LayoutBuilder(

                    builder: (context, constraints) {

                      // Para pantallas pequeñas (menos de 600px de ancho), cambiamos a columna

                      if (constraints.maxWidth < 600) {

                        return Column(

                          children: [

                            // Selector de atributo

                            Column(

                              crossAxisAlignment: CrossAxisAlignment.start,

                              children: [

                                const Text(

                                  'Atributo:',

                                  style: TextStyle(fontWeight: FontWeight.w500),

                                ),

                                const SizedBox(height: 4),

                                DropdownButtonFormField<int>(

                                  decoration: const InputDecoration(

                                    border: OutlineInputBorder(),

                                    hintText: 'Selecciona un atributo',

                                    isDense: true,

                                  ),

                                  items:

                                      _atributos.map((atributo) {

                                        return DropdownMenuItem<int>(

                                          value: atributo['id'],

                                          child: Text(

                                            atributo['denominacion'] ??

                                                'Sin nombre',

                                          ),

                                        );

                                      }).toList(),

                                  onChanged: (value) {

                                    setState(() {

                                      _selectedAtributoId = value;

                                    });

                                  },

                                ),

                              ],

                            ),

                            const SizedBox(height: 12),



                            // Campo de precio

                            Column(

                              crossAxisAlignment: CrossAxisAlignment.start,

                              children: [

                                const Text(

                                  'Precio:',

                                  style: TextStyle(fontWeight: FontWeight.w500),

                                ),

                                const SizedBox(height: 4),

                                TextFormField(

                                  controller: _variantePrecioController,

                                  decoration: const InputDecoration(

                                    border: OutlineInputBorder(),

                                    prefixText: '\$ ',

                                    hintText: '0.00',

                                    isDense: true,

                                  ),

                                  keyboardType:

                                      const TextInputType.numberWithOptions(

                                        decimal: true,

                                      ),

                                ),

                              ],

                            ),

                            const SizedBox(height: 12),



                            // Botón agregar

                            SizedBox(

                              width: double.infinity, // Ocupa todo el ancho

                              child: ElevatedButton.icon(

                                onPressed: _agregarVariante,

                                icon: const Icon(Icons.add, size: 18),

                                label: const Text('Agregar Variante'),

                                style: ElevatedButton.styleFrom(

                                  backgroundColor: AppColors.primary,

                                  foregroundColor: Colors.white,

                                ),

                              ),

                            ),

                          ],

                        );

                      } else {

                        // Para pantallas grandes, mantenemos el diseño en fila

                        return Row(

                          children: [

                            // Selector de atributo

                            Expanded(

                              flex: 2,

                              child: Column(

                                crossAxisAlignment: CrossAxisAlignment.start,

                                children: [

                                  const Text(

                                    'Atributo:',

                                    style: TextStyle(

                                      fontWeight: FontWeight.w500,

                                    ),

                                  ),

                                  const SizedBox(height: 4),

                                  DropdownButtonFormField<int>(

                                    decoration: const InputDecoration(

                                      border: OutlineInputBorder(),

                                      hintText: 'Selecciona un atributo',

                                      isDense: true,

                                    ),

                                    items:

                                        _atributos.map((atributo) {

                                          return DropdownMenuItem<int>(

                                            value: atributo['id'],

                                            child: Text(

                                              atributo['denominacion'] ??

                                                  'Sin nombre',

                                            ),

                                          );

                                        }).toList(),

                                    onChanged: (value) {

                                      setState(() {

                                        _selectedAtributoId = value;

                                      });

                                    },

                                  ),

                                ],

                              ),

                            ),

                            const SizedBox(width: 16),



                            // Campo de precio

                            Expanded(

                              flex: 1,

                              child: Column(

                                crossAxisAlignment: CrossAxisAlignment.start,

                                children: [

                                  const Text(

                                    'Precio:',

                                    style: TextStyle(

                                      fontWeight: FontWeight.w500,

                                    ),

                                  ),

                                  const SizedBox(height: 4),

                                  TextFormField(

                                    controller: _variantePrecioController,

                                    decoration: const InputDecoration(

                                      border: OutlineInputBorder(),

                                      prefixText: '\$ ',

                                      hintText: '0.00',

                                      isDense: true,

                                    ),

                                    keyboardType:

                                        const TextInputType.numberWithOptions(

                                          decimal: true,

                                        ),

                                  ),

                                ],

                              ),

                            ),

                            const SizedBox(width: 16),



                            // Botón agregar

                            Column(

                              children: [

                                const SizedBox(height: 20),

                                ElevatedButton.icon(

                                  onPressed: _agregarVariante,

                                  icon: const Icon(Icons.add, size: 18),

                                  label: const Text('Agregar'),

                                  style: ElevatedButton.styleFrom(

                                    backgroundColor: AppColors.primary,

                                    foregroundColor: Colors.white,

                                  ),

                                ),

                              ],

                            ),

                          ],

                        );

                      }

                    },

                  ),

                ],

              ),

            ),



            const SizedBox(height: 16),



            // Lista de variantes seleccionadas

            if (_selectedVariantes.isNotEmpty) ...[

              const Text(

                'Variantes Agregadas:',

                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),

              ),

              const SizedBox(height: 8),



              ...List.generate(_selectedVariantes.length, (index) {

                final variante = _selectedVariantes[index];

                return Container(

                  margin: const EdgeInsets.only(bottom: 8),

                  padding: const EdgeInsets.all(12),

                  decoration: BoxDecoration(

                    color: Colors.white,

                    borderRadius: BorderRadius.circular(8),

                    border: Border.all(color: Colors.grey[300]!),

                  ),

                  child: Row(

                    children: [

                      Icon(Icons.label, color: AppColors.primary, size: 20),

                      const SizedBox(width: 12),



                      Expanded(

                        child: Column(

                          crossAxisAlignment: CrossAxisAlignment.start,

                          children: [

                            Text(

                              variante['atributo_nombre'],

                              style: const TextStyle(

                                fontSize: 16,

                                fontWeight: FontWeight.w600,

                              ),

                            ),

                            Text(

                              'Precio: \$${variante['precio'].toStringAsFixed(2)}',

                              style: TextStyle(

                                fontSize: 14,

                                color: AppColors.primary,

                                fontWeight: FontWeight.w500,

                              ),

                            ),

                          ],

                        ),

                      ),



                      IconButton(

                        onPressed: () => _eliminarVariante(index),

                        icon: Icon(

                          Icons.delete_outline,

                          color: Colors.red[600],

                        ),

                        tooltip: 'Eliminar variante',

                      ),

                    ],

                  ),

                );

              }),

            ] else ...[

              Container(

                padding: const EdgeInsets.all(16),

                decoration: BoxDecoration(

                  color: Colors.grey[100],

                  borderRadius: BorderRadius.circular(8),

                  border: Border.all(color: Colors.grey[300]!),

                ),

                child: Row(

                  children: [

                    Icon(Icons.info_outline, color: Colors.grey[600]),

                    const SizedBox(width: 8),

                    Text(

                      'No hay variantes agregadas',

                      style: TextStyle(color: Colors.grey[600]),

                    ),

                  ],

                ),

              ),

            ],

          ],

        ),

      ),

    );

  }



  void _agregarVariante() {

    if (_selectedAtributoId == null) {

      ScaffoldMessenger.of(

        context,

      ).showSnackBar(const SnackBar(content: Text('Selecciona un atributo')));

      return;

    }



    final precio = double.tryParse(_variantePrecioController.text);

    if (precio == null || precio <= 0) {

      ScaffoldMessenger.of(

        context,

      ).showSnackBar(const SnackBar(content: Text('Ingresa un precio válido')));

      return;

    }



    // Verificar que no esté duplicado

    final yaExiste = _selectedVariantes.any(

      (v) => v['id_atributo'] == _selectedAtributoId,

    );



    if (yaExiste) {

      ScaffoldMessenger.of(context).showSnackBar(

        const SnackBar(content: Text('Este atributo ya fue agregado')),

      );

      return;

    }



    final atributo = _atributos.firstWhere(

      (attr) => attr['id'] == _selectedAtributoId,

      orElse: () => {},

    );



    setState(() {

      _selectedVariantes.add({

        'id_atributo': _selectedAtributoId,

        'atributo_nombre': atributo['denominacion'] ?? 'Sin nombre',

        'precio': precio,

      });



      // Limpiar formulario

      _selectedAtributoId = null;

      _variantePrecioController.clear();

    });

  }



  void _eliminarVariante(int index) {

    setState(() {

      _selectedVariantes.removeAt(index);

    });

  }



  void _addEtiqueta() {

    showDialog(

      context: context,

      builder: (context) {

        final controller = TextEditingController();

        return AlertDialog(

          title: const Text('Agregar Etiqueta'),

          content: TextField(

            controller: controller,

            decoration: const InputDecoration(

              labelText: 'Etiqueta',

              hintText: 'Ej: Orgánico, Sin gluten, etc.',

            ),

            autofocus: true,

          ),

          actions: [

            TextButton(

              onPressed: () => Navigator.pop(context),

              child: const Text('Cancelar'),

            ),

            ElevatedButton(

              onPressed: () {

                if (controller.text.isNotEmpty) {

                  setState(() => _etiquetas.add(controller.text));

                  Navigator.pop(context);

                }

              },

              child: const Text('Agregar'),

            ),

          ],

        );

      },

    );

  }



  // Botón de acción flotante para cada miniatura de multimedia.
  Widget _mediaActionButton({
    required IconData icon,
    required Color color,
    required VoidCallback onTap,
  }) {
    return InkWell(
      borderRadius: BorderRadius.circular(20),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(4),
        decoration: BoxDecoration(
          color: Colors.white.withOpacity(0.9),
          shape: BoxShape.circle,
        ),
        child: Icon(icon, size: 18, color: color),
      ),
    );
  }

  // Elimina una imagen del listado. Si era la principal, reasigna a la primera
  // que quede (o null si no queda ninguna).
  void _removeMultimedia(int index) {
    setState(() {
      final removed = (_multimedias[index]['media'] ??
              _multimedias[index]['url'] ??
              '')
          .toString();
      _multimedias.removeAt(index);
      if (removed == _imagenPrincipalUrl) {
        _imagenPrincipalUrl = _multimedias.isNotEmpty
            ? (_multimedias.first['media'] ?? _multimedias.first['url'] ?? '')
                .toString()
            : null;
      }
    });
  }

  // Selecciona una imagen del dispositivo, la sube al storage y la agrega a la
  // lista de multimedia. La primera imagen se marca como principal.
  Future<void> _addMultimedia() async {
    try {
      final picked = await ImagePickerService.pickImage(context: context);
      if (picked == null) return;

      setState(() => _subiendoMultimedia = true);

      final fileName = picked.fileName.isNotEmpty
          ? picked.fileName
          : 'product_${DateTime.now().millisecondsSinceEpoch}.jpg';

      final url = await ProductService.uploadProductMedia(
        picked.bytes,
        fileName,
      );

      if (url == null) {
        if (mounted) {
          _showErrorSnackBar('No se pudo subir la imagen. Intenta de nuevo.');
        }
        return;
      }

      setState(() {
        _multimedias.add({'media': url});
        // La primera imagen subida se usa como imagen principal del producto.
        _imagenPrincipalUrl ??= url;
      });
    } catch (e) {
      if (mounted) {
        _showErrorSnackBar('Error al subir la imagen: $e');
      }
    } finally {
      if (mounted) {
        setState(() => _subiendoMultimedia = false);
      }
    }
  }



  void _addPresentacionAdicional() {

    // Validar que existe precio de venta base

    final basePrice = double.tryParse(_precioVentaController.text);

    if (basePrice == null || basePrice < 0) {

      _showErrorSnackBar(

        'Debe ingresar un precio de venta base válido (0 o mayor) antes de agregar presentaciones adicionales',

      );

      return;

    }



    // Validar que existe presentación base seleccionada

    if (_selectedBasePresentationId == null) {

      _showErrorSnackBar(

        'Debe seleccionar una presentación base antes de agregar presentaciones adicionales',

      );

      return;

    }



    // Validar que la cantidad de presentación base es válida

    final baseCantidad = double.tryParse(_cantidadPresentacionController.text);

    if (baseCantidad == null || baseCantidad <= 0) {

      _showErrorSnackBar(

        'Debe ingresar una cantidad válida para la presentación base',

      );

      return;

    }



    showDialog(

      context: context,

      builder:

          (context) => AlertDialog(

            title: const Text('Agregar Presentación Adicional'),

            content: SizedBox(

              width: double.maxFinite,

              child: _PresentacionDialog(

                presentaciones: _presentaciones,

                basePresentacionId: _selectedBasePresentationId,

                basePrice: basePrice,

                presentacionesExistentes: _presentacionesAdicionales,

                onSave: (presentacion) {

                  setState(() => _presentacionesAdicionales.add(presentacion));

                  Navigator.pop(context);

                  ScaffoldMessenger.of(context).showSnackBar(

                    const SnackBar(

                      content: Text('Presentación agregada exitosamente'),

                    ),

                  );

                },

              ),

            ),

          ),

    );

  }



  void _editPresentacionAdicional(int index) {

    if (index >= 0 && index < _presentacionesAdicionales.length) {

      final presentacion = _presentacionesAdicionales[index];

      final basePrice = double.tryParse(_precioVentaController.text);



      showDialog(

        context: context,

        builder:

            (context) => AlertDialog(

              title: const Text('Editar Presentación Adicional'),

              content: SizedBox(

                width: double.maxFinite,

                child: _PresentacionDialog(

                  presentaciones: _presentaciones,

                  basePresentacionId: _selectedBasePresentationId,

                  basePrice: basePrice,

                  initialPresentacion: presentacion,

                  onSave: (updatedPresentacion) {

                    setState(() {

                      _presentacionesAdicionales[index] = updatedPresentacion;

                    });

                    Navigator.pop(context);

                    ScaffoldMessenger.of(context).showSnackBar(

                      const SnackBar(

                        content: Text('Presentación actualizada exitosamente'),

                      ),

                    );

                  },

                ),

              ),

            ),

      );

    }

  }



  void _removePresentacionAdicional(int index) {

    if (index >= 0 && index < _presentacionesAdicionales.length) {

      showDialog(

        context: context,

        builder:

            (context) => AlertDialog(

              title: const Text('Confirmar eliminación'),

              content: Text(

                '¿Estás seguro de que deseas eliminar la presentación "${_presentacionesAdicionales[index]['denominacion']}"?',

              ),

              actions: [

                TextButton(

                  onPressed: () => Navigator.pop(context),

                  child: const Text('Cancelar'),

                ),

                ElevatedButton(

                  onPressed: () {

                    setState(() {

                      _presentacionesAdicionales.removeAt(index);

                    });

                    Navigator.pop(context);

                    ScaffoldMessenger.of(context).showSnackBar(

                      const SnackBar(

                        content: Text('Presentación eliminada exitosamente'),

                      ),

                    );

                  },

                  style: ElevatedButton.styleFrom(

                    backgroundColor: Colors.red,

                    foregroundColor: Colors.white,

                  ),

                  child: const Text('Eliminar'),

                ),

              ],

            ),

      );

    }

  }



  // Métodos para gestionar ingredientes

  void _agregarIngrediente() {

    print('🔍 DEBUG: _agregarIngrediente llamado');

    print('🔍 DEBUG: _esElaborado: $_esElaborado');

    print('🔍 DEBUG: _esServicio: $_esServicio');

    print('🔍 DEBUG: Lista actual de ingredientes: ${_ingredientes.length}');



    showDialog(

      context: context,

      builder:

          (context) => _IngredientDialog(

            ingrediente: null, // Nuevo ingrediente vacío

            ingredientesExistentes: _ingredientes,

            onSave: (ingrediente) {

              print('🔍 DEBUG: onSave callback ejecutado');

              print('🔍 DEBUG: Ingrediente recibido: $ingrediente');



              setState(() {

                _ingredientes.add(ingrediente); // Agregar nuevo ingrediente

                _calcularCostoProduccion();

              });



              print(

                '🔍 DEBUG: Ingrediente agregado. Total: ${_ingredientes.length}',

              );

            },

          ),

    );

  }



  void _editarIngrediente(int index) {

    showDialog(

      context: context,

      builder:

          (context) => _IngredientDialog(

            ingrediente: _ingredientes[index],

            ingredientesExistentes:

                _ingredientes

                    .where((ing) => ing != _ingredientes[index])

                    .toList(),

            onSave: (ingrediente) {

              setState(() {

                _ingredientes[index] = ingrediente;

                _calcularCostoProduccion();

              });

            },

          ),

    );

  }



  void _eliminarIngrediente(int index) {

    setState(() {

      _ingredientes.removeAt(index);

      _calcularCostoProduccion();

    });

  }



  void _calcularCostoProduccion() {

    _costoProduccionCalculado = _ingredientes.fold(0.0, (total, ingrediente) {

      final cantidad = ingrediente['cantidad'] ?? 0.0;

      final costo = ingrediente['costo_unitario'] ?? 0.0;

      return total + (cantidad * costo);

    });

  }

}



class _PresentacionDialog extends StatefulWidget {

  final List<Map<String, dynamic>> presentaciones;

  final int? basePresentacionId;

  final double? basePrice;

  final Function(Map<String, dynamic>) onSave;

  final Map<String, dynamic>? initialPresentacion;

  final List<Map<String, dynamic>>? presentacionesExistentes;



  const _PresentacionDialog({

    required this.presentaciones,

    required this.basePresentacionId,

    required this.basePrice,

    required this.onSave,

    this.initialPresentacion,

    this.presentacionesExistentes,

  });



  @override

  State<_PresentacionDialog> createState() => _PresentacionDialogState();

}



class _IngredientDialogState extends State<_IngredientDialog> {

  final _formKey = GlobalKey<FormState>();

  final _cantidadController = TextEditingController();



  // Variables para selección de producto

  List<Map<String, dynamic>> _productosDisponibles = [];

  Map<String, dynamic>? _productoSeleccionado;

  bool _isLoadingProducts = true;

  String _searchQuery = '';



  // Variables para unidades de medida (fallback si el producto no tiene presentaciones)

  List<Map<String, dynamic>> _unidadesMedida = [];

  Map<String, dynamic>? _unidadSeleccionada;

  bool _isLoadingUnidades = true;



  // Variables para presentaciones del producto seleccionado

  List<Map<String, dynamic>> _presentacionesProducto = [];

  Map<String, dynamic>? _presentacionSeleccionada;

  bool _isLoadingPresentaciones = false;

  /// La receta traía una unidad (texto) que no existe como presentación de este
  /// ingrediente. Es el caso de las filas heredadas con 'g' cuando el producto
  /// no tiene presentación «Gramo»: el motor las mide en unidades base, así que
  /// hay que avisar en vez de mostrar una equivalencia falsa.
  bool _unidadNoReconocida = false;

  /// Texto de ayuda con la equivalencia a unidades base de lo capturado.
  /// Es lo que se guarda en la receta, y evita que «30 g» se lea como 30 unidades.
  String? get _equivalenciaPresentacion {
    final List<String> partes = <String>[];

    if (_unidadNoReconocida) {
      partes.add(
        'La unidad guardada no es una presentación de este ingrediente: '
        'se mide en unidades base. Elige una presentación.',
      );
    }

    final Map<String, dynamic>? pres = _presentacionSeleccionada;
    final double? cantidad = double.tryParse(_cantidadController.text.trim());
    final double? factor = (pres?['cantidad'] as num?)?.toDouble();

    if (pres != null && cantidad != null && cantidad > 0 && factor != null) {
      final double base = cantidad * factor;
      partes.add(
        '= ${_formatoNumero(base)} unidad(es) base'
        ' (1 ${pres['denominacion']} = ${_formatoNumero(factor)})',
      );
    }

    return partes.isEmpty ? null : partes.join('\n');
  }

  /// Número sin ceros de relleno: 0.075000 -> 0.075, 2.0 -> 2.
  static String _formatoNumero(double valor) {
    return valor
        .toStringAsFixed(4)
        .replaceAll(RegExp(r'0+$'), '')
        .replaceAll(RegExp(r'\.$'), '');
  }



  @override

  void initState() {

    super.initState();

    _loadProductosDisponibles();

    _loadUnidadesMedida();



    if (widget.ingrediente != null) {

      _cantidadController.text =

          widget.ingrediente!['cantidad']?.toString() ?? '';



      // ✅ NO inicializar _productoSeleccionado ni _unidadSeleccionada aquí

      // Se inicializarán después de cargar la lista real de productos y presentaciones

      print(

        '🔄 Modo edición - ID producto: ${widget.ingrediente!['id_producto']}',

      );

      print(

        '🔄 Unidad del ingrediente: ${widget.ingrediente!['unidad_medida']}',

      );

    }

  }



  Future<void> _loadProductosDisponibles() async {

    try {

      print('🔍 ===== INICIANDO CARGA DE PRODUCTOS PARA INGREDIENTES =====');

      setState(() => _isLoadingProducts = true);



      final productos = await ProductService.getProductsForIngredients();

      print('📦 Productos recibidos del servicio: ${productos.length}');



      // DEBUG: Mostrar detalles de los primeros 3 productos

      if (productos.isNotEmpty) {

        print('🔍 ===== ANÁLISIS DE PRODUCTOS RECIBIDOS =====');

        for (int i = 0; i < productos.length && i < 3; i++) {

          final producto = productos[i];

          print('--- Producto ${i + 1} ---');

          print('ID: ${producto['id']}');

          print('Denominación: ${producto['denominacion']}');

          print('SKU: ${producto['sku']}');

          print('Es elaborado: ${producto['es_elaborado']}');

          print(

            'Precio venta: ${producto['precio_venta']} (tipo: ${producto['precio_venta'].runtimeType})',

          );

          print(

            'Stock disponible: ${producto['stock_disponible']} (tipo: ${producto['stock_disponible'].runtimeType})',

          );

          print('Imagen: ${producto['imagen']}');

          print('Claves disponibles: ${producto.keys.toList()}');

          print('---');

        }

        print('=======================================');

      } else {

        print('❌ No se recibieron productos del servicio');

      }



      setState(() {

        _productosDisponibles = productos;

        _isLoadingProducts = false;



        // ✅ SINCRONIZAR PRODUCTO SELECCIONADO CON LA LISTA REAL

        if (widget.ingrediente != null && _productoSeleccionado != null) {

          final idProducto = widget.ingrediente!['id_producto'];



          // Buscar el producto real en la lista cargada

          final productoReal = productos.firstWhere(

            (p) => p['id'] == idProducto,

            orElse: () => <String, dynamic>{},

          );



          if (productoReal.isNotEmpty) {

            _productoSeleccionado = productoReal;

            print('✅ Producto sincronizado: ${productoReal['denominacion']}');



            // Cargar presentaciones del producto seleccionado

            _loadPresentacionesProducto(

              (productoReal['id'] as num).toInt(),

              unidadMedidaInicial:

                  widget.ingrediente?['unidad_medida']?.toString(),

              // En edición, la presentación guardada manda: la denominación
              // puede haber cambiado de nombre o faltar (filas heredadas).
              idPresentacionInicial:
                  widget.ingrediente?['id_presentacion'] as int?,

            );

          } else {

            print('❌ No se encontró el producto con ID: $idProducto');

            _productoSeleccionado = null;

          }

        }

      });



      print(

        '✅ Productos cargados en el estado: ${_productosDisponibles.length}',

      );

    } catch (e) {

      print('❌ Error cargando productos para ingredientes: $e');

      print('📍 Stack trace: ${StackTrace.current}');

      setState(() => _isLoadingProducts = false);

    }

  }



  Future<void> _loadUnidadesMedida() async {

    try {

      setState(() => _isLoadingUnidades = true);



      final unidades = await ProductService.getUnidadesMedida();



      // ✅ DEDUPLICAR POR 'abreviatura' PARA EVITAR DUPLICADOS

      final uniqueUnidades = <String, Map<String, dynamic>>{};

      for (final unidad in unidades) {

        final abreviatura = unidad['abreviatura']?.toString() ?? '';

        if (abreviatura.isNotEmpty) {

          uniqueUnidades[abreviatura] = unidad;

        }

      }

      final unidadesLimpias = uniqueUnidades.values.toList();



      setState(() {

        _unidadesMedida = unidadesLimpias;

        _isLoadingUnidades = false;



        // ✅ VALIDAR QUE LA UNIDAD SELECCIONADA EXISTE EN LA LISTA LIMPIA

        if (_unidadSeleccionada != null) {

          final abrevActual = _unidadSeleccionada!['abreviatura'];

          final existeEnLista = unidadesLimpias.any(

            (u) => u['abreviatura'] == abrevActual,

          );

          // ✅ SINCRONIZAR UNIDAD SELECCIONADA CON LA LISTA REAL (para modo edición)

          if (widget.ingrediente != null) {

            final unidadIngrediente =

                widget.ingrediente!['unidad_medida'] ?? 'und';



            // Buscar la unidad real en la lista cargada

            final unidadReal = unidadesLimpias.firstWhere(

              (u) => u['abreviatura'] == unidadIngrediente,

              orElse: () => <String, dynamic>{},

            );



            if (unidadReal.isNotEmpty) {

              _unidadSeleccionada = unidadReal;

              print('✅ Unidad sincronizada: ${unidadReal['denominacion']}');

            } else {

              print('❌ No se encontró la unidad: $unidadIngrediente');

              _unidadSeleccionada =

                  unidadesLimpias.isNotEmpty ? unidadesLimpias.first : null;

            }

          } else if (_unidadSeleccionada == null &&

              unidadesLimpias.isNotEmpty) {

            _unidadSeleccionada = unidadesLimpias.first;

          }

          if (!existeEnLista) {

            _unidadSeleccionada =

                unidadesLimpias.isNotEmpty ? unidadesLimpias.first : null;

          }

        } else if (unidadesLimpias.isNotEmpty) {

          _unidadSeleccionada = unidadesLimpias.first;

        }

      });

    } catch (e) {

      print('Error cargando unidades de medida: $e');

      setState(() => _isLoadingUnidades = false);

    }

  }



  /// Carga las presentaciones del producto seleccionado para usarlas como unidades de medida.
  /// Prioriza [idPresentacionInicial] (la que está guardada en la receta) y cae
  /// a [unidadMedidaInicial] por denominación, y luego a la base.
  Future<void> _loadPresentacionesProducto(
    int productId, {
    String? unidadMedidaInicial,
    int? idPresentacionInicial,
  }) async {
    try {
      print('🔍 Cargando presentaciones para producto ingrediente: $productId');
      setState(() => _isLoadingPresentaciones = true);

      final presentaciones = await ProductService.getPresentacionesCompletas(productId);

      setState(() {
        _presentacionesProducto = presentaciones;
        _isLoadingPresentaciones = false;

        if (presentaciones.isNotEmpty) {
          final Map<String, dynamic> porDefecto = presentaciones.firstWhere(
            (p) => p['es_base'] == true,
            orElse: () => presentaciones.first,
          );

          // ¿La unidad heredada corresponde a alguna presentación real?
          final bool nombreResuelve = unidadMedidaInicial == null ||
              unidadMedidaInicial.isEmpty ||
              presentaciones.any(
                (p) => p['denominacion']?.toString() == unidadMedidaInicial,
              );

          _unidadNoReconocida =
              idPresentacionInicial == null && !nombreResuelve;

          if (idPresentacionInicial != null) {
            _presentacionSeleccionada = presentaciones.firstWhere(
              (p) => (p['id'] as num?)?.toInt() == idPresentacionInicial,
              orElse: () => porDefecto,
            );
          } else if (unidadMedidaInicial != null && unidadMedidaInicial.isNotEmpty) {
            _presentacionSeleccionada = presentaciones.firstWhere(
              (p) => p['denominacion']?.toString() == unidadMedidaInicial,
              orElse: () => porDefecto,
            );
          } else {
            _presentacionSeleccionada = porDefecto;
          }
        } else {
          _presentacionSeleccionada = null;
          _unidadNoReconocida = false;
        }
      });

      print('✅ Presentaciones cargadas: ${presentaciones.length}');
    } catch (e) {
      print('❌ Error cargando presentaciones del producto: $e');
      setState(() {
        _presentacionesProducto = [];
        _presentacionSeleccionada = null;
        _isLoadingPresentaciones = false;
      });
    }
  }

  List<Map<String, dynamic>> get _productosFiltrados {

    if (_searchQuery.isEmpty) return _productosDisponibles;



    return _productosDisponibles.where((producto) {

      final denominacion = (producto['denominacion'] ?? '').toLowerCase();

      final sku = (producto['sku'] ?? '').toLowerCase();

      final query = _searchQuery.toLowerCase();

      return denominacion.contains(query) || sku.contains(query);

    }).toList();

  }



  @override

  Widget build(BuildContext context) {

    return AlertDialog(

      title: Text(

        widget.ingrediente == null

            ? 'Agregar Ingrediente'

            : 'Editar Ingrediente',

      ),

      content: ConstrainedBox(

        constraints: BoxConstraints(

          maxHeight:

              MediaQuery.of(context).size.height *

              0.8, // Aumentado de 0.6 a 0.8

          maxWidth: MediaQuery.of(context).size.width * 0.85,

          minHeight: 400, // Aumentado de 300 a 400

        ),

        child: SizedBox(

          width: double.maxFinite,

          child: SingleChildScrollView(

            child: Form(

              key: _formKey,

              child: Column(

                mainAxisSize: MainAxisSize.min,

                crossAxisAlignment: CrossAxisAlignment.start,

                children: [

                  // Selector de producto

                  const Text(

                    'Seleccionar Producto:',

                    style: TextStyle(fontWeight: FontWeight.bold),

                  ),

                  const SizedBox(height: 8),



                  // Campo de búsqueda

                  TextFormField(

                    decoration: const InputDecoration(

                      labelText: 'Buscar producto...',

                      border: OutlineInputBorder(),

                      prefixIcon: Icon(Icons.search),

                      isDense: true,

                    ),

                    onChanged: (value) {

                      setState(() => _searchQuery = value);

                    },

                  ),

                  const SizedBox(height: 12),



                  // Lista de productos con estado de carga mejorado

                  if (_isLoadingProducts) ...[

                    Container(

                      height: 150,

                      decoration: BoxDecoration(

                        border: Border.all(color: Colors.grey.shade300),

                        borderRadius: BorderRadius.circular(8),

                      ),

                      child: Center(

                        child: Column(

                          mainAxisAlignment: MainAxisAlignment.center,

                          children: [

                            CircularProgressIndicator(strokeWidth: 2),

                            SizedBox(height: 8),

                            Text('Cargando productos...'),

                          ],

                        ),

                      ),

                    ),

                  ] else if (_productosFiltrados.isEmpty) ...[

                    Container(

                      height: 150,

                      decoration: BoxDecoration(

                        border: Border.all(color: Colors.grey.shade300),

                        borderRadius: BorderRadius.circular(8),

                      ),

                      child: Center(

                        child: Text('No se encontraron productos disponibles'),

                      ),

                    ),

                  ] else ...[

                    Container(

                      height: 150,

                      decoration: BoxDecoration(

                        border: Border.all(color: Colors.grey.shade300),

                        borderRadius: BorderRadius.circular(8),

                      ),

                      child: ListView.builder(

                        shrinkWrap: true,

                        itemCount: _productosFiltrados.length,

                        itemBuilder: (context, index) {

                          final producto = _productosFiltrados[index];

                          final isSelected =

                              _productoSeleccionado?['id'] == producto['id'];



                          return ListTile(

                            selected: isSelected,

                            leading: Stack(

                              children: [

                                CircleAvatar(

                                  backgroundImage:

                                      producto['imagen'] != null &&

                                              producto['imagen'].isNotEmpty

                                          ? NetworkImage(producto['imagen'])

                                          : null,

                                  child:

                                      producto['imagen'] == null ||

                                              producto['imagen'].isEmpty

                                          ? const Icon(Icons.inventory_2)

                                          : null,

                                ),

                                if (producto['es_elaborado'] == true)

                                  Positioned(

                                    top: -2,

                                    right: -2,

                                    child: Container(

                                      padding: const EdgeInsets.all(2),

                                      decoration: const BoxDecoration(

                                        color: Colors.orange,

                                        shape: BoxShape.circle,

                                      ),

                                      child: const Icon(

                                        Icons.restaurant,

                                        size: 12,

                                        color: Colors.white,

                                      ),

                                    ),

                                  ),

                              ],

                            ),

                            title: Text(

                              producto['denominacion'] ?? 'Sin nombre',

                              style: TextStyle(

                                fontWeight:

                                    isSelected

                                        ? FontWeight.bold

                                        : FontWeight.normal,

                              ),

                            ),

                            subtitle: Column(

                              crossAxisAlignment: CrossAxisAlignment.start,

                              children: [

                                Text('SKU: ${producto['sku'] ?? 'N/A'}'),

                                if (producto['es_elaborado'] == true)

                                  const Text(

                                    '🍽️ Producto Elaborado',

                                    style: TextStyle(

                                      color: Colors.orange,

                                      fontWeight: FontWeight.bold,

                                      fontSize: 12,

                                    ),

                                  ),

                              ],

                            ),

                            onTap: () {

                              print(

                                '🔍 Producto seleccionado: ${producto['denominacion']}',

                              );

                              setState(() => _productoSeleccionado = producto);

                              // Cargar presentaciones del producto seleccionado

                              if (producto['id'] != null) {

                                _loadPresentacionesProducto(

                                  (producto['id'] as num).toInt(),

                                );

                              }

                            },

                          );

                        },

                      ),

                    ),

                  ],

                  const SizedBox(height: 16),



                  // Información del producto seleccionado (MANTENER SOLO UNA VERSIÓN)

                  if (_productoSeleccionado != null) ...[

                    Container(

                      padding: const EdgeInsets.all(12),

                      decoration: BoxDecoration(

                        color: AppColors.primary.withOpacity(0.1),

                        borderRadius: BorderRadius.circular(8),

                      ),

                      child: Column(

                        crossAxisAlignment: CrossAxisAlignment.start,

                        children: [

                          Text(

                            'Producto Seleccionado:',

                            style: TextStyle(

                              fontWeight: FontWeight.bold,

                              color: AppColors.primary,

                            ),

                          ),

                          Text(

                            _productoSeleccionado!['denominacion'] ??

                                'Sin nombre',

                          ),

                          Text(

                            'ID: ${_productoSeleccionado!['id']} | SKU: ${_productoSeleccionado!['sku'] ?? 'N/A'}',

                            style: TextStyle(

                              fontSize: 12,

                              color: Colors.grey[600],

                            ),

                          ),

                        ],

                      ),

                    ),

                    const SizedBox(height: 16),

                  ],

                  // Campos de cantidad y unidad

                  const SizedBox(height: 12),



                  // Campo de cantidad (fila separada)

                  TextFormField(

                    controller: _cantidadController,

                    decoration: const InputDecoration(

                      labelText: 'Cantidad *',

                      border: OutlineInputBorder(),

                      hintText: 'Ej: 2.5',

                      isDense: true,

                    ),

                    keyboardType: const TextInputType.numberWithOptions(

                      decimal: true,

                    ),

                    // Para que la equivalencia en unidades base se recalcule al
                    // teclear (el helperText depende de la cantidad).
                    onChanged: (_) => setState(() {}),

                    validator: (value) {

                      if (value == null || value.isEmpty) {

                        return 'Requerido';

                      }

                      final cantidad = double.tryParse(value);

                      if (cantidad == null || cantidad <= 0) {

                        return 'Cantidad inválida';

                      }

                      return null;

                    },

                  ),



                  const SizedBox(height: 12),



                  // Campo de unidad de medida / presentación del producto seleccionado

                  if (_productoSeleccionado == null)

                    const Center(

                      child: Text(

                        'Seleccione un producto para ver sus presentaciones',

                        style: TextStyle(color: Colors.grey),

                      ),

                    )

                  else if (_isLoadingPresentaciones)

                    const Center(child: CircularProgressIndicator())

                  else if (_presentacionesProducto.isNotEmpty)

                    DropdownButtonFormField<Map<String, dynamic>>(

                      value: _presentacionSeleccionada,

                      decoration: InputDecoration(

                        labelText: 'Presentación *',

                        border: const OutlineInputBorder(),

                        isDense: true,

                        // Equivalencia a unidades base: es lo que se guarda y lo
                        // que compara el motor de inventario.
                        helperText: _equivalenciaPresentacion,

                        helperMaxLines: 3,

                      ),

                      items:

                          _presentacionesProducto.map((presentacion) {

                            return DropdownMenuItem<Map<String, dynamic>>(

                              value: presentacion,

                              child: Text(

                                '${presentacion['denominacion']} (${presentacion['cantidad']} base)',

                                style: const TextStyle(fontSize: 12),

                              ),

                            );

                          }).toList(),

                      onChanged: (value) {

                        setState(() => _presentacionSeleccionada = value);

                      },

                      validator:

                          (value) =>

                              value == null

                                  ? 'Seleccione una presentación'

                                  : null,

                    )

                  else if (_isLoadingUnidades)

                    const Center(child: CircularProgressIndicator())

                  else

                    DropdownButtonFormField<Map<String, dynamic>>(

                      value: _unidadSeleccionada,

                      decoration: const InputDecoration(

                        labelText: 'Unidad de Medida *',

                        border: OutlineInputBorder(),

                        isDense: true,

                      ),

                      items:
                          _unidadesMedida.map((unidad) {

                            return DropdownMenuItem<Map<String, dynamic>>(

                              value: unidad,

                              child: Text(

                                '${unidad['abreviatura']} - ${unidad['denominacion']}',

                                style: const TextStyle(fontSize: 12),

                              ),

                            );

                          }).toList(),

                      onChanged: (value) {

                        setState(() => _unidadSeleccionada = value);

                      },

                      validator:

                          (value) =>

                              value == null ? 'Seleccione una unidad' : null,

                    ),

                ],

              ),

            ),

          ),

        ),

      ),

      actions: [

        TextButton(

          onPressed: () => Navigator.of(context).pop(),

          child: const Text('Cancelar'),

        ),

        ElevatedButton(

          onPressed:

              (_productoSeleccionado == null ||

                      (_presentacionSeleccionada == null &&

                          _unidadSeleccionada == null))

                  ? null

                  : () {

                    if (_formKey.currentState!.validate()) {

                      // Verificar si el producto ya está agregado (solo para nuevos ingredientes)

                      if (widget.ingrediente == null) {

                        final productosExistentes =

                            widget.ingredientesExistentes ?? [];

                        final productoYaExiste = productosExistentes.any(

                          (ing) =>

                              ing['id_producto']?.toString() ==

                              _productoSeleccionado!['id']?.toString(),

                        );



                        if (productoYaExiste) {

                          ScaffoldMessenger.of(context).showSnackBar(

                            SnackBar(

                              content: Text(

                                'Este producto ya está agregado como ingrediente',

                              ),

                              backgroundColor: Colors.red,

                            ),

                          );

                          return;

                        }

                      }



                      // Usar presentación seleccionada como unidad, o unidad de medida como fallback

                      final unidadMedida =

                          _presentacionSeleccionada != null

                              ? _presentacionSeleccionada!['denominacion']

                                  ?.toString()

                              : _unidadSeleccionada?['abreviatura']?.toString();



                      final ingrediente = {

                        'id_producto': _productoSeleccionado!['id'],

                        'nombre': _productoSeleccionado!['denominacion'],

                        'cantidad': double.parse(_cantidadController.text),

                        'unidad_medida': unidadMedida,

                        // Fila de app_dat_producto_presentacion. Sin esto la
                        // receta se mide en la presentación base y «30 g de
                        // jamón» se lee como 30 unidades (≈12 kg).
                        'id_presentacion':
                            _presentacionSeleccionada?['id'] as int?,

                      };



                      print('💾 ===== GUARDANDO INGREDIENTE =====');

                      print('💾 Datos del ingrediente: $ingrediente');

                      print('💾 ================================');



                      widget.onSave(ingrediente);

                      Navigator.of(context).pop();

                    }

                  },

          // ... resto del botón

          //),

          style: ElevatedButton.styleFrom(

            backgroundColor: AppColors.primary,

            foregroundColor: Colors.white,

          ),

          child: const Text('Guardar'),

        ),

      ],

    );

  }



  double _calcularCostoTotal() {

    return 0.0;

  }



  @override

  void dispose() {

    _cantidadController.dispose();

    super.dispose();

  }

}



class _PresentacionDialogState extends State<_PresentacionDialog> {

  int? _selectedPresentacionId;

  final _cantidadController = TextEditingController(text: '1');

  final _precioController = TextEditingController();



  @override

  void initState() {

    super.initState();

    if (widget.initialPresentacion != null) {

      _selectedPresentacionId = widget.initialPresentacion!['id_presentacion'];

      _cantidadController.text =

          widget.initialPresentacion!['cantidad'].toString();

      _precioController.text =

          widget.initialPresentacion!['precio']?.toString() ?? '0.0';

    }



    _cantidadController.addListener(_calculatePrice);



    if (widget.basePrice != null) {

      _calculatePrice();

    }

  }



  @override

  void dispose() {

    _cantidadController.removeListener(_calculatePrice);

    _cantidadController.dispose();

    _precioController.dispose();

    super.dispose();

  }



  void _calculatePrice() {

    if (widget.basePrice != null) {

      final cantidad = double.tryParse(_cantidadController.text) ?? 1;

      final calculatedPrice = widget.basePrice! * cantidad;

      _precioController.text = calculatedPrice.toStringAsFixed(2);

    }

  }



  void _savePresentacion() {

    if (_selectedPresentacionId == null) {

      ScaffoldMessenger.of(context).showSnackBar(

        const SnackBar(content: Text('Por favor selecciona una presentación')),

      );

      return;

    }



    final cantidad = double.tryParse(_cantidadController.text);

    if (cantidad == null || cantidad <= 0) {

      ScaffoldMessenger.of(context).showSnackBar(

        const SnackBar(

          content: Text('Por favor ingresa una cantidad válida mayor a 0'),

        ),

      );

      return;

    }



    final selectedPresentacion = widget.presentaciones.firstWhere(

      (p) => p['id'] == _selectedPresentacionId,

      orElse: () => {'denominacion': 'Presentación'},

    );



    final presentacion = {

      'id_presentacion': _selectedPresentacionId,

      'denominacion': selectedPresentacion['denominacion'] ?? 'Presentación',

      'cantidad': cantidad,

    };



    if (widget.presentacionesExistentes != null &&

        widget.presentacionesExistentes!.any(

          (p) => p['id_presentacion'] == presentacion['id_presentacion'],

        )) {

      ScaffoldMessenger.of(context).showSnackBar(

        const SnackBar(

          content: Text('Ya existe una presentación con el mismo ID'),

        ),

      );

      return;

    }



    widget.onSave(presentacion);

  }



  @override

  Widget build(BuildContext context) {

    final basePresentacion = widget.presentaciones.firstWhere(

      (p) => p['id'] == widget.basePresentacionId,

      orElse: () => {'denominacion': 'unidad'},

    );



    final selectedPresentacion =

        _selectedPresentacionId != null

            ? widget.presentaciones.firstWhere(

              (p) => p['id'] == _selectedPresentacionId,

              orElse: () => {},

            )

            : null;



    final cantidad = double.tryParse(_cantidadController.text) ?? 1;



    return ConstrainedBox(

      constraints: const BoxConstraints(maxHeight: 400),

      child: SingleChildScrollView(

        child: Column(

          mainAxisSize: MainAxisSize.min,

          crossAxisAlignment: CrossAxisAlignment.start,

          children: [

            const Text(

              'Seleccionar Presentación:',

              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),

            ),

            const SizedBox(height: 8),

            DropdownButtonFormField<int>(

              value: _selectedPresentacionId,

              decoration: const InputDecoration(

                border: OutlineInputBorder(),

                hintText: 'Selecciona una presentación',

              ),

              items:

                  widget.presentaciones

                      .where((p) => p['id'] != widget.basePresentacionId)

                      .map((presentacion) {

                        return DropdownMenuItem<int>(

                          value: presentacion['id'],

                          child: Text(

                            presentacion['denominacion'] ?? 'Sin nombre',

                          ),

                        );

                      })

                      .toList(),

              onChanged: (value) {

                setState(() {

                  _selectedPresentacionId = value;

                });

              },

              validator:

                  (value) =>

                      value == null ? 'Seleccione una presentación' : null,

            ),

            const SizedBox(height: 16),



            const Text(

              'Cantidad de unidades base por presentación:',

              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),

            ),

            const SizedBox(height: 8),

            TextFormField(

              controller: _cantidadController,

              decoration: InputDecoration(

                border: const OutlineInputBorder(),

                hintText: 'Ej: 24',

                suffixText: basePresentacion['denominacion'],

              ),

              keyboardType: TextInputType.number,

              onChanged: (value) {

                setState(() {});

              },

            ),

            const SizedBox(height: 16),

            const Text(

              'Precio por presentación:',

              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),

            ),

            const SizedBox(height: 8),

            TextFormField(

              controller: _precioController,

              decoration: const InputDecoration(

                border: OutlineInputBorder(),

                prefixText: '\$ ',

              ),

              keyboardType: const TextInputType.numberWithOptions(

                decimal: true,

              ),

            ),

            const SizedBox(height: 16),



            if (selectedPresentacion != null && selectedPresentacion.isNotEmpty)

              Container(

                padding: const EdgeInsets.all(12),

                decoration: BoxDecoration(

                  color: AppColors.primary.withOpacity(0.1),

                  borderRadius: BorderRadius.circular(8),

                  border: Border.all(color: AppColors.primary.withOpacity(0.3)),

                ),

                child: Row(

                  children: [

                    Icon(

                      Icons.info_outline,

                      color: AppColors.primary,

                      size: 16,

                    ),

                    const SizedBox(width: 8),

                    Expanded(

                      child: Text(

                        '1 ${selectedPresentacion['denominacion']} = ${cantidad.toStringAsFixed(cantidad.truncateToDouble() == cantidad ? 0 : 1)} ${basePresentacion['denominacion']}',

                        style: const TextStyle(

                          fontWeight: FontWeight.w600,

                          color: AppColors.primary,

                        ),

                      ),

                    ),

                  ],

                ),

              ),



            const SizedBox(height: 20),

            Row(

              mainAxisAlignment: MainAxisAlignment.end,

              children: [

                TextButton(

                  onPressed: () => Navigator.of(context).pop(),

                  child: const Text('Cancelar'),

                ),

                const SizedBox(width: 8),

                ElevatedButton(

                  onPressed: _savePresentacion,

                  style: ElevatedButton.styleFrom(

                    backgroundColor: AppColors.primary,

                    foregroundColor: Colors.white,

                  ),

                  child: const Text('Guardar'),

                ),

              ],

            ),

          ],

        ),

      ),

    );

  }

}

