import 'dart:convert';
import 'dart:html' as html;

/// En web no hay sistema de archivos: se descarga el archivo desde el navegador.
///
/// Devuelve una descripción legible del destino, que es lo que se le enseña al
/// usuario en el SnackBar.
Future<String?> guardarTexto({
  required String nombre,
  required String contenido,
  String? directorio,
}) async {
  final html.Blob blob = html.Blob(
    <Object>[utf8.encode(contenido)],
    'application/x-ndjson',
  );
  final String url = html.Url.createObjectUrlFromBlob(blob);
  final html.AnchorElement enlace =
      html.AnchorElement(href: url)
        ..download = nombre
        ..style.display = 'none';

  html.document.body?.children.add(enlace);
  enlace.click();
  enlace.remove();
  // No se revoca en el acto: algunos navegadores cancelan la descarga si la URL
  // desaparece antes de que arranque.
  Future<void>.delayed(
    const Duration(seconds: 5),
    () => html.Url.revokeObjectUrl(url),
  );

  return 'descarga del navegador ($nombre)';
}
