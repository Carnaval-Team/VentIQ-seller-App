import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:ventiq_admin_app/screens/excel_import_screen.dart';
import 'package:ventiq_admin_app/screens/suppliers/supplier_reports_screen.dart';
import 'package:ventiq_admin_app/widgets/supplier/supplier_alerts_widget.dart';
import 'config/app_colors.dart';
import 'models/product.dart';
import 'models/supplier.dart';
import 'screens/splash_screen.dart';
import 'screens/dashboard_screen.dart';
import 'screens/dashboard_web_screen.dart';
import 'screens/login_screen.dart';
import 'utils/platform_utils.dart';
import 'screens/store_registration_screen.dart';
import 'screens/activacion_tienda_screen.dart';
import 'screens/products_screen.dart';
import 'screens/products_dashboard_screen.dart';
import 'screens/product_detail_screen.dart';
import 'screens/add_product_screen.dart';
import 'screens/add_product_web_screen.dart';
import 'screens/inventory_screen.dart';
import 'screens/inventory_web_screen.dart';
import 'screens/sales_screen.dart';
import 'screens/price_lists/price_lists_screen.dart';
import 'screens/tpv_management_screen.dart';
import 'screens/cocinas_management_screen.dart';
import 'screens/servicentro_management_screen.dart';
import 'screens/promotions_screen.dart';
import 'screens/marketing_dashboard_screen.dart';
import 'screens/analytics_screen.dart';
import 'screens/campaigns_screen.dart';
import 'screens/communications_screen.dart';
import 'screens/segments_screen.dart';
import 'screens/loyalty_screen.dart';
import 'screens/financial_screen.dart';
import 'screens/financial_setup_screen.dart';
import 'screens/financial_dashboard_screen.dart';
import 'screens/financial_reports_screen.dart';
import 'screens/financial_expenses_screen.dart';
import 'screens/production_costs_screen.dart';
import 'screens/customers_screen.dart';
import 'screens/workers_screen.dart';
import 'screens/settings_screen.dart';
import 'screens/warehouse_screen.dart';
import 'screens/add_warehouse_screen.dart';
import 'services/auth_service.dart';
import 'screens/crm_dashboard_screen.dart';
import 'screens/crm_analytics_screen.dart';
import 'screens/crm_relationships_screen.dart';
import 'screens/suppliers/suppliers_list_screen.dart';
import 'screens/suppliers/supplier_detail_screen.dart';
import 'screens/suppliers/add_edit_supplier_screen.dart';
import 'screens/inventory_extractionbysale_screen.dart';
import 'screens/subscription_detail_screen.dart';
import 'screens/store_selection_screen.dart';
import 'screens/wifi_printers_screen.dart';
import 'screens/consignacion_screen.dart';
import 'screens/cuentas_por_cobrar_screen.dart';
import 'screens/fondo_inversion_screen.dart';
import 'screens/fondo_inversion/fdi_liquidacion_screen.dart';
import 'services/sales_service.dart';
import 'screens/compras/compras_list_screen.dart';
import 'screens/compras/pendientes_screen.dart';
import 'screens/compras/pendiente_detalle_screen.dart';
import 'screens/compras/facturas_screen.dart';
import 'screens/reportes/reportes_screen.dart';
import 'screens/wapi_notifications_screen.dart';
import 'screens/interacciones_clientes_screen.dart';
import 'screens/precios_productos_screen.dart';
import 'screens/carnaval_orders_screen.dart';
import 'screens/carnaval_provider_dashboard_screen.dart';
import 'screens/hr/hr_dashboard_screen.dart';
import 'screens/hr/hr_checkin_screen.dart';
import 'screens/hr/hr_checkout_screen.dart';
import 'screens/hr/hr_salary_report_screen.dart';
import 'screens/hr/hr_worker_config_screen.dart';
import 'screens/hr/hr_attendance_history_screen.dart';
import 'screens/importadora/importadora_facturas_screen.dart';
import 'screens/importadora/estados_factura_screen.dart';
import 'screens/pago_proveedores/pago_proveedores_screen.dart';
import 'screens/pago_proveedores/estados_factura_proveedores_screen.dart';
import 'screens/pago_proveedores/monedas_proveedores_screen.dart';
import 'screens/depositos_bancarios/depositos_bancarios_screen.dart';
import 'screens/depositos_bancarios/estados_deposito_screen.dart';
import 'screens/depositos_bancarios/monedas_depositos_screen.dart';
import 'screens/depositos_bancarios/bancos_screen.dart';
import 'screens/depositos_bancarios/tipos_extraccion_screen.dart';
import 'utils/app_route_observer.dart';
import 'widgets/motion/motion.dart';
import 'widgets_home/widget_background_scheduler.dart';
import 'widgets/ai_assistant_overlay.dart';

