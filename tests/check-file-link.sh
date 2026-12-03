#!/usr/bin/env bash
# Exercise the rendered link action with stub editor and notification commands.
set -eu

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/stub bin"
cat > "$TMP/stub bin/herdr-edit" <<'EOF'
#!/bin/bash
printf '%s\0' "$@" > "$EDITOR_ARGS"
exit "${EDITOR_STATUS:-0}"
EOF
cat > "$TMP/stub bin/herdr" <<'EOF'
#!/bin/bash
printf '%s\0' "$@" > "$NOTIFICATION_ARGS"
EOF
cat > "$TMP/stub bin/lazygit" <<'EOF'
#!/bin/bash
exit 0
EOF
chmod +x "$TMP/stub bin/"*
PATH="$TMP/stub bin:$PATH" "$ROOT/bin/herdr-extensions" render --dest "$TMP/plugin" >/dev/null

/usr/bin/python3 - "$TMP" "$ROOT" <<'PY'
import json
import os
import re
import runpy
import subprocess
import sys
from pathlib import Path

tmp, root = map(Path, sys.argv[1:])
plugin = tmp / "plugin"
manifest = (plugin / "herdr-plugin.toml").read_text()
assert re.search(r'^min_herdr_version = "0\.9\.0"$', manifest, re.M)
handler = manifest.split("[[link_handlers]]", 1)[1]
pattern = re.search(r'^pattern = "(.*)"$', handler, re.M)[1]
action = re.search(r'^action = "([^"]+)"$', handler, re.M)[1]
block = next(b for b in manifest.split("[[actions]]") if f'id = "{action}"' in b)
command = json.loads(re.search(r'^command = (\[.*\])$', block, re.M)[1])
assert command[2] == str(tmp / "stub bin/herdr-edit")
assert command[3] == str(tmp / "stub bin/herdr")
print("PASS rendered manifest registers the local file action with minimum herdr 0.9.0")

cli = runpy.run_path(str(root / "bin/herdr-extensions"))
assert cli["MIN_HERDR_VERSION"] == (0, 9, 0)
disabled = cli["mouse_capture_disabled"]
assert disabled("[ui]\nmouse_capture = false # local preference")
assert disabled("ui.mouse_capture = false\n")
assert not disabled("[ui]\n# mouse_capture = false\nmouse_capture = true")
assert not disabled("[terminal]\nmouse_capture = false\n")
print("PASS doctor recognizes disabled mouse capture in Herdr config")

path = tmp / "one space #$;é % + ' \".txt"
path.touch()
url = path.as_uri()
editor_args, notification_args = tmp / "editor-args", tmp / "notification-args"


def check(label, link, suffix, message, status=0, context=False):
    for captured in (editor_args, notification_args):
        if captured.exists():
            captured.unlink()
    env = dict(os.environ, PATH="/usr/bin:/bin:/usr/sbin:/sbin", EDITOR_ARGS=str(editor_args),
               NOTIFICATION_ARGS=str(notification_args), EDITOR_STATUS=str(status))
    env.pop("HERDR_BIN_PATH", None)
    env["HERDR_PLUGIN_CONTEXT_JSON"] = json.dumps({"clicked_url": link}) if context else "{}"
    env["HERDR_PLUGIN_CLICKED_URL"] = "" if context else link
    result = subprocess.run(command, cwd=plugin, env=env, capture_output=True, timeout=5)
    assert result.returncode == 0, (label, result.stderr)
    if suffix:
        assert editor_args.read_bytes().split(b"\0") == [
            b"--open-at", os.fsencode(str(path) + suffix), b""], label
    else:
        assert not editor_args.exists(), label
    if message:
        args = notification_args.read_bytes().decode().split("\0")
        assert args[:4] == ["notification", "show", "Editor file link", "--body"], args
        assert args[4].startswith(message), args
        assert message.encode() in result.stderr
    else:
        assert not notification_args.exists(), label
    print("PASS " + label)


for fragment, suffix in (("#L12", ":12"), ("#L12C3", ":12:3"), ("#12", ":12"),
                         ("?line=12", ":12"), ("?line=12&column=3", ":12:3"), ("", ":1")):
    assert re.search(pattern, url + fragment)
    check("encoded path with " + (fragment or "no line"), url + fragment, suffix, "sent ")
local = url.replace("file://", "file://LOCALHOST", 1)
assert re.search(pattern, local)
check("localhost and context JSON fallback", local, ":1", "sent ", context=True)
remote = url.replace("file://", "file://example.org", 1)
assert not re.search(pattern, remote)
check("remote host ignored even from a direct invocation", remote, None, None)
check("missing file", url + ".missing", None, "file does not exist")
check("exit 3", url, ":1", "no editor is open on that project", status=3)
check("exit 1", url, ":1", "could not send file link to the editor (exit 1)", status=1)
print("13 passed")
PY
