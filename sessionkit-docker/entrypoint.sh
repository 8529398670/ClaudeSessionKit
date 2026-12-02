#!/usr/bin/env bash
# First-run steps that need a signed-in Claude Code or your answers:
# the plugins and `sessionkit setup`. Run once with `kit-init`.
set -e
cat > "$HOME/.local/bin/kit-init" <<'INIT'
#!/usr/bin/env bash
set -e
if ! claude plugin marketplace list 2>/dev/null | grep -q sessionkit; then
    claude plugin marketplace add sessionkit/sessionkit
fi
claude plugin install sessionkit@sessionkit
sessionkit setup || true
pager settings hooks on 2>/dev/null || true
echo "Done. Start a session with: session start"
INIT
chmod +x "$HOME/.local/bin/kit-init"
exec "$@"
