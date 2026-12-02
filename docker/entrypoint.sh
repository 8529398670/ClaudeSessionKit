#!/usr/bin/env bash
# Runs at every container start, as the kit user:
#   1. the environment every shell and job sees (speech server, PulseAudio)
#   2. the kit's speech settings, pointed at the speaches container
#   3. sshd on port 2222, key only, for this user only
#   4. the kit's background jobs, through the launchctl shim
set -euo pipefail
export USER=${USER:-$(id -un)}

SPEECH_URL=${SPEECH_URL:-http://speech:8000/v1}
STT_MODEL=${STT_MODEL:-Systran/faster-whisper-small.en}
TTS_MODEL=${TTS_MODEL:-speaches-ai/Kokoro-82M-v1.0-ONNX}
VOICE=${VOICE:-af_heart}
PULSE_HOST=${PULSE_HOST:-host.docker.internal}
KIT_PY=/opt/uv/tools/sessionkit/bin/python
PATH_ALL=/opt/sessionkit/bin:/opt/uv/bin:$HOME/.local/bin:/usr/local/bin:/usr/bin:/bin

mkdir -p "$HOME/.ssh" "$HOME/.config/pulse" "$HOME/.local/bin"
chmod 700 "$HOME/.ssh"

# --- 1. environment ---------------------------------------------------------
# One file, read by login shells, SSH sessions and the kit's jobs alike.
cat > "$HOME/.sessionkit-docker.env" <<EOF
PATH=$PATH_ALL
UV_TOOL_DIR=/opt/uv/tools
UV_TOOL_BIN_DIR=/opt/uv/bin
UV_PYTHON_INSTALL_DIR=/opt/uv/python
EARS_STT_URL=$SPEECH_URL
EARS_STT_MODEL=$STT_MODEL
DC_STT_URL=$SPEECH_URL/audio/transcriptions
DC_STT_MODEL=$STT_MODEL
MOUTH_KOKORO_URL=$SPEECH_URL
MOUTH_KOKORO_MODEL=$TTS_MODEL
DC_KOKORO_URL=$SPEECH_URL/audio/speech
DC_KOKORO_MODEL=$TTS_MODEL
DC_TTS_URL=$SPEECH_URL/audio/speech
DC_TTS_MODEL=$TTS_MODEL
DC_VOICE=$VOICE
EOF
cp "$HOME/.sessionkit-docker.env" "$HOME/.ssh/environment"
chmod 600 "$HOME/.ssh/environment"
# Debian's /etc/profile resets PATH for login shells, and its .bashrc returns
# early when not interactive, so both files load the environment themselves.
for rc in .bashrc .profile; do
    if ! grep -q sessionkit-docker.env "$HOME/$rc" 2>/dev/null; then
        tmp=$(mktemp)
        { printf '# Session Kit container\nset -a; . "$HOME/.sessionkit-docker.env"; set +a\n\n'
          cat "$HOME/$rc" 2>/dev/null || true; } > "$tmp"
        mv "$tmp" "$HOME/$rc"
    fi
done
set -a; . "$HOME/.sessionkit-docker.env"; set +a

# PulseAudio on the Mac, over TCP, with the Mac's cookie. The client opens its
# cookie read-write, so the read-only mount is copied in first.
if [ -f /run/pulse-cookie ]; then
    install -m 600 /run/pulse-cookie "$HOME/.config/pulse/cookie"
fi
{
    echo "default-server = tcp:$PULSE_HOST:4713"
    echo "autospawn = no"
    echo "cookie-file = $HOME/.config/pulse/cookie"
} > "$HOME/.config/pulse/client.conf"

# --- 2. the kit's speech settings -----------------------------------------
"$KIT_PY" - "$SPEECH_URL" "$STT_MODEL" "$TTS_MODEL" "$VOICE" <<'PY' || echo "entrypoint: speech settings not written" >&2
import json, sys
from pathlib import Path
url, stt, tts, voice = sys.argv[1:]
from ears.listen.stt import conf_path
from mouth import voices

def merge(path, update):
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    try:
        data = json.loads(path.read_text())
    except (OSError, ValueError):
        data = {}
    for k, v in update.items():
        if isinstance(v, dict) and isinstance(data.get(k), dict):
            data[k].update(v)
        else:
            data[k] = v
    path.write_text(json.dumps(data, indent=2) + "\n")
    path.chmod(0o600)

merge(conf_path(), {"final": {"url": url, "model": stt}})
merge(voices.settings_path(), {"tts": {"url": url, "model": tts}, "voice": voice})

# The phone bot takes its DC_* settings from its job file and phone.json, both
# written by `sessionphone bot install`. Keep their speech settings in step with
# this container, so calls speak through the speaches container rather than the
# bot's default of 127.0.0.1:8890, which nothing serves here.
import plistlib
speech = {
    "DC_STT_URL": f"{url}/audio/transcriptions", "DC_STT_MODEL": stt,
    "DC_KOKORO_URL": f"{url}/audio/speech", "DC_KOKORO_MODEL": tts,
    "DC_TTS_URL": f"{url}/audio/speech", "DC_TTS_MODEL": tts,
    "DC_VOICE": voice,
}
for p in (Path.home() / "Library" / "LaunchAgents").glob("dev.sessionkit.phone.bot.*.plist"):
    job = plistlib.loads(p.read_bytes())
    job.setdefault("EnvironmentVariables", {}).update(speech)
    p.write_bytes(plistlib.dumps(job))
phone = Path.home() / ".sessionkit" / "phone" / "settings" / "phone.json"
if phone.exists():
    data = json.loads(phone.read_text())
    for bot in data.get("bots", {}).values():
        bot.update(speech)
    phone.write_text(json.dumps(data, indent=2) + "\n")
PY

# --- 3. sshd -----------------------------------------------------------------
SSHD_DIR=$HOME/.ssh/sshd
mkdir -p "$SSHD_DIR"
[ -f "$SSHD_DIR/ssh_host_ed25519_key" ] || ssh-keygen -q -t ed25519 -N '' -f "$SSHD_DIR/ssh_host_ed25519_key"
if [ -f /run/authorized_keys ]; then
    cp /run/authorized_keys "$HOME/.ssh/authorized_keys"
    chmod 600 "$HOME/.ssh/authorized_keys"
fi
cat > "$SSHD_DIR/sshd_config" <<EOF
Port 2222
HostKey $SSHD_DIR/ssh_host_ed25519_key
PidFile $SSHD_DIR/sshd.pid
AuthorizedKeysFile $HOME/.ssh/authorized_keys
PasswordAuthentication no
KbdInteractiveAuthentication no
PubkeyAuthentication yes
PermitUserEnvironment yes
AllowUsers $USER
UsePAM no
StrictModes yes
AllowTcpForwarding yes
X11Forwarding no
Subsystem sftp /usr/lib/openssh/sftp-server
EOF
/usr/sbin/sshd -f "$SSHD_DIR/sshd_config" -E "$SSHD_DIR/sshd.log" || echo "entrypoint: sshd did not start (see $SSHD_DIR/sshd.log)" >&2

# --- 4. the kit's background jobs -----------------------------------------
# Some jobs run a renamed hard link of the kit's Python (<venv>/libexec/NAME),
# made at install time inside /opt/uv, which a new container does not have.
"$KIT_PY" - <<'PY' || echo "entrypoint: could not remake libexec links" >&2
import plistlib
from pathlib import Path
from sessionphone.procname import named_python
for p in (Path.home() / "Library" / "LaunchAgents").glob("*.plist"):
    try:
        exe = Path(plistlib.loads(p.read_bytes())["ProgramArguments"][0])
    except Exception:
        continue
    if exe.parent.name == "libexec" and not exe.exists():
        named_python(exe.name, str(exe.parent.parent / "bin" / "python"))
PY
launchctl boot || true

exec "$@"
