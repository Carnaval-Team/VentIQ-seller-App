# Publicar Inventtia Caja y Gestión en Google Play

Guía operativa: qué hay que poner en cada pantalla de Play Console, en qué orden, y
qué va a rebotar si se sube tal como está hoy.

Fecha de referencia: **2026-11-28**. Las reglas de Play cambian; al final hay enlaces a
las fuentes oficiales para reconfirmar antes de subir.

---

## 0. Estado real del repo (verificado, no supuesto)

| | Inventtia Caja | Inventtia Gestión |
|---|---|---|
| `applicationId` | `com.inventtia.caja` ✅ | `com.inventtia.gestion` ✅ |
| Versión | 2.9.1 (versionCode **854**) | 2.9.8 (versionCode **297**) |
| `targetSdk` | **36** (Android 16) ✅ | 36 ✅ |
| `minSdk` | 24 (Android 7.0) | 24 |
| AAB firmado | `deliverables/play/inventtia-caja-2.9.1+854.aab` (86,4 MB) | `deliverables/play/inventtia-gestion-2.9.8+297.aab` |
| Firma | `keystores/ventiq-caja-upload.jks` · CN=Inventtia / OU=Inventtia Caja | `keystores/ventiq-gestion-upload.jks` · OU=Inventtia Gestion |
| SHA-256 del AAB | ver `deliverables/play/CHECKSUMS.sha256` | ídem |
| Permisos restringidos | ✅ ninguno (`SMS`, `REQUEST_INSTALL_PACKAGES`, `USE_EXACT_ALARM` fuera) | ✅ ninguno (`USE_EXACT_ALARM` fuera) |
| Alineación 16 KB | ✅ arm64 y x86_64 alineadas (solo `libbarhopper_v3.so` de armeabi-v7a queda 4 KB, y eso no aplica a 64 bits) | ✅ ídem |
| Probado en Android 16 | ✅ instala, arranca y no pide permisos restringidos (build final de permisos) | ✅ instala y arranca (login en español, sin crash) |
| Página web de la app | `ventiq_landing/play/caja.html` | `ventiq_landing/play/gestion.html` |

Lo que ya está hecho y no hay que repetir: keystores creadas, `key.properties` en su sitio
(fuera de git), firma conectada en Gradle, `applicationId` real, `targetSdk` 36, AAB
compilados y firmados, assets de tienda generados.

---

## 1. Bloqueantes: ya resueltos en el repo (2026-11-28)

Quedan documentados porque explican **por qué** el proyecto está como está, y porque si
alguien los vuelve a meter, la app deja de ser publicable.

### 1.1 `READ_SMS` + `RECEIVE_SMS` — Inventtia Caja · ✅ RESUELTO

Se quitaron ambos permisos **y** el receiver `IncomingSmsReceiver` del manifiesto. La
confirmación automática de transferencias por SMS queda apagada con una bandera explícita:

`ventiq_app/lib/services/bank_sms_service.dart` → `BankSmsService.smsConfirmationEnabled = false`

Esa bandera hace que `isSupported` devuelva `false`, así que `startListening()`,
`requestPermissions()` y `reconcileFromInbox()` se convierten en no-ops y la app nunca pide
un permiso que ya no declara. El parser, el buffer de pagos y la conciliación **siguen
intactos**: si algún día la confirmación llega por el backend (webhook de PAGOxMOVIL a
Supabase) en vez de por SMS, se enchufa ahí mismo.

Qué pierde el producto: el cajero ya no ve el aviso "ha llegado el SMS de la transferencia".
El cobro se cierra igual, confirmando la transferencia a mano (el flujo de pago por método
sigue existiendo). Si más adelante quieres recuperar la confirmación automática, la vía que
Play acepta es el webhook, no leer el SMS.

Por qué no se puede recuperar con un formulario: el grupo de permisos SMS solo se concede a
la app de SMS por defecto o a categorías concretas (automatización de dispositivo, CRM
empresarial, backup), y la excepción de "APKs antiguos" exige publicación antes del 1 de
enero de 2019.

### 1.2 `REQUEST_INSTALL_PACKAGES` — Inventtia Caja · ✅ RESUELTO

