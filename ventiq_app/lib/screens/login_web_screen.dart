import 'package:flutter/material.dart';
import '../services/auth_service.dart';
import '../theme/ventiq_home_theme.dart';
import '../services/user_preferences_service.dart';
import '../services/store_config_service.dart';
import '../services/auto_sync_service.dart';
import '../services/settings_integration_service.dart';
import '../services/seller_service.dart';
import '../services/promotion_service.dart';
import '../services/admin_access_service.dart';
import '../services/comanda_service.dart';
import '../services/mandatory_update_gate.dart';
import '../utils/navigation_helper.dart';

class LoginWebScreen extends StatefulWidget {
  const LoginWebScreen({super.key});

  @override
  State<LoginWebScreen> createState() => _LoginWebScreenState();
}

class _LoginWebScreenState extends State<LoginWebScreen> {
  final _formKey = GlobalKey<FormState>();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  final _authService = AuthService();
  final _userPreferencesService = UserPreferencesService();
  final _sellerService = SellerService();
  final _promotionService = PromotionService();
  bool _isLoading = false;
  bool _obscure = true;
  bool _rememberMe = false;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _pauseSyncForLoginScreen();
    _loadSavedCredentials();
  }

  Future<void> _pauseSyncForLoginScreen() async {
    try {
      await AutoSyncService().stopAutoSync();
      await SettingsIntegrationService().stop();
    } catch (_) {}
  }

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _loadSavedCredentials() async {
    final shouldRemember = await _userPreferencesService.shouldRememberMe();
    if (shouldRemember) {
      final credentials = await _userPreferencesService.getSavedCredentials();
      setState(() {
        _emailController.text = credentials['email'] ?? '';
        _passwordController.text = credentials['password'] ?? '';
        _rememberMe = true;
      });
    }
  }

  Future<void> _submit() async {
    if (_formKey.currentState?.validate() ?? false) {
      setState(() {
        _isLoading = true;
        _errorMessage = null;
      });

      FocusScope.of(context).unfocus();

      try {
        final response = await _authService.signInWithEmailAndPassword(
          email: _emailController.text.trim(),
          password: _passwordController.text,
        );

        if (response.user != null) {
          // Guardar datos básicos del usuario en las preferencias
          await _userPreferencesService.saveUserData(
            userId: response.user!.id,
            email: response.user!.email ?? _emailController.text.trim(),
            accessToken: response.session?.accessToken ?? '',
          );

          print('✅ Usuario guardado en preferencias:');
          print('  - ID: ${response.user!.id}');
          print('  - Email: ${response.user!.email}');
          print(
            '  - Access Token: ${response.session?.accessToken != null ? response.session!.accessToken.substring(0, 20) : "null"}...',
          );

          // Verificar acceso a Caja: vendedor, gerente o supervisor
          try {
            final sellerProfile = await _sellerService
                .verifySellerAndGetProfile(response.user!.id);

            final sellerData = sellerProfile['seller'] as Map<String, dynamic>;
            final workerData = sellerProfile['worker'] as Map<String, dynamic>;
            final entryRole =
                sellerProfile['entryRole']?.toString() ?? 'vendedor';

            final idTpv = (sellerProfile['idTpv'] as num).toInt();
            final idTienda = (sellerProfile['idTienda'] as num).toInt();
            final idSeller = (sellerData['id'] as num?)?.toInt() ?? 0;
            final idAlmacen = (sellerProfile['idAlmacen'] as num?)?.toInt();
            final idTrabajador =
                (sellerData['id_trabajador'] as num?)?.toInt() ?? 0;

            print('🔍 IDs extraídos por separado:');
            print('  - Entry role: $entryRole');
            print('  - ID TPV: $idTpv');
            print('  - ID Tienda: $idTienda');
            print('  - ID Seller: $idSeller');
            print('  - ID Almacen: $idAlmacen');

            await _userPreferencesService.saveSellerData(
              idTpv: idTpv,
              idTrabajador: idTrabajador,
              permitirCustomizarPrecioVenta:
                  sellerData['permitir_customizar_precio_venta'] == true,
            );

            if (idSeller > 0) {
              await _userPreferencesService.saveIdSeller(idSeller);
            }
            if (idAlmacen != null) {
              await _userPreferencesService.saveIdAlmacen(idAlmacen);
            }

            await _userPreferencesService.saveWorkerProfile(
              nombres: (workerData['nombres'] ?? '').toString(),
              apellidos: (workerData['apellidos'] ?? '').toString(),
              idTienda: idTienda,
              idRoll: (workerData['id_roll'] as num?)?.toInt() ?? 4,
            );

            await _userPreferencesService.ensureOfflineStoreScope(idTienda);

            await _userPreferencesService.setCajaEntryRole(entryRole);

            // Rol de cocina para decidir el home (ver NavigationHelper).
            // Un fallo aquí no interrumpe el login.
            await _userPreferencesService.setCocinaRole(
              await ComandaService().rolDeCocina(),
            );

            try {
              final adminRole = await AdminAccessService().refreshAndCache();
              print('  - Admin Lite role: $adminRole');
            } catch (e) {
              print('⚠️ No se pudo cachear rol admin: $e');
            }

            // Guardar credenciales si el usuario marcó "Recordarme"
            if (_rememberMe) {
              await _userPreferencesService.saveCredentials(
                _emailController.text.trim(),
                _passwordController.text,
              );
            } else {
              await _userPreferencesService.clearSavedCredentials();
            }

            print('✅ Perfil de acceso a Caja guardado ($entryRole)');

            // Buscar promoción global para la tienda
            try {
              final globalPromotion = await _promotionService
                  .getGlobalPromotion(idTienda);
              if (globalPromotion != null) {
                await _promotionService.saveGlobalPromotion(
                  idPromocion: globalPromotion['id_promocion'],
                  codigoPromocion: globalPromotion['codigo_promocion'],
                  valorDescuento: globalPromotion['valor_descuento'],
                  tipoDescuento: globalPromotion['tipo_descuento'],
                  idTipoPromocion: globalPromotion['id_tipo_promocion'],
                  minCompra:
                      (globalPromotion['min_compra'] as num?)?.toDouble(),
                  aplicaTodo: globalPromotion['aplica_todo'],
                  requiereMedioPago: globalPromotion['requiere_medio_pago'],
                  idMedioPagoRequerido:
                      globalPromotion['id_medio_pago_requerido'],
                );
                print('🎯 Promoción global configurada para la tienda');
              } else {
                // Guardar null cuando no hay promoción
                await _promotionService.saveGlobalPromotion(
                  idPromocion: null,
                  codigoPromocion: null,
                  valorDescuento: null,
                  tipoDescuento: null,
                );
                print('ℹ️ No hay promoción global activa - guardando null');
              }
            } catch (e) {
              print('⚠️ Error obteniendo promoción global: $e');
              // Guardar null en caso de error también
              await _promotionService.saveGlobalPromotion(
                idPromocion: null,
                codigoPromocion: null,
                valorDescuento: null,
                tipoDescuento: null,
              );
            }

            // Misma carga que el login móvil. Sin esto el cache de
            // configuración queda vacío y apertura/cierre ignoran
            // maneja_inventario.
            try {
              print('🔧 Cargando configuración de tienda...');
              final storeConfig = await StoreConfigService.getStoreConfig(
                idTienda,
              );
              if (storeConfig != null) {
                print(
                  '✅ Configuración de tienda cargada - maneja_inventario: '
                  '${storeConfig['maneja_inventario']}',
                );
              } else {
                print(
                  '⚠️ No se pudo cargar configuración de tienda - usando valores por defecto',
                );
              }
            } catch (e) {
              print('❌ Error cargando configuración de tienda: $e');
            }

            // Login exitoso: el guardián de actualización obligatoria decide
            // antes de entrar (gestión, KDS, catálogo o mesas dentro).
            if (mounted) {
              await MandatoryUpdateGate.instance.entrarAlHome(
                context,
                resolverHome: NavigationHelper.homeRoute,
              );
            }
          } catch (e) {
            // Error: usuario no es vendedor válido
            print('❌ Error de verificación: $e');

            // Limpiar datos guardados
            await _userPreferencesService.clearUserData();
            await _authService.signOut();

            setState(() {
              _errorMessage =
                  e is PendientesOtraTiendaException
                      ? e.mensaje
                      : 'Acceso denegado: $e';
              _isLoading = false;
            });
            return;
          }
        } else {
          setState(() {
            _errorMessage =
                'Error de autenticación. Verifica tus credenciales.';
          });
        }
      } catch (e) {
        setState(() {
          _errorMessage = _getErrorMessage(e.toString());
        });
      } finally {
        if (mounted) {
          setState(() {
            _isLoading = false;
          });
        }
      }
    }
  }

  String _getErrorMessage(String error) {
    if (error.contains('Invalid login credentials')) {
      return 'Credenciales inválidas. Verifica tu email y contraseña.';
    } else if (error.contains('Email not confirmed')) {
      return 'Email no confirmado. Revisa tu bandeja de entrada.';
    } else if (error.contains('Too many requests')) {
      return 'Demasiados intentos. Intenta de nuevo más tarde.';
    } else if (error.contains('Network')) {
      return 'Error de conexión. Verifica tu internet.';
    }
    return 'Error de autenticación. Intenta de nuevo.';
  }

  @override
  Widget build(BuildContext context) {
    final screenSize = MediaQuery.of(context).size;
    final isLargeScreen = screenSize.width > 1200;
    final cardWidth = isLargeScreen ? 500.0 : screenSize.width * 0.9;

    return SafeArea(
        top: false,
        child: Scaffold(
      body: Container(
        width: double.infinity,
        height: double.infinity,
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              VentiqHomeTheme.primary,
              Color(0xFF357ABD),
              Color(0xFF2E6BA8),
            ],
          ),
        ),
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24.0),
            child: Card(
              elevation: 20,
              shadowColor: Colors.black.withOpacity(0.3),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(20),
              ),
              child: Container(
                width: cardWidth,
                padding: const EdgeInsets.all(48.0),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // Logo y título
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: VentiqHomeTheme.primary.withOpacity(0.1),
                        shape: BoxShape.circle,
                      ),
                      child: ColorFiltered(
                        colorFilter: const ColorFilter.mode(
                          VentiqHomeTheme.primary,
                          BlendMode.srcIn,
                        ),
                        child: Image.asset(
                          'assets/inventia_logo.png',
                          width: 80,
                          height: 80,
                          fit: BoxFit.contain,
                        ),
                      ),
                    ),
                    const SizedBox(height: 24),

                    // Título
                    /* const Text(
                      'Inventtia Caja',
                      style: TextStyle(
                        fontSize: 32,
                        fontWeight: FontWeight.bold,
                        color: Color(0xFF2D3748),
                      ),
                    ), */
                    const SizedBox(height: 8),

                    // Subtítulo
                    Text(
                      'Inicia sesión en tu cuenta',
                      style: TextStyle(
                        fontSize: 16,
                        color: VentiqHomeTheme.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 40),

                    // Formulario
                    Form(
                      key: _formKey,
                      child: Column(
                        children: [
                          // Campo de email
                          Container(
                            decoration: BoxDecoration(
                              color: const Color(0xFFF8F9FA),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: const Color(0xFFE2E8F0),
                                width: 1,
                              ),
                            ),
                            child: TextFormField(
                              controller: _emailController,
                              textInputAction: TextInputAction.next,
                              keyboardType: TextInputType.emailAddress,
                              decoration: const InputDecoration(
                                hintText: 'Correo electrónico',
                                hintStyle: TextStyle(color: Color(0xFF9CA3AF)),
                                prefixIcon: Icon(
                                  Icons.email_outlined,
                                  color: VentiqHomeTheme.primary,
                                ),
                                border: InputBorder.none,
                                contentPadding: EdgeInsets.symmetric(
                                  vertical: 16,
                                  horizontal: 20,
                                ),
                              ),
                              validator: (v) {
                                if (v == null || v.trim().isEmpty) {
                                  return 'Ingrese su email';
                                }
                                if (!v.contains('@')) {
                                  return 'Ingrese un email válido';
                                }
                                return null;
                              },
                            ),
                          ),
                          const SizedBox(height: 20),

                          // Campo de contraseña
                          Container(
                            decoration: BoxDecoration(
                              color: const Color(0xFFF8F9FA),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: const Color(0xFFE2E8F0),
                                width: 1,
                              ),
                            ),
                            child: TextFormField(
                              controller: _passwordController,
                              obscureText: _obscure,
                              decoration: InputDecoration(
                                hintText: 'Contraseña',
                                hintStyle: const TextStyle(
                                  color: Color(0xFF9CA3AF),
                                ),
                                prefixIcon: const Icon(
                                  Icons.lock_outline,
                                  color: VentiqHomeTheme.primary,
                                ),
                                suffixIcon: IconButton(
                                  onPressed:
                                      () =>
                                          setState(() => _obscure = !_obscure),
                                  icon: Icon(
                                    _obscure
                                        ? Icons.visibility_off_outlined
                                        : Icons.visibility_outlined,
                                    color: const Color(0xFF9CA3AF),
                                  ),
                                ),
                                border: InputBorder.none,
                                contentPadding: const EdgeInsets.symmetric(
                                  vertical: 16,
                                  horizontal: 20,
                                ),
                              ),
                              onFieldSubmitted: (_) => _submit(),
                              validator:
                                  (v) =>
                                      (v == null || v.isEmpty)
                                          ? 'Ingrese su contraseña'
                                          : null,
                            ),
                          ),
                          const SizedBox(height: 20),

                          // Checkbox recordarme
                          Row(
                            children: [
                              Checkbox(
                                value: _rememberMe,
                                onChanged: (value) {
                                  setState(() {
                                    _rememberMe = value ?? false;
                                  });
                                },
                                activeColor: VentiqHomeTheme.primary,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(4),
                                ),
                              ),
                              const Text(
                                'Recordar mis credenciales',
                                style: TextStyle(
                                  color: Color(0xFF6B7280),
                                  fontSize: 14,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 24),

                          // Mensaje de error
                          if (_errorMessage != null)
                            Container(
                              width: double.infinity,
                              padding: const EdgeInsets.all(16),
                              margin: const EdgeInsets.only(bottom: 24),
                              decoration: BoxDecoration(
                                color: Colors.red.shade50,
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(color: Colors.red.shade200),
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    Icons.error_outline,
                                    color: Colors.red.shade600,
                                    size: 20,
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Text(
                                      _errorMessage!,
                                      style: TextStyle(
                                        color: Colors.red.shade700,
                                        fontSize: 14,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),

                          // Botón de login
                          SizedBox(
                            width: double.infinity,
                            height: 56,
                            child: ElevatedButton(
                              style: ElevatedButton.styleFrom(
                                backgroundColor: VentiqHomeTheme.primary,
                                foregroundColor: Colors.white,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                elevation: 2,
                                shadowColor: const Color(
                                  0xFF4A90E2,
                                ).withOpacity(0.3),
                              ),
                              onPressed: _isLoading ? null : _submit,
                              child:
                                  _isLoading
                                      ? const SizedBox(
                                        height: 24,
                                        width: 24,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2.5,
                                          valueColor:
                                              AlwaysStoppedAnimation<Color>(
                                                Colors.white,
                                              ),
                                        ),
                                      )
                                      : const Text(
                                        'Iniciar Sesión',
                                        style: TextStyle(
                                          fontSize: 16,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                            ),
                          ),
                          const SizedBox(height: 24),

                          // Enlace de contraseña olvidada
                          TextButton(
                            onPressed: () {
                              /* TODO: forgot password flow */
                            },
                            style: TextButton.styleFrom(
                              foregroundColor: VentiqHomeTheme.primary,
                            ),
                            child: const Text(
                              '¿Olvidaste tu contraseña?',
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w500,
                              ),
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
        ),
      ),
    ));
  }
}
