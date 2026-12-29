#!/usr/bin/env python3
"""speak.py: text on stdin -> Kokoro TTS -> audio on stdout.

Two output modes:
  default   one WAV file, written after all text is synthesized
            (used by speak-test.sh)
  --raw     STREAMING: raw signed 16-bit little-endian mono PCM at 24000 Hz,
            written chunk by chunk as it is synthesized (used by user.Speak):
              ... | speak.py --raw | pacat --format=s16le --rate=24000 --channels=1

Streaming design: a background thread synthesizes chunks into a queue; the
main thread writes them to stdout. Writing blocks at playback speed, but that
never stalls synthesis, which runs ~2.4x faster than real time and so stays
ahead. The first chunk is the first sentence alone, so speech starts fast.

Writes ONLY audio to stdout. Everything else goes to stderr, so as the qrexec
service nothing but sound ever leaves the process.

Settings (environment, all optional):
    KOKORO_VOICE   voice name from VOICES.md          (default: af_heart)
    KOKORO_SPEED   float, 0.5 to 2.0                   (default: 1.0)
    KOKORO_LANG    espeak language code                (default: en-us)
    KOKORO_LEAD    seconds of silence before speech    (default: 0.3)
"""
import io
import os
import queue
import re
import sys
import threading
import wave

import numpy as np
import onnxruntime as ort
from kokoro_onnx import Kokoro

# The fp16 model makes onnxruntime print ~150 harmless "can't constant fold
# Reciprocal node" warnings on every load. 3 = errors only.
ort.set_default_logger_severity(3)

BASE = os.path.expanduser("~/.local/share/kokoro/models")
MODEL = os.path.join(BASE, "kokoro-v1.0.fp16.onnx")
VOICES = os.path.join(BASE, "voices-v1.0.bin")
MAX_BYTES = 200_000      # ~30k words; caps how much one call can make us chew
RATE = 24000             # Kokoro's output rate; --raw consumers are told this
CHUNK_CHARS = 400        # target chunk size: bounds the wait per chunk
PARA_GAP = 0.35          # seconds of silence between paragraphs
QUEUE_MAX = 64           # chunks buffered ahead (~25 s each): caps memory

SENTENCE_END = re.compile(r"(?<=[.!?…])[\"'”’)\]]*\s+")


def fail(msg: str, code: int = 1) -> "None":
    print(f"speak.py: {msg}", file=sys.stderr)
    sys.exit(code)


def chunk_text(text: str) -> "list[tuple[str, bool]]":
    """Split into (chunk, ends_paragraph) pairs, sized to stream without gaps.

    Paragraphs split on blank lines, then into sentences. Chunks never cross
    a paragraph end. The first chunk is the first sentence alone (fast first
    audio); after that the size limit DOUBLES each chunk up to CHUNK_CHARS.
    Why ramp: while chunk N plays, chunk N+1 must finish synthesizing. At a
    real-time factor under 0.5, a chunk up to twice the audio already queued
    is always ready in time; one big chunk right after a short first
    sentence would leave a gap.
    """
    sentences: "list[tuple[str, bool]]" = []   # (sentence, ends_paragraph)
    for para in re.split(r"\n\s*\n", text):
        para = " ".join(para.split())
        parts = [s for s in SENTENCE_END.split(para) if s.strip()]
        for j, s in enumerate(parts):
            sentences.append((s, j == len(parts) - 1))

    chunks: "list[tuple[str, bool]]" = []
    group, limit = "", 0
    for s, ends_para in sentences:
        if not chunks and not group:
            chunks.append((s, ends_para))          # first sentence alone
            limit = max(2 * len(s), 60)
            continue
        if group and len(group) + 1 + len(s) > limit:
            chunks.append((group, False))
            limit = min(2 * limit, CHUNK_CHARS)
            group = ""
        group = f"{group} {s}" if group else s
        if ends_para:
            chunks.append((group, True))
            limit = min(2 * limit, CHUNK_CHARS)
            group = ""
    if group:
        chunks.append((group, True))
    return chunks