Permiso retirado. Play solo lo permite a tiendas de apps y actualizadores; "mi app se
actualiza a sí misma" es rechazo, y Play ya entrega las actualizaciones. No había código
Dart que lo usara, así que no hubo que tocar pantallas.

Consecuencia: si quedaba algún flujo de "descargar el APK nuevo e instalarlo desde la app",
ya no puede funcionar. La actualización va por Google Play, y el enlace de descarga del APK
en la web se abre en el navegador (que sí puede instalar).

### 1.3 `USE_EXACT_ALARM` — ambas apps · ✅ RESUELTO

Retirado de los dos manifiestos. `SCHEDULE_EXACT_ALARM` se mantiene: es el permiso que
Android pide al usuario para alarmas exactas y el que necesitan las notificaciones
programadas de la app. `USE_EXACT_ALARM` es una declaración para apps cuya función
principal son alarmas o calendario; fuera de ese caso Play la rechaza.

### 1.4 Tipo de cuenta de desarrollador (define tu calendario)

- **Cuenta personal creada después del 13/11/2023** → antes de pasar a producción necesitas
  un test cerrado con **12 testers** opt-in **14 días continuos**, y luego solicitar acceso a
  producción. Cuenta desde el primer upload: **17–21 días**.
- **Cuenta de organización (empresa)** → sin ese requisito, acceso a producción directo
  (la revisión de política de cada app sigue existiendo).

Si la cuenta es personal y no quieres esperar: valora crear una cuenta de organización
(requiere verificación de empresa / D-U-N-S). Decisión de negocio, no técnica.

### 1.5 Detalles que sí se pueden corregir rápido

- **Pantalla de login de Caja en inglés** ("Password", "Login", "FORGOT PASSWORD ?"). En una
  ficha en español es lo primero que ve el revisor. Gestión ya está en español: copiar ese
  patrón. Si el login no se puede tocar, la ficha se pone en inglés — pero entonces pierdes
  el mercado hispano, así que mejor traducir.
- La app **exige login** → en Play Console hay que dar credenciales de prueba en
  *App access*. Sin eso: rechazo por "app no evaluable". Crea un usuario demo con datos y
  no lo borres.
- `targetSdk` ya va en 36; si en el futuro Play sube el mínimo, hay que subirlo otra vez.

---

### 1.6 El aviso de Play: «tu app apunta a Android 14 (API 34)»

Ese aviso se refiere a la **build publicada**, no al repo. Ya está resuelto en los AAB de
`deliverables/play/`: los dos llevan `targetSdk 36` (Android 16), verificado en el manifiesto
del release. Lo que falta es **publicar un release nuevo** con esas builds; Play confirma por
notificación cuando detecta la actualización.

Matices que conviene tener claros:

- Desde el **31/08/2026**, apps nuevas y actualizaciones deben apuntar a **API 36+**.
- La regla de «el nivel de API objetivo debe tener 1 año o menos» es la misma norma vista por
  año: en agosto de 2027 tocará **API 37**. No es un problema puntual, vuelve cada año.
- En `ventiq_app` el `targetSdk` estaba **fijado a mano en 34**, y por eso se quedó atrás.
  Ahora está en 36 con un comentario al lado. Alternativa más resistente: usar
  `targetSdk = flutter.targetSdkVersion` (lo que hace Gestión), para heredar el valor de cada
  actualización de Flutter en lugar de depender de que alguien se acuerde.
- El aviso **no bloquea subir** una actualización: bloquea publicar con un target viejo. Si
  subes la build de 36, el aviso desaparece.

## 2. Cuenta y primer registro (una vez)

1. **Google Play Console** → 25 USD pago único. Verifica identidad (documento) y teléfono.
2. **Cuenta de organización** si aplica: datos fiscales de la empresa.
3. *Todos los desarrolladores* → cuentas que podrán subir builds. Añade a quien vaya a
   publicar; no compartas tu cuenta personal.
4. **Registro del nombre de paquete**: desde el 30/09/2026 los paquetes de Play deben estar
   registrados para la verificación de desarrollador. Al crear la app, Play lo registra;
   confirma que `com.inventtia.caja` y `com.inventtia.gestion` salen como registrados.
