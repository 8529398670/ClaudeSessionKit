# Claude Session Kit in Docker

[Session Kit](https://sessionkit.ai/) gives your Claude Code sessions a voice, a
phone line and a mailbox. Its installer only runs on macOS on Apple silicon.
This folder runs the same kit in Docker on any Mac, Intel included.

- Website: <https://sessionkit.ai/>
- Source: <https://github.com/sessionkit/sessionkit> (a copy is cloned into `upstream/`)

![sessionkit.ai](docs/sessionkit-site.png)

## What runs where

| Piece | Where | Notes |
| --- | --- | --- |
| Session Kit 0.4 (mail, voice, phone, tools, view), Claude Code, tmux, notmuch | `sessionkit` container | Debian, non-root user `kit` |
| Speech-to-text (Whisper) and text-to-speech (Kokoro) | `sessionkit-speech` container | [speaches](https://github.com/speaches-ai/speaches), CPU only, in place of the kit's Apple-only mlx-audio server |
| Speakers (and a microphone, if the Mac has one) | PulseAudio on the Mac | the container plays through it over TCP, localhost only |
| Your phone | Delta Chat app | text or ring your session |

Data lives in two Docker volumes: `sessionkit-home` (Claude Code, its login, the
kit's mail and settings) and `sessionkit-hf` (the speech models, about 1 GB).

## Requirements

- Docker. With Colima, give it room for the speech models:
  `colima start --cpu 6 --memory 8`. With 2 GB, speech-to-text runs out of memory.
- For sound through the Mac: `brew install pulseaudio`.
- For calls: the Delta Chat app on your phone.

## Start

```bash
./run.sh
```

Safe to run any time: it starts or repairs whatever is needed, then follows
the kit's log (Ctrl-C stops following; everything keeps running). It starts
PulseAudio on the Mac if it is installed, builds the image (again whenever
`Dockerfile` or `docker/` change), starts the speech server (fetching its two
models once), restarts the kit container when its image or sound settings are
out of date, and starts the phone seat once Claude Code is signed in. Then,
the first time only:

```bash
./run.sh shell
```

Inside the container: sign in with `claude` then `/login`, quit, and run:

```bash
kit-init
```

`kit-init` runs the same steps as Session Kit's installer after its
prerequisites: the plugins, `ears install`, the voice services, `sessionkit
setup` and the mail hooks.

Start the session that hears your phone (the default seat), from the Mac:

```bash
./run.sh seat
```

It runs `session start` in a tmux session named `claude` inside the container
(or opens it if it is already running). Detach with `Ctrl-b d`; it keeps
listening.

## Your phone

Inside the container:

```bash
sessionphone setup --name Claude
sessionphone link --timeout 1800 &
sessionphone qr > /tmp/connect.html
```

Open the connect page and scan its QR with Delta Chat. The first phone to join
becomes the owner, so keep the invite private. Then install the bot:

```bash
sessionphone bot install
```

Text or ring "Claude" in Delta Chat; a session started with `session start`
hears it and answers.

## Sound through the Mac

```bash
./run.sh audio
```

Starts PulseAudio on the Mac with only the default output (and default input,
when it is a real microphone), listening on 127.0.0.1:4713 with a cookie.
PulseAudio's own device detection opens every CoreAudio device and hangs on
virtual ones such as Background Music, so `mac/coreaudio-default.py` picks the
devices instead. `./run.sh` starts it too, and restarts the kit container so it gets the
cookie.

Test it from inside the container:

```bash
mouth say --wait "Hello from Docker"
```

## The Claude Code desktop app

The container runs an SSH server on 127.0.0.1:2222 (key only, user `kit`).

```bash
./run.sh ssh-config
```

adds a `sessionkit` host to `~/.ssh/config` with the key in `ssh/`. Add an SSH
connection named `sessionkit` in the desktop app to start sessions inside the
container, where the kit's plugins load.

## Commands

| Command | What it does |
| --- | --- |
| `./run.sh` (or `up`) | start or repair everything (sound, image, containers, seat), then follow the log |
| `./run.sh restart` | stop and start both containers; the volumes stay |
| `./run.sh shell` | a shell in the kit container |
| `./run.sh seat` | open the phone seat (starts it in tmux if needed) |
| `./run.sh audio` | start PulseAudio on the Mac |
| `./run.sh ssh-config` | add the `sessionkit` SSH host |
| `./run.sh status` | what is running |
| `./run.sh logs` | follow the kit container's log (Ctrl-C stops following) |
| `./run.sh build` | rebuild the image (upgrades the kit) |
| `./run.sh down` | stop both containers; the volumes stay |

Claude's voice is `VOICE` at the top of `run.sh` (default `af_heart`), used for
both calls and the room. Any Kokoro voice id works; `mouth voices` in the
container lists them. Change it, then run `./run.sh`; it restarts the kit
container when `VOICE`, `STT_MODEL` or `TTS_MODEL` changed.

## How the Linux gaps are covered

Session Kit says Linux is "preliminary" with no install steps yet. Five things
stood in the way, each handled at build time:

1. **`launchctl`.** The kit installs its background jobs as launchd agents.
   `docker/launchctl` is a small stand-in that reads the same plists from
   `~/Library/LaunchAgents` and runs each job under a supervisor (KeepAlive,
   ThrottleInterval, `bootstrap`, `bootout`, `print`, `list`, `kickstart`). The
   container's start loads every RunAtLoad job, as login does on a Mac.
2. **The pager's wake.** `pager` watches a mailbox with kqueue, which Linux
   lacks, so it refused to listen. `docker/linux-patches.py` gives it a
   polling-only wait (it already polled every second behind kqueue).
3. **macOS-only gates.** The default seat (the session your phone reaches) and
   `sessionphone bot install` refused off macOS. The patch lifts both.
4. **Linux start times.** A session gets the seat's mail (its "doorbell
   copy") only when its process start time matches the one Claude Code
   recorded. On Linux, Claude Code records clock ticks since boot rather than a
   date, so no session ever counted as live and phone messages never woke the
   seat. The patch converts the ticks.
5. **Silent calls.** `uv tool install` does not read the kit's `uv.lock`, and
   the newer pyOpenSSL 26.5 / cryptography 51 stop aiortc's DTLS handshake:
   a call rings and its timer runs, but no audio flows either way. The
   Dockerfile pins the lock's pyOpenSSL 26.4.0 and cryptography 50.0.2. (This
   likely affects a fresh install on a Mac too.)

Each patch matches exact text and fails the build if the kit's code changes,
so an upgrade cannot skip one silently.

## Known gaps

- **Speed.** Speech runs on the CPU. On a 2018 Mac mini with 6 CPUs, a
  short phrase takes about 2 s to transcribe with Whisper `base.en` (the
  default `STT_MODEL` in `run.sh`), and Claude's reply 5 to 8 s more.
  `small.en` hears better and is about twice as slow.
- **Who is calling.** Claude sees the caller by their Delta Chat display name
  and is careful with people it does not know. Tell it once that the owner's
  chat is you.
- **The room microphone.** The keeper (the room ear) still calls macOS's
  `system_profiler` to watch input devices; hearing the room is untested. A Mac
  mini has no built-in microphone anyway.
- **Kit upgrades.** Run `./run.sh` after a change to the
  Dockerfile, or `./run.sh build` then `./run.sh restart` for a newer kit; if a patch no longer matches, the build stops and says
  which.

## Files

| Path | What it is |
| --- | --- |
| `Dockerfile` | the kit image |
| `run.sh` | start, stop, shell, audio, SSH config |
| `docker/entrypoint.sh` | container start: environment, speech settings, sshd, jobs |
| `docker/launchctl` | the launchd stand-in |
| `docker/linux-patches.py` | the build-time patches |
| `docker/kit-init` | one-time kit setup inside the container |
| `mac/coreaudio-default.py` | the Mac's default audio device ids, for PulseAudio |
| `ssh/` | the container's SSH key (private, not shared) |
| `private/` | the phone's connect page (private: its invite makes the owner) |
| `upstream/` | a clone of github.com/sessionkit/sessionkit |
