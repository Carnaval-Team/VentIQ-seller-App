import 'package:supabase_flutter/supabase_flutter.dart';

/// ¿El error significa que esa RPC **no existe** en este proyecto?
///
/// PostgREST contesta `PGRST202` («Could not find the function ... in the schema
/// cache») y PostgreSQL `42883` cuando la función no está: es el caso de un
/// cliente nuevo contra una base sin las migraciones (p. ej. una web en release
/// apuntando a main antes del pase).
///
/// **Solo** eso cuenta como «no disponible». Un `42501` (permisos), un timeout o
/// un error de red no deben degradarse a la versión antigua en silencio: si el
/// servidor está caído o el rol no puede, hay que verlo, no cobrar el precio
/// general calladamente.
bool esRpcNoDisponible(Object error) {
  if (error is PostgrestException) {
    final codigo = error.code ?? '';
    if (codigo == 'PGRST202' || codigo == '42883') return true;
    final mensaje = error.message.toLowerCase();
    if (mensaje.contains('could not find the function')) return true;
    if (mensaje.contains('function') && mensaje.contains('does not exist')) {
      return true;
    }
    return false;
  }
  final texto = error.toString().toLowerCase();
  return texto.contains('could not find the function') ||
      texto.contains('does not exist');
}
