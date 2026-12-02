#!/usr/bin/env bash
# Session Kit in Docker on a Mac.
#
#   ./run.sh             start or repair whatever is needed, then follow the kit's log
#                        (Ctrl-C stops following; everything keeps running):
#                        PulseAudio on the Mac, the image (rebuilt when Dockerfile or
#                        docker/ changed), the speech server, the kit (restarted on a new
#                        image or changed settings), and the phone seat. Safe to run any time. Same as ./run.sh up
#   ./run.sh restart     stop and start both containers (picks up run.sh and image changes)
#   ./run.sh shell       a shell in the kit container
#   ./run.sh seat        open the phone seat (the Claude session your phone reaches)
#   ./run.sh ssh-config  add a "sessionkit" host to ~/.ssh/config (for the desktop app)
#   ./run.sh audio       start PulseAudio on the Mac, so the container can use its mic and speakers
#   ./run.sh status      what is running
#   ./run.sh logs        follow the kit container's log (Ctrl-C to stop following)
#   ./run.sh build       rebuild the kit image (upgrades the kit)
#   ./run.sh down        stop both containers (your data stays in Docker volumes)
set -euo pipefail
cd "$(dirname "$0")"

IMAGE=sessionkit
KIT=sessionkit
SPEECH=sessionkit-speech
NET=sessionkit
SPEECH_IMAGE=ghcr.io/speaches-ai/speaches:latest-cpu
STT_MODEL=Systran/faster-whisper-base.en   # small.en hears better, about twice as slow on a CPU
TTS_MODEL=speaches-ai/Kokoro-82M-v1.0-ONNX
VOICE=af_heart   # a Kokoro voice id: `mouth voices` in the container lists them
SSH_PORT=2222
SPEECH_PORT=8890
KEY=$PWD/ssh/id_ed25519
PULSE_COOKIE=$HOME/.config/pulse/cookie

say() { printf '%s\n' "$*"; }

running() { [ "$(docker inspect -f '{{.State.Running}}' "$1" 2>/dev/null)" = true ]; }

status() { docker ps --filter "name=sessionkit" --format 'table {{.Names}}\t{{.Status}}\t{{.Ports}}'; }

# Follow the kit's log in a terminal; in a script, just show the recent lines.
follow_logs() {
    if [ -t 1 ]; then
        say "Following the kit log. Ctrl-C stops following; the containers keep running."
        docker logs -f --tail 50 "$KIT" || true
    else
        docker logs --tail 50 "$KIT"
    fi
}

stop_all() {
    docker rm -f "$KIT" "$SPEECH" >/dev/null 2>&1 || true
    say "Stopped. Data stays in the sessionkit-home and sessionkit-hf volumes."
}

# The seat (the Claude session your phone reaches) runs in tmux session
# "claude" inside the container. A container restart ends it, so up starts it
# again once Claude Code is signed in.
start_seat() {
    # wait for the entrypoint to finish (it starts sshd after writing the settings;
    # its pid file stays in the volume, so look for the process)
    local i
    for i in $(seq 30); do
        docker exec "$KIT" pgrep -x sshd >/dev/null 2>&1 && break
        sleep 1
    done
    if docker exec "$KIT" tmux has-session -t claude 2>/dev/null; then
        return
    fi
    if ! docker exec "$KIT" test -f /home/kit/.claude/.credentials.json; then
        say "Seat not started: sign in first (./run.sh shell, then claude and /login, then kit-init)."
        return
    fi
    docker exec "$KIT" bash -lc 'mkdir -p ~/work && cd ~/work && tmux new-session -d -s claude "bash -lc \"session start; exec bash -l\""'
    say "Seat started in tmux session \"claude\"; open it with ./run.sh seat."
}

# PulseAudio on the Mac, unless it is already listening or not installed.
ensure_audio() {
    lsof -nP -iTCP:4713 -sTCP:LISTEN >/dev/null 2>&1 && return
    if command -v pulseaudio >/dev/null; then
        ( audio ) || say "PulseAudio did not start; the kit runs without sound through the Mac."
    else
        say "No sound through the Mac until PulseAudio is installed: brew install pulseaudio"
    fi
}

