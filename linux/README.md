# Naimer Keyboard on Linux

A Linux front end for the Mac app's typing logic (see the [LEIAME](../LEIAME.md) for the Portuguese fork as a whole).
The keys are read by the tiny model: a few megabytes read on the CPU, the same Swift module the iPhone uses (`tiny/`
at the top of the repository). The language model of the upstream release (Llama 3.2 1B with MLX, on an NVIDIA GPU or
the CPU) is no longer needed, downloaded or loaded; it stays available only on an install that has it, as a legacy
choice (`naimer-keyboard motor llama`).

## What it needs

- Linux on x86_64 with a Wayland compositor that offers `zwp_virtual_keyboard_manager_v1` (Hyprland, Sway, river...).
  Without it the text is typed through uinput as U.S. keys, without accents.
- Your user in the `input` group (`sudo usermod -aG input $USER`, then log out and in): it reads the keyboards from
  `/dev/input` and passes the keys it does not read through `/dev/uinput`.
- [uv](https://docs.astral.sh/uv/) (a Python with evdev for the front end), `curl`, `tar`, systemd (a user service).
- Swift for Linux, to build the typing core and the tiny model's decoder: the installer downloads it into
  `~/.local/share/swift` (about 900 MB) when there is no `swiftc`.
- The tiny model's file, `naimer.bin` (30 MB, not in the repository: `tiny/py/export.py` makes it, see
  [tiny/README.md](../tiny/README.md)). No GPU.

The keys are read by their place on the keyboard, so any layout works (U.S., ABNT2...): the home row is the row of
A S D F G H J K L and the key after L.

## Install

```
linux/install.sh --modelo ~/path/to/naimer.bin
```

Everything goes into `~/.local/share/naimer-keyboard` (the tiny model into its `tiny/naimer.bin`), the service into
`~/.config/systemd/user/naimer-keyboard.service`, the command into `~/.local/bin/naimer-keyboard`. The model is loaded
once to check it before it is installed; without `--modelo` (or `NAIMER_TINY_MODEL`) the installer takes
`tiny/naimer.bin` of the clone, else keeps the one installed before; with none, every key goes through as typed until
`naimer-keyboard motor modelo FILE`. The service starts in a second or two.

`linux/install.sh --llama` also installs the legacy language model as before (the upstream release checked against the
release key's signature, 1.3 GB, MLX): it reads only once chosen with `naimer-keyboard motor llama`, or where no tiny
model is installed. A plain `linux/install.sh` over an install that has it keeps it as it was (its runtime's release
files, model and Python environment), so the choice stays there.

## Who reads the keys

`naimer-core` chooses once, when the service starts:

| Installed | Chosen (`naimer-keyboard motor`) | Reads |
|---|---|---|
| the tiny model | nothing, or `pequeno` | the tiny model, with any keys (Portuguese on QWERTY) |
| the tiny model and the language model | `llama` | the language model |
| the language model alone (an install from before the tiny model) | nothing | the language model |
| the language model alone | `pequeno` | nobody |
| neither | | nobody |

Nothing ever takes the place of the one chosen: the language model is not started, downloaded or loaded when the tiny
model fails, and English or the Norman layout with the tiny model have nobody. With nobody to read, as when the model
does not load or its decoder keeps failing, the keyboard stays off and every key goes through as typed (two taps of
the right Alt key only say so); a key typed while the decoder is down mid-line goes through as typed too, and the
decoder is started again. `naimer-keyboard restart` tries again.

With the tiny model:

- **Ten keys:** the model reads each key's column as on the iPhone, letters only (`TinyDecoder.decode(..., letters:
  true)`): a key is one of its column's letters, with its accents, a capital with Shift (Shift+; reads P), never the
  column's mark. A mark goes in only as typed with its own key (`,` `.` `/` `'` and their shifted `<` `>` `?` `"`),
  which naimer-core fixes as it is: the model reads the words around it. `;` and `:` are on the p column's home key, so
  the ten keys do not type them.
