#!/bin/bash
# Offline checks for the shared file-link helper and panel navigation results.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
/usr/bin/python3 - "$ROOT" <<'PYEOF'
import importlib.util
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time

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

    # ---- links in the Debug panel ------------------------------------------------------------
    # Installed layout: the helper sits beside the panel script.
    (repo / "panel_file_link.py").write_text((root / "plugin" / "panel_file_link.py").read_text())
    (state / "debug-session.json").write_text(json.dumps({
        "state": "stopped", "file": str(src), "line": 7, "root": tmp, "ts": time.time() * 1000,
        "frames": [{"file": str(src), "line": 7, "name": "main.run"},
                   {"file": "/nonexistent/runtime/proc.go", "line": 250, "name": "runtime.main"}],
        "breakpoints": [{"file": str(special), "line": 3, "enabled": True}],
    }))

    def debug_out(**extra):
        env = dict(os.environ, XDG_STATE_HOME=tmp, EXPECTED_LOC="", EDITOR_STATUS="0")
        env.pop("HERDR_PANEL_LINKS", None)
        env.pop("HERDR_PANEL_NO_LINKS", None)
        env.update(extra)
        return subprocess.run(["/bin/bash", str(repo / "debug"), "head"], input="q", text=True,
                              stdout=subprocess.PIPE, stderr=subprocess.STDOUT, cwd=tmp,
                              timeout=10, env=env).stdout

    osc = re.compile("\x1b\\]8;;[^\x1b]*\x1b\\\\")
    plain = debug_out()
    on = debug_out(HERDR_PANEL_LINKS="1")
    check("debug: not a terminal means no hyperlink bytes", "\x1b]8" not in plain)
    check("debug: the off switch wins over the force switch",
          "\x1b]8" not in debug_out(HERDR_PANEL_LINKS="1", HERDR_PANEL_NO_LINKS="1"))
    check("debug: links on changes nothing a reader can see", osc.sub("", on) == plain)
    target = "\x1b]8;;file://" + str(src) + "#L7\x1b\\"
    check("debug: the stopped location and its frame both link to the file and line",
          on.count(target + "main.go:7\x1b]8;;\x1b\\") >= 2)
    check("debug: a breakpoint row links with the path percent-encoded",
          "/space%20%23%3F%25%20%C3%A9.go#L3\x1b\\" in on)
    check("debug: a frame whose file is not on disk stays plain",
          "proc.go#L250" not in on and "proc.go:250" in on)
    # The fixture lives under a long temp path, so these rows are wider than the 80 columns a
    # non-terminal run assumes: this is the clipped case, links and all.
    check("debug: no clipped row is wider than the pane once links are stripped",
          all(len(osc.sub("", l)) <= 80 for l in on.splitlines()
              if l.startswith(("stopped at:", "  ->", "     "))))
    check("debug: every link opened on a line is closed on that line",
          all(len(osc.findall(l)) % 2 == 0 and
              (not osc.findall(l) or osc.findall(l)[-1] == "\x1b]8;;\x1b\\")
              for l in on.splitlines()))

    # The real case: stdout IS a terminal and nothing forces links on. Every location is printed
    # from inside a pipe or a command substitution, so a terminal check made there is always false
    # and the links silently never appear -- which the forced-on checks above cannot see.
    master, slave = os.openpty()
    env = dict(os.environ, XDG_STATE_HOME=tmp)
    env.pop("HERDR_PANEL_LINKS", None)
    env.pop("HERDR_PANEL_NO_LINKS", None)
    proc = subprocess.Popen(["/bin/bash", str(repo / "debug"), "head"], stdin=subprocess.PIPE,
                            stdout=slave, stderr=slave, cwd=tmp, env=env)
    proc.stdin.write(b"q")
    proc.stdin.close()
    os.close(slave)
    seen = b""
    try:
        while True:
            chunk = os.read(master, 65536)
            if not chunk:
                break
            seen += chunk
    except OSError:
        pass
    proc.wait(timeout=10)
    os.close(master)
    check("debug: on a real terminal the links appear with nothing forcing them",
          seen.count(b"\x1b]8;;file://") >= 3)

    # ---- links in the Review panel come from delta ---------------------------------------------
    # A stub that prints its arguments and working directory: what matters is that the panel asks
    # delta for links in the handler format, from inside the repo, and only when links are on.
    fake_delta = repo / "delta"
    fake_delta.write_text('#!/bin/bash\ncat >/dev/null\nprintf "DELTA-ARGS %s\\n" "$*"\n'
                          'printf "DELTA-CWD %s\\n" "$PWD"\n')
    fake_delta.chmod(0o755)
    # The panel only reaches delta when there is a diff to show: commit, then change the file.
    git = ["/usr/bin/git", "-C", tmp, "-c", "user.email=t@example.invalid", "-c", "user.name=t"]
    subprocess.run(git + ["add", "main.go"], check=True)
    subprocess.run(git + ["commit", "-q", "-m", "fixture", "--", "main.go"], check=True)
    src.write_text("package main\n")
    review_text = (root / "libexec" / "review").read_text()
    m = re.search(r'^DELTA_BIN=.*$', review_text, re.M)
    check("review: the delta binary is a single assignment the test can point at a stub",
          m is not None)
    if m:
        (repo / "review").write_text(review_text.replace(m.group(0),
                                                         'DELTA_BIN="%s"' % fake_delta))

        def review_out(**extra):
            env = dict(os.environ, XDG_STATE_HOME=tmp)
            for k in ("HERDR_PANEL_LINKS", "HERDR_PANEL_NO_LINKS", "HERDR_REVIEW_NO_DELTA"):
                env.pop(k, None)
            env.update(extra)
            return subprocess.run(["/bin/bash", str(repo / "review"), "head"], input="q\n",
                                  text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                  cwd="/", timeout=10, env=env).stdout

        fmt = "--hyperlinks --hyperlinks-file-link-format file://{path}#L{line}"
        r_on = review_out(HERDR_PANEL_LINKS="1")
        check("review: links on asks delta for hyperlinks in the handler format", fmt in r_on)
        check("review: delta runs inside the repo so its paths resolve",
              "DELTA-CWD " + os.path.realpath(tmp) in r_on or "DELTA-CWD " + tmp in r_on)
        check("review: not a terminal means delta is not asked for links",
              "DELTA-ARGS" in review_out() and "--hyperlinks" not in review_out())
        check("review: the off switch wins",
              "--hyperlinks" not in review_out(HERDR_PANEL_LINKS="1", HERDR_PANEL_NO_LINKS="1"))

sys.exit(bool(failures))
PYEOF
