# Offline neural read-aloud on Qubes OS: Kokoro TTS as a qrexec service

## What this builds

This guide sets up natural-sounding, fully offline text-to-speech on Qubes OS: you highlight a chapter in your writing qube, and a separate, networkless qube reads it aloud with the Kokoro neural voice.

I wanted it for proofreading. Reading your own prose silently, your brain fills in what you meant to write; hearing it read back catches dropped words, doubled words and clumsy rhythm. The stock Linux voices (espeak-ng) are too robotic to listen to for long, and cloud TTS means sending unpublished drafts to someone else’s servers.

**What you end up with:**

- A `tts` qube with **no network at all**, running Kokoro-82M (Apache 2.0) on CPU through `kokoro-onnx`. On 2 vCPUs it synthesizes about 2.4 times faster than real time.
- Two qrexec services, `user.Speak` and `user.SpeakStop`. Your writing qube pipes text in; audio comes out of your speakers; **nothing comes back**.
- Streaming playback: a whole chapter starts speaking in about 2 seconds, with no gaps between paragraphs.
- A hash-pinned, offline-installable dependency set (13 wheels), verified against independent witnesses.
- A signed rebuild kit in `vault`, verifiable with either of two YubiKeys.

**TL;DR of the hard parts:** pin everything with `pip-compile --generate-hashes` and install with `--no-index`; never build a shell command out of the text you want spoken; and if the first word of every clip gets cut off, it is audio-output suspend, at two levels (the qube’s PipeWire and dom0’s HDMI output), not your TTS engine.

## Repository layout

```
build/      requirements.in and the hash-pinned requirements.txt (kokoro-onnx 0.7.0, Python 3.14)
models/     models.sha256 only; the model files are downloaded from upstream (Step 2.3)
tts/        everything that goes into the tts qube: speak.py, the two qrexec services, a WirePlumber override
dom0/       lines and files to read and type into dom0 BY HAND; nothing here is meant to be scripted
tools/      tamper-test.sh, speak-test.sh, make-lockbox.sh
docs/       the architecture diagram
```

No wheels or model files are committed. The fp16 model is 164 MB, over GitHub's per-file limit, and redistributing other people's binaries would make this repo the thing you have to trust. Fetch them from their original sources and verify them as Step 2 describes.

## Quick start (if you already know Qubes)

1. Create `tts`: an AppVM on a Fedora 44 template, net qube none, 2 vCPUs. Check `paplay` works.
2. In a networked disposable: `pip-compile --generate-hashes` from `build/requirements.in`, `pip download` the wheelhouse, `curl` the two model files, check them against the release page's digests from a different qube.
3. Copy the files (flat) into `tts`, `sha256sum -c models.sha256`, create the venv, install with `--require-hashes --no-index --find-links`, run `tools/tamper-test.sh`.
4. Install `tts/speak.py` to `~/.local/share/kokoro/`, the two services to `/usr/local/etc/qubes-rpc/` (`chmod +x`), and the WirePlumber override; restart WirePlumber.
5. In dom0: the policy lines and, if first words clip, the output-suspend rule.
6. From your writing qube: `soffice --cat chapter.odt | qrexec-client-vm tts user.Speak`.

Every step is explained, with the reasoning, below.

### Verify this repo

Every commit and the `v1.0` tag are signed with a hardware-backed SSH key
(YubiKey, `ED25519-SK`). Verifying doesn't need a YubiKey, only `git` 2.34+
and OpenSSH 8.2+. This repo uses SHA-256 object IDs, so you need
git 2.30 or newer to clone it at all.

**Signing keys**

| Key     | Fingerprint                                           |
|---------|-------------------------------------------------------|
| Primary | `SHA256:WZ8RsukLaYSwTNfyJARtl3iCkrG1NwssLQz9Ua2SFG0`  |
| Backup  | `SHA256:TGdDUwtM+1BSnnavaCLOv9RsE2wc7WWqecGwh+Ki/fM`  |

### 1. Check the keys against an independent source

`docs/allowed_signers` ships inside this repo, so on its own it proves
nothing: anyone who could tamper with the code could swap the keys too.
Compare it with the signing keys GitHub holds for my account:

```sh
curl -s https://api.github.com/users/ModelSM9208/ssh_signing_keys \
  | grep -o 'sk-ssh-ed25519@openssh.com [A-Za-z0-9+/=]*'
awk '{print $3, $4}' docs/allowed_signers
```

Both commands should print the same two keys. To compare fingerprints
instead, run `awk '{print $3, $4}' docs/allowed_signers | ssh-keygen -lf -`
and check the output against the table above.

