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

- `naimer_linux.py` grabs the keyboards (evdev). While it is off every key passes through a uinput keyboard unchanged.
  While it is on, it sends the decoder (`homerow.server`, as the Mac app does) the keys of the line, and writes the
  reading through `vkbd.py`, a Wayland virtual keyboard spoken over the Wayland socket directly, with a keymap of its
  own that holds every character it may type.
- Any key with Ctrl, Alt or Super, any other key (arrows, Tab, Escape...), a mouse click or another window in front
  ends the line and passes through.
- The text in front of the line is the field's text before the cursor and the text shown above the field, read
  through AT-SPI by `screen.py` (under the system Python, which has PyGObject) when a line starts; where the app shows
  none (terminals, Chromium and Electron apps opened without `--force-renderer-accessibility`), what you typed in the
  same window since it was last in front (Hyprland's window events). Password fields and password managers are never
  read, and nothing read is kept.
- Each app may have a place of its own (`naimer-keyboard config`, a page served on 127.0.0.1): its mode's example
  text, your prompts to coding agents (read by `prompts.py`, sorted and fixed by DeepSeek through `correct.py`) and
  the lines you typed in it. The decoder builds them when it loads (`homerow/profiles.py`).

## Not on Linux (yet)

- Changing an earlier word by holding both Shift keys and typing it again; one-hand typing; the Norman layout.
- Readings of another length than the keys offered by both Shift keys.

## Commands

`naimer-keyboard on | off | modo casual|formal | lingua pt|en | config | importar | status | logs | start | stop | restart | uninstall`