- **All 26 keys** (`naimer-keyboard teclas 26`, or three taps of the right Alt key): each key is its own letter, and only
  its accented forms may take its place ("nao" reads "não", "voce" "você"); slips are not put right (the language model
  did). The model reads the letters' columns, kept to those characters.
- **One hand** (`teclas esquerda|direita` for good; three taps of one Shift key for a while; or recognised by itself,
  autoHand): each key is its own character or its mirror's on the other half, as naimer-core's own maps have them
  (`linux/core/KeyMaps.swift`, `app/Sources/Core/Keys.swift`). The model's encoder reads one column per key, so a key
  of two columns is read by the word lists (yours first, then the public one) and the trigrams alone: words of up to
  12 keys are looked up as words, longer ones keep their own letters; as before, no accents with one hand.
- With the left hand Tab is Return, the key left of 1 is Tab, and two taps of the left Alt key switch it off; Space
  held is the other Shift; a key held when the hand began repeats as itself (1.0.17, 1.0.18, all in naimer-core).
- **Other readings** (both Shift keys, or retyping a word) come from your own lines and the commonest words of
  `lang/pt/words-casual.tsv` (`words-formal.tsv` in formal mode) that the keys may read: with 26 keys the same letters
  with other accents, with one hand either key's word.
- The app profiles' amount of text before the line and word memory are the language model's settings; the tiny model
  reads the field's text before the cursor and the text shown above it (32 characters of it reach its encoder), and your
  own lines as below.

## How it works

- `naimer-core` (`core/`) is the Mac app's own typing logic, built for Linux from `app/Sources/Core`: the typist that
  decides what each key does and when a reading is shown, the decoder client that starts the decoder process, both
  Shift keys for the next reading and for retyping an earlier word, and holding a key for its own letter. `core/` adds
  the part of the Mac app's engine that is not about macOS (`LinuxEngine.swift`), the choice of decoder (`main.swift`)
  and the 26 keys' accented forms (`KeyMaps.swift`), and speaks JSON lines with the front end.
- `naimer-tiny` (`linux/tiny/`) is the decoder process: it speaks the language model's JSON lines
  (`decoder/homerow/server.py`), so naimer-core starts it as it would start `homerow.server`. It turns each request's
  keys into what each position may read, with naimer-core's own maps (`Bridge.swift`), keeps every character within
  that, keeps what you fixed or picked by hand, and gives the model the text before the line. The ten keys go to
  `TinyDecoder.decode`; other keys to `decode(allowed:)` (`Allowed.swift`, which reads some of TinyDecoder's insides:
  `tiny/TinyDecoder.swift` shows them to this module and changes nothing of what it reads).
- `naimer_linux.py` is the front end: it grabs the keyboards (evdev), hands each key to `naimer-core` and does what it
  answers (let the key through a uinput keyboard, drop it, or change the text before the cursor), and types the changes
  through `vkbd.py`, a Wayland virtual keyboard spoken over the Wayland socket directly, with a keymap of its own that
  holds every character it may type. While it is off, or nobody reads, every key passes through unchanged.
- It tells `naimer-core` the window in front (Hyprland's events), clicks, and when a terminal in front asks for a
  password (a tty under it reads with echo off, as `sudo` and `ssh` do): until it is answered every key passes through
  untouched.
- Two quick taps of the right Alt key switch it on or off; a third changes between the ten keys and all 26.
  `naimer-core` starts the decoder again for the other keys and keeps the choice in the support folder's `keys` (also
  `naimer-keyboard teclas 10|26|esquerda|direita`). Three quick taps of one Shift key type with that hand alone until a
  key of the other half (`HandAlone`, as in the Mac app). As in the Mac app (`autoHand`), it also recognises one hand by
  itself when the keys you type come from one half alone, with the ten keys and never for the iPhone's keys (the marks
  `,` `.` `/` typed with their own keys, Shift's `<` `>` `?` too, are no evidence of it, and stay as typed);
  `"autoHand": false` in the support folder's `apps.json` stops that from the next time you switch it on. Its four
  counts of your runs of keys on one half (numbers only) are kept in the support folder's `hand-odds`.
