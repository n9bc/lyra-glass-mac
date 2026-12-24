"""Print the commands of one README section, in order, exactly as written."""
import re
import sys

readme, start, end = sys.argv[1:4]
text = open(readme, encoding="utf-8").read()
section = text[text.index(start + "\n"):text.index(end + "\n")]
blocks = re.findall(r"^[ ]*```bash\n(.*?)^[ ]*```", section, re.S | re.M)
if not blocks:
    sys.exit("no commands found")
for line in (line.strip() for block in blocks for line in block.splitlines()):
    if line:
        print(line)
