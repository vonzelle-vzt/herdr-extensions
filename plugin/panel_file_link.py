"""Format local source locations for the panels' OSC 8 link handler."""

import os
import re
from urllib.parse import quote_from_bytes


def file_link(root, path, line, label):
    """Wrap a clipped, single-line label for an existing source file."""
    if not path or not label or any(char in label for char in "\r\n\x1b"):
        return label
    line = str(line)
    if not re.fullmatch(r"[1-9][0-9]*", line):
        return label
    absolute = os.path.abspath(os.path.join(root, path))
    if not os.path.isfile(absolute):
        return label
    url_path = quote_from_bytes(os.fsencode(absolute))
    return "\x1b]8;;file://%s#L%s\x1b\\%s\x1b]8;;\x1b\\" % (url_path, line, label)


if __name__ == "__main__":
    # panel_file_link.py ROOT PATH LINE LABEL -- for the bash side of a panel, which cannot import.
    import sys

    sys.stdout.write(file_link(*sys.argv[1:5]))
