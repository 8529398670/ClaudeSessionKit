#!/usr/bin/env bash
# Session Kit in Docker on a Mac.
#
#   ./run.sh up          build if needed, start the speech server and the kit
#   ./run.sh shell       a shell in the kit container
#   ./run.sh seat        open the phone seat (the Claude session your phone reaches)
#   ./run.sh ssh-config  add a "sessionkit" host to ~/.ssh/config (for the desktop app)
#   ./run.sh audio       start PulseAudio on the Mac, so the container can use its mic and speakers
#   ./run.sh status      what is running
#   ./run.sh logs        the kit container's log
#   ./run.sh build       rebuild the kit image (upgrades the kit)
#   ./run.sh down        stop both containers (your data stays in Docker volumes)
set -euo pipefail
cd "$(dirname "$0")"

IMAGE=sessionkit
KIT=sessionkit
SPEECH=sessionkit-speech
NET=sessionkit
SPEECH_IMAGE=ghcr.io/speaches-ai/speaches:latest-cpu
STT_MODEL=Systran/faster-whisper-small.en
TTS_MODEL=speaches-ai/Kokoro-82M-v1.0-ONNX
VOICE=af_heart   # a Kokoro voice id: `mouth voices` in the container lists them
SSH_PORT=2222
SPEECH_PORT=8890
KEY=$PWD/ssh/id_ed25519
PULSE_COOKIE=$HOME/.config/pulse/cookie

say() { printf '%s\n' "$*"; }

running() { [ "$(docker inspect -f '{{.State.Running}}' "$1" 2>/dev/null)" = true ]; }

build() { docker build -t "$IMAGE" .; }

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
    if running "$KIT" && [ ! "$(docker exec "$KIT" sh -c 'test -f /run/pulse-cookie && echo y')" ]; then
        say "Restart the kit container once so it picks up the PulseAudio cookie: ./run.sh down && ./run.sh up"
    fi
}

case "${1:-up}" in
    up) start_speech; start_kit ;;
    shell) exec docker exec -it "$KIT" bash -l ;;
    seat)
        if ! docker exec "$KIT" tmux has-session -t claude 2>/dev/null; then
            docker exec "$KIT" bash -lc 'mkdir -p ~/work && cd ~/work && tmux new-session -d -s claude "bash -lc \"session start; exec bash -l\""'
        fi
        exec docker exec -it "$KIT" tmux attach -t claude ;;
    ssh-config) ssh_config ;;
    audio) audio ;;
    status) docker ps --filter "name=sessionkit" --format 'table {{.Names}}\t{{.Status}}\t{{.Ports}}' ;;
    logs) docker logs --tail 100 "$KIT" ;;
    build) build ;;
    down) docker rm -f "$KIT" "$SPEECH" >/dev/null 2>&1 || true; say "Stopped. Data stays in the sessionkit-home and sessionkit-hf volumes." ;;
    *) sed -n '2,12p' "$0"; exit 2 ;;
esac
