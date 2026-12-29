# Security

## Reporting a problem

Please report security issues privately, not in a public issue: use GitHub's
"Report a vulnerability" button on this repository's Security tab, or contact
Report vulnerabilities privately via this repository's Security → Security and quality tap. Please don't open a public issue.

## What carries security weight here

| File | Why it matters |
| --- | --- |
| `tts/qubes-rpc/user.Speak` | Receives text from another qube. Must never build a shell command from that text, and must never write to stdout (the channel back to the caller). |
| `tts/qubes-rpc/user.SpeakStop` | Kills processes. Its matching must stay narrow enough never to hit unrelated processes. |
| `dom0/30-user.policy.snippet` | Decides which qubes may call the services and copy files into `tts` and `vault`. |
| `build/requirements.txt` | The hashes every rebuild trusts. A changed hash is a changed dependency. |
| `models/models.sha256` | Digests of the downloaded model files. One witness among several; always compare with the upstream release page. |

## Threat model, in short

The `tts` qube has no network, so a compromised parser (onnxruntime, espeak-ng)
can read the text it is sent but cannot send it anywhere, and has no channel back
to the calling qube. The install is offline and hash-pinned; the first download
is still trust-on-first-use. See "What this does not protect against" in the README.
