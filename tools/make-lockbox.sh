#!/usr/bin/env bash
# make-lockbox.sh: pack the tested Kokoro TTS kit in tts for archiving in vault.
#
# Builds a staging copy, checks it, writes a per-file manifest, then tars it.
# The venv is never copied (it is rebuilt offline from the wheelhouse), and
# tar also excludes any 'venv' directory as a second guard.
#
# Output: ~/kokoro-lockbox-YYYY-MM-DD.tar.gz, then prints its listing and SHA-256.
#
# Layout inside the archive:
#   kokoro-lockbox/
#     MANIFEST.sha256          sha256 of every other file (check with sha256sum -c)
#     build/                   requirements.in, requirements.txt, wheelhouse/ (13 wheels)
#     models/                  kokoro-v1.0.fp16.onnx, voices-v1.0.bin, models.sha256
#     speak.py
#     qubes-rpc/               user.Speak, user.SpeakStop
#     wireplumber/             90-no-suspend.conf
#     tests/                   tamper-test.sh, speak-test.sh
#
# Not included (dom0, record in the runbook): the qrexec policy lines and
# dom0's 51-no-output-suspend.conf.

set -euo pipefail

K="$HOME/.local/share/kokoro"
RPC="/usr/local/etc/qubes-rpc"
WP="$HOME/.config/wireplumber/wireplumber.conf.d/90-no-suspend.conf"
TESTS_DIR="${TESTS_DIR:-$HOME/Documents}"   # where tamper-test.sh / speak-test.sh live
EXPECT_WHEELS=13
OUT="$HOME/kokoro-lockbox-$(date +%F).tar.gz"

die() { echo "make-lockbox: $*" >&2; exit 1; }

# --- every source must exist before we start --------------------------------
for f in "$K/build/requirements.in" "$K/build/requirements.txt" "$K/build/wheelhouse" \
         "$K/models/kokoro-v1.0.fp16.onnx" "$K/models/voices-v1.0.bin" \
         "$K/models/models.sha256" "$K/speak.py" \
         "$RPC/user.Speak" "$RPC/user.SpeakStop" "$WP" \
         "$TESTS_DIR/tamper-test.sh" "$TESTS_DIR/speak-test.sh"; do
  [ -e "$f" ] || die "missing: $f"
done
[ -e "$OUT" ] && die "already exists: $OUT (move or delete it first)"

STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
B="$STAGE/kokoro-lockbox"
mkdir -p "$B/qubes-rpc" "$B/wireplumber" "$B/tests"

# --- copy (no venv: only build/ and models/ come from the kokoro dir) --------
cp -a "$K/build" "$K/models" "$K/speak.py" "$B/"
cp -a "$RPC/user.Speak" "$RPC/user.SpeakStop" "$B/qubes-rpc/"
cp -a "$WP" "$B/wireplumber/"
cp -a "$TESTS_DIR/tamper-test.sh" "$TESTS_DIR/speak-test.sh" "$B/tests/"

# --- check the staged copy, not the originals --------------------------------
shopt -s nullglob
wheels=("$B/build/wheelhouse"/*.whl)
[ "${#wheels[@]}" -eq "$EXPECT_WHEELS" ] || die "expected $EXPECT_WHEELS wheels, found ${#wheels[@]}"
[ -z "$(find "$B" -name venv)" ] || die "a venv directory got staged"
[ -z "$(find "$B" -type l)" ] || die "staged tree contains symlinks"
( cd "$B/models" && sha256sum --quiet -c models.sha256 ) || die "model hashes do not match"

# --- manifest of every file, relative paths ---------------------------------
( cd "$B" && find . -type f ! -name MANIFEST.sha256 -print0 | sort -z \
    | xargs -0 sha256sum > MANIFEST.sha256 )

# --- pack: sorted, ownership normalized, venv excluded as a second guard -----
tar --exclude=venv --sort=name --owner=0 --group=0 --numeric-owner \
    -C "$STAGE" -czf "$OUT" kokoro-lockbox

echo "== Listing (check: only d/- entries, no absolute paths, no ..):"
tar -tvf "$OUT"
echo
echo "== Files: $(tar -tf "$OUT" | grep -vc '/$')"
echo "== SHA-256:"
sha256sum "$OUT"