5. Ten a mano:
   - **Política de privacidad** (una por app, ya creadas):
     - Caja → `https://inventtia.com/legal/privacidad-caja.html`
     - Gestión → `https://inventtia.com/legal/privacidad-gestion.html`
   - **Términos y condiciones** (opcionales para Play, obligatorios para el contrato):
     - Caja → `https://inventtia.com/legal/terminos-caja.html`
     - Gestión → `https://inventtia.com/legal/terminos-gestion.html`
   - URL de eliminación de cuenta: `https://inventtia.com/delete-account.html`
   - Email de soporte: `soporteinventtia@gmail.com`
   - Web: `https://inventtia.com/play/caja.html` y `.../gestion.html`

---

## 3. Crear la app en Play Console

**Todas las apps → Crear app.** Dos veces, una por app.

| Campo | Caja | Gestión |
|---|---|---|
| Nombre de la app (≤30) | `Inventtia Caja` | `Inventtia Gestión` |
| **Nombre del paquete** | `com.inventtia.caja` | `com.inventtia.gestion` |
| Idioma predeterminado | Español (Latinoamérica) o España | ídem |
| Tipo | Aplicación | Aplicación |
| Gratis / de pago | **Gratis** | **Gratis** |
| Declaraciones | Acepta las de Play (EE. UU. export laws, etc.) | ídem |

### 3.1 El nombre del paquete: lo más delicado de este paso

Play lo llama también *package name*, *application ID* o "nombre de paquete de app". Es lo
que identifica la app en la tienda y en el dispositivo:

```
https://play.google.com/store/apps/details?id=com.inventtia.caja
https://play.google.com/store/apps/details?id=com.inventtia.gestion
```

Reglas que no se pueden saltar:

- **Es permanente.** Una vez creada la app, el paquete no se puede cambiar. Tampoco se puede
  reutilizar en otra app. Si te equivocas aquí, hay que crear la app de cero, con otro
  paquete, y no puedes migrar las instalaciones.
- **Tiene que coincidir exactamente** con el `applicationId` del AAB. Los dos ya lo llevan:
  `com.inventtia.caja` y `com.inventtia.gestion`. Si Play te dice "el paquete no coincide con
  el del AAB", es que subiste otra build.
- **`com.example.*` no vale.** El proyecto estaba en `com.example.ventiq_app` /
  `com.example.ventiq_admin_app`; ya se cambió. Play rechaza los paquetes de ejemplo.
- **Se escribe en minúsculas, sin guiones y con al menos dos puntos** (`com.miempresa.app`).
- **Registro obligatorio (verificación de desarrollador):** desde el 30/09/2026 Play exige
  registrar el paquete. Al crear la app suele auto-registrarse; si te pide demostrar que
  controlas la clave de firma, se sube el **APK firmado** de esa app y Play muestra el
  SHA-256 del certificado. Los tienes en `keystores/CREDENCIALES.txt`:
  - Caja → `75:71:B2:86:…:2B:DB`
  - Gestión → `10:5D:C8:29:…:9B:BD:27`

  Si además pide el archivo `assets/adi-registration.properties`, se crea con el snippet que
  da la consola, se coloca en `android/app/src/main/assets/` y se recompila el APK **solo
  para esa prueba** (ese archivo no debe ir en el AAB que publiques).

> La app es gratis y sin compras dentro de la app: el cobro va por suscripción de la suite
> fuera de Play. Eso te deja fuera del requisito de Play Billing. **No añadas IAP** sin
> revisar antes la política de pagos.

---

## 4. Ficha de tienda: textos listos para pegar

### 4.1 Inventtia Caja

**Nombre (máx. 30):**
```
Inventtia Caja
```

**Descripción corta (máx. 80):**
```
Punto de venta para tiendas: cobra, imprime tickets y cuadra la caja, incluso sin internet.
```

