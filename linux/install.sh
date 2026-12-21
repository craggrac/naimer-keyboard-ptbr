#!/bin/bash
# Installs Naimer Keyboard on Linux with the tiny model: the Linux front end from this clone, its typing core
# (naimer-core) and the tiny model's decoder (naimer-tiny, on the CPU), a Python environment with evdev only, a systemd
# user service and the naimer-keyboard command. Nothing of the language model is downloaded or needed. Run it again to
# repair or update; what an earlier install with the language model left (its runtime, model and environment) is kept
# as it was, for naimer-keyboard motor llama.
#   linux/install.sh [--modelo FILE] [--llama]
# --modelo FILE (or NAIMER_TINY_MODEL=FILE): the tiny model's naimer.bin, checked and put in DATA/tiny; else tiny/naimer.bin
#   in this clone, else the one installed before. Without one every key goes through as typed until
#   naimer-keyboard motor modelo FILE.
# --llama: also the legacy language model (Llama 3.2 1B, 1.3 GB, with MLX on an NVIDIA GPU or the CPU), from the
#   upstream release checked against the release key's signature, as before; it reads only once chosen
#   (naimer-keyboard motor llama), or where the tiny model is not installed.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
REPO=jackn11/naimer-keyboard
GITHUB=https://github.com
DATA="${XDG_DATA_HOME:-$HOME/.local/share}/naimer-keyboard"
RT="$DATA/rt"
SIGNERS="$PWD/scripts/release-key.pub"
PY_VERSION=3.12
MLX_VERSION=0.32.5
SWIFT_VERSION=6.4.4
UNIT="$HOME/.config/systemd/user/naimer-keyboard.service"

say() { printf '%s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

llama=0
model=${NAIMER_TINY_MODEL:-}
while (( $# )); do
    case $1 in
        --llama) llama=1 ;;
        --modelo | --model) [[ -n ${2:-} ]] || die "--modelo FILE"; model=$2; shift ;;
        *) die "linux/install.sh [--modelo FILE] [--llama]" ;;
    esac
    shift
done
[[ -z $model && -f tiny/naimer.bin ]] && model=$PWD/tiny/naimer.bin
[[ -z $model || -f $model ]] || die "the tiny model $model is not there"

[[ $(uname -s) == Linux ]] || die "linux/install.sh is for Linux; on a Mac run ./install.sh"
for c in curl tar; do command -v "$c" >/dev/null || die "$c is needed"; done
(( ! llama )) || for c in sha256sum ssh-keygen; do command -v "$c" >/dev/null || die "$c is needed"; done
command -v uv >/dev/null || die "uv is needed (https://docs.astral.sh/uv/): it sets up Python $PY_VERSION"
# without the keyboards (the input group) everything is installed, and the service is started once they can be read
access=1
[[ -w /dev/uinput && -r $(ls /dev/input/event* 2>/dev/null | head -1) ]] || access=0
mkdir -p "$DATA/support"
chmod 700 "$DATA/support"
[[ -f $DATA/support/layout ]] || printf 'qwerty\n' > "$DATA/support/layout"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
new="$DATA/rt.new"
rm -rf "$new"
venv="$DATA/venv"
gpu=0

