#!/usr/bin/env bash
# tamper-test.sh: prove --require-hashes actually refuses a wheel whose hash
# doesn't match the lock. Run in tts.
#
#   1. CONTROL: install from the real lock into a throwaway venv. Must SUCCEED,
#      or the test harness itself is broken and a "pass" below means nothing.
#   2. TAMPER: flip one character of the hash that matches the real
#      kokoro-onnx wheel, install again. Must FAIL with a hash mismatch.
#
# Why that specific hash: a package can list many hashes (one per platform
# file). Pip accepts the wheel if ANY of them matches, so tampering an
# unrelated platform's hash proves nothing. We tamper the one that matches
# the file on disk, so no other line can rescue it.
#
# Touches nothing outside a temp directory. Your real venv is not used.

set -u
KOKORO="$HOME/.local/share/kokoro"
LOCK="$KOKORO/build/requirements.txt"
WHEELS="$KOKORO/build/wheelhouse"
TARGET_GLOB="kokoro_onnx-*.whl"

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

pip_install() {  # $1 = venv dir, $2 = lock file
  "$1/bin/pip" install --quiet --require-hashes --only-binary :all: \
    --no-index --find-links "$WHEELS" -r "$2"
}

# --- 1. control ------------------------------------------------------------
echo "== CONTROL: real lock, fresh venv (must succeed)"
python3 -m venv "$WORK/control"
if ! pip_install "$WORK/control" "$LOCK" > "$WORK/control.log" 2>&1; then
  echo "FAIL: control install failed, the harness is broken. Log:"
  cat "$WORK/control.log"
  exit 2
fi
echo "   ok: installs cleanly"

# --- 2. tamper -------------------------------------------------------------
wheel=( "$WHEELS"/$TARGET_GLOB )
[ "${#wheel[@]}" -eq 1 ] && [ -f "${wheel[0]}" ] || { echo "FAIL: expected 1 $TARGET_GLOB"; exit 2; }
real=$(sha256sum < "${wheel[0]}" | cut -d' ' -f1)

hits=$(grep -c -- "--hash=sha256:$real" "$LOCK")
[ "$hits" -eq 1 ] || { echo "FAIL: wheel's hash found $hits times in lock (expected 1)"; exit 2; }

# Flip the last hex digit: 0 -> 1, anything else -> 0.
last=${real: -1}
if [ "$last" = 0 ]; then new_last=1; else new_last=0; fi
fake=${real%?}$new_last

sed "s/--hash=sha256:$real/--hash=sha256:$fake/" "$LOCK" > "$WORK/tampered.txt"
changed=$(diff "$LOCK" "$WORK/tampered.txt" | grep -c '^>')
[ "$changed" -eq 1 ] || { echo "FAIL: expected 1 changed line, got $changed"; exit 2; }

echo "== TAMPER: $(basename "${wheel[0]}")"
echo "   real: $real"
echo "   lock: $fake"
python3 -m venv "$WORK/tampered"
if pip_install "$WORK/tampered" "$WORK/tampered.txt" > "$WORK/tamper.log" 2>&1; then
  echo "FAIL: install SUCCEEDED with a wrong hash. --require-hashes is not protecting you."
  exit 1
fi

if grep -q "DO NOT MATCH THE HASHES" "$WORK/tamper.log"; then
  echo "   ok: refused with a hash mismatch"
  echo
  echo "PASS: control installs, tampered lock is refused"
  exit 0
fi

echo "FAIL: install failed, but not with the hash-mismatch message. Log:"
cat "$WORK/tamper.log"
exit 1
