/* ============================================================================
   ESTADÍSTICAS DEL SITIO · pintado de datos reales
   ----------------------------------------------------------------------------
   Llama a `fn_landing_metricas` (PostgREST) y rellena los nodos marcados con
   data-stat / data-lista. Sin dependencias y sin librerías de gráficos.

   Reglas de la casa
     · Nunca se inventan números. Si la RPC falla, se muestra el error con
       reintento. Si responde con cero eventos, se dice explícitamente.
     · El bloque del home no aparece hasta tener una muestra mínima
       (UMBRAL_HOME visitas); el 1 de la primera visita no vende nada.
   ============================================================================ */
(function () {
  'use strict';

  var SUPABASE_URL = 'https://vsieeihstajlrdvpuooh.supabase.co';
  var SUPABASE_ANON_KEY =
    'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6InZzaWVlaWhzdGFqbHJkdnB1b29oIiwicm9sZSI6ImFub24iLCJpYXQiOjE3NTQ1MzIyMDYsImV4cCI6MjA3MDEwODIwNn0.ZQmME9zoNTd77WwblxosRv5nnyMTWN8pKkDA6UMKcO4';
  var RPC_URL = SUPABASE_URL + '/rest/v1/rpc/fn_landing_metricas';
  var CLAVE_CACHE = 'ventiq_stats_cache_v1';
  var CACHE_MS = 5 * 60 * 1000;
  var UMBRAL_HOME = 50; // visitas mínimas para publicar el bloque del home

  var NOMBRE_APP = {
    caja: 'Inventtia Caja',
    admin: 'Inventtia Gestión',
    catalogo: 'Inventtia Catálogo',
    flow: 'GoReserva',
    muevete: 'Muevete',
    carnaval: 'Carnaval',
    'carnaval-delivery': 'Carnaval Delivery',
    'carnaval-proveedores': 'Carnaval Proveedores',
    superadmin: 'Super Admin',
    otro: 'Otras builds',
  };

  var NOMBRE_PAGINA = {
    'index.html': 'Portada',
    'descargas.html': 'Descargas',
    'apps/index.html': 'Índice de apps',
    'contact.html': 'Contacto',
    'sales.html': 'Servicios IT',
    'tutorials.html': 'Tutoriales',
    'estadisticas.html': 'Estadísticas',
    'r.html': 'Invitación Carnaval',
  };

  var NOMBRE_SECCION = {
    inicio: 'Hero',
    empresa: 'Nosotros',
    servicios: 'Servicios',
    apps: 'Apps',
    muevete: 'Muevete',
    flow: 'GoReserva',
    carnaval: 'Carnaval',
    suite: 'Suite completa',
    producto: 'Por qué Inventtia',
    descargas: 'Descargas',
    'en-numeros': 'En números',
    cta: 'Cierre',
  };

  var NOMBRE_DESTINO = {
    whatsapp: 'WhatsApp',
    email: 'Correo',
    telefono: 'Teléfono',
    play_store: 'Google Play',
    app_store: 'App Store',
    redes: 'Redes sociales',
    externo: 'Otros enlaces',
    otro: 'Otro',
  };

  /* ------------------------------------------------------------- utilidades -- */
  function formatear(n) {
    var v = Number(n) || 0;
    if (v >= 1000000) return (v / 1000000).toFixed(v >= 10000000 ? 0 : 1).replace('.', ',') + ' M';
    if (v >= 10000) return (v / 1000).toFixed(0) + ' mil';
    return v.toLocaleString('es-ES');
  }

  function inyectar(el, valor) {
    if (el) el.textContent = String(valor);
  }

  function construir(tag, clase, texto) {
    var nodo = document.createElement(tag);
    if (clase) nodo.className = clase;
    if (texto !== undefined) nodo.textContent = texto;
    return nodo;
  }

  /* ------------------------------------------------------------------ datos -- */
  function leerCache() {
    try {
      var bruto = sessionStorage.getItem(CLAVE_CACHE);
      if (!bruto) return null;
      var guardado = JSON.parse(bruto);
      if (!guardado || !guardado.datos) return null;
      if (Date.now() - guardado.ts > CACHE_MS) return null;
      return guardado.datos;
    } catch (e) {
      return null;
    }
  }

  function guardarCache(datos) {
    try {
      sessionStorage.setItem(CLAVE_CACHE, JSON.stringify({ ts: Date.now(), datos: datos }));
    } catch (e) {
      /* sin caché, se vuelve a pedir */
    }
  }

  function cargar(dias) {
    var cache = leerCache();
    if (cache && Number(cache.dias) === Number(dias)) {
      return Promise.resolve(cache);
    }

    return fetch(RPC_URL, {
      method: 'POST',
      headers: {
        apikey: SUPABASE_ANON_KEY,
        Authorization: 'Bearer ' + SUPABASE_ANON_KEY,
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({ p_dias: dias }),
    }).then(function (res) {
      if (!res.ok) throw new Error('HTTP ' + res.status);
      return res.json();
    }).then(function (json) {
      var datos = typeof json === 'string' ? JSON.parse(json) : json;
      if (!datos || !datos.periodo || !datos.historico) throw new Error('respuesta_invalida');
      guardarCache(datos);
      return datos;
    });
  }

  /* ------------------------------------------------------------------ vistas -- */
  function pintarBarras(contenedor, filas, etiqueta) {
    if (!contenedor) return;
    contenedor.innerHTML = '';
    if (!filas || !filas.length) {
      contenedor.appendChild(construir('li', 'vs-vacio', 'Todavía sin datos en este periodo.'));
      return;
    }

    var maximo = 0;
    filas.forEach(function (f) {
      if (f.valor > maximo) maximo = f.valor;
    });

    filas.forEach(function (f) {
      var li = construir('li', 'vs-fila');
      var nombre = construir('span', 'vs-fila-nombre', f.nombre);
      var pista = construir('span', 'vs-fila-barra');
      var relleno = construir('span', 'vs-fila-relleno');
      var valor = construir('span', 'vs-fila-valor', formatear(f.valor));

      relleno.style.width = maximo > 0 ? Math.max(2, Math.round((f.valor / maximo) * 100)) + '%' : '0%';
      pista.setAttribute('role', 'img');
      pista.setAttribute('aria-label', f.nombre + ': ' + formatear(f.valor) + ' ' + (etiqueta || ''));
      pista.appendChild(relleno);

      li.appendChild(nombre);
      li.appendChild(pista);
      li.appendChild(valor);
      contenedor.appendChild(li);
    });
  }

  function pintarBarrasDia(contenedor, porDia) {
    if (!contenedor) return;
    contenedor.innerHTML = '';
    if (!porDia || !porDia.length) return;

    var maximo = 0;
    porDia.forEach(function (d) {
      if (d.visitas > maximo) maximo = d.visitas;
    });

    var total = 0;
    porDia.forEach(function (d) {
      total += Number(d.visitas) || 0;
    });

    contenedor.setAttribute('role', 'img');
    contenedor.setAttribute('aria-label', 'Visitas por día de los últimos ' + porDia.length + ' días. Total: ' + total + '.');

    porDia.forEach(function (d) {
      var columna = construir('span', 'vs-dia');
      var alto = maximo > 0 ? Math.round((d.visitas / maximo) * 100) : 0;
      columna.style.height = Math.max(alto, d.visitas > 0 ? 6 : 2) + '%';
      columna.classList.toggle('vs-dia--cero', !d.visitas);
      columna.title = d.fecha + ' · ' + d.visitas + (d.visitas === 1 ? ' visita' : ' visitas');
      contenedor.appendChild(columna);
    });
  }

  function pintarKpis(raiz, periodo, historico) {
    var mapa = {
      visitas: periodo.visitas,
      visitantes: periodo.visitantes,
      descargas: periodo.descargas,
      contactos: periodo.contactos,
      clics_tienda: periodo.clics_tienda,
      clics_whatsapp: periodo.clics_whatsapp,
      tiempo: periodo.tiempo_medio_seg,
      scroll: periodo.scroll_medio,
      tasa: Math.round((Number(periodo.tasa_descarga) || 0) * 100),
      historico_visitas: historico.visitas,
      historico_visitantes: historico.visitantes,
      historico_descargas: historico.descargas,
      historico_contactos: historico.contactos,
    };
    Object.keys(mapa).forEach(function (clave) {
      raiz.querySelectorAll('[data-stat="' + clave + '"]').forEach(function (el) {
        var v = mapa[clave];
        inyectar(el, clave === 'tiempo' ? v + ' s' : clave === 'tasa' ? v + ' %' : formatear(v));
      });
    });
  }

  function pintarPagina(raiz, datos) {
    var periodo = datos.periodo;
    var historico = datos.historico;

    pintarKpis(raiz, periodo, historico);

    var desde = raiz.querySelector('[data-stats-desde]') ||
      (raiz.closest('section') || document).querySelector('[data-stats-desde]');
    if (desde) {
      desde.textContent = historico.desde
        ? 'Midiendo desde el ' + new Date(historico.desde).toLocaleDateString('es-ES', { day: 'numeric', month: 'long', year: 'numeric' })
        : 'Aún no hay eventos registrados.';
    }

    var serie = raiz.querySelector('[data-grafico="visitas"]');
    pintarBarrasDia(serie, datos.por_dia);

    pintarBarras(
      raiz.querySelector('[data-lista="apps"]'),
      (datos.por_app || []).map(function (a) {
        return { nombre: NOMBRE_APP[a.app] || a.app, valor: a.descargas };
      }),
      'descargas',
    );

    pintarBarras(
      raiz.querySelector('[data-lista="fuente"]'),
      (datos.por_fuente || []).map(function (f) {
        return { nombre: f.fuente === 'directo' ? 'Directo' : f.fuente, valor: f.visitas };
      }),
      'visitas',
    );

    pintarBarras(
      raiz.querySelector('[data-lista="plataforma"]'),
      (datos.por_plataforma || []).map(function (p) {
        return { nombre: p.plataforma, valor: p.visitas };
      }),
      'visitas',
    );

    pintarBarras(
      raiz.querySelector('[data-lista="pagina"]'),
      (datos.por_pagina || []).map(function (p) {
        return { nombre: NOMBRE_PAGINA[p.pagina] || p.pagina, valor: p.visitas };
      }),
      'visitas',
    );

    pintarBarras(
      raiz.querySelector('[data-lista="seccion"]'),
      (datos.por_seccion || []).map(function (s) {
        return { nombre: NOMBRE_SECCION[s.seccion] || s.seccion, valor: s.sesiones };
      }),
      'sesiones',
    );

    pintarBarras(
      raiz.querySelector('[data-lista="enlace"]'),
      (datos.por_enlace || []).map(function (e) {
        return { nombre: NOMBRE_DESTINO[e.destino] || e.destino, valor: e.clics };
      }),
      'clics',
    );

    pintarBarras(
      raiz.querySelector('[data-lista="campana"]'),
      (datos.por_campana || []).map(function (c) {
        return { nombre: c.campana || 'Sin nombre', valor: c.visitas };
      }),
      'visitas',
    );
  }

  function pintarHome(raiz, datos) {
    var historico = datos.historico;
    var apps = (datos.por_app || []).length;
    // El bloque vive dentro de una <section hidden>; se muestra la sección.
    var bloque = raiz.closest('section') || raiz;

    // Sin muestra suficiente no se publica nada: un "1 visita" no vende.
    if ((historico.visitas || 0) < UMBRAL_HOME) {
      bloque.hidden = true;
      return;
    }

    bloque.hidden = false;
    pintarKpis(raiz, datos.periodo, historico);

    raiz.querySelectorAll('[data-stat="apps"]').forEach(function (el) {
      el.textContent = String(apps);
    });

    var desde = raiz.querySelector('[data-stats-desde]') ||
      (raiz.closest('section') || document).querySelector('[data-stats-desde]');
    if (desde && historico.desde) {
      desde.textContent = 'Desde ' + new Date(historico.desde).toLocaleDateString('es-ES', {
        month: 'long',
        year: 'numeric',
      });
    }

    var top = raiz.querySelector('[data-lista="apps"]');
    if (top) {
      pintarBarras(
        top,
        (datos.por_app || []).slice(0, 5).map(function (a) {
          return { nombre: NOMBRE_APP[a.app] || a.app, valor: a.descargas };
        }),
        'descargas',
      );
    }
  }

  function mostrarError(raiz, error, reintentar) {
    var caja = raiz.querySelector('[data-stats-error]');
    if (!caja) return;
    caja.hidden = false;
    inyectar(caja.querySelector('[data-error-texto]'), 'No se pudieron cargar las estadísticas (' + error.message + ').');
    var boton = caja.querySelector('[data-error-reintentar]');
    if (boton && !boton.dataset.listo) {
      boton.dataset.listo = '1';
      boton.addEventListener('click', function () {
        caja.hidden = true;
        reintentar();
      });
    }
  }

  function iniciar() {
    var nodos = document.querySelectorAll('[data-stats]');

    Array.prototype.forEach.call(nodos, function (raiz) {
      var modo = raiz.getAttribute('data-stats'); // 'home' | 'pagina'
      var dias = parseInt(raiz.getAttribute('data-stats-dias') || (modo === 'home' ? '30' : '30'), 10);

      function pedir() {
        cargar(dias)
          .then(function (datos) {
            if (modo === 'home') pintarHome(raiz, datos);
            else pintarPagina(raiz, datos);
          })
          .catch(function (error) {
            if (modo === 'home') {
              (raiz.closest('section') || raiz).hidden = true; // en el home, silencio antes que un error
              return;
            }
            mostrarError(raiz, error, pedir);
          });
      }

      pedir();
    });
  }

  window.VentiqStats = { cargar: cargar, iniciar: iniciar };

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', iniciar);
  } else {
    iniciar();
  }
})();
