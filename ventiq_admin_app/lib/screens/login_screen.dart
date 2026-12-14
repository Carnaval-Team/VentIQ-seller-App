import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:intl/intl.dart';
import '../config/app_colors.dart';
import '../widgets/motion/motion.dart';
import '../services/auth_service.dart';
import '../services/drawer_menu_service.dart';
import '../services/user_preferences_service.dart';
import '../services/permissions_service.dart';
import '../services/subscription_service.dart';
import '../services/subscription_guard_service.dart';
import '../services/update_service.dart';
import '../models/subscription.dart';
import '../widgets/update_dialog.dart';

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _formKey = GlobalKey<FormState>();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  final _authService = AuthService();
  final _userPreferencesService = UserPreferencesService();
  final _permissionsService = PermissionsService();
  final _subscriptionService = SubscriptionService();
  final _subscriptionGuard = SubscriptionGuardService();
  bool _isLoading = false;
  bool _obscurePassword = true;
  bool _rememberMe = false;
  String? _errorMessage;

  /// Identidad del mensaje de error visible. Cambia solo cuando llega un
  /// mensaje **distinto**, y es lo que dispara la sacudida del banner: repetir
  /// el mismo aviso en cada rebuild no lo vuelve a mover.
  int _golpeError = 0;

  @override
  void initState() {
    super.initState();
    _checkAutoLogin();
    _loadSavedCredentials();
  }

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _checkAutoLogin() async {
    // Sesión Supabase usable (no el token_expiry artificial de preferencias).
    final hasValidSession = await AuthService.ensureValidSession();
    if (hasValidSession && mounted) {
      await DrawerMenuService.prepare();
      if (!mounted) return;
      print('✅ Valid session found, auto-logging in...');
      // Agregar pequeño delay para asegurar que la UI se renderice primero
      await Future.delayed(const Duration(milliseconds: 100));
      if (!mounted) return;

      // Verificar rol para redirigir correctamente
      try {
        final role = await _permissionsService.getUserRole();
        if (role == UserRole.recursosHumanos && mounted) {
          print(
            '✅ Usuario HR detectado en auto-login, navegando a HR dashboard...',
          );
          Navigator.pushNamedAndRemoveUntil(
            context,
            '/hr-dashboard',
            (route) => false,
          );
          return;
        }
      } catch (e) {
        print('⚠️ Error verificando rol en auto-login: $e');
      }

      if (mounted) {
        Navigator.pushNamedAndRemoveUntil(
          context,
          '/dashboard',
          (route) => false,
        );
      }
    } else {
      print('❌ No valid session, staying on login screen');
    }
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

  /// Logo de Inventtia Gestión.
  ///
  /// Es `ic.png`, el icono de esta app (el mismo de `flutter_launcher_icons`).
  /// **No** usar `inventia_logo.png` (ese es el de VentiQ Caja, otro producto y
  /// otro color) ni `inventia.png` (cuadro casi opaco: al teñirlo con `srcIn`
  /// pintaba el bloque entero, que era el azul del móvil y el gris del
  /// escritorio).
  ///
  /// `ic.png` viene sobre fondo blanco, sin wordmark, con márgenes amplios: el
  /// contenido ocupa ~50 % del lienzo. Por eso las llamadas piden un ancho
  /// mayor del que se quiere ver.
  ///
  /// [enPastilla] lo monta sobre una pastilla blanca (panel azul). Sin él va
  /// suelto: sobre la tarjeta blanca del móvil se funde solo.
  Widget _logo({required double ancho, bool enPastilla = false}) {
    final imagen = Image.asset(
      'assets/images/ic.png',
      width: ancho,
      fit: BoxFit.contain,
    );
    if (!enPastilla) return imagen;
    return Container(
      padding: const EdgeInsets.all(6),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
      ),
      child: imagen,
    );
  }

  @override
  Widget build(BuildContext context) {
    final ancho = MediaQuery.sizeOf(context).width;
    final dosColumnas = ancho >= 980;

    if (dosColumnas) {
      return Scaffold(
        backgroundColor: AppColors.background,
        body: SafeArea(
          child: Row(
            children: [
              // Panel de marca: solo en pantallas anchas. Es lo que hace que el
              // login parezca un producto y no un formulario suelto.
              Expanded(flex: 5, child: EntradaMarca(child: _panelMarca())),
              Expanded(
                flex: 4,
                child: Center(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 40,
                      vertical: 32,
                    ),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 380),
                      child: _formulario(compacto: false),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    // Móvil y tablet estrecha: el mismo patrón que el login de VentiQ Caja —
    // fondo azul y el formulario en una tarjeta blanca flotante.
    return Scaffold(
      body: Container(
        width: double.infinity,
        height: double.infinity,
        decoration: const BoxDecoration(gradient: AppColors.primaryGradient),
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 440),
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.fromLTRB(28, 32, 28, 28),
                  decoration: BoxDecoration(
                    color: AppColors.surface,
                    borderRadius: BorderRadius.circular(20),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.22),
                        blurRadius: 28,
                        offset: const Offset(0, 12),
                      ),
                    ],
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // `ic.png` no trae wordmark y tiene márgenes blancos: el
                      // contenido ocupa ~50 % del lienzo, así que se pide más
                      // ancho del que se quiere ver.
                      Center(child: _logo(ancho: 132)),
                      const SizedBox(height: 14),
                      const Text(
                        'Inventtia Gestión',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w700,
                          letterSpacing: -0.4,
                          color: AppColors.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 4),
                      const Text(
                        'Inicia sesión en tu cuenta',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 13.5,
                          color: AppColors.textSecondary,
                        ),
                      ),
                      const SizedBox(height: 26),
                      _formulario(compacto: true),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Panel izquierdo con la marca y los tres argumentos del producto.
  ///
  /// Lleva una foto de una tienda real de fondo (generada para el producto) y
  /// encima un velo azul. El velo no es decoración: sin él, el texto blanco cae
  /// sobre zonas claras de la foto (la fruta, la luz de la lámpara) y deja de
  /// leerse. Va más oscuro por la izquierda, que es donde vive el titular.
  Widget _panelMarca() {
    return DecoratedBox(
      decoration: const BoxDecoration(gradient: AppColors.primaryGradient),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Image.asset(
            'assets/images/login_bg.jpg',
            fit: BoxFit.cover,
            // La foto entra con un fade cuando termina de decodificarse, no de
            // golpe a mitad de la entrada del texto. `AnimatedOpacity` conserva
            // su estado entre los rebuilds del `frameBuilder`, así que la
            // opacidad va de 0 a 1 una sola vez.
            frameBuilder: (context, hijo, frame, sincrona) {
              if (sincrona || prefersReducedMotion(context)) return hijo;
              return AnimatedOpacity(
                opacity: frame == null ? 0 : 1,
                duration: MotionTokens.image,
                curve: MotionCurves.enter,
                child: hijo,
              );
            },
            // La foto es secundaria: si el asset falta, el panel sigue siendo
            // azul y el texto se lee igual.
            errorBuilder: (_, __, ___) => const SizedBox.shrink(),
          ),
          // Velo: azul corporativo con opacidad alta a la izquierda (donde va
          // el texto) y más baja a la derecha, para que se vea la tienda.
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.centerLeft,
                end: Alignment.centerRight,
                colors: [
                  Color(0xF2123A6B),
                  Color(0xE6194B8C),
                  Color(0xB3194B8C),
                ],
                stops: [0.0, 0.55, 1.0],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(48),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // `ic.png` es un cuadro blanco: sobre el azul va en pastilla.
                Row(
                  children: [
                    _logo(ancho: 56, enPastilla: true),
                    const SizedBox(width: 12),
                    const Text(
                      'Inventtia Gestión',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: Colors.white,
                        letterSpacing: 0.2,
                      ),
                    ),
                  ],
                ),
                const Spacer(),
                const Text(
                  'Tu tienda,\n bajo control.',
                  style: TextStyle(
                    fontSize: 40,
                    height: 1.12,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -1.1,
                    color: Colors.white,
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  'Inventario, ventas, caja y equipo en un solo sitio. '
                  'Sin cuadernos y sin sorpresas al cerrar el día.',
                  style: TextStyle(
                    fontSize: 15,
                    height: 1.55,
                    color: Colors.white.withValues(alpha: 0.82),
                  ),
                ),
                const SizedBox(height: 36),
                for (final (icono, texto) in const [
                  (Icons.speed_outlined, 'Cobra rápido, incluso sin internet'),
                  (Icons.inventory_2_outlined, 'Sabes qué tienes y dónde está'),
                  (Icons.insights_outlined, 'Ves tus ganancias reales del día'),
                ]) ...[
                  Row(
                    children: [
                      Container(
                        width: 30,
                        height: 30,
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.13),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Icon(icono, size: 16, color: Colors.white),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          texto,
                          style: TextStyle(
                            fontSize: 13.5,
                            height: 1.4,
                            color: Colors.white.withValues(alpha: 0.9),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                ],
                const Spacer(),
                Text(
                  '© ${DateTime.now().year} Inventtia',
                  style: TextStyle(
                    fontSize: 11.5,
                    color: Colors.white.withValues(alpha: 0.55),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _formulario({required bool compacto}) {
    return Form(
      key: _formKey,
      child: RevealGroup(
        // Tres grupos: qué es esta pantalla, lo que se rellena y lo que se
        // pulsa. Es la unidad en la que se lee un formulario.
        count: 3,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Reveal(index: 0, child: _grupoTitulo(compacto)),
            Reveal(index: 1, child: _grupoCampos()),
            Reveal(index: 2, child: _grupoAcciones()),
          ],
        ),
      ),
    );
  }

  /// Grupo 0: qué es esta pantalla.
  ///
  /// En la tarjeta móvil el título ya va fuera del formulario; el grupo se
  /// queda vacío en vez de duplicarlo.
  Widget _grupoTitulo(bool compacto) {
    if (compacto) return const SizedBox.shrink();
    return const Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Iniciar sesión',
          style: TextStyle(
            fontSize: 26,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.5,
            color: AppColors.textPrimary,
          ),
        ),
        SizedBox(height: 6),
        Text(
          'Usa el correo con el que registraste tu tienda.',
          style: TextStyle(fontSize: 13.5, color: AppColors.textSecondary),
        ),
        SizedBox(height: 28),
      ],
    );
  }

  /// Grupo 1: lo que se rellena.
  Widget _grupoCampos() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text(
          'Email',
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
            color: AppColors.textPrimary,
          ),
        ),
        const SizedBox(height: 6),
        TextFormField(
          controller: _emailController,
          keyboardType: TextInputType.emailAddress,
          textInputAction: TextInputAction.next,
          style: const TextStyle(fontSize: 14.5),
          decoration: _decoracionCampo(
            icono: Icons.alternate_email,
            pista: 'tu@correo.com',
          ),
          validator: (value) {
            if (value == null || value.trim().isEmpty) {
              return 'Ingresa tu email';
            }
            if (!RegExp(
              r'^[^@\s]+@[^@\s]+\.[^@\s]+$',
            ).hasMatch(value.trim())) {
              return 'Ingresa un email válido';
            }
            return null;
          },
        ),
        const SizedBox(height: 18),

        const Text(
          'Contraseña',
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
            color: AppColors.textPrimary,
          ),
        ),
        const SizedBox(height: 6),
        TextFormField(
          controller: _passwordController,
          obscureText: _obscurePassword,
          textInputAction: TextInputAction.done,
          style: const TextStyle(fontSize: 14.5),
          decoration: _decoracionCampo(
            icono: Icons.lock_outline,
            pista: '••••••••',
            sufijo: IconButton(
              // El ojo cambia con un crossfade escalado: sin él, el icono
              // saltaba de glifo entre dos estados que se leen juntos.
              icon: AnimatedSwitcher(
                duration: _movimiento(context, MotionTokens.press),
                transitionBuilder: (hijo, animacion) =>
                    ScaleTransition(scale: animacion, child: hijo),
                child: Icon(
                  _obscurePassword
                      ? Icons.visibility_outlined
                      : Icons.visibility_off_outlined,
                  key: ValueKey(_obscurePassword),
                  size: 19,
                ),
              ),
              color: AppColors.textSecondary,
              tooltip: _obscurePassword ? 'Mostrar' : 'Ocultar',
              onPressed: () =>
                  setState(() => _obscurePassword = !_obscurePassword),
            ),
          ),
          onFieldSubmitted: (_) => _handleLogin(),
          validator: (value) {
            if (value == null || value.isEmpty) {
              return 'Ingresa tu contraseña';
            }
            if (value.length < 6) {
              return 'La contraseña debe tener al menos 6 caracteres';
            }
            return null;
          },
        ),
        const SizedBox(height: 10),

        // En 390 px la fila «Recordarme | ¿Olvidaste?» no cabe: el enlace
        // baja a su propia línea en pantallas estrechas.
        LayoutBuilder(
          builder: (context, constraints) {
            final recordarme = Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: 22,
                  height: 22,
                  child: Checkbox(
                    value: _rememberMe,
                    onChanged: (value) =>
                        setState(() => _rememberMe = value ?? false),
                    activeColor: AppColors.primary,
                    side: const BorderSide(color: AppColors.border, width: 1.4),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(5),
                    ),
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                ),
                const SizedBox(width: 8),
                GestureDetector(
                  onTap: () => setState(() => _rememberMe = !_rememberMe),
                  child: const Text(
                    'Recordarme',
                    style: TextStyle(
                      fontSize: 13,
                      color: AppColors.textSecondary,
                    ),
                  ),
                ),
              ],
            );

            final olvido = TextButton(
              onPressed: () => _showComingSoonDialog('Recuperar contraseña'),
              style: TextButton.styleFrom(
                foregroundColor: AppColors.primary,
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                minimumSize: const Size(0, 32),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                textStyle: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
              child: const Text('¿Olvidaste tu contraseña?'),
            );

            if (constraints.maxWidth < 340) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [recordarme, olvido],
              );
            }
            return Row(
              children: [
                recordarme,
                const Spacer(),
                Flexible(child: olvido),
              ],
            );
          },
        ),
        const SizedBox(height: 16),
        _bannerError(),
      ],
    );
  }

  /// Grupo 2: lo que se pulsa.
  Widget _grupoAcciones() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: 50,
          child: FilledButton(
            onPressed: _isLoading ? null : _handleLogin,
            style: FilledButton.styleFrom(
              backgroundColor: AppColors.primary,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
              textStyle: const TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
              ),
            ),
            // El ancho no se mueve: el `stretch` del formulario ya fija el del
            // botón y el `AnimatedSwitcher` apila la etiqueta y el spinner en
            // el mismo hueco, así que el fondo no salta de tamaño.
            child: AnimatedSwitcher(
              duration: _movimiento(context, MotionTokens.press),
              switchInCurve: MotionCurves.enter,
              switchOutCurve: MotionCurves.exit,
              child: _isLoading
                  ? const SizedBox(
                      key: ValueKey('login-spinner'),
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                        color: Colors.white,
                        strokeWidth: 2,
                      ),
                    )
                  : const Text('Entrar', key: ValueKey('login-etiqueta')),
            ),
          ),
        ),
        const SizedBox(height: 24),

        // Separador con el texto en medio. El texto no se encoge: si la caja
        // es estrecha (tarjeta móvil), los `Divider` desaparecen en vez de
        // empujar la fila fuera del ancho. Antes desbordaba 44 px a 390.
        LayoutBuilder(
          builder: (context, constraints) {
            final etiqueta = Text(
              '¿Todavía no tienes tienda?',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 11.5,
                color: AppColors.textSecondary.withValues(alpha: 0.9),
              ),
            );
            // 220 px cubre el texto a 11.5 px con holgura.
            if (constraints.maxWidth < 260) {
              return Center(child: etiqueta);
            }
            return Row(
              children: [
                const Expanded(child: Divider(color: AppColors.border)),
                Flexible(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: etiqueta,
                  ),
                ),
                const Expanded(child: Divider(color: AppColors.border)),
              ],
            );
          },
        ),
        const SizedBox(height: 16),

        SizedBox(
          height: 48,
          child: OutlinedButton.icon(
            onPressed: () =>
                Navigator.pushNamed(context, '/store-registration'),
            icon: const Icon(Icons.add_business_outlined, size: 18),
            label: const Text('Crear mi tienda'),
            style: OutlinedButton.styleFrom(
              foregroundColor: AppColors.primary,
              side: BorderSide(
                color: AppColors.primary.withValues(alpha: 0.45),
                width: 1.2,
              ),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
              textStyle: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ),
        const SizedBox(height: 20),

        Center(
          child: TextButton.icon(
            onPressed: _showSupportDialog,
            icon: const Icon(Icons.support_agent, size: 16),
            label: const Text('Contactar soporte'),
            style: TextButton.styleFrom(
              foregroundColor: AppColors.textSecondary,
              visualDensity: VisualDensity.compact,
              textStyle: const TextStyle(fontSize: 12.5),
            ),
          ),
        ),
      ],
    );
  }

  /// Banner de error del formulario.
  ///
  /// Vive siempre en el árbol: así `AnimatedSize` tiene un tamaño con el que
  /// animar la entrada (y la salida, si el mensaje se limpia) en vez de
  /// aparecer de golpe y empujar el botón. La sacudida la pone
  /// [SacudidaError] y solo cuando llega un mensaje distinto del anterior.
  Widget _bannerError() {
    final reducido = prefersReducedMotion(context);
    return AnimatedSize(
      duration: reducido ? Duration.zero : MotionTokens.hover,
      curve: MotionCurves.enter,
      alignment: Alignment.topCenter,
      child: AnimatedOpacity(
        opacity: _errorMessage == null ? 0 : 1,
        duration: reducido ? Duration.zero : MotionTokens.hover,
        curve: MotionCurves.enter,
        child: _errorMessage == null
            ? const SizedBox(width: double.infinity, height: 0)
            : SacudidaError(
                golpe: _golpeError,
                child: Container(
                  padding: const EdgeInsets.all(12),
                  margin: const EdgeInsets.only(bottom: 16),
                  decoration: BoxDecoration(
                    color: AppColors.error.withValues(alpha: 0.06),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: AppColors.error.withValues(alpha: 0.25),
                    ),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Icon(
                        Icons.error_outline,
                        color: AppColors.error,
                        size: 18,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          _errorMessage!,
                          style: const TextStyle(
                            color: AppColors.error,
                            fontSize: 12.5,
                            height: 1.45,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
      ),
    );
  }

  InputDecoration _decoracionCampo({
    required IconData icono,
    String? pista,
    Widget? sufijo,
  }) {
    final borde = OutlineInputBorder(
      borderRadius: BorderRadius.circular(10),
      borderSide: const BorderSide(color: AppColors.border),
    );
    return InputDecoration(
      isDense: true,
      hintText: pista,
      hintStyle: const TextStyle(fontSize: 14, color: AppColors.textLight),
      prefixIcon: Icon(icono, size: 19, color: AppColors.textSecondary),
      suffixIcon: sufijo,
      filled: true,
      fillColor: AppColors.surface,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
      border: borde,
      enabledBorder: borde,
      focusedBorder: borde.copyWith(
        borderSide: const BorderSide(color: AppColors.primary, width: 1.6),
      ),
      errorBorder: borde.copyWith(
        borderSide: const BorderSide(color: AppColors.error, width: 1.2),
      ),
      focusedErrorBorder: borde.copyWith(
        borderSide: const BorderSide(color: AppColors.error, width: 1.6),
      ),
    );
  }

  Future<void> _handleLogin() async {
    if (!_formKey.currentState!.validate()) {
      return;
    }

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    FocusScope.of(context).unfocus();

    try {
      // Paso 1: Autenticar con Supabase
      final authResponse = await _authService.signInWithEmailAndPassword(
        email: _emailController.text.trim(),
        password: _passwordController.text,
      );

      if (authResponse.user == null) {
        throw Exception('Authentication failed');
      }

      final user = authResponse.user!;
      final session = authResponse.session!;

      // Limpiar TODO el caché de permisos antes de detectar rol del nuevo usuario
      DrawerMenuService.invalidate();
      _permissionsService.clearAllCache();
      print('🧹 TODO el caché de permisos limpiado para nuevo login');

      // Paso 2: Obtener todos los roles del usuario por tienda
      final rolesByStore = await _permissionsService.getUserRolesByStore();
      print('🔍 Roles por tienda detectados: $rolesByStore');

      // Paso 3: Verificar que tenga acceso a al menos una tienda como admin
      // Filtrar solo roles de admin (gerente, supervisor, almacenero)
      final adminRolesByStore = Map<int, UserRole>.fromEntries(
        rolesByStore.entries.where(
          (entry) =>
              entry.value != UserRole.vendedor && entry.value != UserRole.none,
        ),
      );

      if (adminRolesByStore.isEmpty) {
        await _authService.signOut();
        throw Exception('NO_ADMIN_PRIVILEGES');
      }

      // Usar el primer rol de admin para compatibilidad con código existente
      final defaultStoreId = adminRolesByStore.keys.first;
      final userRole = adminRolesByStore[defaultStoreId]!;
      final roleName = _permissionsService.getRoleName(userRole);
      print(
        '🔍 Rol principal detectado: $roleName ($userRole) en tienda $defaultStoreId',
      );

      // Paso 4: Obtener tiendas del usuario (todas las tiendas donde tiene algún rol)
      List<Map<String, dynamic>> userStores = [];
      final supabase = Supabase.instance.client;

      // Obtener información de todas las tiendas donde el usuario tiene acceso.
      // `estado_onboarding` viaja en el mapa porque es lo que decide si el
      // usuario aterriza en el dashboard o en el checklist de activación: una
      // tienda recién creada está en `borrador` y no debe ver un dashboard de
      // ceros como si ya vendiera.
      //
      // Cuidado: la columna `estado` de `app_dat_tienda` NO es el estado de la
      // tienda, guarda el código de provincia (`'16'`, `'04'`). El estado de
      // onboarding es `estado_onboarding`.
      for (final storeId in adminRolesByStore.keys) {
        try {
          final tiendaData = await supabase
              .from('app_dat_tienda')
              .select('id, denominacion, estado_onboarding')
              .eq('id', storeId)
              .maybeSingle();

          if (tiendaData != null) {
            userStores.add({
              'id_tienda': storeId,
              'app_dat_tienda': tiendaData,
            });
          }
        } catch (e) {
          print('⚠️ Error obteniendo datos de tienda $storeId: $e');
        }
      }

      if (userStores.isEmpty || defaultStoreId == null) {
        await _authService.signOut();
        throw Exception('NO_STORE_ASSIGNED');
      }

      // Estado de onboarding de la tienda por defecto. Si la tienda no está en
      // el mapa (no se pudo leer su fila), se asume `activa`: es el
      // comportamiento de antes de esta fase y no queremos encerrar en un
      // checklist a quien sí puede vender por un fallo de lectura.
      String? estadoOnboardingTiendaPorDefecto;
      for (final store in userStores) {
        if (store['id_tienda'] != defaultStoreId) continue;
        final datosTienda = store['app_dat_tienda'];
        if (datosTienda is Map) {
          estadoOnboardingTiendaPorDefecto = datosTienda['estado_onboarding']
              ?.toString();
        }
        break;
      }
      estadoOnboardingTiendaPorDefecto ??= 'activa';
      final tiendaEnBorrador = estadoOnboardingTiendaPorDefecto == 'borrador';
      print(
        '🏪 Estado de onboarding de la tienda $defaultStoreId: '
        '$estadoOnboardingTiendaPorDefecto',
      );

      // Paso 5: Obtener suscripción activa de la tienda por defecto
      Subscription? activeSubscription;
      try {
        activeSubscription = await _subscriptionService.getActiveSubscription(
          defaultStoreId,
        );
        if (activeSubscription != null) {
          print('✅ Suscripción activa encontrada:');
          print('  - Plan: ${activeSubscription.planDenominacion}');
          print('  - Estado: ${activeSubscription.estadoText}');
          print(
            '  - Vence: ${activeSubscription.fechaFin ?? 'Sin vencimiento'}',
          );
          if (activeSubscription.diasRestantes > 0) {
            print('  - Días restantes: ${activeSubscription.diasRestantes}');
          }
        } else {
          print(
            '⚠️ No se encontró suscripción activa para la tienda $defaultStoreId',
          );
        }
      } catch (e) {
        print('❌ Error obteniendo suscripción: $e');
        // No bloquear el login por error de suscripción
      }

      // Paso 6: Preparar datos para guardar
      final storesForPreferences = userStores
          .map(
            (store) => {
              'id_tienda': store['id_tienda'],
              'denominacion':
                  store['app_dat_tienda']?['denominacion'] ??
                  'Tienda ${store['id_tienda']}',
              'id': store['app_dat_tienda']?['id'] ?? store['id_tienda'],
            },
          )
          .toList();

      // Paso 7: Guardar datos del usuario
      await _userPreferencesService.saveUserData(
        userId: user.id,
        email: user.email ?? _emailController.text.trim(),
        accessToken: session.accessToken,
        adminName: user.userMetadata?['full_name'] ?? user.email?.split('@')[0],
        adminRole: roleName,
        idTienda: defaultStoreId,
        userStores: storesForPreferences,
        tokenExpiresAt: session.expiresAt,
      );

      // Paso 7b: Guardar roles por tienda
      final rolesForStorage = <int, String>{};
      for (final entry in adminRolesByStore.entries) {
        rolesForStorage[entry.key] = _permissionsService.getRoleName(
          entry.value,
        );
      }
      await _userPreferencesService.saveUserRolesByStore(rolesForStorage);
      await _permissionsService.initializeSessionPermissions();
      print('💾 Roles por tienda guardados: $rolesForStorage');

      print('✅ Usuario autenticado:');
      print('  - ID: ${user.id}');
      print('  - Email: ${user.email}');
      print('  - Rol principal: $roleName');
      print('  - Tienda principal: $defaultStoreId');
      print('  - Total tiendas: ${userStores.length}');
      print('  - Roles por tienda: $rolesForStorage');

      // Save credentials if user marked "Remember me"
      if (_rememberMe) {
        await _userPreferencesService.saveCredentials(
          _emailController.text.trim(),
          _passwordController.text,
        );
      } else {
        await _userPreferencesService.clearSavedCredentials();
      }

      print('✅ Login exitoso como $roleName');

      // Verificar actualizaciones obligatorias antes de navegar al dashboard
      if (mounted) {
        await _checkAndShowMandatoryUpdate();
      }

      // Verificar suscripción antes de navegar al dashboard
      if (mounted) {
        final hasActiveSubscription = await _subscriptionGuard
            .hasActiveSubscription(forceRefresh: true);

        // Guardar datos de suscripción si existe
        if (activeSubscription != null) {
          await _userPreferencesService.saveSubscriptionData(
            subscriptionId: activeSubscription.id,
            state: activeSubscription.estado,
            planId: activeSubscription.idPlan,
            planName: activeSubscription.planDenominacion ?? 'Plan desconocido',
            startDate: activeSubscription.fechaInicio,
            endDate: activeSubscription.fechaFin,
            features: activeSubscription.planFuncionesHabilitadas,
          );
          print('💾 Datos de suscripción guardados en preferencias');
        }

        await DrawerMenuService.prepare();
        if (!mounted) return;

        // Si hay múltiples tiendas, mostrar pantalla de selección
        if (userStores.length > 1) {
          print('🏪 Múltiples tiendas detectadas - Mostrando selector');
          Navigator.pushReplacementNamed(
            context,
            '/store-selection',
            arguments: {'stores': userStores, 'defaultStoreId': defaultStoreId},
          );
        } else if (hasActiveSubscription) {
          print('✅ Suscripción válida - Navegando al dashboard');

          // Verificar si la suscripción está próxima a vencer
          await _checkAndShowSubscriptionWarning(defaultStoreId);

          // Si es usuario HR puro, ir al dashboard HR
          if (userRole == UserRole.recursosHumanos && mounted) {
            print('✅ Usuario Recursos Humanos - navegando a HR dashboard');
            Navigator.pushReplacementNamed(context, '/hr-dashboard');
            return;
          }

          // Tienda en borrador: **también** al dashboard.
          //
          // Antes se mandaba a `/activacion`, una pantalla completa sin salida:
          // el cliente aterrizaba en un checklist a pantalla completa, sin
          // dashboard y sin más forma de salir que volver a iniciar sesión. Eso
          // convertía la ayuda en un muro.
          //
          // Ahora el destino es siempre el dashboard y el checklist vive en una
          // burbuja flotante abajo a la derecha (`OnboardingBurbuja`), que se
          // cierra y se reabre sin perder nada. `tiendaEnBorrador` se sigue
          // calculando porque el dashboard no necesita saberlo: la burbuja
          // consulta el estado por su cuenta y se oculta sola si la tienda ya
          // está activa.
          Navigator.pushReplacementNamed(context, '/dashboard');
        } else {
          print(
            '⚠️ Sin suscripción activa - Navegando a detalles de suscripción',
          );

          // Mostrar mensaje informativo
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(_subscriptionGuard.getSubscriptionStatusMessage()),
              backgroundColor: _subscriptionGuard.getSubscriptionStatusColor(),
              duration: const Duration(seconds: 5),
            ),
          );

          // Navegar a detalles de suscripción
          Navigator.pushReplacementNamed(context, '/subscription-detail');
        }
      }
    } catch (e) {
      print('❌ Login error: $e');
      final mensaje = _mensajeDeError(e);
      setState(() {
        // Un mensaje distinto es un aviso nuevo: incrementa el golpe y el
        // banner se sacude **una** vez. Repetir el mismo error no lo mueve.
        if (mensaje != _errorMessage) _golpeError++;
        _errorMessage = mensaje;
        _isLoading = false;
      });
    }
  }

  /// Traduce el fallo del login al texto que ve el usuario.
  String _mensajeDeError(Object e) {
    if (e.toString().contains('NO_SUPERVISOR_PRIVILEGES')) {
      return 'Esta es la app de administración. Los vendedores deben usar la app de ventas.';
    }
    if (e.toString().contains('NO_ADMIN_PRIVILEGES')) {
      return 'No tienes permisos de administrador. Solo gerentes, supervisores, auditores y almaceneros pueden acceder.';
    }
    if (e.toString().contains('NO_STORE_ASSIGNED')) {
      return 'Tu usuario no tiene una tienda asignada. Contacta al administrador.';
    }
    if (e.toString().contains('Invalid login credentials')) {
      return 'Credenciales inválidas. Verifica tu email y contraseña.';
    }
    if (e.toString().contains('Email not confirmed')) {
      return 'Email no confirmado. Revisa tu bandeja de entrada.';
    }
    if (e.toString().contains('Too many requests')) {
      return 'Demasiados intentos. Intenta de nuevo más tarde.';
    }
    return 'Error de conexión. Verifica tu internet e intenta de nuevo.';
  }

  void _showSupportDialog() {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.support_agent, color: AppColors.primary),
            SizedBox(width: 8),
            Text('Contactar Soporte'),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Nuestro equipo de soporte está disponible para ayudarte:',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w500),
            ),
            const SizedBox(height: 20),

            // Teléfono
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppColors.primary.withOpacity(0.1),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: AppColors.primary.withOpacity(0.3)),
              ),
              child: Row(
                children: [
                  const Icon(Icons.phone, color: AppColors.primary),
                  const SizedBox(width: 12),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Teléfono - Via Whatsapp',
                        style: TextStyle(
                          fontSize: 12,
                          color: AppColors.textSecondary,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '+53 53765120',
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                          color: AppColors.textPrimary,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),

            // Email
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppColors.primary.withOpacity(0.1),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: AppColors.primary.withOpacity(0.3)),
              ),
              child: Row(
                children: [
                  const Icon(Icons.email, color: AppColors.primary),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Email',
                          style: TextStyle(
                            fontSize: 12,
                            color: AppColors.textSecondary,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'soporteinventtia@gmail.com',
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                            color: AppColors.textPrimary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),

            const Text(
              'Horarios de atención: Lunes a Viernes de 9:00 AM a 6:00 PM',
              style: TextStyle(
                fontSize: 12,
                color: AppColors.textSecondary,
                fontStyle: FontStyle.italic,
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cerrar'),
          ),
        ],
      ),
    );
  }

  void _showComingSoonDialog(String feature) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(feature),
        content: const Text('Esta funcionalidad se implementará próximamente.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  /// Verificar si la suscripción está próxima a vencer y mostrar diálogo de advertencia
  Future<void> _checkAndShowSubscriptionWarning(int idTienda) async {
    try {
      print('⏰ Verificando expiración de suscripción...');

      final expirationInfo = await _subscriptionService
          .checkSubscriptionExpiration(idTienda);

      if (expirationInfo != null && mounted) {
        final diasRestantes = expirationInfo['diasRestantes'] as int;
        final fechaFin = expirationInfo['fechaFin'] as DateTime;
        final planNombre = expirationInfo['planNombre'] as String;
        final estado = expirationInfo['estado'] as String;

        print('⚠️ Suscripción próxima a vencer: $diasRestantes días restantes');

        // Obtener información de la tienda
        String nombreTienda = 'Tu tienda';

        try {
          final tiendaData = await Supabase.instance.client
              .from('app_dat_tienda')
              .select('denominacion')
              .eq('id', idTienda)
              .single();
          nombreTienda = tiendaData['denominacion'] ?? nombreTienda;
        } catch (e) {
          print('⚠️ No se pudo obtener nombre de tienda: $e');
        }

        final dateFormat = DateFormat('dd/MM/yyyy');

        // Mostrar diálogo de advertencia
        await showDialog(
          context: context,
          barrierDismissible: false,
          builder: (context) => AlertDialog(
            title: Row(
              children: [
                Icon(
                  Icons.warning_amber_rounded,
                  color: diasRestantes == 0 ? AppColors.error : Colors.orange,
                  size: 28,
                ),
                const SizedBox(width: 12),
                const Expanded(
                  child: Text(
                    '⚠️ Suscripción Próxima a Vencer',
                    style: TextStyle(fontSize: 18),
                  ),
                ),
              ],
            ),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: diasRestantes == 0
                          ? AppColors.error.withOpacity(0.1)
                          : Colors.orange.shade50,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: diasRestantes == 0
                            ? AppColors.error.withOpacity(0.3)
                            : Colors.orange.shade200,
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          diasRestantes == 0
                              ? '¡Tu suscripción vence HOY!'
                              : diasRestantes == 1
                              ? '¡Tu suscripción vence MAÑANA!'
                              : 'Tu suscripción vence en $diasRestantes días',
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 16,
                            color: diasRestantes == 0
                                ? AppColors.error
                                : Colors.orange.shade700,
                          ),
                        ),
                        const SizedBox(height: 8),
                        const Divider(),
                        const SizedBox(height: 8),
                        _buildInfoRow('🏪 Tienda:', nombreTienda),
                        const SizedBox(height: 6),
                        _buildInfoRow('📦 Plan:', planNombre),
                        const SizedBox(height: 6),
                        _buildInfoRow('📊 Estado:', estado),
                        const SizedBox(height: 6),
                        _buildInfoRow(
                          '📅 Fecha de vencimiento:',
                          dateFormat.format(fechaFin),
                        ),
                        const SizedBox(height: 6),
                        _buildInfoRow(
                          '⏰ Días restantes:',
                          diasRestantes == 0
                              ? 'Vence hoy'
                              : '$diasRestantes días',
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    'Por favor, renueva tu suscripción para continuar disfrutando de todos los servicios sin interrupciones.',
                    style: TextStyle(
                      fontSize: 14,
                      color: AppColors.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('Entendido'),
              ),
              ElevatedButton(
                onPressed: () {
                  Navigator.of(context).pop();
                  // Navegar a la pantalla de suscripción
                  Navigator.of(context).pushNamed('/subscription-detail');
                },
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.primary,
                  foregroundColor: Colors.white,
                ),
                child: const Text('Ver Suscripción'),
              ),
            ],
          ),
        );
      } else {
        print('✅ Suscripción no requiere advertencia');
      }
    } catch (e) {
      print('❌ Error verificando expiración de suscripción: $e');
      // No mostrar error al usuario, solo log
    }
  }

  /// Verificar si hay actualizaciones obligatorias y mostrar diálogo si es necesario
  Future<void> _checkAndShowMandatoryUpdate() async {
    try {
      print('🔍 Verificando actualizaciones obligatorias...');

      final updateInfo = await UpdateService.checkForUpdates();

      if (updateInfo['hay_actualizacion'] == true && mounted) {
        final isObligatory = updateInfo['obligatoria'] == true;

        if (isObligatory) {
          print('⚠️ Actualización obligatoria detectada');

          // Mostrar diálogo de actualización obligatoria (no se puede cerrar)
          await showDialog(
            context: context,
            barrierDismissible: false,
            builder: (context) => UpdateDialog(updateInfo: updateInfo),
          );

          // Si el usuario descargó, no continuar con el login
          // El diálogo no permite cerrar sin actualizar
        } else {
          print('ℹ️ Actualización opcional disponible');
          // Para actualizaciones opcionales, mostrar pero permitir continuar
          if (mounted) {
            await showDialog(
              context: context,
              builder: (context) => UpdateDialog(updateInfo: updateInfo),
            );
          }
        }
      } else {
        print('✅ Aplicación está actualizada');
      }
    } catch (e) {
      print('❌ Error verificando actualizaciones: $e');
      // No bloquear el login si hay error al verificar actualizaciones
    }
  }

  Widget _buildInfoRow(String label, String value) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
        ),
        const SizedBox(width: 8),
        Expanded(child: Text(value, style: const TextStyle(fontSize: 13))),
      ],
    );
  }
}