**Descripción completa (máx. 4000):**
```
Inventtia Caja es el punto de venta para tiendas que venden todos los días. Cobra en segundos, imprime el ticket por Bluetooth y cierra el turno con el arqueo cuadrado.

FUNCIONA SIN INTERNET
La caja sigue registrando ventas cuando se cae la red y sincroniza sola al recuperar la conexión. Si la conexión es mala, la app no se detiene a esperar: vende y reconcilia después.

COBRO EN SEGUNDOS
Flujo pensado para pantalla táctil: categoría, producto, cantidad y cobrar. Sin menús escondidos ni pasos de más. Compatible con lector de código de barras.

CAJA Y TURNOS
Apertura con fondo inicial, extracciones parciales, egresos y cierre con arqueo. Cada movimiento queda firmado por su responsable y se ve en el resumen del turno.

TICKETS TÉRMICOS
Impresora Bluetooth de 58 mm y 80 mm con protocolo ESC/POS, con desglose de pagos y reimpresión del último ticket cuando el cliente lo pide.

VARIAS MONEDAS
La venta guarda el importe real en la moneda cobrada. Los pagos se pueden repartir entre efectivo y transferencia sin recalcular precios a posteriori.

STOCK EN VIVO
Al confirmar la venta se descuenta del almacén que corresponde. El inventario se consulta por categoría y no hay hojas de cálculo paralelas.

PARA QUIÉN ES
Tiendas de barrio, mercados, cafeterías, ferreterías y cualquier negocio con mostrador. Se instala en la tablet Android que ya tienes, con una impresora térmica si vas a imprimir.

PARTE DE LA SUITE INVENTTIA
Lo que cobras aquí aparece en Inventtia Gestión (inventario, costos, equipo y multi-tienda) sin exportar nada.

SOPORTE
Escríbenos desde inventtia.com o al +53 53765120. Respondemos en español.
```

### 4.2 Inventtia Gestión

**Nombre (máx. 30):**
```
Inventtia Gestión
```

**Descripción corta (máx. 80):**
```
Inventario por almacén, productos, ventas en vivo y equipo. La consola de administración.
```

**Descripción completa (máx. 4000):**
```
Inventtia Gestión es la consola de administración de tu tienda: inventario, productos, ventas del punto de venta en tiempo real, dinero y equipo en un solo sitio.

DASHBOARD QUE DECIDE
Ventas del día, ticket medio, productos que rotan y stock crítico en una sola pantalla. Sin exportar nada a Excel.

ALMACENES Y ZONAS
Cada tienda puede tener varios almacenes o zonas. El stock se mueve con recepciones y transferencias trazables: queda registrado quién, cuándo y a qué costo.

INVENTARIO CON HISTORIA
Cada entrada y salida deja un movimiento. El inventario valorado sale de esos movimientos, no de una hoja aparte.

PERMISOS POR ROL
Un cajero ve su caja; un almacenero ve su almacén; el dueño lo ve todo. Los permisos se configuran por equipo, no por teléfono.

FINANZAS CLARAS
Costos, precios y márgenes por producto y por tienda. Sabes qué te deja dinero y qué solo ocupa estante.

MULTI-TIENDA SIN MIGRAR
De una sucursal a varias sin cambiar de sistema ni perder el histórico: la segunda tienda se crea en minutos.

PARTE DE LA SUITE INVENTTIA
Se conecta con Inventtia Caja: lo que se cobra en el mostrador aparece aquí antes de que el cliente guarde el ticket.

SOPORTE
Escríbenos desde inventtia.com o al +53 53765120. Respondemos en español.
```

**Categoría:** Negocios (Business) para las dos. Categoría secundaria: Productividad (Gestión).

**Email de contacto:** `soporteinventtia@gmail.com`
**Sitio web:** `https://inventtia.com/play/caja.html` / `.../gestion.html`
**Política de privacidad:** `https://inventtia.com/legal/privacidad-caja.html` (Caja) ·
`https://inventtia.com/legal/privacidad-gestion.html` (Gestión)
**Términos y condiciones:** `https://inventtia.com/legal/terminos-caja.html` / `.../terminos-gestion.html`

**Etiquetas / palabras clave:** punto de venta, TPV, inventario, caja, tickets, tienda,
POS, gestión de inventario, almacén. (Play no usa meta keywords, pero el texto sí pesa.)

---

## 5. Assets gráficos

Ya están generados y conformes a las reglas de Play. Están en `ventiq_landing/play/`:

