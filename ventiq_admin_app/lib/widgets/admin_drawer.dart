import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'dart:convert';
import '../config/app_colors.dart';
import '../widgets_home/screens/widget_tutorial_sheet.dart';
import '../services/user_preferences_service.dart';
import '../services/permissions_service.dart';
import '../services/auth_service.dart';
import '../services/subscription_service.dart';
import '../utils/navigation_guard.dart';
import '../utils/platform_utils.dart';
import '../utils/web_reload.dart' as web_reload;
import '../services/changelog_service.dart';
import '../services/update_service.dart';
import '../widgets/changelog_dialog.dart';
import '../widgets/update_dialog.dart';
import '../services/drawer_menu_service.dart';

/// Rutas que el resumen de Fondo de Inversión ya ofrece como acción rápida.
///
/// Se **ocultan, no se eliminan**: las rutas siguen en `main.dart`, en la matriz
/// de permisos y en `DrawerMenuService.routes`, así que el deep link y
/// `NavigationGuard` funcionan igual. La caché de visibilidad no se toca.
const Set<String> rutasEnResumenFondo = {
  '/compras',
  '/compras/pendientes',
  '/compras/facturas',
  '/reportes',
};

/// ¿Esta entrada del menú se oculta porque el resumen de Fondo de Inversión ya
/// la ofrece?
///
/// Solo para quien puede ver el fondo (dueño/gerente). El almacenero entra a
/// «Pendientes de recepción» y «Facturas» por permiso propio y no ve el fondo:
/// ocultárselas lo dejaría sin puerta. Si la visibilidad aún no cargó,
/// `fondoVisible` es false y las entradas se muestran (falla abierta).
bool ocultaEnDrawer(String ruta, {required bool fondoVisible}) =>
    fondoVisible && rutasEnResumenFondo.contains(ruta);

class AdminDrawer extends StatefulWidget {
  const AdminDrawer({Key? key}) : super(key: key);

  @override
  State<AdminDrawer> createState() => _AdminDrawerState();
}

class _AdminDrawerState extends State<AdminDrawer> {
  String _userName = '';
  String _userEmail = '';
  bool _isLoading = true;
  String _appVersion = 'v1.0.0';
  final ChangelogService _changelogService = ChangelogService();

  @override
  void initState() {
    super.initState();
    _loadUserData();
    _loadAppVersion();
    DrawerMenuService.changes.addListener(_menuChanged);
    DrawerMenuService.prepare();
  }

