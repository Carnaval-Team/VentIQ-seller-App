/* ============================================================================
   ANALÍTICA DEL SITIO PÚBLICO · inventtia.com
   ----------------------------------------------------------------------------
   Escribe en Supabase (proyecto de producción) mediante la RPC
   `fn_landing_track`, servida por PostgREST. No usa `supabase.min.js`: hace
   falta el cliente de Supabase para esto.

   Qué registra
     · page_view            una por página y sesión (el servidor deduplica)
     · seccion_vista        qué secciones llega a ver (IntersectionObserver)
     · apk_download         descarga de APK, con la app identificada
     · store_click          clic a Google Play / App Store
     · web_app_click        clic a la versión web
     · enlace_saliente      WhatsApp, correo, teléfono, redes
     · contacto_iniciado    envío válido del formulario de contacto
     · scroll               profundidad máxima alcanzada (25/50/75/100)
     · tiempo               segundos en la página, al salir

   Privacidad
     · No se envía IP, ni nombre, ni correo, ni el texto del mensaje.
     · `visitante_id` es un UUID aleatorio guardado en localStorage.
     · `sesion_id` vive en sessionStorage y caduca a los 30 min sin actividad.
     · Solo se guarda la ruta de la página, nunca la query string.

   Local / desarrollo
     En localhost, 127.0.0.1 y file:// no se envía nada, para no ensuciar las
     métricas reales. Con `?analytics_debug=1` sí se envía.
   ============================================================================ */
