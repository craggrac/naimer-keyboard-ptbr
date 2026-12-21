# Naimer Keyboard on Linux

A Linux front end for the decoder the Mac app uses (see the [LEIAME](../LEIAME.md) for the Portuguese fork as a
whole). The model and the parts of the decoder this fork does not change come from the upstream release, checked
against the release key's signature; MLX runs the model on an NVIDIA GPU through CUDA, or on the CPU.

## What it needs

- Linux on x86_64 with a Wayland compositor that offers `zwp_virtual_keyboard_manager_v1` (Hyprland, Sway, river...).
  Without it the text is typed through uinput as U.S. keys, without accents.
- Your user in the `input` group (`sudo usermod -aG input $USER`, then log out and in): it reads the keyboards from
  `/dev/input` and passes the keys it does not read through `/dev/uinput`.
- [uv](https://docs.astral.sh/uv/), `curl`, `ssh-keygen`, systemd (a user service), about 3 GB of disk.
- Swift for Linux, to build the typing core: the installer downloads it into `~/.local/share/swift` (about 900 MB)
  when there is no `swiftc`.
- An NVIDIA GPU with a CUDA 12 driver (tested on a GTX 1660, 6 GB), or a CPU fast enough for a 1B model.

The keys are read by their place on the keyboard, so any layout works (U.S., ABNT2...): the home row is the row of
A S D F G H J K L and the key after L.

## Install

```
linux/install.sh
```

Everything goes into `~/.local/share/naimer-keyboard`, the service into `~/.config/systemd/user/naimer-keyboard.service`,
the command into `~/.local/bin/naimer-keyboard`. The first start compiles MLX's GPU kernels (a minute or two); later
starts load in about 10 seconds.

## How it works

- `naimer-core` (`core/`) is the Mac app's own typing logic, built for Linux from `app/Sources/Core`: the typist that
  decides what each key does and when a reading is shown, the decoder client that starts `homerow.server`, both Shift
  keys for the next reading and for retyping an earlier word, and holding a key for its own letter. `core/` adds the
  part of the Mac app's engine that is not about macOS (`LinuxEngine.swift`) and speaks JSON lines with the front end.
- `naimer_linux.py` is the front end: it grabs the keyboards (evdev), hands each key to `naimer-core` and does what it
  answers (let the key through a uinput keyboard, drop it, or change the text before the cursor), and types the changes
  through `vkbd.py`, a Wayland virtual keyboard spoken over the Wayland socket directly, with a keymap of its own that
  holds every character it may type. While it is off every key passes through unchanged.
- It tells `naimer-core` the window in front (Hyprland's events), clicks, and when a terminal in front asks for a
  password (a tty under it reads with echo off, as `sudo` and `ssh` do): until it is answered every key passes through
  untouched.
- Two quick taps of the right Alt key switch it on or off; a third changes between the ten keys and all 26 (each letter
  its own key: the decoder only puts right the slips and the accents). `naimer-core` starts the decoder again for the
  other keys and keeps the choice in the support folder's `keys` (also `naimer-keyboard teclas 10|26|esquerda|direita`).
  Three quick taps of one Shift key type with that hand alone until a key of the other half (`HandAlone`, as in the Mac
  app); with the left hand, Tab is then Return, the key left of 1 is Tab and two taps of the left Alt key switch the
  keyboard off. As in the Mac app (`autoHand`), it also recognises one hand by itself when the keys you type come from
  one half alone, if the decoder takes one hand's keys (the bundled one does), with the ten keys and never for the
  iPhone's keys; `"autoHand": false` in the support folder's `apps.json` stops that from the next time you switch it on.
  Its four counts of your runs of keys on one half (numbers only) are kept in the support folder's `hand-odds`.
- The text in front of the line is the field's text around the cursor and the text shown above the field, read through
  AT-SPI by `screen.py` (under the system Python, which has PyGObject) when the window changes, after a click, after
  Return, and after a key that can move the cursor or change the text other than by typing (arrows, Home/End, Delete,
  Backspace outside a line, any key with Ctrl or Alt); where the app shows none (terminals, Chromium and Electron apps opened without
  `--force-renderer-accessibility`), the lines you typed in that window. Password fields and password managers are
  never read, and nothing read is kept.
- Each app may have a place of its own (`naimer-keyboard config`, a page served on 127.0.0.1): its mode's example
  text, your prompts to coding agents (read by `prompts.py`, sorted and fixed by DeepSeek through `correct.py`) and
  the lines you typed in it. The decoder builds them when it loads (`homerow/profiles.py`).

## On the iPhone

The iPhone keyboard (`ios/`) sends each key to this PC over Tailscale and applies what naimer-core answers, so the
phone uses the same model, app profiles and prompts. The service listens on the PC's Tailscale address only
(port 47811), and only devices of the same Tailscale user may connect. The keyboard needs the PC on and Tailscale up
on both.

Installing it costs nothing: GitHub Actions builds `Naimer.ipa` (Actions › iOS › Run workflow, with the PC's Tailscale
address) onto the `ios-latest` release, and SideStore installs it with a free Apple Account. Put SideStore on the phone
once with iloader over USB; it renews the apps on the phone every 7 days (on Wi-Fi, with LocalDevVPN on). Then: Settings
› General › Keyboard › Keyboards › Add New Keyboard › Naimer, and turn on Allow Full Access.

`tools/phone_probe.py LINES` types lines as the phone does against the running service.

## Not on Linux (yet)

- The Norman layout.
- What the Mac app reads from the field itself: address bars and Spotlight, the words already in the field, the line as
  it shows after a resync (`FieldLine`: here the screen is read again after the keys above instead).
- Accents while one hand types alone.

## Checks

- `tools/core_sim.py SENTENCES` types sentences into `naimer-core` key by key onto a screen of its own and checks the
  screen (`--shifts` also tries both Shift keys, `--keys 26` types with all 26 keys, `--hand left|right` with one hand
  after its three Shift taps, and `--auto` with it, without the taps); no window is needed.
- `linux/core/tests/autohand_test.py` checks one hand alone in the built `naimer-core` without the model (a stand-in
  decoder behind the real `homerow.server`): recognised by itself, not with `"autoHand": false`, a decoder without one
  hand's keys, all 26 keys or the iPhone's keys, and the left hand's Tab and the key left of 1.
- `tools/user_bench.py` sets aside some of your own typed prompts as test lines, and `tools/bench.py` compares decoder
  variants on them (a quick run on 12 lines, a full one at a person's pace).

## Commands

`naimer-keyboard on | off | modo casual|formal | lingua pt|en | config | importar | status | logs | start | stop | restart | uninstall`
