#!/usr/bin/env bash
# Oracle -- VS Code skins are valid TOML and apply nested sidebar styling without corrupting the
# user's existing [ui] table.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
pass=0
fail=0
ok() { printf "  \033[32mPASS\033[0m %s\n" "$1"; pass=$((pass + 1)); }
no() { printf "  \033[31mFAIL\033[0m %s\n" "$1"; fail=$((fail + 1)); }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
CFG="$TMP/.config/herdr/config.toml"
mkdir -p "$(dirname "$CFG")"
cat >"$CFG" <<'EOF'
[ui]
agent_panel_sort = "spaces"

[theme]
name = "terminal"
EOF

if python3 - "$ROOT/skins/vscode-dark-modern.toml" "$ROOT/skins/vscode-light.toml" <<'PY'
import sys
try:
    import tomllib
except Exception:
    import tomli as tomllib
for path in sys.argv[1:]:
    with open(path, "rb") as f:
        tomllib.load(f)
PY
then
  ok "a) bundled VS Code skins are valid TOML"
else
  no "a) a bundled skin is invalid TOML"
fi

HOME="$TMP" "$ROOT/bin/herdr-extensions" skin vscode-dark-modern >/dev/null 2>&1
if grep -q '^\[ui.sidebar.agents\]$' "$CFG" && grep -q '^\[ui.sidebar.spaces\]$' "$CFG"; then
  ok "b) skin applies nested sidebar sections"
else
  no "b) nested sidebar sections were not written: $(cat "$CFG")"
fi
if grep -q 'sidebar_width = 30' "$CFG" && grep -q 'agent_panel_sort = "priority"' "$CFG"; then
  ok "b) VS Code density settings are spliced into [ui]"
else
  no "b) VS Code [ui] density settings missing: $(cat "$CFG")"
fi
if [ "$(grep -c '^\[ui\]$' "$CFG")" -eq 1 ]; then
  ok "b) applying the skin does not redeclare [ui]"
else
  no "b) applying the skin redeclared [ui]: $(cat "$CFG")"
fi
if python3 - "$CFG" <<'PY'
import sys
try:
    import tomllib
except Exception:
    import tomli as tomllib
with open(sys.argv[1], "rb") as f:
    tomllib.load(f)
PY
then
  ok "b) applied config remains valid TOML"
else
  no "b) applied config is invalid TOML: $(cat "$CFG")"
fi

before="$TMP/before"
after="$TMP/after"
cp "$CFG" "$before"
HOME="$TMP" "$ROOT/bin/herdr-extensions" skin vscode-dark-modern >/dev/null 2>&1
cp "$CFG" "$after"
if diff -u "$before" "$after" >/dev/null; then
  ok "c) reapplying the same skin is idempotent"
else
  no "c) reapplying the skin changed the config"
fi

HOME="$TMP" "$ROOT/bin/herdr-extensions" skin reset >/dev/null 2>&1
if grep -q 'herdr-extensions skin' "$CFG" || grep -q '^\[ui.sidebar' "$CFG"; then
  no "d) skin reset left managed skin content behind: $(cat "$CFG")"
else
  ok "d) skin reset removes managed nested sections"
fi

echo
printf "  %d passed, %d failed\n" "$pass" "$fail"
[ "$fail" -eq 0 ]
