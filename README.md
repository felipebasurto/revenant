<p align="center"><img src="docs/banner.png" alt="Revenant: your old Mac is back" width="800"></p>

<p align="center">
Turn an old Intel Mac into a second display for your new Mac, and let it do background work for you.
</p>

<p align="center">No accounts · no subscription · no cable required · MIT license</p>

## Why

A ten-year-old iMac still has a great screen, and a processor that is not much use as a main computer any more. Apple's Target Display Mode does not work with Apple Silicon Macs. Revenant puts those machines back to work, without buying anything.

## What it does

<img src="docs/ajustes.png" align="right" width="330" alt="The Revenant window (the interface is in Spanish for now)">

**Display**
- The two Macs find each other on the network.
- Extra desktop, or a mirror of the main one.
- Matches the resolution of the old panel; on 4K and 5K panels, exactly half.
- The pointer is drawn on the old Mac, so it does not wait for the video.
- Works at its login screen too. <kbd>Esc</kbd> gives the old Mac back.

**Send it to the other Mac**
- Drop a video and get it back compressed.
- Drop audio or video and get it back transcribed, as text and subtitles.
- Runs at low priority while the Mac keeps being a display.

**Privacy**
- Everything is encrypted between your two Macs, with a key only they hold. Nothing goes to the internet.

<br clear="right">

## How it works

```mermaid
flowchart LR
    A["New Mac<br/>captures and encodes H.264"] -- "Wi‑Fi or cable · TLS" --> B["Old Mac<br/>decodes on its GPU"]
    A -- "video and audio files" --> C["Old Mac<br/>ffmpeg · whisper.cpp"]
    C -- "result" --> A
```

H.264 rather than HEVC on purpose: graphics cards of that era decode it in hardware.

## Measured

27" iMac, late 2013 (i5, GTX 775M, Catalina) with a MacBook Air M4, over Wi‑Fi:

| | |
|---|---|
| Picture delay (capture → acknowledgement) | 15–24 ms |
| Pointer delay | about 5 ms |
| Frames per second with motion, at 2560 × 1440 | 54–57 |
| Decoding one frame | 2 ms |
| Transcribing 25 s of synthetic Spanish speech | 18 s |
| Compressing a 30 s 1080p test video, transfer included | 25 s (75 → 20 MB) |

## Requirements

| | Minimum | Tested |
|---|---|---|
| New Mac | macOS 14, Apple Silicon or Intel, Xcode command line tools | MacBook Air M4 |
| Old Mac | Intel with macOS 10.15 | 27" iMac, 2013 |

## Install

On the old Mac, turn on *System Preferences → Sharing → Remote Login*. Everything else is done from the new one.

**1. Build and create the key**

```sh
git clone https://github.com/felipebasurto/revenant && cd revenant
./build.sh
head -c 32 /dev/urandom > ~/.imac-pantalla-key
```

**2. Install the receiver on the old Mac** (change `user@old-mac.local`)

```sh
old=user@old-mac.local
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

**3. Open the app on the new Mac**

```sh
ditto build/Revenant.app ~/Applications/Revenant.app && open ~/Applications/Revenant.app
```

Grant the screen recording and local network permissions.

**4. Optional: video and transcription**

Needs `git` and `cmake`. Downloads ffmpeg and the speech model (about 600 MB) and copies them to the old Mac:

```sh
./herramientas.sh user@old-mac.local
```

**5. Optional: fewer Wi‑Fi stalls**

AirDrop makes the radio hop between channels. This service turns it off only while you are connected:

```sh
sudo install -o root -g wheel -m 644 local.imacpantalla.awdl.plist /Library/LaunchDaemons/
sudo launchctl bootstrap system /Library/LaunchDaemons/local.imacpantalla.awdl.plist
```

## Troubleshooting

| Symptom | Check |
|---|---|
| «Buscando tu otro Mac…» (looking for your other Mac) never ends | Both Macs must be on the same network. If it blocks discovery, type the address by hand. |
| «Falta el permiso de grabación de pantalla» (screen recording permission missing) | System Settings → Privacy & Security. |
| Jobs fail | The old Mac must be logged in and have the tools from step 4. |
| The receiver does not start | `~/Library/Logs/imac-pantalla.log` on the old Mac. |

## Limitations

- The extra desktop uses a private macOS API (`CGVirtualDisplay`): an update can break it.
- The app's interface is only in Spanish for now.
- Not tested: over a cable, with an Intel sender, or on 4K and 5K panels.
- Compressing HDR video drops the HDR.

## Code

| File | What it is |
|---|---|
| `Sender.swift`, `App.swift`, `SendJobs.swift` | New Mac: display, interface and job queue |
| `Receiver.swift`, `Jobs.swift` | Old Mac: showing the picture and running jobs |
| `Link.swift` | The shared protocol, over TCP with TLS |
| `brand/`, `web/` | Icon and landing page |

Contributions are welcome, especially testing on other old Macs.

---

<sub>ffmpeg and whisper.cpp are downloaded separately and have their own licenses. Mac and iMac are Apple trademarks; this project is not affiliated with Apple.</sub>
