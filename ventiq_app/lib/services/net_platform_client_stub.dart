import 'package:http/http.dart' as http;

/// Implementación para web (o cualquier plataforma sin `dart:io`).
///
/// En web no se puede fijar proxy ni tiempo de conexión a nivel de socket: eso
/// lo hace el navegador. El proxy de 2G solo aplica al emulador/móvil.
http.Client crearClientePlataforma({String? proxy}) => http.Client();
