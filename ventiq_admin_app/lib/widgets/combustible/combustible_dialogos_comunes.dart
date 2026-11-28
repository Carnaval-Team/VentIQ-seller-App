/// Piezas compartidas por los diálogos de acción del isotanque (fase 6).
///
/// Solo presentación con los componentes que ya existen (`panelCompras`,
/// `avisoCompras`, `cifraCompra`, `AppColors`): ni colores ni radios nuevos.
library;

import 'package:flutter/material.dart';

import '../../config/app_colors.dart';
import '../../models/combustible.dart';
import '../../screens/compras/compras_widgets.dart';
import '../../utils/formato_combustible.dart';

/// Ancho máximo de los formularios de acción; en móvil el `AlertDialog` los
/// encoge solo.
const double combustibleAnchoFormulario = 460;

/// Decoración común de los campos de estos diálogos.
InputDecoration combustibleCampo({
  required String etiqueta,
  String? ayuda,
  String? error,
  String? sufijo,
  String? pista,
}) {
  return InputDecoration(
    labelText: etiqueta,
    hintText: pista,
    helperText: ayuda,
    helperMaxLines: 4,
    errorText: error,
    errorMaxLines: 3,
    suffixText: sufijo,
    isDense: true,
    border: const OutlineInputBorder(),
  );
}

/// Recuadro de error del formulario (no cierra el diálogo: el usuario corrige y
/// reintenta con la misma clave de idempotencia).
Widget combustibleError(String mensaje) {
  return Container(
    width: double.infinity,
    margin: const EdgeInsets.only(bottom: 12),
    padding: const EdgeInsets.all(10),
    decoration: BoxDecoration(
      color: AppColors.error.withValues(alpha: 0.08),
      borderRadius: BorderRadius.circular(8),
      border: Border.all(color: AppColors.error.withValues(alpha: 0.35)),
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Icon(Icons.error_outline, size: 18, color: AppColors.error),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            mensaje,
            style: const TextStyle(
              fontSize: 13,
              height: 1.35,
              color: AppColors.error,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
      ],
    ),
  );
}

/// Botón de confirmación con estado «en curso»: nunca deja enviar dos veces.
Widget combustibleBotonConfirmar({
  required String etiqueta,
  required VoidCallback? onPressed,
  required bool enCurso,
}) {
  return FilledButton(
    onPressed: enCurso ? null : onPressed,
    child: enCurso
        ? const SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
          )
        : Text(etiqueta),
  );
}

/// Dato en solo lectura, con la misma jerarquía que una etiqueta de campo.
///
/// Se usa para lo que el usuario no elige (el motivo de la merma, el isotanque
/// cuando solo hay uno): un `TextField` deshabilitado promete un campo editable
/// que no lo es.
Widget datoSoloLecturaCombustible(
  String etiqueta,
  String valor, {
  String? ayuda,
}) {
  return Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        etiqueta,
        style: const TextStyle(fontSize: 12, color: AppColors.textSecondary),
      ),
      const SizedBox(height: 2),
      Text(
        valor,
        style: const TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w600,
          color: AppColors.textPrimary,
        ),
      ),
      if (ayuda != null) ...[
        const SizedBox(height: 2),
        Text(
          ayuda,
          style: const TextStyle(
            fontSize: 11,
            height: 1.3,
            color: AppColors.textSecondary,
          ),
        ),
      ],
    ],
  );
}

/// Diálogo para elegir el isotanque cuando el producto tiene más de uno.
///
/// Devuelve el nombre elegido o `null` si se canceló.
Future<String?> elegirIsotanqueCombustible({
  required BuildContext context,
  required List<CombustibleIsotanque> isotanques,
  required String producto,
  required String unidad,
  String? titulo,
}) {
  return showDialog<String>(
    context: context,
    builder: (context) {
      return AlertDialog(
        title: Text(titulo ?? '¿Qué isotanque?'),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: combustibleAnchoFormulario),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              textoMetaCompras(producto),
              const SizedBox(height: 8),
              for (final isotanque in isotanques)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(
                    Icons.local_gas_station_outlined,
                    size: 20,
                    color: AppColors.textSecondary,
                  ),
                  title: Text(
                    isotanque.isotanque,
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: AppColors.textPrimary,
                    ),
                  ),
                  subtitle: Text(
                    'Existencia ${formatearCantidadCombustible(isotanque.existenciaTeorica, unidad)}',
                    style: const TextStyle(
                      fontSize: 12,
                      color: AppColors.textSecondary,
                    ),
                  ),
                  trailing: const Icon(Icons.chevron_right, size: 18),
                  onTap: () => Navigator.of(context).pop(isotanque.isotanque),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancelar'),
          ),
        ],
      );
    },
  );
}