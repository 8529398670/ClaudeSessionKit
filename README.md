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
./run.sh up
```

Builds the image the first time, starts the speech server (fetches its two
models once), then the kit. Then, once:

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

Start the session that hears your phone (the default seat):

```bash
session start
```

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
devices instead. Restart the kit container once after the first run so it
gets the cookie.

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
| `./run.sh up` | build if needed, start both containers |
| `./run.sh shell` | a shell in the kit container |
| `./run.sh audio` | start PulseAudio on the Mac |
| `./run.sh ssh-config` | add the `sessionkit` SSH host |
| `./run.sh status` | what is running |
| `./run.sh logs` | the kit container's log |
| `./run.sh build` | rebuild the image (upgrades the kit) |
| `./run.sh down` | stop both containers; the volumes stay |

## How the Linux gaps are covered

Session Kit says Linux is "preliminary" with no install steps yet. Three things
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

Each patch matches exact text and fails the build if the kit's code changes,
so an upgrade cannot skip one silently.

## Known gaps

- **Speed.** Speech runs on the CPU: a sentence takes a few seconds to speak.
- **The room microphone.** The keeper (the room ear) still calls macOS's
  `system_profiler` to watch input devices; hearing the room is untested. A Mac
  mini has no built-in microphone anyway.
- **Kit upgrades.** Rebuild the image (`./run.sh build`, then `./run.sh down`
  and `./run.sh up`); if a patch no longer matches, the build stops and says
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
