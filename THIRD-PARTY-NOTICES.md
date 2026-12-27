# Third-party notices

Code and test data in this repository that other people wrote.

## InkDraw: InkCore and RoughSwift

- Source: https://github.com/PratikRai0101/inkdraw, folder `Packages/InkCore`
- Commit: `00c3e7b679c288e39d11101543e59d89c9139a6f` (2026-12-21)
- Licence: MIT, copyright (c) 2026 PratikRai0101
- Where: `Sources/InkCore/Upstream/` and `Sources/RoughSwift/`. Each folder has the licence text.
- The commit that added this entry holds the files unchanged. Our fixes are later commits. See `Docs/ADR/0004-inkcore-is-copied-in.md`.

InkDraw describes parts of its code as ports of these MIT-licensed projects:

- perfect-freehand, copyright (c) 2021 Stephen Ruiz Ltd, https://github.com/steveruizok/perfect-freehand
- rough.js, copyright (c) 2019 Preet Shihn, https://github.com/rough-stuff/rough

## @excalidraw/fractional-indexing

- Source: https://github.com/excalidraw/excalidraw, folder `packages/fractional-indexing`, version 3.3.0, commit `c2afe49b0c37eef1983e65fc6a4a15d873a1fd0c`
- Licence: CC0-1.0, by arv@rocicorp.dev
- Where: `Sources/InkCore/FractionalIndex.swift` is a Swift port.

## lz-string

- Source: https://github.com/pieroxy/lz-string, version 1.5.0
- Licence: MIT, copyright (c) 2013 pieroxy
- Where: `Sources/InkCore/LZString.swift` is a Swift port of the base64 packing.

```text
Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

The same terms cover perfect-freehand and rough.js above.

## Yams and libyaml

[Yams 6.2.2](https://github.com/jpsim/Yams/tree/6.2.2) includes
[libyaml](https://github.com/yaml/libyaml). Both use the MIT license.

```text
Copyright (c) 2006-2020 Kirill Simonov
Copyright (c) 2016 JP Simard.

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```