| Asset | Archivo | Regla de Play |
|---|---|---|
| Icono | `caja/icon-512.png` · `gestion/icon-512.png` | 512×512 PNG, sin transparencia, sin esquinas redondeadas (Play aplica la máscara) |
| Imagen destacada | `*/feature-1024x500.png` | 1024×500, JPEG o PNG de 24 bits, **sin alfa** |
| Capturas teléfono | `*/01-*.png` … `08-*.png` | 1080×1920, de 2 a 8 por app, lado menor ≥320 px, lado mayor ≤2× el menor |

**Por qué 1080×1920 y no 1080×2400:** las capturas del repo son 1080×2400 (ratio 2,22). Play
rechaza cualquier imagen cuyo lado mayor supere 2× el menor, así que se reencuadraron a 9:16
con fondo de marca. Los PNG sirven para subir; los JPG de `*/web/` son solo para la web.

Regenerar todo:

```powershell
python ventiq_landing/play/tools/make-play-assets.py
```

**Recomendación:** el icono de Gestión sale de un PNG de 192×192 y se ve algo blando a 512.
Pide al diseñador el original en 512 (o un SVG) y sustituye `gestion/icon-512.png`.
Repetir el script sobrescribe los archivos, así que guarda el original aparte.

Opcional pero recomendado: un vídeo de 30 s en YouTube (solo la URL) sube conversión.
También tablet (7"/10") y Chromebook si quieres aparecer en más dispositivos: bastan las
mismas capturas reencuadradas a 16:9 o 4:3.

---

## 6. Clasificación de contenido (IARC)

Cuestionario de ~10 preguntas. Para estas apps:

- Violencia, miedo, sexo, lenguaje, drogas, apuestas → **No** en todo.
- Compras dentro de la app → **No**.
- Publicidad → **No**.
- Interacción con usuarios / ubicación compartida → **No**.
- Se declara app de **utilidad / productividad**.

Resultado esperado: **PEGI 3 / Everyone**. Cualquier desviación es señal de que respondiste
mal alguna pregunta.

---

## 7. Seguridad de los datos (Data safety)

Esto es lo que más rechazos causa por descuido. La app tiene cuenta y trata datos
personales, así que **no es "no recojo nada"**.

Las políticas ya están escritas y publicadas en el repo, una por app:
`ventiq_landing/legal/privacidad-caja.html` y `.../privacidad-gestion.html`. Incluyen la
tabla de permisos con la justificación de cada uno. **Úsalas como fuente para rellenar este
formulario**: si la ficha de Data safety dice algo distinto de la política, es un rechazo
seguro.

Punto de partida honesto (confírmalo contra el código antes de enviarlo):

### Inventtia Caja

| Dato | ¿Se recoge? | ¿Compartido? | Finalidad | Cifrado en tránsito | ¿Se puede pedir borrado? |
|---|---|---|---|---|---|
| Email | Sí | No | Cuenta / autenticación | Sí | Sí |
| Nombre | Sí | No | Cuenta | Sí | Sí |
| Teléfono (del cliente, si se escribe) | Sí | No | Funcionalidad de la app | Sí | Sí |
| Historial de compras | Sí | No | Funcionalidad | Sí | Sí |
| Fotos (cámara del paquete) | Sí | No | Funcionalidad | Sí | Sí |
| Ubicación aproximada/precisa | Solo en el dispositivo para escanear Bluetooth | No | Funcionalidad | — | — |

- ¿Los datos se cifran en tránsito? **Sí** (HTTPS/Supabase).
- ¿Se puede solicitar la eliminación? **Sí** → `https://inventtia.com/delete-account.html`.
- ¿La app cumple con la política para familias? **No** (no es para niños).

### Inventtia Gestión

Igual que Caja, más: datos de negocio (productos, costos, inventario, ventas del equipo).
Declara *Email, Nombre, Historial de compras y Datos de la app (otros)*. Nada de ubicación
salvo el escaneo Bluetooth local.

**Trampa frecuente:** si declaras "no se recogen datos" y el revisor ve un login, te
devuelven la app. Declarar de más es más seguro que declarar de menos.

---

## 8. Contenido y declaraciones adicionales

- **Público objetivo:** 18+ (es una app de negocio). No marques franjas infantiles.
- **Anuncios:** No contiene anuncios.
- **Acceso a la app:** *Todas las funcionalidades están restringidas* → sí. Añade
  credenciales demo (usuario y contraseña) y una nota: "usuario de demostración con datos de
  prueba". Sin esto te rechazan por no poder evaluar.
