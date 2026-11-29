import re
import sys

src, tag, repo = sys.argv[1:4]
with open(src, encoding="utf-8", newline="") as f:
    text = f.read()
for key, value in (
    ("documentation", f"https://github.com/{repo}"),
    ("issue_tracker", f"https://github.com/{repo}/issues"),
    ("version", f"{tag}-powerlabs.1"),
):
    text, n = re.subn(
        r'("%s"\s*:\s*")[^"]*(")' % key,
        lambda m: m.group(1) + value + m.group(2),
        text,
        count=1,
    )
    if n != 1:
        sys.exit(f"manifest.json: key {key!r} not found")
sys.stdout.write(text)