if (( llama )); then
    check_signature() {
        ssh-keygen -Y verify -f "$SIGNERS" -I naimer -n naimer-release -s "$1.sig" < "$1" >/dev/null 2>&1 \
            || die "$(basename "$1") is not signed with the keyboard's release key: nothing was installed"
    }
    download() {    # TAG DIR NAME...
        local tag=$1 dir=$2 name
        shift 2
        for name in "$@"; do
            [[ $name =~ ^[A-Za-z0-9._-]+$ ]] || die "a release file has a name that is not allowed: $name"
            if [[ -n ${PROGRESS:-} ]]; then show=--progress-bar; else show=-sS; fi
            curl -fL --retry 3 "$show" -o "$dir/$name" "$GITHUB/$REPO/releases/download/$tag/$name" || return 1
        done
    }
    json() { python3 -c 'import json,sys; print(json.load(open(sys.argv[2]))[sys.argv[1]])' "$1" "$2"; }

    url=$(curl -fsS --max-time 30 -o /dev/null -w '%{redirect_url}' "$GITHUB/$REPO/releases/latest") || die "GitHub cannot be reached"
    tag=${url##*/releases/tag/}
    [[ $tag =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "no release of $REPO was found"
    ver=${tag#v}
    mkdir -p "$DATA/models"

    # the release: its signed list first, then the runtime it lists
    say "Downloading Naimer Keyboard $ver (the language model's runtime)"
    download "$tag" "$tmp" SHA256SUMS SHA256SUMS.sig manifest.json || die "could not download release $tag"
    check_signature "$tmp/SHA256SUMS"
    download "$tag" "$tmp" "naimer-keyboard-runtime-$ver.tar.gz" || die "could not download release $tag"
    (cd "$tmp" && sha256sum -c --ignore-missing --quiet SHA256SUMS) || die "release $tag does not match its checksums"
    [[ $(json version "$tmp/manifest.json") == "$ver" ]] || die "release $tag is not version $ver"

    # its model: NAME=MODEL_RELEASE
    for pair in $(json models "$tmp/manifest.json"); do
        [[ $pair =~ ^[a-z]+=[A-Za-z0-9._-]+$ ]] || die "release $tag names a model in a way that is not allowed: $pair"
        mtag=${pair#*=}
        dir="$DATA/models/$mtag"
        if [[ ! -f $dir/.complete ]]; then
            say "Downloading the model $mtag (1.3 GB)"
            m="$DATA/models/.$mtag.download"
            mkdir -p "$m"
            download "$mtag" "$m" SHA256SUMS SHA256SUMS.sig || die "could not download the model's checksums"
            check_signature "$m/SHA256SUMS"
            if download "$mtag" "$m" SHA256SUMS.parts SHA256SUMS.parts.sig 2>/dev/null; then
                check_signature "$m/SHA256SUMS.parts"
                if ! (cd "$m" && [[ -f model.safetensors ]] && sha256sum -c --ignore-missing --quiet SHA256SUMS); then
                    rm -f "$m/model.safetensors"
                    for part in $(awk '{print $2}' "$m/SHA256SUMS.parts"); do
                        [[ $part =~ ^model\.safetensors\.part-[a-z]+$ ]] || die "the model lists a part that is not allowed: $part"
                        (cd "$m" && [[ -f $part ]] && grep " $part\$" SHA256SUMS.parts | sha256sum -c --quiet) 2>/dev/null && continue
                        PROGRESS=1 download "$mtag" "$m" "$part" || die "could not download the model; run this again"
                    done
                    (cd "$m" && sha256sum -c --quiet SHA256SUMS.parts) || die "part of the model was damaged in the download; run this again"
                    for part in $(awk '{print $2}' "$m/SHA256SUMS.parts"); do cat "$m/$part" >> "$m/model.safetensors.joining"; rm -f "$m/$part"; done
                    mv "$m/model.safetensors.joining" "$m/model.safetensors"
                fi
            fi
            for name in $(awk '{print $2}' "$m/SHA256SUMS"); do
                [[ $name =~ ^[A-Za-z0-9._-]+$ ]] || die "the model lists a file that is not allowed: $name"
                (cd "$m" && [[ -f $name ]] && grep " $name\$" SHA256SUMS | sha256sum -c --quiet) 2>/dev/null && continue
                PROGRESS=1 download "$mtag" "$m" "$name" || die "could not download the model's $name"
            done
            (cd "$m" && sha256sum -c --quiet SHA256SUMS) || { rm -rf "$m"; die "the model did not match its checksums; run this again"; }
            touch "$m/.complete"
            rm -rf "$dir"
            mv "$m" "$dir"
        fi
        models+=("${pair%%=*}=$mtag")
    done

    say "Setting up Python $PY_VERSION and MLX"
    [[ -x $venv/bin/python ]] || uv venv -q -p "$PY_VERSION" "$venv"
    if command -v nvidia-smi >/dev/null && nvidia-smi -L >/dev/null 2>&1; then
        # MLX compiles its CUDA kernels at run time with NVRTC 12.9: it is given the CUDA 12.9 headers that go with it
        # (a system CUDA of another version breaks the compile)
        uv pip install -q -p "$venv/bin/python" "mlx[cuda]==$MLX_VERSION" "nvidia-cuda-runtime-cu12==12.9.*" "nvidia-cuda-cccl-cu12==12.9.*" \
            numpy==2.5.5 tokenizers==0.23.3 evdev
        gpu=1
    else
        uv pip install -q -p "$venv/bin/python" "mlx[cpu]==$MLX_VERSION" numpy==2.5.5 tokenizers==0.23.3 evdev
    fi
    mkdir -p "$new/models" "$new/linux"
    tar xzf "$tmp/naimer-keyboard-runtime-$ver.tar.gz" -C "$new"
    for pair in "${models[@]}"; do ln -sfn "$DATA/models/${pair#*=}" "$new/models/${pair%%=*}"; done
    if (( gpu )); then
        sp=$("$venv/bin/python" -c 'import nvidia, os; print(os.path.dirname(nvidia.__path__[0]))')/nvidia
        mkdir -p "$new/cuda/include"
        for d in cuda_runtime cuda_cccl cuda_nvrtc; do
            [[ -d $sp/$d/include ]] && cp -rsn "$sp/$d/include/." "$new/cuda/include/"
        done
    fi
else
    # the Python of the front end needs evdev only; an environment set up before (with MLX, for the language model)
    # is kept as it is
    say "Setting up Python $PY_VERSION for the front end (evdev)"
    [[ -x $venv/bin/python ]] || uv venv -q -p "$PY_VERSION" "$venv"
    "$venv/bin/python" -c 'import evdev' 2>/dev/null || uv pip install -q -p "$venv/bin/python" evdev
    # the language model's runtime of an earlier install (its release files, model links, CUDA headers) goes on in the
    # new one, unchanged: it reads only when naimer-keyboard motor llama chooses it
    if [[ -d $RT/models ]]; then
        cp -a "$RT" "$new"
        rm -rf "$new/linux"
        legacy=1
    fi
    mkdir -p "$new/linux"
fi
ln -sfn "$venv" "$new/.venv"
# this fork's decoder files over the release's: its code (homerow.keymap is read by the front end, homerow.profiles by
# the settings page), its settings and the Portuguese lists (the tiny model's other readings come from them)
(cd decoder && find homerow -name '*.py' -print0 | xargs -0 cp --parents -t "$new")
cp decoder/settings.env "$new/settings.env"
cp -r decoder/lang "$new/"
cp linux/naimer_linux.py linux/phone.py linux/vkbd.py linux/screen.py linux/prompts.py linux/correct.py linux/config_ui.py linux/config.html "$new/linux/"
# naimer-core and naimer-tiny are built with Swift, set up in ~/.local/share/swift if there is none
if ! command -v swiftc >/dev/null && ! ls "$HOME"/.local/share/swift/*/usr/bin/swiftc >/dev/null 2>&1; then
    say "Downloading Swift $SWIFT_VERSION to build the typing core (about 900 MB, in ~/.local/share/swift)"
    mkdir -p "$HOME/.local/share/swift"
    if [[ -n ${PROGRESS:-} ]]; then show=--progress-bar; else show=-sS; fi
    curl -fL --retry 3 "$show" "https://download.swift.org/swift-$SWIFT_VERSION-release/ubuntu2404/swift-$SWIFT_VERSION-RELEASE/swift-$SWIFT_VERSION-RELEASE-ubuntu24.04.tar.gz" \
        | tar xz -C "$HOME/.local/share/swift" || die "could not download Swift"
fi
say "Building the typing core and the tiny model's decoder"
linux/core/build.sh "$new/linux/naimer-core" >/dev/null 2>&1 || die "naimer-core did not build (linux/core/build.sh)"
linux/tiny/build.sh "$new/linux/naimer-tiny" >/dev/null 2>&1 \
    || say "warning: naimer-tiny did not build (linux/tiny/build.sh): no tiny model reads, and the keys go through as typed"
# the tiny model, outside the runtime (a repair keeps it): checked by loading it once before it takes the place of one
if [[ -n $model && -x $new/linux/naimer-tiny ]]; then
    mkdir -p "$DATA/tiny"
    chmod 700 "$DATA/tiny"
    install -m 600 "$model" "$DATA/tiny/.naimer.bin.new"
    if "$new/linux/naimer-tiny" --check --model "$DATA/tiny/.naimer.bin.new" >/dev/null 2>&1; then
        mv -f "$DATA/tiny/.naimer.bin.new" "$DATA/tiny/naimer.bin"
    else
        rm -f "$DATA/tiny/.naimer.bin.new"
        say "warning: the tiny model $model did not load: it was not installed"
    fi
fi
systemctl --user stop naimer-keyboard.service 2>/dev/null || true
rm -rf "$RT"
mv "$new" "$RT"

# the service and the command
mkdir -p "$(dirname "$UNIT")" "$HOME/.local/bin"
cat > "$UNIT" <<EOF
[Unit]
Description=Naimer Keyboard (ten-key typing, read by the tiny model)
After=graphical-session.target
PartOf=graphical-session.target

[Service]
Environment=NAIMER_RT=$RT
Environment=NAIMER_SUPPORT=$DATA/support
ExecStart=$RT/.venv/bin/python $RT/linux/naimer_linux.py
Restart=on-failure
RestartSec=3

[Install]
WantedBy=graphical-session.target default.target
EOF
install -m 755 linux/naimer-keyboard "$HOME/.local/bin/naimer-keyboard"
systemctl --user daemon-reload
if (( ! access )); then
    systemctl --user enable naimer-keyboard.service
    say "One step left: $(id -un) cannot read the keyboards under /dev/input. Run"
    say "    sudo usermod -aG input $(id -un)"
    say "then log out and in: the keyboard starts with the session."
elif [[ -n ${NAIMER_NO_START:-} ]]; then
    systemctl --user enable naimer-keyboard.service
    say "The service is enabled but not started (NAIMER_NO_START): naimer-keyboard start"
else
    systemctl --user enable --now naimer-keyboard.service
fi
say ""
if [[ -f $DATA/tiny/naimer.bin ]]; then
    say "Installed Naimer Keyboard with the tiny model (on the CPU)."
else
    say "Installed Naimer Keyboard without the tiny model: every key goes through as typed until"
    say "    naimer-keyboard motor modelo FILE"
fi
if (( llama )) || [[ -n ${legacy:-} ]]; then
    say "The language model (legacy) is installed too: naimer-keyboard motor llama reads with it, motor pequeno goes back."
fi
say "Double-tap the right Alt key to switch the keyboard on or off. Commands: naimer-keyboard help"