- **Permisos sensibles:** si aplicaste la sección 1, ya no tienes SMS ni instalación de
  paquetes. Solo tendrás que justificar **Bluetooth + ubicación** (impresora térmica y
  escaneo BLE): texto sugerido → *"La ubicación se usa únicamente para descubrir impresoras
  Bluetooth cercanas. No se almacena ni se comparte."*
  Si en Android 12+ el escaneo no necesita ubicación, quita `ACCESS_FINE_LOCATION` y usa
  `BLUETOOTH_SCAN` con `android:usesPermissionFlags="neverForLocation"`: menos fricción en la
  revisión y menos datos declarados.
- **Cifrado / seguridad:** la app no maneja credenciales de terceros.

---

## 9. Firma: Play App Signing (hazlo así)

1. En Play Console, la primera vez que subes un AAB te ofrece **Play App Signing**.
   **Actívalo.** Google guarda la clave de firma de la app; tú solo subes con tu *upload key*.
2. Sube el AAB ya firmado con `keystores/ventiq-*-upload.jks`. Google re-firma.
3. Guarda las keystores y `CREDENCIALES.txt` en un gestor de contraseñas (el zip
   `keystores/inventtia-upload-keystores.zip` es la copia para el equipo, **nunca** al repo).
4. Si se pierde la upload key: *App integrity → Upload key reset*. Si no hubieras activado
   Play App Signing, perder la keystore significa no poder actualizar la app jamás.

Verificar que el AAB que vas a subir está firmado con la clave correcta:

```powershell
& "C:\Program Files\Android\Android Studio\jbr\bin\jarsigner.exe" -verify -verbose:summary `
  deliverables\play\inventtia-caja-2.9.1+854.aab
# debe decir: Signed by "CN=Inventtia, OU=Inventtia Caja, ..."
```

### 9.1 Incidente: las upload keys estuvieron en el repositorio

El **2026-11-30** se detectó `keystores.rar` versionado en el repo (commit `5fb541b2`,
publicado en `origin/multimoneda`). Contenía las dos keystores y `CREDENCIALES.txt` con las
contraseñas en claro.

Qué se hizo:

- Se sacó del índice con `git rm --cached` y se commiteó la baja (`c2213b39`).
- Se añadió `keystores.*` a `.gitignore` para que no vuelva a colarse un comprimido.
- El archivo local se movió a `keystores/` (ignorado).

Qué **no** se puede deshacer: el archivo sigue en el historial y ya viajó al remoto. Decisión
tomada (2026-11-30): **no rotar las claves** para no invalidar el zip que ya circula entre
los desarrolladores.

Consecuencia asumida, con los ojos abiertos:

- Cualquiera con acceso al repositorio (o a una copia de él) tiene la upload key y su
  contraseña. No puede subir nada a Play Console sin la cuenta, pero **sí puede firmar un APK
  que Android aceptará como actualización legítima** de las apps que distribuyes por tu web.
  Esto no afecta a quien instale desde Google Play: ahí manda la clave de firma de Play.
- Antes de publicar en Play, valora rotar: regenerar keystores, actualizar los dos
  `key.properties` y recompilar los AAB. No hay trámite con Google mientras Play App Signing
  no esté activo; solo hay que repartir el zip nuevo.
- Si algún día quieres borrarlo del historial: `git filter-repo` o BFG + force-push, y todo
  el equipo tiene que volver a clonar. Es una operación de una sola vez, no urgente ahora.

---

## 10. Subida y tracks

Orden recomendado (no lo saltes):

1. **Prueba interna** (hasta 100 testers, sin revisión de Play): sube el AAB, instala desde
   el enlace, prueba en un Android real. Aquí se descubren los fallos de verdad.
2. **Prueba cerrada** (si la cuenta es personal nueva: 12 testers / 14 días).
3. **Prueba abierta** (opcional).
4. **Producción** → despliegue gradual al 10–20 % → 100 %.

Reglas del AAB que Play no perdona:

- `versionCode` debe ser **mayor** que el último subido. Ya hay 854 y 297; el siguiente build
  sube solo (`flutter build appbundle` toma el `+N` de `pubspec.yaml`).
- No se puede reutilizar un `versionCode` ni siquiera si borras el release.
- El `applicationId` **no se puede cambiar** una vez publicado. Si hay que cambiarlo, es una
  app nueva con otro paquete y hay que migrar usuarios.

---

## 11. Checklist final antes de pulsar "Enviar para revisión"

- [x] `READ_SMS`, `RECEIVE_SMS`, `REQUEST_INSTALL_PACKAGES`, `USE_EXACT_ALARM` fuera de los manifiestos
- [x] `flutter build appbundle --release` tras esos cambios → AAB nuevo en `deliverables/play/`
- [ ] Instalado y probado en un Android 12+ real, no solo en emulador
- [ ] Credenciales demo cargadas en *App access*
- [ ] Política de privacidad y borrado de cuenta: URLs responden 200
- [ ] Términos y condiciones enlazados desde la ficha y desde la app
- [ ] Icono 512, feature 1024×500, 2–8 capturas subidas
- [ ] Data safety completo y coherente con los permisos
- [ ] Cuestionario de contenido enviado
- [ ] `versionCode` nuevo
- [ ] Play App Signing activado
- [ ] Email de soporte revisado (nadie mira un Gmail si hay reclamaciones)

---

## 12. Después de publicar

- **Actualizar:** subir AAB nuevo con `versionCode` mayor. Cambios de permisos → revisión
  otra vez (puede tardar días, no horas).
- **Vitals:** vigila ANR y crashes las primeras 48 h; Play baja el ranking de apps inestables.
- **Fechas que vuelven:** cada agosto Play sube el `targetSdk` obligatorio. En 2026 ya es
  API 36; el siguiente salto tocará API 37. Anótalo en el calendario de agosto.
- **Usuarios que ya instalan APK desde la web:** no migran solos a Play. Si quieres unificarlos,
  publica el APK de la web con el mismo `applicationId` y la misma keystore: Android acepta
  la actualización desde Play si la firma coincide. **Esto solo funciona si el APK que
  distribuyes por tu web lo firmas con la upload key**, no con otra.

---

## 13. Comandos útiles

```powershell
# Compilar los dos AAB
cd ventiq_app;        flutter build appbundle --release
cd ventiq_admin_app;  flutter build appbundle --release

