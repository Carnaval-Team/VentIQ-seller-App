/// Compatibilidad: la liquidación FDI es ahora una vista independiente.
///
/// Preferir `screens/fondo_inversion/fdi_liquidacion_screen.dart`.
library;

export '../screens/fondo_inversion/fdi_liquidacion_screen.dart'
    show FdiLiquidacionScreen;

import '../screens/fondo_inversion/fdi_liquidacion_screen.dart';

/// Nombre histórico del diálogo. Misma pantalla.
typedef FdiLiquidacionDialog = FdiLiquidacionScreen;
