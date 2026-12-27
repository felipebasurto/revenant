<img src="brand/icon.svg" width="120" alt="Revenant">

# Revenant

**Tu Mac viejo ha vuelto.**

Tu Mac Intel antiguo tiene una pantalla estupenda. Esta app la convierte en la segunda pantalla de tu Mac nuevo, por Wi‑Fi o cable. Gratis, sin cuentas y de código abierto (MIT).

<img src="docs/ajustes.png" width="420" alt="La ventana de la app">

## Qué hace

- **Se encuentran solos.** El Mac antiguo se anuncia en la red; no hay que escribir direcciones.
- **Pantalla extra o copia** del Mac nuevo.
- **A la resolución del panel antiguo** (en paneles 4K y 5K, a la mitad exacta).
- **Pensada para Intel:** H.264, que sus gráficas descodifican por hardware. En un iMac de 2013, unos 2 ms por fotograma.
- **Ratón sin retraso:** el puntero se dibuja en el Mac antiguo, no viaja dentro del vídeo.
- **Funciona en la pantalla de inicio de sesión** del Mac antiguo. Esc te lo devuelve.
- **Cifrada** (TLS con una clave que solo tienen tus dos Macs).
- **Mándaselo al otro Mac:** arrastra un vídeo para comprimirlo o un audio para transcribirlo; lo hace el antiguo mientras sigue de pantalla.

## Requisitos

| | Mínimo | Probado |
|---|---|---|
| Mac nuevo (emisor) | macOS 14, Apple Silicon o Intel | MacBook Air M4 |
| Mac antiguo (receptor) | Intel con macOS 10.15 | iMac 27" de 2013 |

La interfaz está en español. Los vídeos HDR pierden el HDR al comprimirlos. No se ha probado por cable, ni con un emisor Intel, ni con pantallas 4K o 5K.

## Instalar

1. En el Mac nuevo, con las herramientas de Xcode: `./build.sh`
2. Crea la clave y guárdala en los dos Macs:

       head -c 32 /dev/urandom > ~/.imac-pantalla-key

   En el antiguo va en `/Library/Application Support/imac-pantalla/key`.
3. Copia `build/Revenant Receptor.app` a `/Applications` del Mac antiguo y `local.imacpantalla.receiver.plist` a `/Library/LaunchAgents`, y reinícialo.
4. Copia `build/Revenant.app` al Mac nuevo, ábrela y concede los permisos de grabación de pantalla y red local.

5. Para los trabajos (vídeo y transcripción): `./herramientas.sh usuario@mac-antiguo.local`

Opcional: `local.imacpantalla.awdl.plist` en `/Library/LaunchDaemons` del Mac nuevo apaga AirDrop mientras hay conexión; evita cortes en el Wi‑Fi.

## Límites

La pantalla extra usa una API privada de macOS (`CGVirtualDisplay`): una actualización de macOS puede romperla.

Mac e iMac son marcas de Apple. Este proyecto no tiene relación con Apple.