- The text in front of the line is the field's text around the cursor and the text shown above the field, read through
  AT-SPI by `screen.py` (under the system Python, which has PyGObject) when the window changes, after a click, after
  Return, and after a key that can move the cursor or change the text other than by typing (arrows, Home/End, Delete,
  Backspace outside a line, any key with Ctrl or Alt); where the app shows none (terminals, Chromium and Electron apps
  opened without `--force-renderer-accessibility`), the lines you typed in that window. Password fields and password
  managers are never read, and nothing read is kept.
- Your own lines, kept in memory only, come from where you allowed them for the app in front (`naimer-keyboard
  config`): the prompts you typed yourself from the sources picked for that app (never spoken ones or of another kind,
  nor those you skipped), and the lines you typed in it when its place keeps them. A finished line is added to
  `typed.jsonl` only for such an app. Nothing the decoder reads is logged.

## Update an install that has the language model (reversible)

An install from before (the runtime of release 1.0.18 with its model, and the tiny model chosen or not) goes over to
this one without any download, and back:

```
D=~/.local/share/naimer-keyboard
naimer-keyboard stop
B=$D/before-tiny-$(date +%Y%m%d%H%M); mkdir -p "$B"
cp -a "$D/rt" "$B/rt"                                   # release files, naimer-core, naimer-tiny, model link
cp -a ~/.local/bin/naimer-keyboard ~/.config/systemd/user/naimer-keyboard.service "$B/"
cp -a "$D/support/decoder" "$B/" 2>/dev/null || true    # the choice of decoder, if any
linux/install.sh                                        # from this clone; keeps the runtime's release files,
                                                        # models/, the Python environment and tiny/naimer.bin
naimer-keyboard motor                                   # "Motor: pequeno"
```

The installer leaves `models/`, `venv/`, `tiny/`, `support/` and any other folder of `$D` as they were; it puts a new
`rt/` together beside the old one and swaps them once it has built. To go back:

```
naimer-keyboard stop
rm -rf "$D/rt" && cp -a "$B/rt" "$D/rt"
cp -a "$B/naimer-keyboard" ~/.local/bin/ && cp -a "$B/naimer-keyboard.service" ~/.config/systemd/user/
cp -a "$B/decoder" "$D/support/" 2>/dev/null || rm -f "$D/support/decoder"
systemctl --user daemon-reload && naimer-keyboard start
```

## On the iPhone

The iPhone keyboard (`ios/`) sends each key to this PC over Tailscale and applies what naimer-core answers, so the
phone uses the same decoder, app profiles and prompts. The service listens on the PC's Tailscale address only
(port 47811), and only devices of the same Tailscale user may connect. The keyboard needs the PC on and Tailscale up
on both. The phone types with ten keys: while the PC types with all 26 or one hand for good, or nobody reads, its keys
are typed as they are. Its columns read letters only, as the PC's ten keys; its marks come from its 123 plane, sent as
the PC's own keys (or typed on the phone for `;`, `:` and accented letters, which have none), and the phone takes no
change from the PC with a mark it did not type (`ios/LEIAME.md`).

Installing it costs nothing: GitHub Actions builds `Naimer.ipa` (Actions › iOS › Run workflow, with the PC's Tailscale
address) onto the `ios-latest` release, and SideStore installs it with a free Apple Account. Put SideStore on the phone
once with iloader over USB; it renews the apps on the phone every 7 days (on Wi-Fi, with LocalDevVPN on). Then: Settings
› General › Keyboard › Keyboards › Add New Keyboard › Naimer, and turn on Allow Full Access.

