// Selección del cliente HTTP de la plataforma.
//
// `dart:io` solo existe en móvil/escritorio; en web el cliente es el de
// `package:http`. El resto de la app importa este archivo y no le importa en
// qué plataforma corre.
export 'net_platform_client_stub.dart'
    if (dart.library.io) 'net_platform_client_io.dart';
