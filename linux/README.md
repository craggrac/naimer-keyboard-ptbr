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

## The tiny model (optional)

Instead of the language model (Llama 3.2 1B on the GPU), the keys can be read by the tiny model: a few megabytes, read
on the CPU, the same Swift module the iPhone uses (`tiny/` at the top of the repository). The language model stays the
default until the tiny one is measured as good enough.

- `naimer-tiny` (`linux/tiny/`) is a decoder process that speaks the language model's JSON lines, so `naimer-core`
  starts it in place of `homerow.server` and nothing else changes: it turns each request's keys into the model's compact
  form, keeps every character within what its key reads, keeps what you fixed or picked by hand, and gives the model
  the text before the line (the line so far, the field's text before the cursor and the text shown above it, as
  `screen.py` read them for that app). Both Shift keys and retyping a word get other readings from your own lines and
  the commonest words of `lang/pt/words-casual.tsv`.
- It reads Portuguese with the ten keys and both hands only. With all 26 keys, one hand for good, English or Norman,
  `naimer-core` starts the language model as before; three taps of one Shift key (one hand for a while) do nothing
  while the tiny model reads. If it cannot load, or keeps failing, the language model takes over until the service
  starts again.
- Your own lines, kept in memory only, come from where you allowed them for the app in front (`naimer-keyboard config`):
  the prompts you typed yourself from the sources picked for that app (never spoken ones or of another kind, nor those
  you skipped), and the lines you typed in it when its place keeps them. A finished line is added to `typed.jsonl`
  only for such an app (the language model also keeps lines of other apps there). Nothing it reads is logged.
- The model file is not in the repository: `naimer-keyboard motor modelo FILE` puts it in
  `~/.local/share/naimer-keyboard/tiny/naimer.bin` (outside the runtime, so a reinstall keeps it). The installer
  builds `naimer-tiny` when the clone has `tiny/`.

```
naimer-keyboard motor modelo ~/path/to/naimer.bin   # installs the model after loading it once
naimer-keyboard motor pequeno                       # the tiny model reads (the service restarts)
naimer-keyboard motor llama                         # back to the language model
naimer-keyboard motor                               # which one reads, and what is installed
```

To try it without installing (nothing installed is read or changed):

```
TINY_SRC=../engine/tiny linux/tiny/build.sh /tmp/naimer-tiny        # TINY_SRC: the module, if not in tiny/
/tmp/naimer-tiny --check --model MODEL                              # loads it, reads one sentence, says how long
TINY_SRC=../engine/tiny NAIMER_TINY_MODEL=MODEL linux/tiny/test/run.sh   # the tests below, with the real model
tools/eval_decoder.py LINES --tiny /tmp/naimer-tiny --tiny-model MODEL --app APP   # words read right, ms a key
tools/core_sim.py LINES --decoder tiny --tiny-server /tmp/naimer-tiny --tiny-model MODEL   # through naimer-core
```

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
- `linux/tiny/test/run.sh` tests the tiny model's decoder in temporary folders: its own tests, its JSON lines, the
  `motor` command, which decoder `naimer-core` starts, and lines typed through it. Without the model's module it uses a
  stand-in `TinyDecoder` (`linux/tiny/test/double`) that only reads a few words.

## Commands

`naimer-keyboard on | off | modo casual|formal | lingua pt|en | teclas 10|26|esquerda|direita | motor llama|pequeno|modelo FILE|testar | config | importar | status | logs | start | stop | restart | uninstall`