/// Duración efectiva de un cambio de estado: cero si el sistema pide reducir
/// movimiento.
///
/// Los implicit de esta pantalla (`AnimatedSwitcher`, `AnimatedSize`,
/// `AnimatedOpacity`) no pasan por el kit, así que la preferencia se consulta
/// aquí. Se queda en `Duration.zero` y no en «no montar el widget»: el estado
/// final es el mismo y no hay que duplicar el árbol.
Duration _movimiento(BuildContext context, Duration token) =>
    prefersReducedMotion(context) ? Duration.zero : token;

/// Entrada del panel de marca del login: fade y 12 px desde la izquierda.
///
/// No es un `Reveal` porque el panel no forma parte del escalonado del
/// formulario (arranca a la vez que él, no después) y su recorrido es
/// horizontal, no la subida de 8 px del kit. Con movimiento reducido pinta el
/// hijo tal cual, sin un solo `Opacity` intermedio.
class EntradaMarca extends StatelessWidget {
  const EntradaMarca({super.key, required this.child});

  final Widget child;

  /// Desplazamiento inicial: 12 px a la izquierda de su sitio.
  static const Offset _desde = Offset(-12, 0);

  @override
  Widget build(BuildContext context) {
    if (prefersReducedMotion(context)) return child;
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0, end: 1),
      duration: MotionTokens.brand,
      curve: MotionCurves.enter,
      child: child,
      // `Opacity` + `Transform`: ninguno toca el layout del panel vecino.
      builder: (context, t, hijo) => Opacity(
        opacity: t,
        child: Transform.translate(offset: _desde * (1 - t), child: hijo),
      ),
    );
  }
}