`tools/phone_probe.py LINES` types lines as the phone does against the running service.

## Not on Linux (yet)

- English and the Norman layout with the tiny model (only with the legacy language model).
- Putting slips right with all 26 keys, and accents with one hand.
- What the Mac app reads from the field itself: address bars and Spotlight, the words already in the field, the line as
  it shows after a resync (`FieldLine`: here the screen is read again after the keys above instead).

## Checks

- `tools/core_sim.py SENTENCES --tiny-server NAIMER_TINY --tiny-model MODEL` types sentences into `naimer-core` key by
  key onto a screen of its own and checks the screen (`--shifts` also tries both Shift keys, `--keys 26` types with all
  26 keys, `--hand left|right` with one hand after its three Shift taps, and `--auto` with it, without the taps); no
  window is needed.
- `linux/tiny/test/run.sh` tests the tiny model's decoder in temporary folders: its own tests, its JSON lines with every
  kind of keys, the `motor` and `lingua` commands, which decoder `naimer-core` starts (and that a decoder that fails
  never swallows a key), and lines typed through it. Without the model's module it uses a stand-in `TinyDecoder`
  (`linux/tiny/test/double`) that only reads a few words.
- `linux/core/tests/autohand_test.py` checks one hand alone in the built `naimer-core` without a model (a stand-in
  decoder behind the real `homerow.server`): recognised by itself, not with `"autoHand": false`, a decoder without one
  hand's keys, all 26 keys or the iPhone's keys, and the left hand's Tab and the key left of 1; with `NAIMER_TINY` and
  `NAIMER_TINY_MODEL`, the same with the tiny model's decoder.
- `linux/core/tests/marks_test.py` checks that with the ten keys the marks typed with their own keys (`,` `.` `/` `'`,
  with Shift `<` `>` `?` `"`) come out as typed, at a line's start, between words and within them, and never make one
  hand recognised; that `;` held a moment is `;`, and with all 26 keys `;` and `:` at once. It types with the stand-in
  decoder of `autohand_test.py`, which reads letters only; with `NAIMER_TINY` and `NAIMER_TINY_MODEL`, the same lines
  through the tiny model.
- `tools/eval_decoder.py LINES --tiny NAIMER_TINY --tiny-model MODEL --app APP` measures words read right and ms a key.
- `linux/tests/keys_test.py` checks that `naimer_linux.py` reads a keyboard that is two devices of the same name (a USB
  keyboard's 6-key report and its n-key one) without losing or reordering keys: one device's keys read while an answer
  was awaited, keys of both read together, one device unplugged. No keyboard, model or `naimer-core` is needed.
- `tools/host_sim.py SENTENCES` types sentences through `naimer_linux.py` itself, with the installed `naimer-core` and
  tiny model, onto stand-ins for the keyboard, the uinput keyboard and the compositor, and says what the window would
  hold: `--pace`, `--hold`, `--jitter` and `--poll` set the rhythm, `--missing-space`, `--fix` and `--respace` the
  mistakes, `--second space|rollover:N|random:P` puts keys on a second device, `--late MS` delays the uinput keys.

To try a build without installing (nothing installed is read or changed):

```
linux/tiny/build.sh /tmp/naimer-tiny && linux/core/build.sh /tmp/naimer-core
/tmp/naimer-tiny --check --model MODEL                         # loads it, reads one sentence, says how long
NAIMER_TINY_MODEL=MODEL linux/tiny/test/run.sh                 # the tests above, with the real model
tools/core_sim.py LINES --core /tmp/naimer-core --tiny-server /tmp/naimer-tiny --tiny-model MODEL --keys 26
```

## Commands

`naimer-keyboard on | off | modo casual|formal | lingua pt|en | teclas 10|26|esquerda|direita | motor pequeno|llama|modelo FILE|testar | config | importar | status | logs | start | stop | restart | uninstall`

`lingua en` and `motor llama` are refused where the language model is not installed.
