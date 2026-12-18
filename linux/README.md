# Naimer Keyboard on Linux

A Linux front end for the same decoder the Mac app uses. The decoder (`homerow.server`), its lists and its model come
unchanged from the upstream release, checked against the release key's signature; MLX runs them on an NVIDIA GPU
through CUDA, or on the CPU.

## What it needs

- Linux on x86_64, with Wayland or X11 (it works below both: it reads the keyboards through evdev and types through
  uinput).
- Your user in the `input` group (`sudo usermod -aG input $USER`, then log out and in), so it can read `/dev/input`
  and write `/dev/uinput`.
- [uv](https://docs.astral.sh/uv/), `curl`, `ssh-keygen`, systemd (a user service).
- An NVIDIA GPU with a driver for CUDA 12 (tested on a GTX 1660, 6 GB), or a CPU fast enough for a 1B model
  (slower: readings can lag behind the keys).
- About 3 GB of disk.
- The U.S. keyboard layout active: the text is typed as U.S. key codes.

## Install

```
git clone https://github.com/jackn11/naimer-keyboard.git
cd naimer-keyboard
linux/install.sh
```

It puts everything in `~/.local/share/naimer-keyboard`, the service in `~/.config/systemd/user/naimer-keyboard.service`
and the command in `~/.local/bin/naimer-keyboard`, and starts the service (`NAIMER_NO_START=1` leaves it stopped).
The first start compiles MLX's GPU kernels, which takes a minute or two; later starts load in 10 to 20 seconds.

## How to type

- **Double-tap the right Alt key** to switch it on or off (`naimer-keyboard on` / `off` as well). While it is off,
  every key passes through unchanged.
- The keys and the corrections are those of the [README](../README.md#how-to-type): the home-row key under each
  column, both Shift keys for the next reading (left first: the last word; right first: the whole line), the letter's
  own key or a home-row key held for a moment for an exact letter, Caps Lock.
- Return keeps what is shown and ends the line; the line is learned as on the Mac (`support/typed.jsonl`).
- Any key with Ctrl, Alt or Super, any other key (arrows, Tab, Escape...), a mouse click or another window in front
  ends the line and passes through.

## What it reads

The text in front of the line is what you typed in the same window since it was last in front (by Hyprland's window
events; elsewhere, everything typed since the last click). It does not read the screen, as the Mac app does through
the Accessibility API. In Hyprland a terminal window is told to the decoder as one, as on the Mac.

## Not on Linux (yet)

- Reading the text around the cursor and above the field.
- Changing an earlier word by holding both Shift keys and typing it again; one-hand typing; the Norman layout.
- The address-bar and Spotlight cases of Backspace.
- Readings of another length than the keys (a slip with a key too many or too few) offered by both Shift keys.

## Commands

`naimer-keyboard on | off | status | logs | start | stop | restart | uninstall`