  void _menuChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    DrawerMenuService.changes.removeListener(_menuChanged);
    super.dispose();
  }

  Future<bool> _cachedCanNavigate(
    String route,
    BuildContext context, {
    bool showDialog = false,
  }) => SynchronousFuture(DrawerMenuService.visible(route));

  /// El resumen de Fondo de Inversión sustituye estas entradas del menú.
  bool _oculta(String ruta) => ocultaEnDrawer(
    ruta,
    fondoVisible: DrawerMenuService.visible('/fondo-inversion'),
  );

  Future<void> _loadUserData() async {
    try {
      final userPrefs = UserPreferencesService();

      print('=== DEBUG ADMIN DRAWER USER DATA ===');

      // Obtener perfil del administrador
      final adminProfile = await userPrefs.getAdminProfile();
      print('Admin Profile: $adminProfile');

      final name = adminProfile['name'] as String?;
      final role = adminProfile['role'] as String?;
      final email = adminProfile['email'] as String?;

      print('Name: $name');
      print('Role: $role');
      print('Email: $email');

      String displayName = name ?? 'Administrador';
      String displayEmail = email ?? 'admin@inventtia.com';

      print('Display Name: $displayName');
      print('Display Email: $displayEmail');
      print('===================================');

      if (!mounted) return;
      setState(() {
        _userName = displayName;
        _userEmail = displayEmail;
        _isLoading = false;
      });
    } catch (e) {
      print('Error loading admin user data: $e');
      if (!mounted) return;
      setState(() {
        _userName = 'Administrador';
        _userEmail = 'admin@inventtia.com';
        _isLoading = false;
      });
    }
  }

  /// Cargar versión de la app desde changelog.json
  Future<void> _loadAppVersion() async {
    try {
      final String changelogString = await rootBundle.loadString(
        'assets/changelog.json',
      );
      final Map<String, dynamic> changelog = json.decode(changelogString);
      final String version = changelog['current_version'] ?? '1.0.0';
      final int build = changelog['build'] ?? 100;

      if (mounted) {
        setState(() {
          _appVersion = 'v$version';
        });
      }

      print('✅ Versión de la app cargada: $_appVersion');
    } catch (e) {
      print('❌ Error cargando versión desde changelog.json: $e');
      if (mounted) {
        setState(() {
          _appVersion = 'v1.0.0 (100)'; // Fallback
        });
      }
    }
  }

  /// Verificar si la tienda tiene admin_carnaval habilitado
  Future<bool> _isCarnavalStore() =>
      SynchronousFuture(DrawerMenuService.visible('carnaval'));

  /// Verificar si la tienda puede acceder a consignaciones
  /// Todas las tiendas pueden ver consignaciones (para confirmar contratos)
  /// Pero solo con plan Avanzado pueden crear contratos
  Future<bool> _hasConsignacionFeature() async {
    try {
      final storeId = await UserPreferencesService().getIdTienda();
      if (storeId == null) return false;
      return await SubscriptionService().hasProPlan(storeId);
    } catch (e) {
      print('❌ Error verificando función de consignación: $e');
      return false;
    }
  }

  /// Verificar si la tienda opera en modo restaurante.
  ///
  /// El modulo de cocinas solo aparece si hay mesas: las comandas salen de las
  /// cuentas de mesa. Se lee la configuracion de la tienda en lugar de suponer.
  Future<bool> _tiendaEnModoRestaurante() {
    // Si falla la consulta se oculta la entrada: es preferible no mostrarla
    // que enviar al usuario a una pantalla que no puede usar.
    return SynchronousFuture(DrawerMenuService.visible('restaurante'));
  }

  /// Verificar si la tienda sigue en borrador (no ha hecho Go Live).
  ///
  /// Manda solo `estado_onboarding`, no `onboarding_descartado_en`: la entrada
  /// del menú es **la vía de recuperación** del checklist, así que tiene que
  /// seguir visible después de descartarlo. Ojo con el nombre de la columna:
  /// `app_dat_tienda.estado` es el código de provincia geográfico y no tiene
  /// nada que ver (desviación registrada en el plan).
  ///
  /// Ante error se oculta la entrada: en una tienda activa este acceso sobra, y
  /// es preferible no mostrarlo a mandar al usuario a una pantalla que no aplica.
  Future<bool> _tiendaEnBorrador() =>
      SynchronousFuture(DrawerMenuService.visible('borrador'));

  /// Verificar si el usuario puede acceder al módulo de Recursos Humanos
  Future<bool> _canAccessHR(BuildContext context) => SynchronousFuture(
    DrawerMenuService.visible('/hr-dashboard') && DrawerMenuService.visible('hrPro'),
  );

  @override
  Widget build(BuildContext context) {
    return Drawer(
      child: SafeArea(
        top: false,
        child: Column(
          children: [
            // Header
            Container(
              decoration: const BoxDecoration(
                gradient: AppColors.primaryGradient,
              ),
              child: SafeArea(
                bottom: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16.0, 16.0, 16.0, 12.0),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      const CircleAvatar(
                        radius: 26,
                        backgroundColor: Colors.white24,
                        child: Icon(
                          Icons.admin_panel_settings,
                          size: 30,
                          color: Colors.white,
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              _isLoading ? 'Cargando...' : _userName,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 16,
                                fontWeight: FontWeight.w600,
                              ),
                              overflow: TextOverflow.ellipsis,
                              maxLines: 1,
                            ),
                            const SizedBox(height: 2),
                            Text(
                              _isLoading ? 'Cargando...' : _userEmail,
                              style: const TextStyle(
                                color: Colors.white70,
                                fontSize: 12,
                              ),
                              overflow: TextOverflow.ellipsis,
                              maxLines: 1,
                            ),
                            const SizedBox(height: 4),
                            const Text(
                              'Panel de Administración',
                              style: TextStyle(
                                color: Colors.white60,
                                fontSize: 10,
                                fontStyle: FontStyle.italic,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            // Opciones del menú
            Expanded(
              child: ListView(
                padding: const EdgeInsets.symmetric(vertical: 8),
                children: [
                _buildDrawerItem(
                  context,
                  icon: Icons.dashboard,
                  title: 'Dashboard',
                  subtitle: 'Vista general del negocio',
                  onTap: () {
                    Navigator.pop(context);
                    NavigationGuard.navigateAndRemoveUntil(
                      context,
                      '/dashboard',
                    );
                  },
                ),
                const Divider(height: 1),

                // Poner en marcha la tienda: solo mientras el estado de
                // onboarding sea `borrador`. Sigue visible aunque el checklist
                // se haya descartado, porque es la vía para recuperarlo.
                FutureBuilder<bool>(
                  future: _tiendaEnBorrador(),
                  builder: (context, borradorSnap) {
                    if (borradorSnap.data != true) {
                      return const SizedBox.shrink();
                    }
                    return Column(
                      children: [
                        _buildDrawerItem(
                          context,
                          icon: Icons.rocket_launch_outlined,
                          title: 'Pon en marcha tu tienda',
                          subtitle: 'Los pasos para abrir tu tienda',
                          // Vuelve al dashboard en vez de abrir la pantalla
                          // completa: allí vive la burbuja flotante del
                          // checklist, que es donde se resuelve cada paso sin
                          // sacar al usuario de la app.
                          onTap: () {
                            NavigationGuard.navigateAndRemoveUntil(
                              context,
                              '/dashboard',
                            );
                          },
                        ),
                        const Divider(height: 1),
                      ],
                    );
                  },
                ),

                // Productos (solo Gerente y Supervisor)
                FutureBuilder<bool>(
                  future: _cachedCanNavigate(
                    '/products',
                    context,
                    showDialog: false,
                  ),
                  builder: (context, snapshot) {
                    if (snapshot.data == true) {
                      return Column(
                        children: [
                          _buildDrawerItem(
                            context,
                            icon: Icons.inventory_2,
                            title: 'Productos',
                            subtitle: 'Gestión del catálogo',
                            onTap: () {
                              Navigator.pop(context);
                              NavigationGuard.navigateWithPermission(
                                context,
                                '/products-dashboard',
                              );
                            },
                          ),
                          const Divider(height: 1),
                        ],
                      );
                    }
                    return const SizedBox.shrink();
                  },
                ),

                // Inventario (Gerente, Supervisor, Auditor y Almacenero)
                FutureBuilder<UserRole>(
                  future: SynchronousFuture(DrawerMenuService.role),
                  builder: (context, snapshot) {
                    final userRole = snapshot.data ?? UserRole.none;
                    final canAccessInventory = userRole == UserRole.dueno ||
                        userRole == UserRole.gerente ||
                        userRole == UserRole.supervisor ||
                        userRole == UserRole.auditor ||
                        userRole == UserRole.almacenero;
                    
                    if (canAccessInventory) {
                      return Column(
                        children: [
                          _buildDrawerItem(
                            context,
                            icon: Icons.warehouse,
                            title: 'Inventario',
                            subtitle: 'Control de stock',
                            onTap: () {
                              Navigator.pop(context);
                              NavigationGuard.navigateWithPermission(
                                context,
                                '/inventory',
                              );
                            },
                          ),
                          const Divider(height: 1),
                        ],
                      );
                    }
                    return const SizedBox.shrink();
                  },
                ),

                _buildDrawerItem(
                  context,
                  icon: Icons.store,
                  title: 'Almacenes',
                  subtitle: 'Gestión de almacenes',
                  onTap: () {
                    Navigator.pop(context);
                    NavigationGuard.navigateWithPermission(
                      context,
                      '/warehouse',
                    );
                  },
                ),
                const Divider(height: 1),

                // TPVs (Puntos de Venta) - NO para Almacenero
                FutureBuilder<UserRole>(
                  future: SynchronousFuture(DrawerMenuService.role),
                  builder: (context, snapshot) {
                    final userRole = snapshot.data ?? UserRole.none;
                    final isAlmacenero = userRole == UserRole.almacenero;

                    if (userRole != UserRole.none && !isAlmacenero) {
                      return Column(
                        children: [
                          _buildDrawerItem(
                            context,
                            icon: Icons.point_of_sale,
                            title: 'TPVs',
                            subtitle: 'Gestión de puntos de venta',
                            onTap: () {
                              Navigator.pop(context);
                              NavigationGuard.navigateWithPermission(
                                context,
                                '/tpv-management',
                              );
                            },
                          ),
                          const Divider(height: 1),
                        ],
                      );
                    }
                    return const SizedBox.shrink();
                  },
                ),

                // Listas de precios por TPV (D8): solo gerente y dueño. La
                // decisión viene precargada; el build no consulta permisos.
                FutureBuilder<bool>(
                  future: _cachedCanNavigate(
                    '/price-lists',
                    context,
                    showDialog: false,
                  ),
                  builder: (context, snapshot) {
                    if (snapshot.data != true) {
                      return const SizedBox.shrink();
                    }
                    return Column(
                      children: [
                        _buildDrawerItem(
                          context,
                          icon: Icons.price_change_outlined,
                          title: 'Listas de precios',
                          subtitle: 'Precio USD por producto y TPV asignado',
                          onTap: () {
                            Navigator.pop(context);
                            NavigationGuard.navigateWithPermission(
                              context,
                              '/price-lists',
                            );
                          },
                        ),
                        const Divider(height: 1),
                      ],
                    );
                  },
                ),

                // Cocinas - solo si la tienda opera en modo restaurante.
                // Sin mesas no hay comandas, así que la entrada se oculta en
                // lugar de mostrar un módulo que no aplica.
                FutureBuilder<bool>(
                  future: _tiendaEnModoRestaurante(),
                  builder: (context, restauranteSnap) {
                    if (restauranteSnap.data != true) {
                      return const SizedBox.shrink();
                    }

                    return FutureBuilder<UserRole>(
                      future: SynchronousFuture(DrawerMenuService.role),
                      builder: (context, snapshot) {
                        final userRole = snapshot.data ?? UserRole.none;
                        final isAlmacenero = userRole == UserRole.almacenero;

                        if (userRole == UserRole.none || isAlmacenero) {
                          return const SizedBox.shrink();
                        }

                        return Column(
                          children: [
                            _buildDrawerItem(
                              context,
                              icon: Icons.soup_kitchen,
                              title: 'Cocinas',
                              subtitle: 'Estaciones y platos',
                              onTap: () {
                                Navigator.pop(context);
                                NavigationGuard.navigateWithPermission(
                                  context,
                                  '/cocinas-management',
                                );
                              },
                            ),
                            const Divider(height: 1),
                          ],
                        );
                      },
                    );
                  },
                ),

                // Servicentro se configura por TPV (Gestión de TPVs → menú).
                FutureBuilder<UserRole>(
                  future: SynchronousFuture(DrawerMenuService.role),
                  builder: (context, snapshot) {
                    if (snapshot.data != UserRole.dueno &&
                        snapshot.data != UserRole.gerente) {
                      return const SizedBox.shrink();
                    }
                    return Column(
                      children: [
                        _buildDrawerItem(
                          context,
                          icon: Icons.local_gas_station,
                          title: 'Servicentro',
                          subtitle: 'Configurar por TPV',
                          onTap: () {
                            Navigator.pop(context);
                            NavigationGuard.navigateWithPermission(
                              context,
                              '/tpv-management',
                            );
                          },
                        ),
                        const Divider(height: 1),
                      ],
                    );
                  },
                ),

                // Marketing (solo Gerente)
                FutureBuilder<bool>(
                  future: _cachedCanNavigate(
                    '/marketing-dashboard',
                    context,
                    showDialog: false,
                  ),
                  builder: (context, snapshot) {
                    if (snapshot.data == true) {
                      return Column(
                        children: [
                          _buildDrawerItem(
                            context,
                            icon: Icons.campaign,
                            title: 'Marketing',
                            subtitle: 'Campañas y promociones',
                            onTap: () {
                              Navigator.pop(context);
                              NavigationGuard.navigateWithPermission(
                                context,
                                '/marketing-dashboard',
                              );
                            },
                          ),
                          const Divider(height: 1),
                        ],
                      );
                    }
                    return const SizedBox.shrink();
                  },
                ),

                // Ventas (solo Gerente y Supervisor)
                FutureBuilder<bool>(
                  future: _cachedCanNavigate(
                    '/sales',
                    context,
                    showDialog: false,
                  ),
                  builder: (context, snapshot) {
                    if (snapshot.data == true) {
                      return Column(
                        children: [
                          _buildDrawerItem(
                            context,
                            icon: Icons.point_of_sale,
                            title: 'Ventas',
                            subtitle: 'Monitoreo de ventas',
                            onTap: () {
                              Navigator.pop(context);
                              NavigationGuard.navigateWithPermission(
                                context,
                                '/sales',
                              );
                            },
                          ),
                          const Divider(height: 1),
                        ],
                      );
                    }
                    return const SizedBox.shrink();
                  },
                ),

                // Finanzas (solo Gerente)
                FutureBuilder<bool>(
                  future: _cachedCanNavigate(
                    '/financial',
                    context,
                    showDialog: false,
                  ),
                  builder: (context, snapshot) {
                    if (snapshot.data == true) {
                      return Column(
                        children: [
                          _buildDrawerItem(
                            context,
                            icon: Icons.account_balance_wallet,
                            title: 'Finanzas',
                            subtitle: 'Gestión financiera',
                            onTap: () {
                              Navigator.pop(context);
                              NavigationGuard.navigateWithPermission(
                                context,
                                '/financial',
                              );
                            },
                          ),
                          const Divider(height: 1),
                        ],
                      );
                    }
                    return const SizedBox.shrink();
                  },
                ),

                // CRM (solo Gerente)
                FutureBuilder<bool>(
                  future: _cachedCanNavigate(
                    '/crm-dashboard',
                    context,
                    showDialog: false,
                  ),
                  builder: (context, snapshot) {
                    if (snapshot.data == true) {
                      return Column(
                        children: [
                          _buildDrawerItem(
                            context,
                            icon: Icons.business_center,
                            title: 'CRM Empresarial',
                            subtitle: 'Clientes y proveedores',
                            onTap: () {
                              Navigator.pop(context);
                              NavigationGuard.navigateWithPermission(
                                context,
                                '/crm-dashboard',
                              );
                            },
                          ),
                          const Divider(height: 1),
                        ],
                      );
                    }
                    return const SizedBox.shrink();
                  },
                ),

                // Consignaciones (visible para todos los usuarios)
                _buildDrawerItem(
                  context,
                  icon: Icons.handshake,
                  title: 'Consignaciones',
                  subtitle: 'Gestión de consignaciones',
                  onTap: () {
                    Navigator.pop(context);
                    Navigator.pushNamed(context, '/consignacion');
                  },
                ),
                const Divider(height: 1),

                // Cuentas por Cobrar (solo gerente/supervisor)
                FutureBuilder<bool>(
                  future: _cachedCanNavigate(
                    '/cuentas-por-cobrar',
                    context,
                    showDialog: false,
                  ),
                  builder: (context, snapshot) {
                    if (snapshot.data == true) {
                      return Column(
                        children: [
                          _buildDrawerItem(
                            context,
                            icon: Icons.account_balance_wallet,
                            title: 'Cuentas por Cobrar',
                            subtitle: 'Ventas a pago pendiente y cobros',
                            onTap: () {
                              Navigator.pop(context);
                              NavigationGuard.navigateWithPermission(
                                context,
                                '/cuentas-por-cobrar',
                              );
                            },
                          ),
                          const Divider(height: 1),
                        ],
                      );
                    }
                    return const SizedBox.shrink();
                  },
                ),

                // Fondo de Inversión (solo gerente)
                FutureBuilder<bool>(
                  future: _cachedCanNavigate(
                    '/fondo-inversion',
                    context,
                    showDialog: false,
                  ),
                  builder: (context, snapshot) {
                    if (snapshot.data == true) {
                      return Column(
                        children: [
                          _buildDrawerItem(
                            context,
                            icon: Icons.savings_outlined,
                            title: 'Fondo de Inversión',
                            subtitle: 'Saldos, liquidaciones e inversiones',
                            onTap: () {
                              Navigator.pop(context);
                              NavigationGuard.navigateWithPermission(
                                context,
                                '/fondo-inversion',
                              );
                            },
                          ),
                          const Divider(height: 1),
                        ],
                      );
                    }
                    return const SizedBox.shrink();
                  },
                ),

                // Compras (solo gerente): documento que precede al pago a
                // proveedores y que puede financiar el Fondo de Inversión.
                // Oculto del menú mientras el resumen del fondo lo ofrece como
                // acción rápida; la ruta y su guard siguen vivos.
                if (!_oculta('/compras'))
                  FutureBuilder<bool>(
                    future: _cachedCanNavigate(
                      '/compras',
                      context,
                      showDialog: false,
                    ),
                    builder: (context, snapshot) {
                      if (snapshot.data == true) {
                        return Column(
                          children: [
                            _buildDrawerItem(
                              context,
                              icon: Icons.shopping_cart_outlined,
                              title: 'Compras',
                              subtitle: 'Facturas, ajustes y costo aterrizado',
                              onTap: () {
                                Navigator.pop(context);
                                NavigationGuard.navigateWithPermission(
                                  context,
                                  '/compras',
                                );
                              },
                            ),
                            const Divider(height: 1),
                          ],
                        );
                      }
                      return const SizedBox.shrink();
                    },
                  ),

                // Pendientes de recepción y facturas (fase 9 de Compras).
                // El almacenero entra a las dos: es quien recibe, pero sin
                // importes (lo resuelve la propia pantalla con el permiso).
                // Para el gerente se ocultan: ya están en el resumen del fondo.
                if (!_oculta('/compras/pendientes'))
                  FutureBuilder<bool>(
                    future: _cachedCanNavigate(
                      '/compras/pendientes',
                      context,
                      showDialog: false,
                    ),
                    builder: (context, snapshot) {
                      if (snapshot.data == true) {
                        return Column(
                          children: [
                            _buildDrawerItem(
                              context,
                              icon: Icons.hourglass_bottom,
                              title: 'Pendientes de recepción',
                              subtitle: 'Qué falta por recibir y desde cuándo',
                              onTap: () {
                                Navigator.pop(context);
                                NavigationGuard.navigateWithPermission(
                                  context,
                                  '/compras/pendientes',
                                );
                              },
                            ),
                            const Divider(height: 1),
                          ],
                        );
                      }
                      return const SizedBox.shrink();
                    },
                  ),

                if (!_oculta('/compras/facturas'))
                  FutureBuilder<bool>(
                    future: _cachedCanNavigate(
                      '/compras/facturas',
                      context,
                      showDialog: false,
                    ),
                    builder: (context, snapshot) {
                      if (snapshot.data == true) {
                        return Column(
                          children: [
                            _buildDrawerItem(
                              context,
                              icon: Icons.receipt_long,
                              title: 'Facturas',
                              subtitle: 'Estado de recepción de cada compra',
                              onTap: () {
                                Navigator.pop(context);
                                NavigationGuard.navigateWithPermission(
                                  context,
                                  '/compras/facturas',
                                );
                              },
                            ),
                            const Divider(height: 1),
                          ],
                        );
                      }
                      return const SizedBox.shrink();
                    },
                  ),

                // Reportes del fondo y de compras (solo gerente): conciliación,
                // caja, costo y cambiario, movimientos, inversores y pendientes.
                // Se ocultan del menú porque el resumen del fondo ya los abre.
                if (!_oculta('/reportes'))
                  FutureBuilder<bool>(
                    future: _cachedCanNavigate(
                      '/reportes',
                      context,
                      showDialog: false,
                    ),
                    builder: (context, snapshot) {
                      if (snapshot.data == true) {
                        return Column(
                          children: [
                            _buildDrawerItem(
                              context,
                              icon: Icons.insights_outlined,
                              title: 'Reportes',
                              subtitle: 'Conciliación, costo y pendientes',
                              onTap: () {
                                Navigator.pop(context);
                                NavigationGuard.navigateWithPermission(
                                  context,
                                  '/reportes',
                                );
                              },
                            ),
                            const Divider(height: 1),
                          ],
                        );
                      }
                      return const SizedBox.shrink();
                    },
                  ),

                // Notificación a Clientes — Difusión WhatsApp.
                // Visible para todos los clientes; el acceso real se valida
                // dentro de la pantalla contra la licencia WAPI específica.
                _buildDrawerItem(
                  context,
                  icon: Icons.campaign,
                  title: 'Notificación a Clientes',
                  subtitle: 'Difusión por WhatsApp',
                  onTap: () {
                    Navigator.pop(context);
                    Navigator.pushNamed(context, '/wapi-notifications');
                  },
                ),
                const Divider(height: 1),

                // Órdenes Carnaval (solo si admin_carnaval = true)
                FutureBuilder<bool>(
                  future: _isCarnavalStore(),
                  builder: (context, snapshot) {
                    if (snapshot.data == true) {
                      return Column(
                        children: [
                          _buildDrawerItem(
                            context,
                            icon: Icons.receipt_long,
                            title: 'Órdenes Carnaval',
                            subtitle: 'Gestión de órdenes',
                            onTap: () {
                              Navigator.pop(context);
                              Navigator.pushNamed(context, '/carnaval-orders');
                            },
                          ),
                          const Divider(height: 1),
                        ],
                      );
                    }
                    return const SizedBox.shrink();
                  },
                ),

                // Trabajadores (Gerente, Supervisor, Auditor, RRHH)
                FutureBuilder<bool>(
                  future: _cachedCanNavigate(
                    '/workers',
                    context,
                    showDialog: false,
                  ),
                  builder: (context, snapshot) {
                    if (snapshot.data == true) {
                      return Column(
                        children: [
                          _buildDrawerItem(
                            context,
                            icon: Icons.group,
                            title: 'Trabajadores',
                            subtitle: 'Gestión de personal',
                            onTap: () {
                              Navigator.pop(context);
                              NavigationGuard.navigateWithPermission(
                                context,
                                '/workers',
                              );
                            },
                          ),
                          const Divider(height: 1),
                        ],
                      );
                    }
                    return const SizedBox.shrink();
                  },
                ),

                // Recursos Humanos (Gerente, Supervisor y RRHH con plan Pro)
                FutureBuilder<bool>(
                  future: _canAccessHR(context),
                  builder: (context, snapshot) {
                    if (snapshot.data == true) {
                      return Column(
                        children: [
                          _buildDrawerItem(
                            context,
                            icon: Icons.badge_outlined,
                            title: 'Recursos Humanos',
                            subtitle: 'Fichar entrada, salida y reportes',
                            onTap: () {
                              Navigator.pop(context);
                              NavigationGuard.navigateWithPermission(
                                context,
                                '/hr-dashboard',
                              );
                            },
                          ),
                          const Divider(height: 1),
                        ],
                      );
                    }
                    return const SizedBox.shrink();
                  },
                ),

                // Pagos a Importadora
                /* _buildDrawerItem(
                  context,
                  icon: Icons.import_export,
                  title: 'Pagos a Importadora',
                  subtitle: 'Facturas y saldo importadora',
                  onTap: () {
                    Navigator.pop(context);
                    Navigator.pushNamed(context, '/importadora-facturas');
                  },
                ),
                const Divider(height: 1), */

                // Pago a proveedores
                _buildDrawerItem(
                  context,
                  icon: Icons.handshake_outlined,
                  title: 'Pago a proveedores',
                  subtitle: 'Facturas y saldo por proveedor',
                  onTap: () {
                    Navigator.pop(context);
                    Navigator.pushNamed(context, '/pago-proveedores');
                  },
                ),
                const Divider(height: 1),

                // Fondo de Caja
                _buildDrawerItem(
                  context,
                  icon: Icons.account_balance_wallet,
                  title: 'Fondo de Caja',
                  subtitle: 'Recargas y extracciones por caja/banco',
                  onTap: () {
                    Navigator.pop(context);
                    Navigator.pushNamed(context, '/depositos-bancarios');
                  },
                ),
                const Divider(height: 1),

                // Configuración (solo Gerente)
                FutureBuilder<bool>(
                  future: _cachedCanNavigate(
                    '/settings',
                    context,
                    showDialog: false,
                  ),
                  builder: (context, snapshot) {
                    if (snapshot.data == true) {
                      return _buildDrawerItem(
                        context,
                        icon: Icons.settings,
                        title: 'Configuración',
                        subtitle: 'Ajustes del sistema',
                        onTap: () {
                          Navigator.pop(context);
                          NavigationGuard.navigateWithPermission(
                            context,
                            '/settings',
                          );
                        },
                      );
                    }
                    return const SizedBox.shrink();
                  },
                ),
                const Divider(height: 1),

                // Widgets de pantalla de inicio (solo Android)
                if (!kIsWeb &&
                    defaultTargetPlatform == TargetPlatform.android)
                  _buildDrawerItem(
                    context,
                    icon: Icons.widgets,
                    title: 'Widgets de inicio',
                    subtitle: 'Métricas en tu pantalla de inicio',
                    onTap: () {
                      Navigator.pop(context);
                      WidgetTutorialSheet.show(context);
                    },
                  ),
                if (!kIsWeb &&
                    defaultTargetPlatform == TargetPlatform.android)
                  const Divider(height: 1),

                _buildDrawerItem(
                  context,
                  icon: Icons.logout,
                  title: 'Cerrar Sesión',
                  subtitle: 'Salir del panel de administración',
                  onTap: () => _showLogoutDialog(context),
                  isLogout: true,
                ),
              ],
            ),
          ),

            // Footer
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: Colors.grey[300]!)),
              ),
              child: Column(
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.info_outline,
                        size: 16,
                        color: Colors.grey[600],
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Inventtia® Gestión $_appVersion',
                          style: TextStyle(
                            fontSize: 12,
                            color: Colors.grey[600],
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  SizedBox(
                    width: double.infinity,
                    child: TextButton.icon(
                      onPressed: _checkForUpdates,
                      icon: Icon(
                        Icons.system_update,
                        size: 16,
                        color: AppColors.primary,
                      ),
                      label: Text(
                        'Ver Novedades',
                        style: TextStyle(
                          fontSize: 12,
                          color: AppColors.primary,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                          vertical: 8,
                          horizontal: 12,
                        ),
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Verificar actualizaciones disponibles
  Future<void> _checkForUpdates() async {
    // Mostrar diálogo de carga
    showDialog(
      context: context,
      barrierDismissible: false,
      builder:
          (context) => const AlertDialog(
            content: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                CircularProgressIndicator(),
                SizedBox(width: 16),
                Text('Verificando actualizaciones...'),
              ],
            ),
          ),
    );

    try {
      final updateInfo = await UpdateService.checkForUpdates();

      // Cerrar diálogo de carga
      if (mounted) {
        Navigator.of(context).pop();
      }

      if (updateInfo['hay_actualizacion'] == true) {
        // Hay actualización disponible
        if (mounted) {
          showDialog(
            context: context,
            barrierDismissible: updateInfo['obligatoria'] != true,
            builder: (context) => UpdateDialog(updateInfo: updateInfo),
          );
        }
      } else {
        // No hay actualizaciones, mostrar changelog actual
        final changelog = await _changelogService.getLatestChangelog();
        if (changelog != null && mounted) {
          showDialog(
            context: context,
            barrierDismissible: true,
            builder: (context) => ChangelogDialog(changelog: changelog),
          );
        }
      }
    } catch (e) {
      // Cerrar diálogo de carga
      if (mounted) {
        Navigator.of(context).pop();
      }

      print('Error checking for updates: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error al verificar actualizaciones: $e'),
            backgroundColor: AppColors.error,
          ),
        );
      }
    }
  }

  // Mostrar diálogo de confirmación para cerrar sesión
  void _showLogoutDialog(BuildContext context) {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (BuildContext dialogContext) {
        return StatefulBuilder(
          builder: (BuildContext builderContext, StateSetter setState) {
            bool isLoading = false;

            return AlertDialog(
              title: const Text('Cerrar Sesión'),
              content:
                  isLoading
                      ? const SizedBox(
                        height: 50,
                        child: Center(child: CircularProgressIndicator()),
                      )
                      : const Text(
                        '¿Estás seguro de que deseas cerrar sesión?',
                      ),
              actions: [
                if (!isLoading)
                  TextButton(
                    onPressed: () => Navigator.of(dialogContext).pop(),
                    child: const Text('Cancelar'),
                  ),
                ElevatedButton(
                  onPressed:
                      isLoading
                          ? null
                          : () async {
                            setState(() => isLoading = true);
                            // Hacer logout
                            await _performLogout();
                            // Cerrar diálogo
                            if (dialogContext.mounted) {
                              Navigator.of(dialogContext).pop();
                            }
                            // En Web recargamos la página completa: los
                            // singletons (servicios con caché) sobreviven a la
                            // navegación SPA y arrastran datos de la sesión
                            // anterior. Un reload real los recrea desde cero.
                            if (PlatformUtils.isWeb) {
                              web_reload.reloadToRoot();
                              return;
                            }
                            // Navegar a splash que detectará que no hay sesión
                            if (context.mounted) {
                              Navigator.of(
                                context,
                                rootNavigator: true,
                              ).pushNamedAndRemoveUntil('/', (route) => false);
                            }
                          },
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.red,
                    foregroundColor: Colors.white,
                  ),
                  child:
                      isLoading
                          ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              valueColor: AlwaysStoppedAnimation<Color>(
                                Colors.white,
                              ),
                            ),
                          )
                          : const Text('Cerrar Sesión'),
                ),
              ],
            );
          },
        );
      },
    );
  }

  // Realizar logout
  Future<void> _performLogout() async {
    try {
      print('🔐 Iniciando logout...');
      // AuthService.signOut() limpia Supabase, preferencias, cachés en memoria
      // (roles, tiendas, suscripción, etc.) y SessionCacheManager.clearForLogout().
      await AuthService().signOut();

      // Pequeña espera para asegurar que la limpieza se complete
      await Future.delayed(const Duration(milliseconds: 300));

      print('✅ Logout completado');
    } catch (e) {
      print('❌ Error durante logout: $e');
    }
  }

  Widget _buildDrawerItem(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
    bool isLogout = false,
  }) {
    return ListTile(
      leading: Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color:
              isLogout
                  ? Colors.red.withOpacity(0.1)
                  : AppColors.primary.withOpacity(0.1),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Icon(
          icon,
          color: isLogout ? Colors.red : AppColors.primary,
          size: 24,
        ),
      ),
      title: Text(
        title,
        style: TextStyle(
          fontSize: 16,
          fontWeight: FontWeight.w600,
          color: isLogout ? Colors.red : AppColors.textPrimary,
        ),
      ),
      subtitle: Text(
        subtitle,
        style: TextStyle(
          fontSize: 12,
          color: isLogout ? Colors.red[400] : Colors.grey[600],
        ),
      ),
      onTap: onTap,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
    );
  }

  Widget _buildSubMenuItem(
    BuildContext context, {
    required IconData icon,
    required String title,
    required VoidCallback onTap,
  }) {
    return ListTile(
      leading: Container(
        padding: const EdgeInsets.all(6),
        margin: const EdgeInsets.only(left: 16),
        decoration: BoxDecoration(
          color: Colors.grey.withOpacity(0.1),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Icon(icon, color: Colors.grey[600], size: 18),
      ),
      title: Text(
        title,
        style: TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w500,
          color: Colors.grey[700],
        ),
      ),
      onTap: onTap,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
      dense: true,
    );
  }
}