# A hash of everything the image is built from, kept as a label on the image,
# so up can tell when the image is out of date.
src_hash() { cat Dockerfile docker/* | shasum | cut -c1-16; }
image_hash() { docker image inspect -f '{{index .Config.Labels "sessionkit.src"}}' "$IMAGE" 2>/dev/null || true; }

# The kit container needs recreating when it runs an older image, when its
# speech settings differ from the ones above, or when the PulseAudio cookie
# exists but the container was started without it.
kit_stale() {
    [ "$(docker inspect -f '{{.Image}}' "$KIT" 2>/dev/null)" != "$(docker image inspect -f '{{.Id}}' "$IMAGE" 2>/dev/null)" ] && return 0
    local env
    env=$(docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$KIT" 2>/dev/null)
    local want
    for want in "STT_MODEL=$STT_MODEL" "TTS_MODEL=$TTS_MODEL" "VOICE=$VOICE"; do
        grep -qxF "$want" <<<"$env" || return 0
    done
    [ -f "$PULSE_COOKIE" ] && ! docker exec "$KIT" test -f /run/pulse-cookie && return 0
    return 1
}

up() {
    ensure_audio
    if [ "$(image_hash)" != "$(src_hash)" ]; then
        say "The kit image is missing or older than Dockerfile/docker/: building it."
        build
    fi
    if running "$KIT" && kit_stale; then
        say "Restarting the kit container on the current image and settings."
        docker rm -f "$KIT" >/dev/null
    fi
    start_speech
    start_kit
    start_seat
    status
    follow_logs
}

build() { docker build --label "sessionkit.src=$(src_hash)" -t "$IMAGE" .; }

ensure_key() {
    if [ ! -f "$KEY" ]; then
        mkdir -p ssh && chmod 700 ssh
        ssh-keygen -q -t ed25519 -N '' -C sessionkit-docker -f "$KEY"
        say "Made an SSH key for the container: ssh/id_ed25519"
    fi
}

start_speech() {
    docker network inspect "$NET" >/dev/null 2>&1 || docker network create "$NET" >/dev/null
    if ! running "$SPEECH"; then
        docker rm -f "$SPEECH" >/dev/null 2>&1 || true
        docker run -d --name "$SPEECH" --network "$NET" --network-alias speech --restart unless-stopped \
            -p 127.0.0.1:$SPEECH_PORT:8000 \
            -v sessionkit-hf:/home/ubuntu/.cache/huggingface \
            "$SPEECH_IMAGE" >/dev/null
        say "Speech server starting (speaches) on 127.0.0.1:$SPEECH_PORT"
    fi
    local i
    for i in $(seq 60); do
        curl -fsS -m 2 "http://127.0.0.1:$SPEECH_PORT/health" >/dev/null 2>&1 && break
        sleep 2
    done
    # fetch the two models once (they stay in the sessionkit-hf volume)
    curl -fsS -m 900 -X POST "http://127.0.0.1:$SPEECH_PORT/v1/models/$STT_MODEL" >/dev/null
    curl -fsS -m 900 -X POST "http://127.0.0.1:$SPEECH_PORT/v1/models/$TTS_MODEL" >/dev/null
    say "Speech server ready: $STT_MODEL (hearing), $TTS_MODEL (speaking)"
}

start_kit() {
    docker image inspect "$IMAGE" >/dev/null 2>&1 || build
    ensure_key
    if running "$KIT"; then
        say "Kit container already running."
        return
    fi
    docker rm -f "$KIT" >/dev/null 2>&1 || true
    local cookie=()
    [ -f "$PULSE_COOKIE" ] && cookie=(-v "$PULSE_COOKIE:/run/pulse-cookie:ro")
    docker run -d --name "$KIT" --hostname sessionkit --network "$NET" --restart unless-stopped \
        --add-host host.docker.internal:host-gateway \
        -p 127.0.0.1:$SSH_PORT:2222 \
        -e STT_MODEL="$STT_MODEL" -e TTS_MODEL="$TTS_MODEL" -e VOICE="$VOICE" \
        -v sessionkit-home:/home/kit \
        -v "$KEY.pub:/run/authorized_keys:ro" \
        "${cookie[@]}" \
        "$IMAGE" >/dev/null
    say "Kit container started. SSH: ssh -p $SSH_PORT -i ssh/id_ed25519 kit@127.0.0.1"
}

ssh_config() {
    ensure_key
    local cfg=$HOME/.ssh/config
    if grep -q '^Host sessionkit$' "$cfg" 2>/dev/null; then
        say "~/.ssh/config already has Host sessionkit."
        return
    fi
    mkdir -p "$HOME/.ssh" && chmod 700 "$HOME/.ssh"
    cat >> "$cfg" <<EOF

# Session Kit Docker container (added by $(pwd)/run.sh)
Host sessionkit
    HostName 127.0.0.1
    Port $SSH_PORT
    User kit
    IdentityFile $KEY
    IdentitiesOnly yes
    StrictHostKeyChecking accept-new
    UserKnownHostsFile $PWD/ssh/known_hosts
EOF
    chmod 600 "$cfg"
    say "Added Host sessionkit to ~/.ssh/config. Try: ssh sessionkit"
}

audio() {
    command -v pulseaudio >/dev/null || { say "PulseAudio is missing: brew install pulseaudio"; exit 1; }
    # PulseAudio's own device detection opens every CoreAudio device and can hang
    # on a virtual one (Background Music), so open only the Mac's default devices.
    local out in pa=$PWD/mac/pulse.generated.pa log=$HOME/Library/Logs/pulseaudio-sessionkit.log
    out=$(/usr/bin/python3 mac/coreaudio-default.py output)
    in=$(/usr/bin/python3 mac/coreaudio-default.py input)
    {
        echo "# Written by run.sh audio: the Mac's default devices only."
        echo "load-module module-native-protocol-unix"
        echo "load-module module-native-protocol-tcp port=4713 listen=127.0.0.1 auth-cookie=$PULSE_COOKIE"
        [ -n "$out" ] && echo "load-module module-coreaudio-device object_id=${out%%$'\t'*} record=0 playback=1"
        [ -n "$in" ] && echo "load-module module-coreaudio-device object_id=${in%%$'\t'*} record=1 playback=0"
        echo "load-module module-always-sink"
    } > "$pa"
    pkill -x pulseaudio 2>/dev/null && sleep 1
    rm -f "$HOME"/.config/pulse/*-runtime/pid
    if [ ! -s "$PULSE_COOKIE" ]; then
        mkdir -p "$(dirname "$PULSE_COOKIE")"
        (umask 077; head -c 256 /dev/urandom > "$PULSE_COOKIE")
    fi
    # --daemonize fails on macOS, so it runs in the background instead
    nohup pulseaudio -n -F "$pa" --daemonize=no --exit-idle-time=-1 --log-target="file:$log" \
        >/dev/null 2>&1 &
    local i
    for i in $(seq 20); do
        lsof -nP -iTCP:4713 -sTCP:LISTEN >/dev/null 2>&1 && break
        sleep 0.5
    done
    lsof -nP -iTCP:4713 -sTCP:LISTEN >/dev/null 2>&1 || { say "PulseAudio did not start: see $log"; exit 1; }
    say "PulseAudio is running on the Mac (port 4713, cookie auth)."
    say "  speakers: ${out#*$'\t'}"
    if [ -n "$in" ]; then
        say "  microphone: ${in#*$'\t'} (macOS asks once for microphone access)"
    else
        say "  microphone: none (this Mac has no real input device; plug one in, then run this again)"
    fi
}

case "${1:-up}" in
    up) up ;;
    restart) stop_all; up ;;
    shell) exec docker exec -it "$KIT" bash -l ;;
    seat)
        start_seat
        exec docker exec -it "$KIT" tmux attach -t claude ;;
    ssh-config) ssh_config ;;
    audio) audio; running "$KIT" && kit_stale && say "Run ./run.sh so the kit container picks up the PulseAudio cookie." ;;
    status) status ;;
    logs) follow_logs ;;
    build) build ;;
    down) stop_all ;;
    *) sed -n '2,17p' "$0"; exit 2 ;;
esac