# Ver identidad del AAB compilado (paquete, versión, targetSdk)
Get-Content ventiq_app\build\app\intermediates\packaged_manifests\release\processReleaseManifestForPackage\AndroidManifest.xml |
  Select-String 'package=|targetSdkVersion|versionCode'

# Hash del AAB que subes (compáralo con CHECKSUMS.sha256)
Get-FileHash deliverables\play\inventtia-caja-2.9.1+854.aab -Algorithm SHA256

# Regenerar capturas y gráficos
python ventiq_landing\play\tools\make-play-assets.py

# Verificar el landing (enlaces, CSS, HTML)
cd ventiq_landing; node scripts\verify.mjs
```

Nota del repo: si `flutter` se cuelga o falla al escribir telemetría, apunta `APPDATA` a
`.dsh\dart-tool` antes de ejecutarlo. Y guarda `key.properties` en **UTF-8 sin BOM**
(PowerShell 5.1 mete BOM con `Set-Content -Encoding UTF8` y Gradle falla con
`null cannot be cast to non-null type kotlin.String`; ya pasó una vez en este repo).

---

## 14. Fuentes (reconfirma antes de subir)

- Requisito de `targetSdk` (API 36 desde 31/08/2026): https://support.google.com/googleplay/android-developer/answer/11926878
- Prueba cerrada con 12 testers / 14 días (cuentas personales nuevas): https://support.google.com/googleplay/android-developer/answer/14151465
- Política del permiso SMS / Call Log: https://support.google.com/googleplay/android-developer/answer/10208820
- Política de `REQUEST_INSTALL_PACKAGES`: https://support.google.com/googleplay/android-developer/answer/12085295
- Alineación 16 KB (obligatoria desde 01/11/2025): https://developer.android.com/guide/practices/page-sizes
- Registro de nombres de paquete (desde 30/09/2026): https://support.google.com/googleplay/android-developer/answer/16984799
- Formulario de declaración de permisos: https://support.google.com/googleplay/android-developer/answer/9214102
