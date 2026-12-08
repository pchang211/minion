"""Check that a character sits at the same terminal column on every screen line
that has it: tests/columns.py <screen file> <char> <column>. Wide characters
(emoji, East Asian wide) take two columns, and so does a character followed by
the emoji selector U+FE0F, as terminals draw it."""
import sys
import unicodedata

path, char, col = sys.argv[1], sys.argv[2], int(sys.argv[3])
bad = 0
for n, line in enumerate(open(path, encoding="utf-8").read().splitlines(), 1):
    if char not in line:
        continue
    x = 0
    for c in line[:line.index(char)]:
        if c == "️":
            x += 1
        elif unicodedata.east_asian_width(c) in "WF":
            x += 2
        elif not unicodedata.combining(c):
            x += 1
    if x != col:
        print(f"line {n}: {char} at column {x}, not {col}: {line}")
        bad += 1
sys.exit(1 if bad else 0)