/// Saca el hijo de su sitio **una** vez cada vez que cambia [golpe].
///
/// Es lo que usa el banner de error del login: repetir el mismo mensaje en cada
/// rebuild no debe moverlo. Cuatro ciclos de 6 px, `MotionTokens.shake`, y
/// termina exactamente donde empezó. Con movimiento reducido se queda quieto.
class SacudidaError extends StatefulWidget {
  const SacudidaError({super.key, required this.golpe, required this.child});

  /// Identidad del aviso. Un valor distinto del anterior dispara una sacudida;
  /// el mismo valor reconstruido, ninguna.
  final int golpe;

  final Widget child;

  @override
  State<SacudidaError> createState() => _SacudidaErrorState();
}

class _SacudidaErrorState extends State<SacudidaError>
    with SingleTickerProviderStateMixin {
  /// Amplitud del vaivén y número de ciclos completos.
  static const double _amplitud = 6;
  static const int _ciclos = 4;

  late final AnimationController _controlador;
  bool _reducido = false;

  @override
  void initState() {
    super.initState();
    _controlador = AnimationController(
      vsync: this,
      duration: MotionTokens.shake,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // `MediaQuery` no está disponible en `initState` y esto se consulta al
    // decidir si un golpe nuevo arranca; con la preferencia activa no arranca.
    _reducido = prefersReducedMotion(context);
  }

  @override
  void didUpdateWidget(SacudidaError oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.golpe != widget.golpe && !_reducido) {
      _controlador.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _controlador.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_reducido) return widget.child;
    return AnimatedBuilder(
      animation: _controlador,
      child: widget.child,
      builder: (context, hijo) => Transform.translate(
        offset: Offset(_desplazamiento(), 0),
        child: hijo,
      ),
    );
  }

  /// Un seno de `_ciclos` vueltas: empieza en 0, cruza a los dos lados y
  /// aterriza en 0. Nada de irse a la deriva al terminar.
  double _desplazamiento() {
    if (!_controlador.isAnimating) return 0;
    return _amplitud * math.sin(_ciclos * 2 * math.pi * _controlador.value);
  }
}
