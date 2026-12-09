import 'package:flutter/material.dart';

import 'tutorial_guiado.dart';

/// ============================================================================
///  Pasos del tutorial guiado de "Notificación a Clientes".
///
///  Se reutiliza el motor que ya usan el registro de tienda y las compras
///  (`mostrarTutorialGuiado`): velo, recorte sobre el widget real y tarjeta
///  flotante. Aquí sólo se decide QUÉ se cuenta y en qué orden.
///
///  REGLA QUE SIGUE EL TEXTO
///    Cada paso responde a la pregunta que se hace alguien que abre la pantalla
///    por primera vez y no sabe qué es un "bot" ni por qué un envío no sale:
///    qué es esto, qué necesito para que funcione, qué pasa si se cae, y dónde
///    miro si algo salió mal. Nada de nombres de estados internos.
///
///  REGLA QUE SIGUE LA LISTA
///    Un paso cuya clave no está montada se salta solo (lo hace el motor), así
///    que se pueden incluir pasos condicionales sin miedo: si no hay bots, el
///    paso del bot explica cómo crear el primero en vez de señalar una tarjeta
///    que no existe.
/// ============================================================================
List<PasoGuiado> pasosTutorialWapi({
  required GlobalKey kBots,
  required GlobalKey kEnvio,
  required GlobalKey kProgramacion,
  required GlobalKey kAgotado,
  required GlobalKey kHistorial,
  required bool haySesiones,
  required bool hayProgramacion,
  required bool hayAgotadoDisponible,
}) {
  return [
    PasoTutorialWapi(
      clave: kBots,
      titulo: haySesiones ? 'Este es tu bot de WhatsApp' : 'Primero, un bot',
      icono: Icons.smart_toy_outlined,
      texto: haySesiones
          ? 'Todos los mensajes salen desde el número que vincules aquí. Si el '
              'punto está verde, el bot puede enviar. Si está en ámbar o rojo, '
              'pulsa "Reconectar": no hay que escanear nada de nuevo.'
          : 'Un bot es el número de WhatsApp del negocio. Crea uno, escanea el '
              'código QR con el teléfono y ya puedes difundir. Tarda menos de un '
              'minuto y no necesitas otra app.',
    ),
    PasoTutorialWapi(
      clave: kEnvio,
      titulo: 'Difunde tu catálogo ahora',
      icono: Icons.send_outlined,
      texto:
          'Elige productos y a quién enviarlos. Antes de salir te enseñamos '
          'cuántos mensajes son y cuánto van a tardar: no se envía nada sin que '
          'lo confirmes. Entre mensaje y mensaje hay una pausa para que WhatsApp '
          'no bloquee el número.',
    ),
    PasoTutorialWapi(
      clave: kProgramacion,
      titulo: hayProgramacion
          ? 'Tu envío automático'
          : 'Programa el envío diario',
      icono: Icons.schedule_outlined,
      texto: hayProgramacion
          ? 'A esta hora, todos los días, se manda la lista de productos sola. '
              'El interruptor de la derecha la enciende y la apaga sin borrar la '
              'configuración: puedes apagarla un día y volver a encenderla.'
          : 'Elige una hora y el bot manda la lista de productos todos los días. '
              'Si la tienda está cerrada o el bot se cae, el envío se reintenta '
              'solo; no tienes que estar pendiente.',
    ),
    if (hayAgotadoDisponible)
      PasoTutorialWapi(
        clave: kAgotado,
        titulo: 'Avisa cuando algo se agota',
        icono: Icons.notifications_active_outlined,
        texto:
            'Cuando un producto llega a 0, el bot avisa a los grupos que elijas. '
            'Hay una espera entre avisos para no repetir el mismo producto todo '
            'el rato.',
      ),
    PasoTutorialWapi(
      clave: kHistorial,
      titulo: 'Aquí ves qué pasó de verdad',
      icono: Icons.history,
      texto:
          'Cada envío aparece con cuántos mensajes salieron y cuántos no. Si algo '
          'falló, la tarjeta te dice si basta con reintentar o si primero hay que '
          'reconectar el bot. Nunca se reenvía solo al azar: los mensajes ya '
          'entregados no se repiten.',
    ),
  ];
}

/// Alias local del paso del motor, para que la firma de arriba se lea sin
/// arrastrar el nombre genérico `PasoGuiado` por toda la pantalla.
typedef PasoTutorialWapi = PasoGuiado;
