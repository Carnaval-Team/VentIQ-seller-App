// Guardado de un texto exportable (JSONL de telemetría) en la plataforma que toque.
//
// En móvil/escritorio escribe un archivo; en web dispara una descarga del
// navegador, porque ahí no hay sistema de archivos.
export 'net_export_io.dart' if (dart.library.html) 'net_export_web.dart';
