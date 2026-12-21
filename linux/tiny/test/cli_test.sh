#!/bin/bash
# naimer-keyboard motor, in a home and data folder of their own and with a systemctl that only notes what it is asked:
# choosing the tiny model and going back are reversible, and nothing changes when the model does not load.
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
check "by default: llama" grep -q "^Motor: llama" <<<"$out"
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
check "installing the model does not switch to it" test ! -e "$SUP/decoder" -a "$(restarts)" = 0
out=$(nk motor testar)
check "testar reads a sentence" grep -q "leu uma frase" <<<"$out"
nk motor pequeno >/dev/null; s=$?
check "pequeno: chosen" test $s -eq 0 -a "$(cat "$SUP/decoder" 2>/dev/null)" = tiny
check "and the service restarted" test "$(restarts)" = 1
out=$(nk motor)
check "shows pequeno" grep -q "^Motor: pequeno" <<<"$out"
nk motor llama >/dev/null; s=$?
check "llama: back, the choice gone" test $s -eq 0 -a ! -e "$SUP/decoder" -a "$(restarts)" = 2
printf 'en\n' > "$SUP/lang"
nk motor pequeno >/dev/null; s=$?
check "in English pequeno is refused, llama kept" test $s -ne 0 -a ! -e "$SUP/decoder"
rm -f "$SUP/lang"
nk motor nada >/dev/null; s=$?
check "a word it does not know" test $s -eq 2
nk teclas 26 >/dev/null && k=$(cat "$SUP/keys"); nk teclas 10 >/dev/null
check "teclas as before" test "$k" = 26 -a ! -e "$SUP/keys"
nk uninstall >/dev/null
check "uninstall removes the tiny model, keeps what you typed" test ! -e "$DATA/tiny" -a -d "$SUP"
[ $fails -eq 0 ] && echo "cli: all passed" || { echo "cli: $fails failed"; exit 1; }
