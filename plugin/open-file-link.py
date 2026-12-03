# open-file-link.py — route a local OSC 8 file URL to the installed editor.
import json
import os
import re
import subprocess
import sys
from urllib.parse import parse_qs, unquote, urlsplit


def clicked_url():
    """Read the action environment, with context JSON as a fallback."""
    url = os.environ.get("HERDR_PLUGIN_CLICKED_URL")
    if url:
        return url
    try:
        context = json.loads(os.environ.get("HERDR_PLUGIN_CONTEXT_JSON", "{}"))
    except ValueError:
        return ""
    if isinstance(context, dict) and isinstance(context.get("clicked_url"), str):
        return context["clicked_url"]
    return ""


def location(url):
    """Return an absolute path and editor location suffix for a local file URL."""
    try:
        parts = urlsplit(url)
    except ValueError:
        return None
    if parts.scheme != "file" or parts.netloc.lower() not in ("", "localhost"):
        return None
    path = unquote(parts.path, errors="surrogateescape")
    if not os.path.isabs(path) or "\x00" in path:
        return None

    match = re.fullmatch(r"L?([1-9][0-9]*)(?:C([1-9][0-9]*))?", parts.fragment)
    if match:
        line, col = match.groups()
    else:
        query = parse_qs(parts.query)
        line = query.get("line", ["1"])[0]
        if not re.fullmatch(r"[1-9][0-9]*", line):
            line = "1"
        col = query.get("column", query.get("col", [""]))[0]
        if not re.fullmatch(r"[1-9][0-9]*", col):
            col = None
    return path, ":" + line + (":" + col if col else "")


def notify(herdr, message):
    """Report the result through Herdr, with stderr available to action logs."""
    print("file link: " + message, file=sys.stderr)
    try:
        subprocess.run([herdr, "notification", "show", "Editor file link", "--body", message])
    except OSError:
        pass


def main(editor, herdr):
    """Send the location to the existing editor and report its actual result."""
    target = location(clicked_url())
    if target is None:
        return
    path, suffix = target
    # Escape terminal control characters in notifications without altering editor argv.
    label = "".join(c if c.isprintable() else ascii(c)[1:-1] for c in path)
    if not os.path.isfile(path):
        notify(herdr, "file does not exist or is not a regular file: " + label)
        return

    try:
        status = subprocess.run([editor, "--open-at", path + suffix]).returncode
    except OSError as exc:
        notify(herdr, "could not send file link to the editor (errno %s): %s" % (exc.errno, label))
        return
    # Exit 0 means herdr-edit queued the request. The editor consumes it asynchronously.
    if status == 0:
        notify(herdr, "sent " + label + suffix)
    elif status == 3:
        # Exit 3 means herdr-edit found no running instance for the file's project.
        notify(herdr, "no editor is open on that project: " + label)
    else:
        notify(herdr, "could not send file link to the editor (exit %s): %s" % (status, label))


if __name__ == "__main__":
    main(sys.argv[1], os.environ.get("HERDR_BIN_PATH") or sys.argv[2])
