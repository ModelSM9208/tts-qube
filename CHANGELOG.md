# Changelog

## v1.0 (2026-12-29)

First public release.

### Added

- `tts/speak.py`: Kokoro-82M through `kokoro-onnx` 0.7.0 on CPU. Text on stdin, audio on stdout and nothing else. WAV output by default; `--raw` streams 24 kHz 16-bit mono PCM as it synthesizes.
- Streaming with a producer thread and a bounded queue. The first chunk is the first sentence alone (speech starts in about 2 s); later chunks double in size up to about 400 characters so synthesis stays ahead of playback.
- `user.Speak` qrexec service: one-way by construction (stdout to `/dev/null`), cuts off a previous call, streams to `pacat`.
- `user.SpeakStop` qrexec service: stops the script, synthesis and playback, matching processes by exact name or anchored command line.
- Hash-pinned lock (`build/requirements.txt`, 13 packages) for an offline install with `--require-hashes --no-index`.
- Fix for the clipped first word: WirePlumber suspend disabled in the `tts` qube, and output-only suspend disabled in dom0.
- `tools/tamper-test.sh`, `tools/speak-test.sh`, `tools/make-lockbox.sh`.
- dom0 policy snippet and WirePlumber rule, to apply by hand.

### Known issues

- Comments in `user.SpeakStop` still describe `paplay` as the player and `pacat` as the warm-up only. Since streaming, `pacat` is the player; the code already stops both.
- The first sound after dom0 boots may still clip once: outputs start out suspended, and the rule only keeps them from suspending again.
- At a real-time factor above about 0.5 (a slower or busier CPU), short gaps can appear between chunks. Give `tts` another vCPU.
- `speak.py` caps input at 200 KB, about 30,000 words: a chapter fits, a whole manuscript doesn't.