**If the keys don't match, stop here.**

### 2. Point git at the signers file

From the root of your clone:

```sh
git config gpg.ssh.allowedSignersFile "$PWD/docs/allowed_signers"
```

This only affects your clone of this repo, not your global git config.

### 3. Verify the tag and the commits

```sh
git verify-tag v1.0
git log --show-signature -1
```

### 4. What success looks like

```
Good "git" signature for 153126371+ModelSM9208@users.noreply.github.com with ED25519-SK key SHA256:WZ8RsukLaYSwTNfyJARtl3iCkrG1NwssLQz9Ua2SFG0
```

Releases may also be signed with the backup key (`SHA256:TGdD…`), which is
equally valid.

If you see `No signature`, `Could not verify signature`, or a fingerprint
not in the table above, **don't use these files.** Report it privately as
described in [SECURITY.md](SECURITY.md).

## Architecture and threat model

Four qubes share the work, and text only ever flows toward the speakers.

| Qube | Network | Role |
| --- | --- | --- |
| `downloader` (disposable) | yes | Fetches wheels and model files, compiles the lock. Thrown away after. |
| `quarantine` (optional, disposable) | none | Malware-scans the downloads before they go further. Skip it if you have no scanning stage. |
| `tts` (AppVM) | **none** | Runs Kokoro. Holds the services. Never talks to the internet. |
| `<writing-qube>` | your choice | Where you write. Calls `user.Speak` with the text. |
| `vault` | none | Stores the signed rebuild kit. Never executes it. |

