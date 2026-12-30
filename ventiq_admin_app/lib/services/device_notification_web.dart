import 'dart:html' as html;

Future<void> pedirPermisoNotificacionWeb() async {
  if (!html.Notification.supported) return;
  if (html.Notification.permission == 'default') {
    await html.Notification.requestPermission();
  }
}

Future<void> mostrarNotificacionWeb({
  required String titulo,
  required String mensaje,
}) async {
  if (!html.Notification.supported) return;
  if (html.Notification.permission != 'granted') {
    await pedirPermisoNotificacionWeb();
  }
  if (html.Notification.permission != 'granted') return;
  html.Notification(titulo, body: mensaje);
}
