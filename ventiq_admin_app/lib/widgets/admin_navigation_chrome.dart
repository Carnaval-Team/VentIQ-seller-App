import 'package:flutter/material.dart';

import 'admin_bottom_navigation.dart';

/// Umbral de escritorio: sin barra inferior (AGENTS.md / densidad admin web).
const double kAdminDesktopMinWidth = 1100;

/// Regreso siempre disponible: `pop` si hay pila; si no, al dashboard.
///
/// Usar en pantallas secundarias (drawer / push) que no montan
/// [AdminBottomNavigation], para que no queden sin salida.
class AdminBackButton extends StatelessWidget {
  const AdminBackButton({super.key, this.color = Colors.white});

  final Color? color;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      icon: Icon(Icons.arrow_back, color: color),
      tooltip: MaterialLocalizations.of(context).backButtonTooltip,
      onPressed: () => adminNavigateBack(context),
    );
  }
}

/// Sale de la pantalla actual o vuelve al dashboard si no hay pila.
void adminNavigateBack(BuildContext context) {
  final navigator = Navigator.of(context);
  if (navigator.canPop()) {
    navigator.pop();
    return;
  }
  navigator.pushNamedAndRemoveUntil('/dashboard', (_) => false);
}

/// Acciones de AppBar secundario: las del caller + menú lateral (endDrawer).
List<Widget> adminSecondaryActions({
  List<Widget> actions = const [],
  bool showEndDrawerButton = true,
}) {
  return [
    ...actions,
    if (showEndDrawerButton) const EndDrawerButton(),
  ];
}

/// Barra inferior solo en móvil/tablet; en escritorio (≥ [kAdminDesktopMinWidth]) null.
Widget? adminBottomNavIfCompact(
  BuildContext context, {
  String? currentRoute,
  int? currentIndex,
}) {
  if (MediaQuery.sizeOf(context).width >= kAdminDesktopMinWidth) {
    return null;
  }
  return AdminBottomNavigation(
    currentRoute: currentRoute,
    currentIndex: currentIndex,
  );
}