/// Navigator global: lo necesita HomeWidgetLauncher para navegar cuando la app
/// se abre desde un widget de la pantalla de inicio.
final GlobalKey<NavigatorState> appNavigatorKey = GlobalKey<NavigatorState>();

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Initialize Supabase
  await AuthService.initialize();

  // Home Screen Widgets (solo Android): interactividad + refresco periódico.
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
    await WidgetBackgroundScheduler.initialize();
  }

  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Inventtia Gestión',
      debugShowCheckedModeBanner: false,
      // Navigator global para las aperturas desde Home Screen Widgets.
      navigatorKey: appNavigatorKey,
      // Recuerda la ruta visible: evita que un widget re-navegue a la pantalla
      // en la que ya estamos.
      navigatorObservers: [AppRouteObserver.instance],
      // Botón flotante de ayuda (asistente IA) visible en toda la app.
      builder: (context, child) {
        return AiAssistantOverlay(
          navigatorKey: appNavigatorKey,
          child: child ?? const SizedBox.shrink(),
        );
      },
      // Configuración específica para web deployment
      // useInheritedMediaQuery: true,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: AppColors.primary),
        useMaterial3: true,
        // Una sola transición de ruta para toda la app. Android e iOS conservan
        // las suyas (predictive back / Cupertino); escritorio era donde no había
        // ninguna y cada plataforma se sentía como un producto distinto.
        pageTransitionsTheme: const PageTransitionsTheme(
          builders: <TargetPlatform, PageTransitionsBuilder>{
            TargetPlatform.windows: _RutaCortaPageTransitionsBuilder(),
            TargetPlatform.macOS: _RutaCortaPageTransitionsBuilder(),
            TargetPlatform.linux: _RutaCortaPageTransitionsBuilder(),
          },
        ),
        appBarTheme: const AppBarTheme(
          backgroundColor: AppColors.primary,
          foregroundColor: Colors.white,
          elevation: 0,
          scrolledUnderElevation: 0,
          surfaceTintColor: Colors.transparent,
          centerTitle: true,
          iconTheme: IconThemeData(color: Colors.white),
          actionsIconTheme: IconThemeData(color: Colors.white),
          titleTextStyle: TextStyle(
            color: Colors.white,
            fontSize: 20,
            fontWeight: FontWeight.w600,
          ),
        ),
        elevatedButtonTheme: ElevatedButtonThemeData(
          style: ElevatedButton.styleFrom(
            backgroundColor: AppColors.primary,
            foregroundColor: Colors.white,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(8),
            ),
          ),
        ),
        cardTheme: const CardThemeData(
          elevation: 2,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.all(Radius.circular(12)),
          ),
          color: Colors.white,
        ),
      ),
      initialRoute: '/', // Inicia con splash screen
      onGenerateRoute: (settings) {
        switch (settings.name) {
          case '/product-detail':
            final product = settings.arguments as Product?;
            if (product != null) {
              return MaterialPageRoute(
                builder: (context) => ProductDetailScreen(product: product),
              );
            }
            return MaterialPageRoute(
              builder: (context) => const ProductsScreen(),
            );
          case '/supplier-detail':
            final supplier = settings.arguments as Supplier?;
            if (supplier != null) {
              return MaterialPageRoute(
                builder: (context) => SupplierDetailScreen(supplier: supplier),
              );
            }
            return MaterialPageRoute(
              builder: (context) => const SuppliersListScreen(),
            );
          case '/edit-supplier':
            final supplier = settings.arguments as Supplier?;
            if (supplier != null) {
              return MaterialPageRoute(
                builder: (context) => AddEditSupplierScreen(supplier: supplier),
              );
            }
            return MaterialPageRoute(
              builder: (context) => const AddEditSupplierScreen(),
            );
          case '/store-selection':
            final args = settings.arguments as Map<String, dynamic>?;
            if (args != null) {
              return MaterialPageRoute(
                builder:
                    (context) => StoreSelectionScreen(
                      stores: args['stores'] as List<Map<String, dynamic>>,
                      defaultStoreId: args['defaultStoreId'] as int,
                    ),
              );
            }
            return MaterialPageRoute(
              builder: (context) => const SplashScreen(),
            );
          default:
            // Manejo de rutas no encontradas - redirigir al splash
            print('⚠️ Ruta no encontrada: ${settings.name}');
            return MaterialPageRoute(
              builder: (context) => const SplashScreen(),
            );
        }
      },
      routes: {
        '/': (context) => const SplashScreen(),
        '/login': (context) => const LoginScreen(),
        '/dashboard': (context) => const PlatformAwareDashboardScreen(),
        '/dashboard-mobile': (context) => const DashboardScreen(),
        '/dashboard-web': (context) => const DashboardWebScreen(),
        '/products': (context) => const ProductsScreen(),
        '/precios-productos': (context) => const PreciosProductosScreen(),
        '/products-dashboard': (context) => const ProductsDashboardScreen(),
        // La ruta vieja apuntaba a una pantalla mock. La gestión real de
        // categorías (especial/orden_home/contador) vive en Ajustes →
        // Categorías, así que /categories la abre directamente.
        '/categories': (context) => const SettingsScreen(),
        '/inventory': (context) {
          final args = ModalRoute.of(context)?.settings.arguments;
          int? tab;
          if (args is Map) {
            final raw = args['tab'] ?? args['initialTabIndex'];
            tab = raw is int ? raw : int.tryParse('$raw');
          } else if (args is int) {
            tab = args;
          }
          return PlatformUtils.isWeb
              ? InventoryWebScreen(initialTabIndex: tab)
              : InventoryScreen(initialTabIndex: tab);
        },
        '/sales': (context) => const SalesScreen(),
        '/price-lists': (context) => const PriceListsScreen(),
        '/tpv-management': (context) => const TpvManagementScreen(),
        '/cocinas-management': (context) => const CocinasManagementScreen(),
        '/servicentro-management': (context) {
          final args = ModalRoute.of(context)?.settings.arguments;
          if (args is Map) {
            final id = args['idTpv'];
            final idTpv = id is int ? id : int.tryParse('$id');
            if (idTpv != null) {
              return ServicentroManagementScreen(
                idTpv: idTpv,
                tpvNombre: args['tpvNombre']?.toString(),
              );
            }
          }
          // Sin TPV: volver a gestión de TPVs
          return const TpvManagementScreen();
        },
        '/financial': (context) => const FinancialScreen(),
        '/financial-setup': (context) => const FinancialSetupScreen(),
        '/financial-dashboard': (context) => const FinancialDashboardScreen(),
        '/financial-reports': (context) => const FinancialReportsScreen(),
        '/financial-expenses': (context) => const FinancialExpensesScreen(),
        '/restaurant-costs': (context) => const ProductionCostsScreen(),
        '/customers': (context) => const CustomersScreen(),
        '/crm-dashboard': (context) => const CRMDashboardScreen(),
        '/crm-analytics': (context) => const CRMAnalyticsScreen(),
        '/relationships': (context) => const CRMRelationshipsScreen(),
        '/suppliers': (context) => const SuppliersListScreen(),
        '/supplier-alerts':
            (context) =>
                const SupplierAlertsWidget(alerts: [], isLoading: false),
        '/supplier-reports': (context) => const SupplierReportsScreen(),
        '/excel-import': (context) => const ExcelImportScreen(),
        '/add-supplier': (context) => const AddEditSupplierScreen(),
        '/edit-supplier': (context) => const AddEditSupplierScreen(),
        '/workers': (context) => const WorkersScreen(),
        '/settings': (context) => const SettingsScreen(),
        '/warehouse': (context) => const WarehouseScreen(),
        '/add-warehouse': (context) => const AddWarehouseScreen(),
        '/promotions': (context) => const PromotionsScreen(),
        '/marketing-dashboard': (context) => const MarketingDashboardScreen(),
        '/analytics': (context) => const AnalyticsScreen(),
        '/campaigns': (context) => const CampaignsScreen(),
        '/communications': (context) => const CommunicationsScreen(),
        '/segments': (context) => const SegmentsScreen(),
        '/loyalty': (context) => const LoyaltyScreen(),
        '/add-product': (context) => PlatformUtils.isWeb
            ? const AddProductWebScreen()
            : const AddProductScreen(),
        '/store-registration': (context) => const StoreRegistrationScreen(),
        // Alta progresiva (fase 2 del plan alta-tienda-progresiva-go-live.md):
        // una tienda en `borrador` aterriza aquí en vez de en el dashboard, que
        // le mostraría ceros como si ya vendiera.
        '/activacion': (context) => const ActivacionTiendaScreen(),
        // El Go Live no es una ruta propia: se abre como diálogo desde el
        // checklist (`mostrarGoLive` en `screens/go_live_sheet.dart`), porque
        // necesita las tareas ya cargadas para explicar qué falta.
        // `lib/screens/go_live_sheet.dart`. Se deja fuera a propósito: apuntar a
        // un archivo que aún no existe rompe la compilación de toda la app y
        // `test/app_compile_test.dart` importa este archivo.
        // '/go-live': (context) => const GoLiveSheet(),
        '/sale-by-agreement':
            (context) => const InventoryExtractionBySaleScreen(),
        '/subscription-detail': (context) => const SubscriptionDetailScreen(),
        '/consignacion': (context) => const ConsignacionScreen(),
        '/cuentas-por-cobrar': (context) => const CuentasPorCobrarScreen(),
        '/fondo-inversion': (context) => const FondoInversionScreen(),
        '/fondo-inversion/liquidacion': (context) {
          final args = ModalRoute.of(context)?.settings.arguments;
          DateTime? desde;
          DateTime? hasta;
          var totales = const <TotalesPorMonedaProducto>[];
          // Sin argumentos (card del resumen): selector de fechas arriba.
          var mostrarSelector = true;
          if (args is Map) {
            final rawDesde = args['desde'];
            final rawHasta = args['hasta'];
            if (rawDesde is DateTime) desde = rawDesde;
            if (rawHasta is DateTime) hasta = rawHasta;
            final rawTotales = args['totalesPorMoneda'];
            if (rawTotales is List<TotalesPorMonedaProducto>) {
              totales = rawTotales;
            }
            final rawSel = args['mostrarSelectorFechas'];
            if (rawSel is bool) {
              mostrarSelector = rawSel;
            } else if (desde != null && hasta != null) {
              // Proveedores ya manda el rango: no re-pedir fechas.
              mostrarSelector = false;
            }
          }
          return FdiLiquidacionScreen(
            desde: desde,
            hasta: hasta,
            totalesPorMoneda: totales,
            mostrarSelectorFechas: mostrarSelector,
          );
        },
        '/compras': (context) => const ComprasListScreen(),
        // Fase 9 de Compras: panel de pendientes de recepción, detalle de
        // faltantes por línea y vista documental de facturas. El detalle
        // también se abre por `MaterialPageRoute` desde el panel; la ruta
        // nombrada acepta un `int` (id de compra) o un `Map` con `id_compra`.
        '/compras/pendientes': (context) => const PendientesScreen(),
        '/compras/pendientes/detalle': (context) {
          final argumentos = ModalRoute.of(context)?.settings.arguments;
          final detalle = PendienteDetalleScreen.desdeArgumentos(argumentos);
          if (detalle != null) return detalle;
          // Sin id de compra no hay detalle: se cae al panel.
          return const PendientesScreen();
        },
        '/compras/facturas': (context) => const FacturasScreen(),
        '/reportes': (context) => const ReportesScreen(),
        '/wapi-notifications': (context) => const WapiNotificationsScreen(),
        '/wifi-printers': (context) => const WiFiPrintersScreen(),
        '/interacciones-clientes': (context) => const InteraccionesClientesScreen(),
        '/carnaval-orders': (context) => const CarnavalOrdersScreen(),
        '/carnaval-provider-dashboard': (context) =>
            const CarnavalProviderDashboardScreen(),
        '/hr-dashboard': (context) => const HRDashboardScreen(),
        '/hr-checkin': (context) => const HRCheckinScreen(),
        '/hr-checkout': (context) => const HRCheckoutScreen(),
        '/hr-salary-report': (context) => const HRSalaryReportScreen(),
        '/hr-worker-config': (context) => const HRWorkerConfigScreen(),
        '/hr-attendance-history': (context) => const HRAttendanceHistoryScreen(),
        '/importadora-facturas': (context) => const ImportadoraFacturasScreen(),
        '/importadora-estados': (context) => const EstadosFacturaScreen(),
        '/pago-proveedores': (context) => const PagoProveedoresScreen(),
        '/pago-proveedores-estados': (context) =>
            const EstadosFacturaProveedoresScreen(),
        '/pago-proveedores-monedas': (context) =>
            const MonedasProveedoresScreen(),
        '/depositos-bancarios': (context) => const DepositosBancariosScreen(),
        '/depositos-estados': (context) => const EstadosDepositoScreen(),
        '/depositos-monedas': (context) => const MonedasDepositosScreen(),
        '/depositos-bancos': (context) => const BancosScreen(),
        '/depositos-tipos-extraccion': (context) => const TiposExtraccionScreen(),
      },
    );
  }
}

/// Widget que detecta la plataforma y redirige al dashboard apropiado
class PlatformAwareDashboardScreen extends StatelessWidget {
  const PlatformAwareDashboardScreen({super.key});

  @override
  Widget build(BuildContext context) {
    // Detectar si estamos en web y redirigir al dashboard apropiado
    if (PlatformUtils.isWeb) {
      return const DashboardWebScreen();
    } else {
      return const DashboardScreen();
    }
  }
}

/// Transición de ruta del admin: la de Android U que ya trae el SDK
/// (`FadeForwardsPageTransitionsBuilder`) con la duración corta del kit.
///
/// Se hereda en vez de escribirse a mano porque el SDK ya resuelve el cruce de
/// opacidad y el desplazamiento de la página saliente; lo único que sobra es su
/// `transitionDuration`, fijo en 450 ms, que aquí baja a [MotionTokens.page].
/// `reverseTransitionDuration` la hereda, así que entrar y salir duran lo mismo.
class _RutaCortaPageTransitionsBuilder
    extends FadeForwardsPageTransitionsBuilder {
  const _RutaCortaPageTransitionsBuilder();

  @override
  Duration get transitionDuration => MotionTokens.page;
}
