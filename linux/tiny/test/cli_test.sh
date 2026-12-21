#!/bin/bash
# naimer-keyboard motor and lingua, in a home and data folder of their own and with a systemctl that only notes what it is
# asked: the tiny model reads wherever it is installed, the language model (legacy) only where it is installed and
# chosen, English only with it; every choice is reversible, and nothing changes when the model does not load.
#   cli_test.sh NAIMER_TINY GOOD_MODEL BAD_MODEL
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
CLI=$HERE/../../naimer-keyboard
TINY=$1 GOOD=$2 BAD=$3
T=$(mktemp -d "${TMPDIR:-/tmp}/naimer-tiny-cli.XXXXXX")
trap 'rm -rf "$T"' EXIT
# never the real ones: uninstall removes the command and the service from HOME
export HOME=$T/home XDG_DATA_HOME=$T/home/.local/share
DATA=$XDG_DATA_HOME/naimer-keyboard
SUP=$DATA/support
mkdir -p "$T/bin" "$SUP" "$HOME/.local/bin"
printf '#!/bin/sh\necho "$@" >> "%s/systemctl.log"\n' "$T" > "$T/bin/systemctl"
chmod +x "$T/bin/systemctl"
export PATH=$T/bin:$PATH
fails=0
check() {    # WHAT CONDITION...
    local what=$1
    shift
    if "$@"; then echo "ok   $what"; else echo "FAIL $what"; fails=$((fails + 1)); fi
}
restarts() { grep -c restart "$T/systemctl.log" 2>/dev/null || echo 0; }
nk() { "$CLI" "$@" 2>/dev/null; }

out=$(nk motor)
check "nothing installed: no reader, keys as typed" grep -q "^Motor: nenhum" <<<"$out"
nk motor pequeno >/dev/null; s=$?
check "not installed: refused" test $s -ne 0 -a ! -e "$SUP/decoder"
mkdir -p "$DATA/rt/linux"
cp "$TINY" "$DATA/rt/linux/naimer-tiny"
nk motor pequeno >/dev/null; s=$?
check "no model: refused" test $s -ne 0 -a ! -e "$SUP/decoder"
nk motor modelo "$BAD" >/dev/null; s=$?
check "a model that does not load is not installed" test $s -ne 0 -a ! -e "$DATA/tiny/naimer.bin" -a ! -e "$DATA/tiny/.naimer.bin.new"
nk motor modelo "$GOOD" >/dev/null; s=$?
check "a model that loads is installed" test $s -eq 0 -a -f "$DATA/tiny/naimer.bin"
check "privately" test "$(stat -c %a "$DATA/tiny/naimer.bin") $(stat -c %a "$DATA/tiny")" = "600 700"
check "and read at once: the service restarted, nothing chosen" test ! -e "$SUP/decoder" -a "$(restarts)" = 1
out=$(nk motor)
check "the tiny model reads by default" grep -q "^Motor: pequeno" <<<"$out"
check "the language model is not installed" grep -q "llama (legado): não instalado" <<<"$out"
out=$(nk motor testar)
check "testar reads a sentence" grep -q "leu uma frase" <<<"$out"
nk motor llama >/dev/null; s=$?
check "llama not installed: refused" test $s -ne 0 -a ! -e "$SUP/decoder" -a "$(restarts)" = 1
nk lingua en >/dev/null; s=$?
check "English without the language model: refused" test $s -ne 0 -a ! -e "$SUP/lang"
nk teclas 26 >/dev/null && k=$(cat "$SUP/keys"); nk teclas esquerda >/dev/null && l=$(cat "$SUP/keys"); nk teclas 10 >/dev/null
check "teclas: 26, one hand and back" test "$k $l" = "26 left" -a ! -e "$SUP/keys"
# the language model as linux/install.sh --llama leaves it
mkdir -p "$DATA/rt/.venv/bin" "$DATA/rt/homerow" "$DATA/rt/models/sent"
printf '#!/bin/sh\n' > "$DATA/rt/.venv/bin/python"
chmod +x "$DATA/rt/.venv/bin/python"
touch "$DATA/rt/homerow/server.py"
out=$(nk motor)
check "installed but not chosen: the tiny model still reads" grep -q "^Motor: pequeno" <<<"$out"
n=$(restarts)
nk motor llama >/dev/null; s=$?
check "llama: chosen" test $s -eq 0 -a "$(cat "$SUP/decoder" 2>/dev/null)" = llama -a "$(restarts)" = $((n + 1))
check "shows llama" grep -q "^Motor: llama" <<<"$(nk motor)"
nk lingua en >/dev/null; s=$?
check "English with the language model chosen" test $s -eq 0 -a "$(cat "$SUP/lang" 2>/dev/null)" = en
nk motor pequeno >/dev/null; s=$?
check "in English pequeno is refused, llama kept" test $s -ne 0 -a "$(cat "$SUP/decoder")" = llama
nk lingua pt >/dev/null
nk motor pequeno >/dev/null; s=$?
check "pequeno: back from llama" test $s -eq 0 -a "$(cat "$SUP/decoder" 2>/dev/null)" = tiny
check "shows pequeno" grep -q "^Motor: pequeno" <<<"$(nk motor)"
nk motor nada >/dev/null; s=$?
check "a word it does not know" test $s -eq 2
nk uninstall >/dev/null
check "uninstall removes the tiny model, keeps what you typed" test ! -e "$DATA/tiny" -a -d "$SUP"
[ $fails -eq 0 ] && echo "cli: all passed" || { echo "cli: $fails failed"; exit 1; }