(function () {
  'use strict';

  var SUPABASE_URL = 'https://vsieeihstajlrdvpuooh.supabase.co';
  var SUPABASE_ANON_KEY =
    'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6InZzaWVlaWhzdGFqbHJkdnB1b29oIiwicm9sZSI6ImFub24iLCJpYXQiOjE3NTQ1MzIyMDYsImV4cCI6MjA3MDEwODIwNn0.ZQmME9zoNTd77WwblxosRv5nnyMTWN8pKkDA6UMKcO4';
  var RPC_URL = SUPABASE_URL + '/rest/v1/rpc/fn_landing_track';

  if (window.VentiqTracking) return; // el script se cargó dos veces

  /* -------------------------------------------------------------- límites -- */
  var MAX_EVENTOS_PAGINA = 60;
  var TTL_SESION = 30 * 60 * 1000;
  var CLAVE_SESION = 'ventiq_landing_sid';
  var CLAVE_SESION_TS = 'ventiq_landing_sid_ts';
  var CLAVE_VISITANTE = 'ventiq_landing_vid';
  var CLAVE_ATRIBUCION = 'ventiq_landing_attr';

  /* --------------------------------------------------------- almacenamiento -- */
  function leer(store, clave) {
    try {
      return window[store].getItem(clave);
    } catch (e) {
      return null;
    }
  }

  function escribir(store, clave, valor) {
    try {
      window[store].setItem(clave, valor);
    } catch (e) {
      /* Safari privado: sin almacenamiento, la sesión va sin id */
    }
  }

  function leerJSON(store, clave) {
    var bruto = leer(store, clave);
    if (!bruto) return null;
    try {
      return JSON.parse(bruto);
    } catch (e) {
      return null;
    }
  }

  function escribirJSON(store, clave, valor) {
    try {
      escribir(store, clave, JSON.stringify(valor));
    } catch (e) {
      /* ignora */
    }
  }

  function uuid() {
    try {
      if (window.crypto && typeof window.crypto.randomUUID === 'function') {
        return window.crypto.randomUUID();
      }
    } catch (e) {
      /* fallback abajo */
    }
    return 'xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx'.replace(/[xy]/g, function (c) {
      var r = (Math.random() * 16) | 0;
      var v = c === 'x' ? r : (r & 0x3) | 0x8;
      return v.toString(16);
    });
  }

  /* ----------------------------------------------------------------- ids -- */
  function visitanteId() {
    var id = leer('localStorage', CLAVE_VISITANTE);
    if (!id) {
      id = uuid();
      escribir('localStorage', CLAVE_VISITANTE, id);
    }
    return id;
  }

  function sesionId() {
    var id = leer('sessionStorage', CLAVE_SESION);
    var ts = parseInt(leer('sessionStorage', CLAVE_SESION_TS) || '0', 10);
    var ahora = Date.now();
    if (!id || !ts || ahora - ts > TTL_SESION) {
      id = uuid();
      escribir('sessionStorage', CLAVE_SESION, id);
    }
    escribir('sessionStorage', CLAVE_SESION_TS, String(ahora));
    return id;
  }

  /* ---------------------------------------------------------- dispositivo -- */
  function plataforma() {
    var ua = navigator.userAgent || '';
    if (/Android/i.test(ua)) return 'Android';
    if (/iPad|iPhone|iPod/.test(ua) || (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1)) {
      return 'iOS';
    }
    return 'Desktop';
  }

  function navegador() {
    var ua = navigator.userAgent || '';
    if (/Edg\//.test(ua)) return 'Edge';
    if (/SamsungBrowser/.test(ua)) return 'Samsung';
    if (/OPR\/|Opera/.test(ua)) return 'Opera';
    if (/Firefox\/|FxiOS/.test(ua)) return 'Firefox';
    if (/CriOS/.test(ua)) return 'Chrome';
    if (/Chrome\//.test(ua)) return 'Chrome';
    if (/Safari\//.test(ua)) return 'Safari';
    return 'otro';
  }

  function pantalla() {
    try {
      return (window.screen.width || 0) + 'x' + (window.screen.height || 0);
    } catch (e) {
      return '';
    }
  }

  /* -------------------------------------------------------------- página -- */
  function rutaActual() {
    var ruta = '';
    try {
      ruta = window.location.pathname || '';
    } catch (e) {
      ruta = '';
    }
    ruta = ruta.replace(/^\/+/, '').replace(/\/+$/, '');
    if (ruta === '') ruta = 'index.html';
    if (ruta === 'apps') ruta = 'apps/index.html';
    return ruta.slice(0, 200);
  }

  function appDeRuta(ruta) {
    var m = /^apps\/([a-z0-9-]+)\.html$/.exec(ruta || '');
    return m ? m[1] : '';
  }

  /* ---------------------------------------------- fuente / UTMs (sesión) -- */
  function atribucion() {
    var guardada = leerJSON('sessionStorage', CLAVE_ATRIBUCION);
    if (guardada) return guardada;

    var params;
    try {
      params = new URLSearchParams(window.location.search);
    } catch (e) {
      params = null;
    }
    var obtener = function (k) {
      if (!params) return '';
      var v = params.get(k);
      return v ? String(v).slice(0, 120) : '';
    };

    var host = '';
    try {
      var ref = document.referrer || '';
      if (ref) host = new URL(ref).hostname.replace(/^www\./, '');
      var propio = (window.location.hostname || '').replace(/^www\./, '');
      if (host && host === propio) host = ''; // navegación interna: no es una fuente
    } catch (e) {
      host = '';
    }

    var attr = {
      fuente: host,
      utm_source: obtener('utm_source'),
      utm_medium: obtener('utm_medium'),
      utm_campaign: obtener('utm_campaign'),
    };
    escribirJSON('sessionStorage', CLAVE_ATRIBUCION, attr);
    return attr;
  }

  /* ------------------------------------------------------------- catálogo -- */
  // Nombre de archivo del APK -> slug de app (coincide con apps/<slug>.html).
  var APK_A_SLUG = {
    'inventtia caja.apk': 'caja',
    'vendedor admin.apk': 'admin',
    'inventtia marketplace.apk': 'catalogo',
    'inventtia catalogo.apk': 'catalogo',
    'goreservas.apk': 'flow',
    'flow.apk': 'flow',
    'muevete.apk': 'muevete',
    'carnaval_new.apk': 'carnaval',
    'carnaval.apk': 'carnaval',
    'carnaval-delivery.apk': 'carnaval-delivery',
    'carnaval proveedores.apk': 'carnaval-proveedores',
    'superadmin.apk': 'superadmin',
  };

  function nombreArchivo(href) {
    if (!href) return '';
    var limpio = href.split('#')[0].split('?')[0];
    var partes = limpio.split('/');
    var nombre = partes[partes.length - 1] || '';
    try {
      nombre = decodeURIComponent(nombre);
    } catch (e) {
      /* deja el nombre codificado */
    }
    return nombre;
  }

  function slugDeEnlace(a) {
    var explicito = a.getAttribute('data-track-app');
    if (explicito) return explicito;
    var nombre = nombreArchivo(a.getAttribute('href') || '').toLowerCase();
    return APK_A_SLUG[nombre] || '';
  }

  function destinoDeEnlace(href) {
    if (!href) return '';
    if (/wa\.me|api\.whatsapp\.com|whatsapp:\/\//i.test(href)) return 'whatsapp';
    if (/^mailto:/i.test(href)) return 'email';
    if (/^tel:/i.test(href)) return 'telefono';
    if (/play\.google\.com/i.test(href)) return 'play_store';
    if (/apps\.apple\.com|itunes\.apple\.com/i.test(href)) return 'app_store';
    if (/facebook\.com|instagram\.com|tiktok\.com|twitter\.com|x\.com|linkedin\.com|youtube\.com/i.test(href)) {
      return 'redes';
    }
    return 'externo';
  }

  function esExterno(href) {
    try {
      var u = new URL(href, window.location.href);
      return u.hostname !== window.location.hostname;
    } catch (e) {
      return false;
    }
  }

  /* --------------------------------------------------------------- envío -- */
  var enviados = 0;
  var cola = Promise.resolve();
  var tiempoInicio = Date.now();
  var tiempoEnviado = false;

  function base() {
    var attr = atribucion();
    return {
      pagina: rutaActual(),
      titulo: (document.title || '').slice(0, 200),
      app_slug: appDeRuta(rutaActual()),
      fuente: attr.fuente,
      utm_source: attr.utm_source,
      utm_medium: attr.utm_medium,
      utm_campaign: attr.utm_campaign,
      plataforma: plataforma(),
      navegador: navegador(),
      idioma: (navigator.language || '').slice(0, 20),
      pantalla: pantalla(),
      sesion_id: sesionId(),
      visitante_id: visitanteId(),
      user_agent: (navigator.userAgent || '').slice(0, 400),
    };
  }

  function fusionar(destino, extra) {
    for (var k in extra) {
      if (Object.prototype.hasOwnProperty.call(extra, k) && extra[k] !== '' && extra[k] !== null) {
        destino[k] = extra[k];
      }
    }
    return destino;
  }

  function enviar(evento) {
    var cuerpo = JSON.stringify({ p_evento: evento });
    try {
      return fetch(RPC_URL, {
        method: 'POST',
        keepalive: true,
        headers: {
          apikey: SUPABASE_ANON_KEY,
          Authorization: 'Bearer ' + SUPABASE_ANON_KEY,
          'Content-Type': 'application/json',
        },
        body: cuerpo,
      })
        .then(function (res) {
          if (!res.ok) {
            console.warn('[VentiqTracking] HTTP ' + res.status);
          }
          return res.ok;
        })
        .catch(function () {
          return false; // adblock, offline o CORS: se ignora en silencio
        });
    } catch (e) {
      return Promise.resolve(false);
    }
  }

  function registrar(tipo, extra) {
    if (!tipo) return;
    if (enviados >= MAX_EVENTOS_PAGINA) return;
    enviados++;
    var evento = fusionar(base(), extra || {});
    evento.tipo = String(tipo).toLowerCase().slice(0, 40);
    cola = cola.then(function () {
      return enviar(evento);
    });
  }

  // Para lo que ocurre al cerrar la pestaña: sin cola, sale ya.
  function registrarYa(tipo, extra) {
    var evento = fusionar(base(), extra || {});
    evento.tipo = String(tipo).toLowerCase().slice(0, 40);
    return enviar(evento);
  }

  /* ------------------------------------------------------------ eventos -- */
  function vistaDePagina() {
    registrar('page_view', {});
  }

  function alHacerClic(e) {
    var objetivo = e.target;
    if (!objetivo || !objetivo.closest) objetivo = e.target && e.target.parentElement;
    if (!objetivo || !objetivo.closest) return;

    var enlace = objetivo.closest('a');
    if (!enlace) return;

    var href = enlace.getAttribute('href') || '';
    var etiqueta = enlace.getAttribute('data-track-event');
    var esDescarga =
      enlace.hasAttribute('download') || /\.apk(\?|#|$)/i.test(href) || etiqueta === 'apk_download';

    // 1. Descarga de APK: manda sobre cualquier data-track-event.
    if (esDescarga) {
      var archivo = nombreArchivo(href);
      registrar('apk_download', {
        app_slug: slugDeEnlace(enlace),
        codigo: enlace.getAttribute('data-track-code') || '',
        metadata: { archivo: archivo.slice(0, 120) },
      });
      return;
    }

    // 2. Evento declarado en el HTML.
    if (etiqueta) {
      var tipo = etiqueta === 'play_store_click' ? 'store_click' : etiqueta;
      registrar(tipo, {
        app_slug: enlace.getAttribute('data-track-app') || '',
        codigo: enlace.getAttribute('data-track-code') || '',
        destino: destinoDeEnlace(href),
      });
      return;
    }

    // 3. Salida a otro dominio (WhatsApp, correo, teléfono, redes...).
    if (/^(mailto:|tel:)/i.test(href) || (esExterno(href) && /^https?:/i.test(href))) {
      registrar('enlace_saliente', {
        destino: destinoDeEnlace(href),
        app_slug: enlace.getAttribute('data-track-app') || '',
      });
    }
  }

  function alEnviarFormulario(e) {
    var form = e.target;
    if (!form || !form.matches || !form.matches('[data-contact-form], #contactForm')) return;

    // sales.js valida después de este evento: se comprueba en el siguiente tick.
    setTimeout(function () {
      try {
        if (form.querySelector('.v2-field-error, .error-message')) return; // no pasó validación
        var datos = {};
        new FormData(form).forEach(function (valor, clave) {
          datos[clave] = String(valor).slice(0, 120);
        });
        registrar('contacto_iniciado', {
          destino: datos.canal || '',
          metadata: {
            asunto: datos.asunto || '',
            canal: datos.canal || '',
            con_organizacion: datos.organizacion ? 1 : 0,
            // Nunca se envían nombre, correo, teléfono ni el mensaje.
          },
        });
      } catch (err) {
        /* el tracking nunca debe romper el formulario */
      }
    }, 0);
  }

  function observarSecciones() {
    if (!('IntersectionObserver' in window)) return;
    var secciones = document.querySelectorAll('section[id]');
    if (!secciones.length) return;

    var vistos = Object.create(null);
    var observador = new IntersectionObserver(
      function (entradas) {
        entradas.forEach(function (entrada) {
          if (!entrada.isIntersecting || entrada.intersectionRatio < 0.5) return;
          var id = entrada.target.id;
          if (!id || vistos[id]) return;
          vistos[id] = true;

          var clave = 'ventiq_landing_sec_' + id;
          if (leer('sessionStorage', clave)) return; // ya contada en esta sesión
          escribir('sessionStorage', clave, '1');

          registrar('seccion_vista', { seccion: id.slice(0, 80) });
          observador.unobserve(entrada.target);
        });
      },
      { threshold: [0.5] },
    );

    secciones.forEach(function (s) {
      observador.observe(s);
    });
  }

  function observarScroll() {
    var umbrales = [25, 50, 75, 100];
    var alcanzados = Object.create(null);
    var pendiente = false;

    function medir() {
      pendiente = false;
      var alto = document.documentElement.scrollHeight - window.innerHeight;
      var porcentaje = alto > 0 ? Math.min(100, Math.round((window.scrollY / alto) * 100)) : 100;
      umbrales.forEach(function (u) {
        if (porcentaje >= u && !alcanzados[u]) {
          alcanzados[u] = true;
          registrar('scroll', { valor: u });
        }
      });
    }

    window.addEventListener(
      'scroll',
      function () {
        if (pendiente) return;
        pendiente = true;
        window.requestAnimationFrame(medir);
      },
      { passive: true },
    );
  }

  function alSalir() {
    if (!tiempoEnviado) {
      tiempoEnviado = true;
      var segundos = Math.max(1, Math.round((Date.now() - tiempoInicio) / 1000));
      registrarYa('tiempo', { valor: Math.min(segundos, 86400) });
    }
  }

  /* ------------------------------------------------------------- arranque -- */
  function getClient() {
    if (window.supabase && typeof window.supabase.createClient === 'function') {
      if (!window._ventiqSupabaseClient) {
        window._ventiqSupabaseClient = window.supabase.createClient(SUPABASE_URL, SUPABASE_ANON_KEY);
      }
      return window._ventiqSupabaseClient;
    }
    // Sin supabase.min.js: cliente mínimo para `r.html`.
    return {
      rpc: function (nombre, params) {
        return fetch(SUPABASE_URL + '/rest/v1/rpc/' + nombre, {
          method: 'POST',
          headers: {
            apikey: SUPABASE_ANON_KEY,
            Authorization: 'Bearer ' + SUPABASE_ANON_KEY,
            'Content-Type': 'application/json',
          },
          body: JSON.stringify(params || {}),
        }).then(function (res) {
          return res.json().catch(function () {
            return null;
          });
        });
      },
    };
  }

  // API pública. `track(nombre, { code })` mantiene r.html funcionando.
  window.VentiqTracking = {
    track: function (nombre, datos) {
      datos = datos || {};
      registrar(nombre, {
        codigo: datos.code || datos.codigo || '',
        app_slug: datos.app || '',
      });
    },
    getClient: getClient,
    // Útil para depurar desde la consola.
    enviados: function () {
      return enviados;
    },
  };

  var host = '';
  try {
    host = window.location.hostname || '';
  } catch (e) {
    host = '';
  }
  var esLocal =
    host === 'localhost' ||
    host === '127.0.0.1' ||
    host === '' ||
    (window.location.protocol || '') === 'file:';
  var forzar = /(?:\?|&)analytics_debug=1/.test(window.location.search || '');
  if (esLocal && !forzar) return;

  document.addEventListener('click', alHacerClic, true);
  document.addEventListener('submit', alEnviarFormulario, true);
  window.addEventListener('pagehide', alSalir);
  document.addEventListener('visibilitychange', function () {
    if (document.visibilityState === 'hidden') alSalir();
  });

  function iniciar() {
    vistaDePagina();
    observarSecciones();
    observarScroll();
  }

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', iniciar);
  } else {
    iniciar();
  }
})();
