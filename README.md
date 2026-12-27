<p align="center"><img src="docs/banner.png" alt="Revenant: tu Mac viejo ha vuelto" width="800"></p>

<p align="center">
Convierte un Mac Intel antiguo en la segunda pantalla de tu Mac nuevo, y que además le haga trabajos de fondo.<br>
<em>Turn an old Intel Mac into a second display and background helper for your new Mac. Free and open source.</em>
</p>

<p align="center">Sin cuentas · sin suscripción · sin cable obligatorio · licencia MIT</p>

## Por qué

Los iMac de hace diez años tienen una pantalla estupenda y un procesador que ya no sirve para mucho como ordenador principal. Desde los Mac con Apple Silicon, el modo de pantalla externa de Apple no funciona con ellos. Revenant los pone a trabajar otra vez, sin comprar nada.

## Qué hace

<img src="docs/ajustes.png" align="right" width="330" alt="La ventana de Revenant">

**Pantalla**
- Los dos Macs se encuentran solos en la red.
- Pantalla extra o copia de la principal.
- Se ajusta a la resolución del panel antiguo; en 4K y 5K, a la mitad exacta.
- El puntero se dibuja en el Mac antiguo, así que no espera al vídeo.
- Funciona también en su pantalla de inicio de sesión. <kbd>Esc</kbd> te lo devuelve.

**Mándaselo al otro Mac**
- Arrastra un vídeo y vuelve comprimido.
- Arrastra un audio o un vídeo y vuelve transcrito, con texto y subtítulos.
- Trabaja a baja prioridad mientras sigue haciendo de pantalla.

**Privacidad**
- Todo va cifrado entre tus dos Macs, con una clave que solo tienen ellos. Nada sale a internet.

<br clear="right">

## Cómo va

```mermaid
flowchart LR
    A["Mac nuevo<br/>captura y codifica H.264"] -- "Wi‑Fi o cable · TLS" --> B["Mac antiguo<br/>descodifica en su gráfica"]
    A -- "vídeos y audios" --> C["Mac antiguo<br/>ffmpeg · whisper.cpp"]
    C -- "resultado" --> A
```

H.264 y no HEVC a propósito: las gráficas de aquella época lo descodifican por hardware.

## Medido

iMac de 27" de finales de 2013 (i5, GTX 775M, Catalina) con un MacBook Air M4, por Wi‑Fi:

| | |
|---|---|
| Retraso de la imagen (captura → confirmación) | 15–24 ms |
| Retraso del puntero | unos 5 ms |
| Fotogramas por segundo con movimiento, a 2560 × 1440 | 54–57 |
| Descodificar un fotograma | 2 ms |
| Transcribir 25 s de voz sintética en español | 18 s |
| Comprimir un vídeo de prueba de 30 s a 1080p, con envío | 25 s (75 → 20 MB) |

## Requisitos

| | Mínimo | Probado |
|---|---|---|
| Mac nuevo | macOS 14, Apple Silicon o Intel, herramientas de Xcode | MacBook Air M4 |
| Mac antiguo | Intel con macOS 10.15 | iMac 27" 2013 |

## Instalar

En el Mac antiguo, activa *Compartir → Sesión remota*. El resto se hace desde el nuevo.

**1. Compila y crea la clave**

```sh
git clone https://github.com/felipebasurto/revenant && cd revenant
./build.sh
head -c 32 /dev/urandom > ~/.imac-pantalla-key
```

**2. Instala el receptor en el Mac antiguo** (cambia `usuario@mac-antiguo.local`)

```sh
old=usuario@mac-antiguo.local
tar -cf - -C build "Revenant Receptor.app" -C "$PWD" local.imacpantalla.receiver.plist -C "$HOME" .imac-pantalla-key \
  | ssh $old 'mkdir -p revenant-tmp && tar -xf - -C revenant-tmp'
ssh -t $old 'cd revenant-tmp && sudo sh -c "
  rm -rf \"/Applications/Revenant Receptor.app\"
  ditto \"Revenant Receptor.app\" \"/Applications/Revenant Receptor.app\"
  mkdir -p \"/Library/Application Support/imac-pantalla\"
  install -g admin -m 640 .imac-pantalla-key \"/Library/Application Support/imac-pantalla/key\"
  install -o root -g wheel -m 644 local.imacpantalla.receiver.plist /Library/LaunchAgents/
  /usr/libexec/ApplicationFirewall/socketfilterfw --add \"/Applications/Revenant Receptor.app\"
  /usr/libexec/ApplicationFirewall/socketfilterfw --unblockapp \"/Applications/Revenant Receptor.app\"
" && cd .. && rm -rf revenant-tmp && sudo reboot'
```

**3. Abre la app en el nuevo**

```sh
ditto build/Revenant.app ~/Applications/Revenant.app && open ~/Applications/Revenant.app
```

Concede los permisos de grabación de pantalla y de red local.

**4. Opcional: vídeo y transcripción**

Necesita `git` y `cmake`. Descarga ffmpeg y el modelo de voz (unos 600 MB) y los copia al Mac antiguo:

```sh
./herramientas.sh usuario@mac-antiguo.local
```

**5. Opcional: menos cortes por Wi‑Fi**

AirDrop hace saltar de canal a la radio. Este servicio lo apaga solo mientras estás conectado:

```sh
sudo install -o root -g wheel -m 644 local.imacpantalla.awdl.plist /Library/LaunchDaemons/
sudo launchctl bootstrap system /Library/LaunchDaemons/local.imacpantalla.awdl.plist
```

## Si algo falla

| Síntoma | Mira esto |
|---|---|
| «Buscando tu otro Mac…» sin parar | Que los dos estén en la misma red. Si tu red bloquea el descubrimiento, escribe la dirección a mano. |
| «Falta el permiso de grabación de pantalla» | Ajustes del Sistema → Privacidad y seguridad. |
| Los trabajos fallan | El Mac antiguo tiene que tener la sesión iniciada y las herramientas del paso 4. |
| El receptor no arranca | `~/Library/Logs/imac-pantalla.log` en el Mac antiguo. |

## Límites

- La pantalla extra usa una API privada de macOS (`CGVirtualDisplay`): una actualización puede romperla.
- La interfaz está solo en español.
- Sin probar: por cable, con un emisor Intel y en paneles 4K o 5K.
- Los vídeos HDR pierden el HDR al comprimirlos.

## Código

| Archivo | Qué es |
|---|---|
| `Sender.swift`, `App.swift`, `SendJobs.swift` | Mac nuevo: pantalla, interfaz y cola de trabajos |
| `Receiver.swift`, `Jobs.swift` | Mac antiguo: mostrar la imagen y hacer los trabajos |
| `Link.swift` | Protocolo común sobre TCP con TLS |
| `brand/`, `web/` | Icono y página de presentación |

Las aportaciones son bienvenidas, sobre todo pruebas en otros Macs antiguos.

---

<sub>ffmpeg y whisper.cpp se descargan aparte y tienen sus propias licencias. Mac e iMac son marcas de Apple; este proyecto no tiene relación con Apple.</sub>
