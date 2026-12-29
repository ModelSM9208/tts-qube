#!/usr/bin/env bash
# speak-test.sh: first spoken test of Kokoro in tts, with timing.
#
#   1. Synthesize a short paragraph to a temp WAV, timing it.
#   2. Report audio length and real-time factor (synthesis time / audio time;
#      under 1.0 means faster than real time).
#   3. Play it with paplay.
#
# Usage: ./speak-test.sh [voice]      (default voice: af_heart)

set -u
KOKORO="$HOME/.local/share/kokoro"
PY="$KOKORO/venv/bin/python"
SPEAK="$KOKORO/speak.py"
export KOKORO_VOICE="${1:-af_heart}"

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
WAV="$WORK/test.wav"

TEXT='The lockbox was signed, the voice files checked out, and the quarantine let everything through. Now we find out how fast this qube can actually talk.'

echo "Voice: $KOKORO_VOICE  vCPUs: $(nproc)"
echo "Synthesizing..."
start=$(date +%s.%N)
if ! printf '%s' "$TEXT" | "$PY" -I "$SPEAK" > "$WAV"; then
  echo "FAIL: speak.py exited non-zero (see the message above)"
  exit 1
fi
end=$(date +%s.%N)

[ -s "$WAV" ] || { echo "FAIL: no audio produced"; exit 1; }

"$PY" -I - "$WAV" "$start" "$end" <<'PY'
import sys, wave
path, start, end = sys.argv[1], float(sys.argv[2]), float(sys.argv[3])
with wave.open(path) as w:
    secs = w.getnframes() / w.getframerate()
    rate = w.getframerate()
synth = end - start
print(f"Synthesis: {synth:.2f} s   Audio: {secs:.2f} s at {rate} Hz   "
      f"Real-time factor: {synth/secs:.2f}")
PY

echo "Playing..."
paplay "$WAV" || { echo "FAIL: paplay could not play the file"; exit 1; }
echo "Done. Did it sound right?"
