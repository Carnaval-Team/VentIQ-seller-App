/// URL de miniatura para una foto de producto.
///
/// Supabase Storage sirve la imagen **transformada** por
/// `/storage/v1/render/image/public/...` cuando el add-on de transformaciones
/// está activo. Una foto de producto guardada como PNG de captura de pantalla
/// pesa cientos de KB; la misma a 96 px y calidad 60 baja a decenas.
///
/// Es una función pura y sin dependencias a propósito: la usan las listas (que
/// se construyen decenas de veces por pantalla) y se prueba sin red.
///
/// Si la URL no es de Supabase Storage, se devuelve **tal cual**: un CDN externo
/// no se puede transformar y adivinar parámetros solo rompería la imagen.
String? urlMiniatura(String? url, {int px = 96, int calidad = 60}) {
  if (url == null) return null;
  final String limpia = url.trim();
  if (limpia.isEmpty) return null;

  // Solo se toca lo que se sabe transformar.
  if (!limpia.contains('supabase.co')) return limpia;
  // Y solo si es una imagen: el mismo bucket sirve APKs y otros objetos que no
  // pasan por el camino de render.
  if (!_pareceImagen(limpia)) return limpia;

  final int ancho = px <= 0 ? 96 : (px > 800 ? 800 : px);

  String base = limpia;
  if (base.contains('/storage/v1/object/public/')) {
    base = base.replaceFirst(
      '/storage/v1/object/public/',
      '/storage/v1/render/image/public/',
    );
  }

  // Ni APKs ni objetos que no estén en el camino de render.
  if (!base.contains('/storage/v1/render/image/')) return limpia;

  final String sinQuery = base.split('?').first;
  return '$sinQuery?width=$ancho&height=$ancho&resize=cover&quality=$calidad';
}

/// `true` si [urlMiniatura] cambiaría la URL (es decir, si hay transformación).
///
/// Lo usa la miniatura para saber si puede reintentar con la original cuando el
/// add-on de Storage no está activo.
bool tieneTransformacion(String? url) {
  final String? mini = urlMiniatura(url);
  return mini != null && mini != url?.trim();
}

const Set<String> _extensionesImagen = <String>{
  'png',
  'jpg',
  'jpeg',
  'webp',
  'gif',
  'avif',
  'bmp',
  'heic',
};

bool _pareceImagen(String url) {
  final String sinQuery = url.split('?').first.toLowerCase();
  final int punto = sinQuery.lastIndexOf('.');
  if (punto < 0 || punto == sinQuery.length - 1) return false;
  return _extensionesImagen.contains(sinQuery.substring(punto + 1));
}