[my quarantine repo](https://github.com/ModelSM9208/quarantine-qube)

**Data flow:** `downloader` → `quarantine` → `tts` for installation; `<writing-qube>` → `tts` over qrexec for speech; `tts` → `vault` once, for the archive.

![Text flows into the offline tts qube; only sound comes out](docs/architecture.png)

**What each design choice defends against:**

- **No network in `tts`.** Kokoro, onnxruntime and espeak-ng all parse your text. If one of them had an exploitable bug, a compromised `tts` still could not send your manuscript anywhere.
- **One-way qrexec channel.** A qrexec service’s stdout goes back to the caller. `user.Speak` sends stdout to `/dev/null` on its first line, so even a compromised `tts` has nothing to talk back through. stderr goes to `tts`’s own journal.
- **No shell interpolation.** The text flows pipe to pipe (stdin → Python → audio player). It is never pasted into a command string, so there is no quoting to get wrong.
- **Hash-pinned, offline install.** Every rebuild installs byte-identical wheels from a local wheelhouse with `--require-hashes --no-index`. Upstream drift, yanked releases or a later PyPI compromise cannot reach a rebuild.
- **Signed archive.** The kit in `vault` is signed with FIDO2 SSH keys on two YubiKeys, so tampering is detectable and either key can vouch for it.

## Prerequisites and tested versions

Everything below was built and tested in December 2026 with these versions; newer ones will mostly work, but re-check anything version-specific.

| Component | Version |
| --- | --- |
| Qubes OS | 4.3 |
| Template for `tts` and `downloader` | Fedora 44 (Python 3.14.11) |
| Audio stack (qube and dom0) | PipeWire 1.2.8 + WirePlumber 0.5 |
| `kokoro-onnx` | 0.7.0 (MIT) |
| `onnxruntime` | 1.32.0 |
| Model | `kokoro-v1.0.fp16.onnx` + `voices-v1.0.bin` from the `kokoro-onnx` release `model-files-v1.1` (Apache 2.0 weights) |

**You need:**

- A template with only standard-repo packages. `paplay`, `pacat` and `pactl` come with the PulseAudio utilities that Fedora templates already ship; nothing in this guide installs into a template.
- A disposable qube with network for downloads.
- Optional: a scanning `quarantine` stage, a `vault` qube, and one or two YubiKeys with a FIDO2 PIN set (only for the signed archive in Step 8).
- Two placeholders used throughout: `<writing-qube>` is the qube you write in; `tts` is the new qube.

Licences, briefly: Kokoro’s weights are Apache 2.0 and `kokoro-onnx` is MIT, both of which permit commercial use (check the licences yourself if that matters to you). That is not true of every neural TTS model: Coqui XTTS-v2, for example, is non-commercial only.

## Step 1: Create the networkless `tts` qube

Create an AppVM named `tts` on your standard Fedora 44 template with **net qube: none**, 2 vCPUs and about 2 GB of maximum memory. Everything out-of-repo will live in its home directory, so the template stays untouched.

Prove the audio path before any TTS is involved:

```
paplay /usr/share/sounds/<any .oga or .wav file>
```

Then check the Python version, because the wheels you are about to download are built for one specific version:

```
python3 --version     # Python 3.14.x here; the downloader must match
```

Run the same check in your `downloader` disposable. If the two disagree, the wheelhouse will not install. Build both on the same template to avoid that.

## Step 2: Fetch and pin everything in a disposable

All network access happens in a throwaway `downloader`. The goal is a lock file with a hash for every wheel, a local wheelhouse of those exact wheels, and the two model files, each checked against a witness outside `downloader`.

### 2.1 Compile the lock

Install pip-tools in its own venv, never in the runtime venv. (Installing pip-tools is itself a trust-on-first-use moment.)

```
python3 -m venv ~/pip-tools && . ~/pip-tools/bin/activate
pip install pip-tools
echo 'kokoro-onnx==0.7.0' > requirements.in
pip-compile --generate-hashes --strip-extras
diff requirements.txt <this repo>/build/requirements.txt   # optional cross-check
```

Pin `kokoro-onnx` to a version you chose on purpose. **Read the output before trusting it.** For 0.7.0 on Python 3.14 the lock resolves to 13 packages:

| Package | Pulled in by | Worth knowing |
| --- | --- | --- |
| `kokoro-onnx` | you | The engine wrapper |
| `onnxruntime`, `numpy`, `packaging`, `flatbuffers`, `protobuf` | kokoro-onnx / onnxruntime | onnxruntime is the big native-code parser; watch its changelog |
| `espeakng-loader` | kokoro-onnx | Ships espeak-ng’s **native library** inside the wheel (the phonemizer) |
| `phonemizer` | kokoro-onnx | Upstream `phonemizer`; older kokoro-onnx releases used `phonemizer-fork` |
| `joblib`, `cloudpickle`, `attrs`, `dlinfo`, `typing-extensions` | phonemizer | `cloudpickle` is a pickle serializer; harmless unless something unpickles foreign data |

No `soundfile`: the examples use it to write WAV files, but Python’s built-in `wave` module does that without another native library.

### 2.2 Build the wheelhouse

```
pip download -r requirements.txt --only-binary :all: -d wheelhouse
ls wheelhouse | wc -l     # expect 13
```

Hash checking turns on automatically when the requirements file contains `--hash` lines, so this download is verified against the lock. Note the trailing colon in `:all:`; without it pip silently treats `:all` as a package name and the wheels-only guard is off.

**Caveat about the lock:** it lists hashes for every file PyPI has for each version (all platforms, plus source distributions). The offline install in Step 3 is what narrows it to your exact bytes.

### 2.3 Fetch the model files

They are GitHub release assets of `thewh1teagle/kokoro-onnx`, not Python packages. Use the **`model-files-v1.1`** release: its re-exports of the v1.0 model add the duration output that kokoro-onnx 0.6.0+ uses and fix the speed input.

```
curl -L -O 'https://github.com/thewh1teagle/kokoro-onnx/releases/download/model-files-v1.1/kokoro-v1.0.fp16.onnx'
curl -L -O 'https://github.com/thewh1teagle/kokoro-onnx/releases/download/model-files-v1.1/voices-v1.0.bin'
```

fp16 is half the size of full precision (about 164 MB) with near-identical output; int8 is noticeably further off. Don’t use the `.pt` voice files from the `hexgrad/Kokoro-82M` Hugging Face repo: they are for the PyTorch package, and `.pt` files are pickles, which run code when loaded.

### 2.4 Check the model files against an independent witness

GitHub shows a SHA-256 digest beside each release asset. **Open the release page in a different qube** from the one that downloaded the files, copy the two digests across with the Qubes clipboard, and check exactly rather than by eye:

```
cat > models.sha256 <<'EOF'
<digest from the release page>  kokoro-v1.0.fp16.onnx
<digest from the release page>  voices-v1.0.bin
EOF
sha256sum -c models.sha256     # both must say OK
```

This repo's [`models/models.sha256`](models/models.sha256) holds the digests I verified in December 2026. Treat it as one more witness, not a replacement: take the digests from the release page yourself and compare all three. `models.sha256` travels with the files, because the check that counts is the one you rerun inside `tts`.

For the wheels, the same idea applies: spot-check a couple of hashes (onnxruntime above all) against PyPI’s file pages from another qube. Only the hash text crosses qubes, never the file.

## Step 3: Move the files into `tts` and install offline

### 3.1 Transfer

Copy the **files, not the folder**: 13 wheels, `requirements.in`, `requirements.txt`, the two model files and `models.sha256`, 18 files in all.

```
qvm-copy-to-vm quarantine wheelhouse/*.whl requirements.in requirements.txt \
  kokoro-v1.0.fp16.onnx voices-v1.0.bin models.sha256
```
[my quarantine repo](https://github.com/ModelSM9208/quarantine-qube)

If you have a scanning stage, scan everything there before forwarding it to `tts`. If not, copy straight to `tts`. Either way the files arrive flat in `~/QubesIncoming/<source>/`.

Two things I learned the hard way with a scanning qube: refresh the virus signatures **before** a session (a stale database correctly refuses every file), and batch the forward into one `qvm-copy-to-vm` call so you get one dom0 dialog, not eighteen.

### 3.2 Verify where it counts, then lay it out

In `tts`, run the model check against the copies that actually arrived:

```
cd ~/QubesIncoming/<source>
sha256sum -c models.sha256     # both OK, here, in tts
```

Then give each job its own directory under `~/.local/share/kokoro/`:

| Directory | Contents | Lifetime |
| --- | --- | --- |
| `venv/` | the Python runtime | Disposable, rebuilt from the wheelhouse |
| `build/` | `requirements.in`, `requirements.txt` | Reference |
| `build/wheelhouse/` | the 13 wheels | Reference |
| `models/` | the `.onnx`, the `.bin`, `models.sha256` | Reference |

Keep the venv separate from everything else. If the models live inside the venv directory, every rebuild deletes them.

### 3.3 Offline install

```
K=~/.local/share/kokoro
python3 -m venv $K/venv
$K/venv/bin/pip install --require-hashes --only-binary :all: \
  --no-index --find-links $K/build/wheelhouse -r $K/build/requirements.txt
```

`tts` has no network, so `--no-index` is enforced by the hardware anyway; keep the flag so the command means what it says.

### 3.4 Prove the hash check actually bites

A guard you have never seen fail is a guess. [`tools/tamper-test.sh`](tools/tamper-test.sh) runs two installs into throwaway venvs: the real lock (must **succeed**, or the harness itself is broken) and a lock with one character flipped in the hash of the real `kokoro-onnx` wheel (must **fail** with pip’s hash-mismatch message).

It flips that specific hash on purpose. pip accepts a wheel if *any* of its listed hashes matches, so tampering with another platform’s hash would “pass” without proving anything.

## Step 4: `speak.py` and the first spoken test

[`tts/speak.py`](tts/speak.py) is the engine: text on stdin, audio on stdout, and **nothing but audio on stdout**. Errors go to stderr. That separation is what lets it become a one-way service later. Put it at `~/.local/share/kokoro/speak.py`.

What it does:

- Caps input at 200 KB (about 30,000 words) and refuses empty input or bad settings with exit code 2.
- Takes its settings from the environment: `KOKORO_VOICE` (default `af_heart`), `KOKORO_SPEED` (0.5 to 2.0), `KOKORO_LANG` (default `en-us`) and `KOKORO_LEAD` (seconds of silence before speech, default 0.3).
- Silences onnxruntime’s warnings. The fp16 model prints about 150 harmless “can’t constant fold Reciprocal node” lines on every load; left on, they would flood the journal.
- Rejects an unknown voice with a one-line list of the voices that exist, instead of a traceback.
- Has two output modes: one WAV file (default), or `--raw`, which streams raw PCM as each chunk is synthesized (Step 7).

Run it with the venv’s Python and `-I` (isolated mode, so no environment variables or user site-packages leak in):

```
printf 'Hello there.' | ~/.local/share/kokoro/venv/bin/python -I \
  ~/.local/share/kokoro/speak.py | paplay
```

[`tools/speak-test.sh`](tools/speak-test.sh) times a short paragraph and reports the **real-time factor**: synthesis time divided by audio length. On 2 vCPUs I measured **0.41 to 0.46**, about 2.4 times faster than real time, including model load.

**Voice names** follow a pattern: the first letter is the accent (`a` American, `b` British), the second the gender (`f` or `m`), then a name. `af_heart` is a highly graded American female voice; `am_michael` and `am_adam` are American male. There is no `am_heart`. The model card’s `VOICES.md` on Hugging Face lists them all with quality grades; it is documentation only, not a download.

## Step 5: Fix the clipped first word

If the first word of every clip comes out as “sting after a pause” instead of “Testing after a pause”, but only after a few seconds of quiet, the cause is **audio-output suspend**, and on my system it happened at two levels. Padding the audio with silence does not fix it; I tried up to a full second.

### 5.1 Diagnose with timing

Play, wait 3 seconds, play; then play, wait 8 seconds, play. If the 3-second gap is fine and the 8-second gap clips, the threshold is near **5 seconds**, WirePlumber’s default suspend timeout. Then check the qube’s output after 10 seconds of quiet:

```
pactl list sinks short     # qubes-sink ... SUSPENDED
```

Why padding fails: the player pushes audio faster than real time, so the first second or more, silence included, is already buffered when the output wakes, and the wake-up throws that buffer away.

### 5.2 Level 1: the qube’s own PipeWire

`qubes-sink` is created at run time by the Qubes audio agent, not by any config file (`Owner Module: 4294967295`, and grepping the config directories finds nothing). So the usual `monitor.alsa.rules` recipe cannot reach it, and `pactl suspend-sink qubes-sink 0` does not wake it either.

The fix is to switch off WirePlumber’s suspend component inside `tts`. First confirm its name, and check whether anything **requires** it (hard dependency) or only **wants** it (soft):

```
grep -n 'suspend' /usr/share/wireplumber/wireplumber.conf
# provides = hooks.node.suspend; policy.node only *wants* it, so disabling is safe
```

Then add `~/.config/wireplumber/wireplumber.conf.d/90-no-suspend.conf` in `tts` ([`tts/wireplumber/90-no-suspend.conf`](tts/wireplumber/90-no-suspend.conf)):

```
wireplumber.profiles = {
  main = {
    hooks.node.suspend = disabled
  }
}
```

Restart with `systemctl --user restart wireplumber`. A restart does not wake an output that is already asleep, so play one clip, wait 10 seconds, and `pactl` should now say `IDLE`.

### 5.3 Level 2: dom0’s real sound card

With `tts` staying `IDLE`, clips after a long pause were *still* cut. The second sleeper was dom0’s own WirePlumber suspending the real output. In my case that was HDMI audio to a monitor, which is especially slow to come back.

In dom0, find the output’s name with `wpctl status` and `wpctl inspect <id> | grep node.name`, then add `~/.config/wireplumber/wireplumber.conf.d/51-no-output-suspend.conf` ([`dom0/wireplumber/51-no-output-suspend.conf`](dom0/wireplumber/51-no-output-suspend.conf)):

```
monitor.alsa.rules = [
  { matches = [ { node.name = "~alsa_output.*" } ]
    actions = { update-props = { session.suspend-timeout-seconds = 0 } } }
]
```

This rule matches **outputs only**. Disabling the whole suspend hook in dom0 would also keep the microphone device open permanently. It is a configuration file in dom0 that installs nothing, and it fixes clipping for every qube. Restart dom0’s WirePlumber; after the first sound, nothing clips again.

If it still clips after that, the next layer down is the Intel HDA driver’s power saving: `cat /sys/module/snd_hda_intel/parameters/power_save` (read-only). I didn’t need to go there.

**While you’re in dom0:** `wpctl status` lists every qube with an audio connection. Mine showed `sys-firewall`, which has no reason to make sound. `qvm-prefs sys-firewall audiovm ''` removes that path into dom0’s audio stack (it takes effect when the qube restarts). Check `sys-net` and other service qubes too.

## Step 6: Turn it into a qrexec service

A qrexec service is just an executable file in `/usr/local/etc/qubes-rpc/<name>` (in an AppVM, `/usr/local` persists). When a permitted qube calls it, the caller’s data arrives on the script’s **stdin**, whatever the script prints to **stdout** goes back to the caller, stderr goes to the local journal, and `$QREXEC_REMOTE_DOMAIN` holds the caller’s name (set by dom0, so it can’t be faked). Qubes starts `tts` automatically if it isn’t running.

### 6.1 `user.Speak`

Source: [`tts/qubes-rpc/user.Speak`](tts/qubes-rpc/user.Speak). In order, it:

1. Sends its own stdout to `/dev/null` on the first line. The service is **one-way by construction**, not by convention.
2. Calls `user.SpeakStop` with `</dev/null`, so a new call **cuts off** the one already speaking (and the stop script can’t swallow the new text).
3. Sets `XDG_RUNTIME_DIR` if it’s missing. A qrexec service is not started inside your desktop session, and without this the player can’t find PipeWire.
4. As a safety net, if `qubes-sink` is somehow `SUSPENDED`, plays 0.3 s of silence through `pacat` to absorb the wake-up.
5. Streams: `speak.py --raw | pacat --format=s16le --rate=24000 --channels=1`. Python reads the caller’s text straight from the script’s inherited stdin; nothing earlier in the script reads stdin.
6. Logs each side’s exit code to stderr and exits with `speak.py`’s error code, so the caller sees failures (2 = bad input).

One note on arguments: qrexec does **not** pass the caller’s command-line arguments. The only argument channel is `user.Speak+something`, which arrives as `$1`. This version ignores it.

### 6.2 `user.SpeakStop`

Source: [`tts/qubes-rpc/user.SpeakStop`](tts/qubes-rpc/user.SpeakStop).

It stops older `user.Speak` scripts first (so none can start a new player afterwards), then the synthesis, then the players, sparing its own parent when `user.Speak` calls it. It always exits 0.

**Match processes narrowly.** My first version searched command lines for the text `user.Speak`. In testing, it killed my own test shell, whose command line contained that text, and it would have killed `nano` with `user.Speak` open. The final version uses an exact process name (`pgrep -x user.Speak`, `pkill -x pacat`) and, for the synthesis, a command line that must **start with** the venv Python followed by `speak.py`.

Install both with `sudo chmod +x` and test locally before any policy:

```
echo "Testing the service" | /usr/local/etc/qubes-rpc/user.Speak
```

### 6.3 Policy in dom0

Add these lines (also in [`dom0/30-user.policy.snippet`](dom0/30-user.policy.snippet)) to `/etc/qubes/policy.d/30-user.policy`, keeping a second dom0 terminal open (a policy file that fails to parse can break qrexec, clipboard included), and run `qubes-policy-lint` before testing:

```
user.Speak      *  <writing-qube>  tts      allow
user.SpeakStop  *  <writing-qube>  tts      allow
user.Speak      *  @anyvm          @anyvm   deny
user.SpeakStop  *  @anyvm          @anyvm   deny

# nothing but the install path may drop files into tts
qubes.Filecopy  *  quarantine      tts      ask
qubes.Filecopy  *  @anyvm          tts      deny
qubes.OpenInVM  *  @anyvm          tts      deny
```

First match wins, so the allow lines go above the denies. The argument column is `*`; if you ever start using `$1` (to pick a voice, say), narrow it then.

### 6.4 Test both directions

From `<writing-qube>`:

```
echo "Hello from my writing qube" | qrexec-client-vm tts user.Speak; echo "rc=$?"
```

Expect speech, `rc=0`, and no output before it. Then run the same command from any other qube: it must be **denied**, with a dom0 notification and a non-zero `rc`. That negative test is your evidence that the deny lines work.

## Step 7: Read a whole chapter

From `<writing-qube>`, send plain text. A LibreOffice `.odt` is really a zip file, so extract the text first; LibreOffice can print a document’s text to stdout, and the conversion happens on your side, so `tts` only ever sees plain text:

```
soffice --cat chapter.odt | qrexec-client-vm tts user.Speak
qrexec-client-vm tts user.Speak < notes.txt            # plain text works directly
qrexec-client-vm tts user.SpeakStop </dev/null         # stop at any point
```

### Why it streams

The first version synthesized everything, then played it. At a real-time factor of 0.41, a 5,000-word chapter (about 33 minutes of audio) meant **13 minutes of silence** before the first word. `speak.py --raw` fixes that:

- **Producer and consumer threads.** A background thread synthesizes chunks into a queue; the main thread writes them to stdout at playback speed. The naive loop (synthesize, write, synthesize) leaves gaps: `pacat` buffers only a couple of seconds and a pipe holds 64 KB, so Python sits blocked in `write()` instead of preparing the next paragraph.
- **Raw PCM, not WAV.** A WAV header has to state the total length up front. Raw 16-bit mono at 24 kHz, with the format given to `pacat`, has no header at all. `speak.py` refuses to run if the model ever returns a different sample rate, which would otherwise play at the wrong pitch.
- **The first chunk is the first sentence alone**, so speech starts in about 2 seconds.
- **Chunk sizes double, up to about 400 characters.** With a fixed 400-character second chunk after a short first sentence, I measured a 4-second gap, because the second chunk took longer to synthesize than the first took to play. While chunk N plays, chunk N+1 must be ready; at a real-time factor under 0.5, doubling is always safe.
- **Paragraphs (split on blank lines) get a 0.35-second pause.**

Measured with a simulated engine at 0.41 × real time on a 5-minute, 12-paragraph text: first audio after 2.0 s and **zero gaps**. At 0.6 × there were about 2 s of gaps over the 5 minutes, so if you hear pauses mid-chapter, give `tts` a third vCPU.

The 200 KB cap means a chapter fits but a whole manuscript doesn’t. Send chapters one at a time.

## Step 8: Archive a signed rebuild kit in `vault`

Once everything works, pack the exact bytes you tested, move them to `vault`, and sign them. Archive only what has been proven to work, and archive the received files, never the built venv.

### 8.1 Pack in `tts`

[`tools/make-lockbox.sh`](tools/make-lockbox.sh) stages a copy of the kit, checks it (13 wheels, no venv, no symlinks, model hashes still match), writes a `MANIFEST.sha256` of every file, and tars it with sorted names and normalized ownership. It refuses to overwrite an existing archive. Layout:

```
kokoro-lockbox/
  MANIFEST.sha256    build/ (lock + 13-wheel wheelhouse)    models/ (model, voices, models.sha256)
  speak.py           qubes-rpc/ (user.Speak, user.SpeakStop)
  wireplumber/ (90-no-suspend.conf)                        tests/ (tamper-test.sh, speak-test.sh)
```

The dom0 pieces (the policy lines and dom0’s `51-no-output-suspend.conf`) are not in the tarball. Copy them into your notes instead.

Read the listing it prints: only `d` and `-` entries, no absolute paths, no `..`. Note the tarball’s SHA-256 somewhere outside Qubes.

### 8.2 Move it to `vault`

Allow it in policy (`qubes.Filecopy * tts vault ask`), and consider `qubes.Filecopy * @anyvm vault deny` beneath it, adding explicit lines for any other source you still want. Then, in `vault`, check the hash against your note and run `tar -tvf` **without extracting**. `vault` stores the kit as inert data and never runs anything from it.

### 8.3 Sign with two YubiKeys

The signing key is a **dedicated FIDO2 SSH key per YubiKey**, separate from any login or git-signing keys, so each can be revoked on its own. Generate it in `vault` with the YubiKey attached as a whole USB device (the Qubes CTAP proxy did not work with OpenSSH in my setup):

```
ssh-keygen -t ed25519-sk -O resident -O verify-required \
  -O application=ssh:lockbox-sign -C "lockbox-sign-primary" -f ~/.ssh/lockbox_signing_primary
```

Repeat with the second YubiKey (`-primary` → `-backup`). FIDO keys can’t be cloned, so the backup is a second, distinct keypair. Don’t run `ssh-keygen -K` in `vault`: it recovers handles for **every** resident credential on the key, not just this one.

`~/.ssh/allowed_signers_lockbox` is the trust anchor, one line per public key with a namespace restriction (build it from the `.pub` files, never retype the base64):

```
lockbox@vault namespaces="file" sk-ssh-ed25519@openssh.com AAAA...= lockbox-sign-primary
lockbox@vault namespaces="file" sk-ssh-ed25519@openssh.com AAAA...= lockbox-sign-backup
```

Sign with each key. `-Y sign` always writes `<file>.sig` and overwrites, so rename between keys:

```
ssh-keygen -Y sign -f ~/.ssh/lockbox_signing_primary -n file kokoro-lockbox.tar.gz
mv kokoro-lockbox.tar.gz.sig kokoro-lockbox.tar.gz.sig.primary
# swap YubiKeys, same with _backup -> .sig.backup
ssh-keygen -Y verify -f ~/.ssh/allowed_signers_lockbox -I lockbox@vault -n file \
  -s kokoro-lockbox.tar.gz.sig.primary < kokoro-lockbox.tar.gz
```

Expect `Good "file" signature for lockbox@vault with ED25519-SK key SHA256:...` for both, with two different fingerprints. Write both fingerprints down outside Qubes. **Then the tamper test:** append one byte to a copy and verify it; it must print `incorrect signature`.

Nothing enforces `allowed_signers` in the background: it only matters when you run `verify`, so make `verify` the first step of every restore. Because the keys are resident, the YubiKeys themselves are the ground truth. If you ever doubt the file, recover the public keys in a disposable (`ssh-keygen -K`) and compare their fingerprints.

### 8.4 Restore

1. In `vault`: verify a signature. **Stop if it fails.**
2. Copy the tarball `vault` → new `tts` (more trusted to less trusted is the safe direction), run `tar -tvf`, extract, then `sha256sum -c MANIFEST.sha256`.
3. Check `python3 --version` against the wheel tags (`cp314`). If the template’s Python has moved, redo Step 2 instead.
4. Put the files back in place, install offline (Step 3.3), run `tamper-test.sh` and `speak-test.sh`, then reinstall the services and the WirePlumber override.

A backup you have never restored is a hope. Do one restore drill into a fresh qube.

## Gotchas and limits

Every row below cost me time on the way to the working version.

| Symptom | Cause | Fix |
| --- | --- | --- |
| First word clipped after a pause | Output suspend in the qube **and** in dom0 | Step 5, both levels |
| Silence padding doesn’t help | The wake-up drops the whole initial buffer | Stop the suspend instead |
| `pactl suspend-sink qubes-sink 0` does nothing | `qubes-sink` is created by a client, not a module | Disable WirePlumber’s suspend hook in the qube |
| `pip download kokoro-onnx` pulls newer versions | A bare name resolves to *latest* | `pip download -r requirements.txt` |
| `pip hash` on the freeze file | Hashes the text file, not the wheels | Use `pip-compile --generate-hashes` |
| Service reads no text | Text passed as a command-line argument | qrexec only passes stdin |
| Service “works” but prints progress | stdout goes back to the caller | `exec 1>/dev/null` first |
| Stop script kills your editor | Matching on command-line text | Exact process names, anchored patterns |
| `ValueError: Voice am_heart not found` | No such voice | Check the pattern in `VOICES.md` |
| Wheelhouse arrives as a folder and gets refused | Copied the directory | Copy the files flat |
| Every file refused by the scanner | Stale signatures | Update before each session |
| Gaps between paragraphs while streaming | Synthesis blocked behind `write()` | Producer thread + queue, chunk sizes that double |
| Models deleted on rebuild | Stored inside the venv directory | Separate `models/` and `venv/` |

### What this does not protect against

- **Trust on first use.** Pinning guarantees every rebuild matches the day you compiled the lock. It can’t vouch for that first download. The independent witnesses (GitHub’s digests, PyPI’s pages, both viewed from a different qube) narrow that gap; they don’t close it, because both ultimately trust the uploader.
- **The parsers.** onnxruntime loads the model and runs native code; espeak-ng’s native library parses every word. The mitigation is containment: no network, nothing secret in `tts`, one-way output.
- **Your writing reaches `tts`.** That’s the point of it. A compromised `tts` can read what you send it, but has no network to send it anywhere and no channel back.
- **Pinning freezes vulnerabilities too.** Pick a cadence (monthly, or on onnxruntime security news): check `pip list --outdated` in the venv, read the changelogs, re-run Step 2 (a new trust-on-first-use moment), test, re-pack and re-sign.

## Files

| Path | Goes where | What it is |
| --- | --- | --- |
| [`tts/speak.py`](tts/speak.py) | `tts`: `~/.local/share/kokoro/speak.py` | Kokoro engine: text on stdin, audio on stdout (WAV, or streaming `--raw`) |
| [`tts/qubes-rpc/user.Speak`](tts/qubes-rpc/user.Speak) | `tts`: `/usr/local/etc/qubes-rpc/` | One-way qrexec service, streams to `pacat` |
| [`tts/qubes-rpc/user.SpeakStop`](tts/qubes-rpc/user.SpeakStop) | `tts`: `/usr/local/etc/qubes-rpc/` | Stops playback; also called by `user.Speak` to cut off the previous call |
| [`tts/wireplumber/90-no-suspend.conf`](tts/wireplumber/90-no-suspend.conf) | `tts`: `~/.config/wireplumber/wireplumber.conf.d/` | Disables WirePlumber's suspend hook in the qube |
| [`dom0/30-user.policy.snippet`](dom0/30-user.policy.snippet) | dom0: `/etc/qubes/policy.d/30-user.policy`, by hand | qrexec and file-copy policy |
| [`dom0/wireplumber/51-no-output-suspend.conf`](dom0/wireplumber/51-no-output-suspend.conf) | dom0: `~/.config/wireplumber/wireplumber.conf.d/`, by hand | Keeps real outputs awake; microphones still sleep |
| [`build/requirements.in`](build/requirements.in), [`build/requirements.txt`](build/requirements.txt) | your build folder | The pin and the hashed lock |
| [`models/models.sha256`](models/models.sha256) | next to the model files | Digests verified in December 2026 |
| [`tools/tamper-test.sh`](tools/tamper-test.sh) | `tts` | Proves `--require-hashes` refuses a tampered lock |
| [`tools/speak-test.sh`](tools/speak-test.sh) | `tts` | Times synthesis and reports the real-time factor |
| [`tools/make-lockbox.sh`](tools/make-lockbox.sh) | `tts` | Packs the tested kit for signing in `vault` |

## License

The scripts and documentation in this repository are MIT licensed (see [`LICENSE`](LICENSE)). Kokoro's model weights (Apache 2.0) and `kokoro-onnx` (MIT) are not included and carry their own licences.
