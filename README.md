<p align="center"><img src="docs/banner.png" alt="Revenant. Your old Mac is back." width="800"></p>

# Use your iMac as a second display

Extend your desktop onto another Mac or mirror your screen. Connect the Macs directly with an Ethernet cable or use the same Wi-Fi network. You can play sound through the iMac, too.

**[Download both apps for macOS (1.3)](https://github.com/felipebasurto/revenant/releases/download/v1.3/Revenant-1.3.zip)**  ·  **[Guía ilustrada en español (PDF)](https://github.com/felipebasurto/revenant/releases/download/v1.3/Guia-Revenant.pdf)**  ·  [Release notes](https://github.com/felipebasurto/revenant/releases/tag/v1.3)

<img src="docs/ajustes.png" align="right" width="320" alt="Revenant connected by cable, with the iMac to the right of the MacBook">

### ¿Qué abro en cada Mac?

En un Mac Intel puedes enviar la pantalla desde Catalina (10.15) y recibirla desde Mojave (10.14.4). En los Mac con chip de Apple, ambas apps funcionan desde Big Sur (11) sin Rosetta. Para enviar sonido necesitas macOS 14.2 o posterior.

Cada Mac usa el primer idioma compatible de tu lista de preferencias de macOS. Puedes usar uno en español y otro en inglés.

**Mac nuevo** — abre **Revenant**. Envía la invitación por AirDrop o guárdala en una memoria USB privada.

**iMac** — abre **Revenant Receptor**. Selecciona **Enlazar.revenant**, pulsa **Enlazar** y borra todas las copias de la invitación.

**Mac nuevo** — permite el acceso a la pantalla y a la red local. Elige **Pantalla extra** para mover ventanas al iMac o **La misma imagen** para duplicar la pantalla.

Pulsa **Esc** en el iMac para recuperarlo. Para volver a conectarlo, pulsa **Reanudar** en el Mac nuevo.

<br clear="right">

[Descarga la guía de ocho páginas](docs/Guia-Revenant.pdf) para seguir cada paso con dibujos y capturas. No necesitas usar Terminal.

## Which app goes where?

| Computer | App | Requirements |
| --- | --- | --- |
| The Mac you work on | **Revenant** | Intel with macOS 10.15 Catalina or later, or Apple silicon with macOS 11 Big Sur or later. Sending sound needs macOS 14.2 or later. |
| The Mac you use as a display | **Revenant Receptor** | Intel with macOS 10.14.4 Mojave or later, or Apple silicon with macOS 11 Big Sur or later |

Both apps run natively on Intel and Apple silicon. On Catalina through Monterey the settings window uses simpler controls. To open the sender at login on these versions, add Revenant in **System Preferences → Users & Groups → Login Items**. From Ventura on, use **More Options → Open at Login**.

Each app follows the language preferences on its own Mac. The first supported language wins, with English as the fallback. To change it for just one app, choose English or Spanish for that app in **System Settings → General → Language & Region → Applications**, then reopen it. The receiver is named **Revenant Receptor** and the invitation is **Enlazar.revenant** in both languages.

To check a Mac's hardware and software, choose **About This Mac** from the Apple menu.

## Set up with Finder

1. **On both Macs**, sign in. Connect a network cable between them, using a USB Ethernet adapter if needed, or join the same Wi-Fi network. Revenant prefers the cable and can switch back to Wi-Fi if you unplug it.
2. **On the new Mac**, download and unzip [Revenant-1.3.zip](https://github.com/felipebasurto/revenant/releases/download/v1.3/Revenant-1.3.zip). Copy **Revenant** into Applications. Pass the ZIP to the iMac using AirDrop or a private USB drive. You can ignore the **Avanzado** folder.
3. **On the iMac**, unzip the archive, drag **Revenant Receptor** into Applications and open it. Leave the file picker open while you create the invitation.
4. **On the new Mac**, open **Revenant**. Click **Send via AirDrop…** and select your iMac, or **Save to USB…** and choose a folder on your USB drive. If already paired, skip this and the next step.
5. **On the iMac**, select **Enlazar.revenant** from Downloads or the USB drive. Click **Pair**, then **Continue**. Delete all copies of the invitation. Keep the receiver running.
6. **On the new Mac**, allow screen recording and local network access when prompted. If macOS asks you to quit and reopen the app, do so. Allow incoming connections on the iMac if prompted. Look for **Connected via Ethernet** or **Connected via Wi-Fi**.

> **Keep the invitation private.** It contains the reusable secret that grants access to the connection. Only accept an invitation you created. Never email it, upload it to a shared folder or include it in a bug report.

## Use it every day

<img src="docs/settings.png" width="460" alt="Example settings in English with Extend Display selected and the iMac on the right">

| I want to… | What to do |
| --- | --- |
| See the same screen on both Macs | Select **Mirror Screen**. |
| Move a window to the iMac | Select **Extend Display**. Choose **Left**, **Above** or **Right**. Drag the window by its title bar past that edge. **Auto** keeps the arrangement set in macOS. |
| Read larger text | Open **More Options → Text Size**. Choose **Large** or **Extra Large**. |
| Use the iMac speakers | Turn on **Play Sound on the Other Mac**. Sound stays on the new Mac during calls or when another output such as headphones is selected. |
| Use the iMac on its own | Press **Esc** on its keyboard or **Pause** on the new Mac. Click **Resume** to reconnect. |
| Find the window after closing it | Click the monitor icon in the new Mac's menu bar, then **Open Revenant…**. |
| Connect after a restart | Open the receiver on the iMac, then Revenant on the new Mac. You can add both apps to Login Items. |

## Updates

Choose **Check for Updates…** from the menu bar or **More Options**. Revenant checks GitHub's latest published release only when you ask. If a newer version is available, **View Download on GitHub** opens the download page in your browser. Installation is manual.

**Upgrading an existing installation?** Pause the display, quit the apps, and replace each with the matching app in Applications. Reopen the receiver first. Keep your existing key. Version 1.1 removed the video compression and transcription tools. If you installed a system-wide receiver in 1.0, use the [login-screen update steps](docs/advanced.md#update-an-existing-login-screen-installation).

## If something goes wrong

| What you see | What to try |
| --- | --- |
| **Looking for your other Mac…** | Make sure the receiver is open. Check both ends of the Ethernet cable or use the same Wi-Fi network. Allow local network access. Select **Find Automatically** if you previously entered an address. |
| **Allow screen recording** | Click **Open Settings**. Enable Revenant under Privacy & Security → Screen Recording or Screen & System Audio Recording. Reopen the app if prompted. |
| Just wallpaper on the iMac | The extra desktop is ready. Drag a window across, or select **Mirror Screen**. |
| Missing invitation | On the new Mac, choose **Pair Another Mac**. On Ventura or later, open **More Options** first. Keep the new copy private. The receiver won't overwrite an existing key. |
| The receiver won't start | Check that another copy isn't running. Its log is in `~/Library/Logs/imac-pantalla.log`. |

[Report a problem](https://github.com/felipebasurto/revenant/issues) with both Mac models, macOS versions, connection type and the step where it stopped working. Leave out personal information and keys.

## How it works

The Macs discover each other with Bonjour and send picture, pointer and optional sound over an encrypted local connection. No account or relay server is needed. The manual update check contacts GitHub separately.

- **Screen capture** uses ScreenCaptureKit starting with macOS 12.3 and CoreGraphics on older systems. Both paths use the same video encoder, patches and encrypted connection.
- **Small changes** such as text and menus travel as exact blocks of the captured image compressed with LZ4.
- **Large changes** use H.264 so older Intel Macs can decode them in hardware. When movement stops, the sender refines the image with exact blocks.
- **The pointer** is drawn on the receiver. Sound uses 16-bit PCM with buffering to account for network jitter.
- **The extra desktop** uses Apple's private `CGVirtualDisplay` API. A future macOS change could affect it. Wide panels above 2560 pixels use half their native width and height in the sharpest setting.

We've tested a MacBook Air M4 with a 27-inch 2013 iMac on Ethernet and Wi-Fi. Frame rate and latency depend on the workload. The older deployment targets are checked during packaging. The new capture path still needs testing on Catalina, Big Sur and early Monterey, and the receiver on Mojave. We haven't verified 4K or 5K panels, or audio switching during calls and with headphones.

## Build and test

With the Xcode command line tools installed on the new Mac:

```sh
git clone https://github.com/felipebasurto/revenant.git
cd revenant
./build.sh
```

The two universal apps are in `build/`. Build on a recent Mac with the current SDK. The machines running the apps do not need Xcode. See [advanced setup](docs/advanced.md) for running the receiver at the login screen.

- `./tests/architectures.sh` checks the Intel and Apple silicon executables and their minimum macOS versions. The release script runs it before packaging.
- `xcrun swiftc -target "$(uname -m)-apple-macos11.0" LegacyCapture.swift tests/LegacyCaptureTest.swift -o /tmp/revenant-legacy && /tmp/revenant-legacy` checks frame format and lifetime without recording the screen.
- `./tests/localization.sh` checks the language preferences, strings and permission messages of both built apps.
- `./prueba.sh` checks image blocks and sound and exercises a local display connection with the existing pairing key.
- `./prueba.sh --cable` scrolls a repeatable text sample at three sizes on an already-connected extended display. Confirm **Connected via Ethernet** first. Compare the steady portion of each run, excluding opening and closing the window. Acknowledgements exclude the panel's physical refresh.
- `swiftc Updates.swift tests/UpdatesTest.swift -o /tmp/revenant-updates && /tmp/revenant-updates` tests version comparison offline. Add `--live` to the executable to check the public GitHub endpoint.
- `uv run --with reportlab docs/guia.py` regenerates the illustrated guide on macOS. `./release.sh --asc` builds the ZIP with Developer ID signing and Apple notarization using configured ASC credentials.

[MIT license](LICENSE). Mac and iMac are Apple trademarks. This project is independent of Apple.
