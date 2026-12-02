# Session Kit in a Linux container.
# Mirrors the steps of https://sessionkit.ai/install.sh (which only runs on macOS):
# tmux/ffmpeg/notmuch, uv, Claude Code, `uv tool install sessionkit`, `ears install`.
# Left out: Homebrew (apt instead) and the mlx-audio speech server (Apple silicon only).
FROM debian:trixie-slim

ENV DEBIAN_FRONTEND=noninteractive \
    LANG=C.UTF-8 \
    TERM=xterm-256color

RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      ca-certificates curl git tmux ffmpeg notmuch less nano procps lsof netcat-openbsd \
 && rm -rf /var/lib/apt/lists/*

# The kit refuses to run as root, so everything installs for a normal user.
RUN useradd --create-home --shell /bin/bash kit
USER kit
WORKDIR /home/kit
ENV PATH=/home/kit/.local/bin:$PATH

RUN curl -LsSf https://astral.sh/uv/install.sh | sh
RUN curl -fsSL https://claude.ai/install.sh | bash
RUN uv tool install --python 3.14 sessionkit
RUN ears install || echo "ears install failed; run it inside the container later"

COPY --chown=kit:kit entrypoint.sh /home/kit/.local/bin/entrypoint.sh
RUN chmod +x /home/kit/.local/bin/entrypoint.sh

ENTRYPOINT ["/home/kit/.local/bin/entrypoint.sh"]
CMD ["bash", "-l"]
