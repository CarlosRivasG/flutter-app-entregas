# Tachi Conductor — piloto Android

[Backend y documentación del proyecto](https://gitlab.com/bitupx00/tachi-entregas/-/tree/feat/importar-carpeta-app-entregas/app-Entregas) · [Estado, API y evidencia móvil](https://gitlab.com/bitupx00/tachi-entregas/-/blob/feat/importar-carpeta-app-entregas/app-Entregas/docs/APP-CONDUCTOR.md)

Este repositorio contiene **solo la app Flutter**, sus fuentes Android y sus pruebas. El backend NestJS/PostgreSQL y el panel se mantienen en el repositorio enlazado; no están incluidos aquí. El móvil usa la API del piloto anterior, no la API experimental de benchmarks Rust. No es una app lista para producción.

Flutter + SQLite. Rutas propias, inicio elegido, orden manual/proximidad o proveedor configurado, navegación externa bajo confirmación, entregas/fallos, receptor, foto opcional y outbox persistente. El servidor autentica al conductor; no acepta empresa/actor elegidos por el teléfono.

## Herramientas de esta implementación

Flutter **3.50.1**, Dart **3.14**, Android SDK 36, NDK 28.2. El proyecto utiliza `material_ui`, extraído del SDK en esta versión. Compilación desde Windows; iOS no está implementado/verificado en esta entrega.

```powershell
# Desde la raíz de este repositorio; el wrapper usa un perfil aislado.
powershell -ExecutionPolicy Bypass -File scripts/flutter.ps1 pub get
powershell -ExecutionPolicy Bypass -File scripts/flutter.ps1 analyze
powershell -ExecutionPolicy Bypass -File scripts/flutter.ps1 test
powershell -ExecutionPolicy Bypass -File scripts/flutter.ps1 build apk --debug
```

Configurar `FLUTTER_HOME` si el SDK no está en `%USERPROFILE%/.local/share/flutter`. El wrapper conserva `JAVA_HOME` existente o busca JDK 17 en la caché Gradle; no cambia PATH del sistema. El primer build descarga herramientas compatibles y puede tardar bastante.

APK: `build/app/outputs/flutter-apk/app-debug.apk`. **Firma de depuración: no distribuir como producción.** No contiene clave de operador/proveedor ni PIN del conductor. No confundir el APK de `integration_test` con la compilación normal de `lib/main.dart`.

## Piloto físico por USB (cuando el operador decida encender su proyecto)

1. Arrancar panel/API/PostgreSQL según el [README del backend](https://gitlab.com/bitupx00/tachi-entregas/-/blob/feat/importar-carpeta-app-entregas/app-Entregas/README.md), después de `npm run setup:local` y migraciones **en ese proyecto, no en este repositorio Flutter**.
2. Crear/vincular equipo, asignar pedidos y **despachar** la ruta. Los borradores no se entregan al móvil.
3. En **Equipo → Acceso app**, generar código/PIN. Entregarlos por un canal seguro. Solo se muestra el PIN una vez. Cambiarlo revoca sesiones; el operador también puede revocar el acceso.
4. Conectar un Android autorizado con depuración USB y ejecutar:

```powershell
adb devices
adb -s ID_DEL_TELEFONO install -r build/app/outputs/flutter-apk/app-debug.apk
adb -s ID_DEL_TELEFONO reverse tcp:3000 tcp:3000
```

5. Abrir **Tachi Conductor**. Servidor `http://127.0.0.1:3000/api`, código `DRV-…` y PIN de 8 dígitos. El primer acceso/descarga necesita conexión por el túnel USB.
6. Elegir inicio manual o solicitar GPS. Se guarda un plan de ejecución separado del snapshot original del operador. No hay rastreo en segundo plano ni solicitud automática de ubicación.
7. Registrar resultado: siempre se confirma primero en SQLite. Con USB desconectado se conservan los pendientes; reconectar, restablecer `adb reverse` si hace falta y pulsar **Sincronizar**.
8. Cerrar la ruta después de sincronizar y resolver todos los pedidos. Se conservan los fallidos; no se reprograman automáticamente.

No se exponen puertos a la red ni se crea un túnel público automáticamente. Solo HTTP loopback de depuración; el resto exige HTTPS. El panel local es un proxy privado del operador: **no** redirigir 5173 al teléfono ni desplegar Vite en Internet.

## Datos, conflictos y fotos

- SQLite guarda rutas por cuenta y outbox por UUID. El token va al almacén seguro nativo, no a SQLite; el PIN no se guarda.
- Reintentos usan el mismo UUID. Si el servidor ya aceptó, devuelve el recibo sin repetir resultado/foto/evento.
- Cada pedido tiene revisión independiente: un cambio en otro pedido no bloquea una sincronización offline. Un cambio del mismo pedido produce conflicto, nunca una sobreescritura silenciosa.
- Ante conflicto, revisar estado del servidor y del teléfono. Reenviar tras revisión crea un UUID nuevo y utiliza la revisión actual; descartar local requiere confirmación, advierte sobre la foto y no elimina nada del servidor.
- No permite cambiar de cuenta/servidor ni cerrar sesión con pendientes. Una sesión vencida conserva la cola para volver a ingresar con la misma cuenta.
- Foto JPG/PNG/WebP de hasta 1 MB; servidor valida imagen real, limita píxeles, redimensiona y elimina EXIF. La cola retiene bytes hasta confirmación; solo se limpia la copia de captura que pertenezca a la caché privada, nunca el original de galería.
- Respaldo y autoría autenticada no equivalen a prueba física automática. Fecha del dispositivo y recepción del servidor se registran separadamente.
- Android no realiza copia de seguridad automática de la app. SQLite aún no usa cifrado propio: faltan endurecimiento y retención para producción.

## Pruebas

Al preparar esta publicación independiente se ejecutaron `flutter analyze` (**sin incidencias**) y `flutter test` (**4 pruebas aprobadas**) con Flutter 3.50.1/Dart 3.14.0. No se ejecutaron de nuevo build APK, integración Android, cámara/GPS físicos ni pruebas contra el backend; no es una autorización productiva.

Pruebas unitarias/widget de este repositorio: `flutter test` (o el wrapper PowerShell anterior). Las pruebas completas `npm run test:driver` (API) y `npm run test:android` (Android emulado con SQLite y HTTP reales) se ejecutan desde `app-Entregas/` del repositorio del backend; sus scripts de orquestación no están incluidos aquí. Crean datos ficticios en una base desechable y cierran sus servicios; no levantan la operación local. Si Docker está apagado, usan un clúster nativo nuevo en la carpeta temporal (`PG_BIN` configurable), **nunca `.pg-local`** ni el contenedor del operador. Para Android se necesita WHPX, imagen API 35 Google Play x86_64 y el emulador exclusivo `TachiMvpPlay`.

La integración interrumpe el transporte HTTP mediante un proxy local, recrea controlador/conexión SQLite y sincroniza después. La foto es una imagen ficticia inyectada en el selector: esto no prueba hardware de cámara. No hay prueba física de GPS/cámara ni de desconexión celular real. Ver [resultados ejecutados y validaciones pendientes](https://gitlab.com/bitupx00/tachi-entregas/-/blob/feat/importar-carpeta-app-entregas/app-Entregas/docs/APP-CONDUCTOR.md#verificación-ejecutada-y-límites).
