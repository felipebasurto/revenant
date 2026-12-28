# Optional login-screen receiver

The [normal Finder setup](../README.md#set-up-with-finder) runs after you sign in. The system-wide option below lets a paired Mac display an image at the iMac login screen too. Use it only on a trusted, personally managed iMac. The receiver runs at the login window, and the shared key is available to local administrators. Sound requires a signed-in session.

## Update an existing login-screen installation

1. Pause the display on the new Mac and quit Revenant. On the iMac, sign in as an administrator. Keep the existing key and LaunchAgent.
2. In Finder on the iMac, replace **Revenant Receptor** in **Applications** with the new copy from the ZIP. If Finder says the app is in use, run the following in Terminal on the iMac to unload the current user agent before replacing it.

   ```sh
   launchctl bootout "gui/$(id -u)" /Library/LaunchAgents/local.imacpantalla.receiver.plist
   ```

3. Save your work and restart the iMac. Replace Revenant in Applications on the new Mac and open it. You do not need a new invitation.

## Set up at the login screen for the first time

First complete the Finder setup, test the connection and pause it. On the iMac, quit the receiver from its menu and remove it from Login Items if present. Make sure the receiver is in /Applications and the extracted Revenant-1.1 folder is in Downloads. Run the following on the iMac as an administrator. It stops if a system key or agent is already present.

```sh
(
  set -e
  cd "$HOME/Downloads/Revenant-1.1/Avanzado"
  test -x "/Applications/Revenant Receptor.app/Contents/MacOS/pantalla"
  test -s "$HOME/.imac-pantalla-key"
  target="/Library/Application Support/imac-pantalla"
  agent=/Library/LaunchAgents/local.imacpantalla.receiver.plist
  sudo test ! -e "$target/key"
  sudo test ! -e "$agent"
  sudo install -d -o root -g admin -m 750 "$target"
  sudo install -o root -g admin -m 640 "$HOME/.imac-pantalla-key" "$target/key"
  sudo install -o root -g wheel -m 644 local.imacpantalla.receiver.plist "$agent"
)
```

Save your work and restart the iMac. The login-screen receiver cannot start before FileVault unlocks the startup disk. Keep the personal key for the normal Finder installation.

## Optional Wi-Fi helper

The included `local.imacpantalla.awdl.plist` is an optional system service for the new Mac. It suppresses AirDrop during Wi-Fi display sessions to reduce radio interruptions. It is unnecessary for Ethernet. Review the plist before installing it.

```sh
cd "$HOME/Downloads/Revenant-1.1/Avanzado" &&
sudo install -o root -g wheel -m 644 local.imacpantalla.awdl.plist /Library/LaunchDaemons/ &&
sudo launchctl bootstrap system /Library/LaunchDaemons/local.imacpantalla.awdl.plist
```