def to_pcm(samples: "np.ndarray") -> bytes:
    """float [-1, 1] -> 16-bit little-endian PCM bytes."""
    return (np.clip(samples, -1.0, 1.0) * 32767).astype("<i2").tobytes()


def silence(seconds: float) -> bytes:
    return b"\x00\x00" * int(RATE * seconds)


def main() -> None:
    raw_mode = "--raw" in sys.argv[1:]

    raw = sys.stdin.buffer.read(MAX_BYTES + 1)
    if len(raw) > MAX_BYTES:
        fail(f"input over {MAX_BYTES} bytes, refusing", 2)
    text = raw.decode("utf-8", errors="replace").strip()
    if not text:
        fail("no text on stdin", 2)

    voice = os.environ.get("KOKORO_VOICE", "af_heart")
    lang = os.environ.get("KOKORO_LANG", "en-us")
    try:
        speed = float(os.environ.get("KOKORO_SPEED", "1.0"))
        lead = float(os.environ.get("KOKORO_LEAD", "0.3"))
    except ValueError:
        fail("KOKORO_SPEED and KOKORO_LEAD must be numbers", 2)
    if not 0.5 <= speed <= 2.0:
        fail("KOKORO_SPEED must be between 0.5 and 2.0", 2)
    if not 0.0 <= lead <= 2.0:
        fail("KOKORO_LEAD must be between 0 and 2 seconds", 2)

    chunks = chunk_text(text)
    if not chunks:
        fail("no speakable text", 2)

    kokoro = Kokoro(MODEL, VOICES)

    get_voices = getattr(kokoro, "get_voices", None)
    if get_voices is not None:
        available = sorted(get_voices())
        if voice not in available:
            fail(f"unknown voice '{voice}'. Available: {', '.join(available)}", 2)

    # --- producer: synthesize every chunk into the queue -------------------
    q: "queue.Queue[object]" = queue.Queue(maxsize=QUEUE_MAX)
    DONE = object()

    def produce() -> None:
        try:
            for i, (chunk, ends_para) in enumerate(chunks):
                samples, sr = kokoro.create(chunk, voice=voice, speed=speed, lang=lang)
                if int(sr) != RATE:
                    raise RuntimeError(f"model returned {sr} Hz, expected {RATE}")
                pcm = to_pcm(samples)
                if i == 0:
                    pcm = silence(lead) + pcm
                if ends_para and i != len(chunks) - 1:
                    pcm += silence(PARA_GAP)
                q.put(pcm)
            q.put(DONE)
        except BaseException as e:  # hand any failure to the main thread
            q.put(e)

    threading.Thread(target=produce, name="synth", daemon=True).start()

    # --- consumer --------------------------------------------------------
    out = sys.stdout.buffer
    if raw_mode:
        try:
            while True:
                item = q.get()
                if item is DONE:
                    break
                if isinstance(item, BaseException):
                    fail(f"synthesis failed: {item}", 2 if isinstance(item, ValueError) else 1)
                out.write(item)       # blocks at playback speed; synth runs on
                out.flush()
        except BrokenPipeError:
            # Player went away (user.SpeakStop, or a newer call cut us off).
            try:
                sys.stdout = None
            finally:
                os._exit(0)
        return

    # WAV mode: gather everything, then write one file.
    pieces = []
    while True:
        item = q.get()
        if item is DONE:
            break
        if isinstance(item, BaseException):
            fail(f"synthesis failed: {item}", 2 if isinstance(item, ValueError) else 1)
        pieces.append(item)

    # Build the WAV in memory: wave wants to seek to patch its header, and a
    # pipe can't seek. One write to stdout, then done.
    buf = io.BytesIO()
    with wave.open(buf, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(RATE)
        w.writeframes(b"".join(pieces))
    out.write(buf.getvalue())
    out.flush()


if __name__ == "__main__":
    main()
