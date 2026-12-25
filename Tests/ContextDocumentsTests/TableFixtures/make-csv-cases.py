#!/usr/bin/env python3
"""Makes csv-cases.json: random delimited files, and the rows Python's csv
module finds in them. The tests read the stored answers and need no Python.

    python3 make-csv-cases.py 500 > csv-cases.json

Two rules differ from Python's on purpose, and are applied here:
- A quote that is never closed is plain text (Python lets it swallow the rest
  of the file).
- An empty line is a row with one empty cell (Python gives no cells).
"""
import base64, csv, io, json, random, sys

TOKENS = ['a', 'bc', '"', '""', ',', ';', '\t', '|', '\n', '\r\n', '\r', ' ', 'é', '日', '=1', '12', '-3.5',
          '\0', '😀', 'x,"y"', '"q\nr"', '"a,""b"', '"m;n"']
ENCODINGS = ['utf-8', 'utf-8', 'utf-8-sig', 'utf-16-le', 'utf-16-be', 'latin-1']


def unclosed(text, d):
    """The place of a quote that opens a cell and is never closed."""
    i, n, start = 0, len(text), True
    while i < n:
        c = text[i]
        if start and c == '"':
            opening, i = i, i + 1
            while True:
                if i >= n:
                    return opening
                if text[i] != '"':
                    i += 1
                elif i + 1 < n and text[i + 1] == '"':
                    i += 2
                else:
                    i += 1
                    break
            start = False
        else:
            start = c in (d, '\n', '\r')
            i += 1
    return None


def rows(text, d):
    at = unclosed(text, d)
    if at is not None:
        end = at
        while end < len(text) and text[end] not in (d, '\n', '\r'):
            end += 1
        text = text[:at] + '"' + text[at:end].replace('"', '""') + '"' + text[end:]
        assert unclosed(text, d) is None
    return [row or [''] for row in csv.reader(io.StringIO(text, newline=''), delimiter=d)]


def case(i):
    text = ''.join(random.choice(TOKENS) for _ in range(random.randint(1, 40)))
    if i % 2:
        cells = ['a', '1', '"x\ny"', '"p,""q"""', 'é', '', 'zz']
        text = '\n'.join(','.join(random.choice(cells) for _ in range(3)) for _ in range(random.randint(1, 8)))
        text += random.choice(['', '\n', '\r\n'])
    encoding = ENCODINGS[i % 6]
    if encoding == 'latin-1':
        text = text.replace('日', 'z').replace('😀', 'z')
    mark = {'utf-16-le': b'\xff\xfe', 'utf-16-be': b'\xfe\xff'}.get(encoding, b'')
    return {'bytes': base64.b64encode(mark + text.encode(encoding)).decode(), 'rows': {d: rows(text, d) for d in ',;\t|'}}


random.seed(int(sys.argv[2]) if len(sys.argv) > 2 else 7)
print(json.dumps([case(i) for i in range(int(sys.argv[1]))], ensure_ascii=True, separators=(',', ':')))
