# Session Kit (https://sessionkit.ai) in a Linux container, for a Mac.
#
# Mirrors the steps of https://sessionkit.ai/install.sh, which only runs on macOS:
# tmux/ffmpeg/notmuch (apt instead of Homebrew), uv, Claude Code,
# `uv tool install sessionkit`, `ears install`. Speech comes from the
# `speaches` container (see run.sh) instead of the Apple-silicon-only mlx-audio.
#
# Layout:
#   /opt/uv            the kit, its Python and its tools (upgrade by rebuilding)
#   /opt/sessionkit    this container's own scripts (launchctl shim, entrypoint)
#   /home/kit          a Docker volume: Claude Code, its login, the kit's state
FROM debian:trixie-slim

ENV DEBIAN_FRONTEND=noninteractive \
    LANG=C.UTF-8 \
    TERM=xterm-256color

RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      ca-certificates curl git jq tmux ffmpeg notmuch less nano procps lsof netcat-openbsd \
      openssh-server libportaudio2 libasound2-plugins pulseaudio-utils alsa-utils \
 && rm -rf /var/lib/apt/lists/* \
 && printf 'pcm.!default { type pulse }\nctl.!default { type pulse }\n' > /etc/asound.conf

# The kit refuses to run as root, so everything installs for a normal user.
RUN useradd --create-home --shell /bin/bash kit \
 && mkdir -p /opt/uv /opt/sessionkit/bin \
 && chown -R kit:kit /opt/uv /opt/sessionkit

USER kit
WORKDIR /home/kit
ENV UV_TOOL_DIR=/opt/uv/tools \
    UV_TOOL_BIN_DIR=/opt/uv/bin \
    UV_PYTHON_INSTALL_DIR=/opt/uv/python \
    UV_INSTALL_DIR=/opt/uv/bin \
    PATH=/opt/sessionkit/bin:/opt/uv/bin:/home/kit/.local/bin:/usr/local/bin:/usr/bin:/bin

RUN curl -LsSf https://astral.sh/uv/install.sh | env UV_NO_MODIFY_PATH=1 sh
# `uv tool install` does not read the kit's uv.lock, so pin what the lock pins
# where a newer release breaks it: pyOpenSSL 26.5 / cryptography 51 stop
# aiortc's DTLS handshake, so phone calls connect but carry no audio.
RUN uv tool install --python 3.14 sessionkit \
      --with 'pyopenssl==26.4.0' --with 'cryptography==50.0.2'

COPY --chown=kit:kit docker/linux-patches.py /opt/sessionkit/linux-patches.py
RUN /opt/uv/tools/sessionkit/bin/python /opt/sessionkit/linux-patches.py \
      /opt/uv/tools/sessionkit/lib/python3.14/site-packages

# Claude Code installs into the home volume and updates itself there.
RUN curl -fsSL https://claude.ai/install.sh | bash

COPY --chown=kit:kit docker/launchctl docker/entrypoint.sh docker/kit-init /opt/sessionkit/bin/
RUN chmod +x /opt/sessionkit/bin/*

EXPOSE 2222
ENTRYPOINT ["/opt/sessionkit/bin/entrypoint.sh"]
CMD ["sleep", "infinity"]
