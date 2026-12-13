# RsyncDrop

Menu bar app to quickly rsync files and folders to preset ssh servers, through a keyboard shortcut or the right click menu.

<img src="docs/screenshot.png" alt="RsyncDrop's folder picker" width="490">

### Requirements
- macOS 14+
- SSH key login to each SSH destination. RsyncDrop never asks for or stores passwords.
- Homebrew rsync for progress: `brew install rsync`. macOS's built-in rsync works but doesn't show progress.

### SSH setup
Set up key login once per destination:

1. **Enable SSH on the destination** for your user (e.g. Synology: Control Panel → Terminal & SNMP → Enable SSH; TrueNAS: System → Services → SSH).
2. **Have a key on your Mac:** press *Create Key* in Settings, or run `ssh-keygen -t ed25519`.
3. **Put the key on the destination:** add the destination, press *Test*, then *Set Up Key Login…*. That opens Terminal running `ssh-copy-id user@server`: confirm the host fingerprint and type the destination password once. Or do it by hand with `ssh-copy-id user@server`, or paste the key from *Copy Public Key* into the server's user settings.
4. Press *Test* again: it should connect.

### Build
Needs the Xcode Command Line Tools (`xcode-select --install`).
```bash
git clone https://github.com/tohaimate/RsyncDrop.git
cd RsyncDrop
./build.sh --install
```

### Install
If you download a build, macOS blocks the first launch: open System Settings → Privacy & Security and click **Open Anyway**.

### Updates
RsyncDrop checks GitHub for a new release at launch and once a day, and only tells you about it. Turn this off in Settings → Advanced.

### Keybinds
| Key | Action |
|---|---|
| ⌃⌥⌘N | Send the Finder selection (change it in Settings) |
| ↑ ↓ | Select |
| → | Open folder |
| ← | Back |
| ⏎ | Send |
| Esc | Cancel |
| ⌘1–9 | Pick destination |
| ⌘D | Toggle delete originals |

