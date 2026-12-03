#!/bin/bash
# Offline checks for the shared file-link helper and panel navigation results.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
/usr/bin/python3 - "$ROOT" <<'PYEOF'
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
failures = 0


def check(label, result):
    global failures
    print("  %s %s" % ("PASS" if result else "FAIL", label))
    failures += not result


with tempfile.TemporaryDirectory() as tmp:
    repo = Path(tmp)
    subprocess.run(["/usr/bin/git", "init", "-q", tmp], check=True)
    src = repo / "main.go"
    src.touch()
    special = repo / "space #?% é.go"
    special.touch()
    state = repo / "spiceedit"
    state.mkdir()
    (state / "active.json").write_text(json.dumps({"file": str(src), "root": tmp, "line": 7}))
    (state / "debug-session.json").write_text(json.dumps({
        "state": "stopped", "file": str(src), "line": 7, "root": tmp,
        "frames": [{"file": str(src), "line": 7}],
    }))

    helper = root / "plugin" / "panel_file_link.py"
    if helper.exists():
        spec = importlib.util.spec_from_file_location("panel_file_link", helper)
        module = importlib.util.module_from_spec(spec)
        sys.dont_write_bytecode = True
        spec.loader.exec_module(module)
        link = module.file_link
    else:
        def link(*args):
            return None

    check("relative path resolves to an absolute, percent-encoded file URL with a line",
          link(tmp, special.name, 7, "label") ==
          "\x1b]8;;file://" + tmp + "/space%20%23%3F%25%20%C3%A9.go#L7\x1b\\label\x1b]8;;\x1b\\")
    check("absolute path is used directly",
          link("/unrelated", str(src), 7, "label") ==
          "\x1b]8;;file://" + str(src) + "#L7\x1b\\label\x1b]8;;\x1b\\")
    check("missing files stay plain", link(tmp, "missing.go", 7, "label") == "label")

    stub = repo / "editor"
    stub.write_text('#!/bin/bash\n[ "$#" = 2 ] && [ "$1" = --open-at ] && '
                    '[ "$2" = "$EXPECTED_LOC" ] || exit 99\nexit "$EDITOR_STATUS"\n')
    stub.chmod(0o755)
    for panel, keys in (("review", "e main.go:7\nq\n"), ("debug", "\nq")):
        script = repo / panel
        script.write_text((root / "libexec" / panel).read_text()
                          .replace("@@SPICEEDIT@@", str(stub)))
        for status, expected in (
            (0, "sent " + ("frame 1 at " if panel == "debug" else "") + "main.go:7"),
            (3, "no editor is open on that project"),
            (1, "could not send " + str(src if panel == "debug" else src.name) + ":7 (exit 1)"),
        ):
            loc = "%s:7" % (src if panel == "debug" else src.name)
            run = subprocess.run(
                ["/bin/bash", str(script), "head"], input=keys, text=True,
                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, cwd=tmp, timeout=10,
                env=dict(os.environ, XDG_STATE_HOME=tmp, HERDR_REVIEW_NO_DELTA="1",
                         EXPECTED_LOC=loc, EDITOR_STATUS=str(status)),
            )
            check("%s reports editor exit %d" % (panel, status),
                  run.returncode == 0 and expected in run.stdout)
            if expected not in run.stdout:
                print("    Expected %r in %s" % (expected, run.stdout.splitlines()[-16:]))

sys.exit(bool(failures))
PYEOF
