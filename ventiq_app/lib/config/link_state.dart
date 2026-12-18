/// Decide si la app considera que hay internet.
///
/// Existe separado de `ConnectivityService` para poder probarlo sin red. La
/// regla importante es la histéresis: en 2G una sonda de 8 s falla con la red
/// perfectamente viva, y declarar "sin conexión" por un fallo aislado expulsa al
/// vendedor al modo offline en mitad de una venta.
class EvaluadorEnlace {
  EvaluadorEnlace({this.fallosParaCaer = 2, this.margenExitoEnIntervalos = 2});

  /// Fallos consecutivos necesarios para declarar caída.
  final int fallosParaCaer;

  /// Si una petición real de la app funcionó hace menos que
  /// `intervalo × margenExitoEnIntervalos`, la red se considera viva aunque la
  /// sonda falle.
  final int margenExitoEnIntervalos;

  int _fallos = 0;
  bool _conectado = true;

  bool get conectado => _conectado;
  int get fallosConsecutivos => _fallos;

  /// Evalúa una observación y devuelve `true` si el estado cambió.
  ///
  /// [hayEnlace] es lo que dice el sistema operativo (Wi-Fi/móvil presentes).
  /// [sondaOk] es el resultado de la petición de prueba; se ignora si no hay
  /// enlace.
  bool evaluar({
    required bool hayEnlace,
    required bool sondaOk,
    required DateTime ahora,
    required Duration intervalo,
    DateTime? ultimoExitoApp,
  }) {
    final bool antes = _conectado;

    if (!hayEnlace) {
      // Sin interfaz no hay nada que discutir: caída inmediata.
      _fallos = fallosParaCaer;
      _conectado = false;
      return antes != _conectado;
    }

    if (sondaOk) {
      _fallos = 0;
      _conectado = true;
      return antes != _conectado;
    }

    _fallos++;

    final bool exitoReciente =
        ultimoExitoApp != null &&
        ahora.difference(ultimoExitoApp) <
            intervalo * margenExitoEnIntervalos;
    if (exitoReciente) {
      // La sonda no llegó, pero la app acaba de hablar con el servidor: no se
      // declara caída. Esto es lo que evita el flip a offline en 2G.
      return false;
    }

    if (_fallos >= fallosParaCaer) {
      _conectado = false;
    }
    return antes != _conectado;
  }

  void reiniciar() {
    _fallos = 0;
    _conectado = true;
  }
}
