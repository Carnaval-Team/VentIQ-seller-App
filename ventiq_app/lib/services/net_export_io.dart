import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:path_provider/path_provider.dart';

/// Guarda un texto exportable y devuelve una descripción del destino.
///
/// En Android/iOS se abre el selector del sistema («Guardar en…»), que por
/// defecto ofrece Descargas y permite elegir Documentos: es la única forma de
/// dejar el archivo donde el usuario pueda verlo sin root ni cable. El
/// directorio de soporte de la app (`/data/data/.../files`) no se puede abrir
/// desde un explorador de archivos, y ese era el problema.
///
/// [directorio] existe para los tests: si viene, se escribe ahí y no se abre
/// ningún diálogo.
Future<String?> guardarTexto({
  required String nombre,
  required String contenido,
  String? directorio,
}) async {
  final Uint8List bytes = Uint8List.fromList(utf8.encode(contenido));

  if (directorio != null) {
    return _escribirEnCarpeta(nombre, bytes, directorio);
  }

  if (Platform.isAndroid || Platform.isIOS) {
    // `null` = el usuario canceló el selector. En Android/iOS file_picker
    // escribe los bytes en el destino elegido; en escritorio devuelve la ruta.
    final String? elegido = await FilePicker.platform.saveFile(
      dialogTitle: 'Guardar telemetría de red',
      fileName: nombre,
      // `.jsonl` no tiene MIME registrado: con FileType.custom algunos
      // selectores lo esconden. `any` muestra todo y el nombre lleva la
      // extensión.
      type: FileType.any,
      bytes: bytes,
    );
    if (elegido == null) return null;
    return 'el destino que elegiste (Descargas o Documentos)';
  }

  // Escritorio: carpeta de soporte de la app; la ruta se muestra al usuario.
  final Directory soporte = await getApplicationSupportDirectory();
  return _escribirEnCarpeta(nombre, bytes, soporte.path);
}

Future<String> _escribirEnCarpeta(
  String nombre,
  Uint8List bytes,
  String ruta,
) async {
  final Directory dir = Directory(ruta);
  if (!dir.existsSync()) {
    dir.createSync(recursive: true);
  }

  final File archivo = File('${dir.path}${Platform.pathSeparator}$nombre');
  await archivo.writeAsBytes(bytes, flush: true);
  return archivo.path;
}
