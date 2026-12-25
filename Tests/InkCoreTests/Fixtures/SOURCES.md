# Where these drawings come from

Files with the name of a project in front are unchanged copies from public repositories under the MIT licence. The licence terms are in `THIRD-PARTY-NOTICES.md`.

| File | Repository and commit | Path there | Copyright |
| --- | --- | --- | --- |
| `excalidraw-banner` | excalidraw/excalidraw `c2afe49b0c37eef1983e65fc6a4a15d873a1fd0c` | `.github/assets/banner/scene.excalidraw` | (c) 2020 Excalidraw |
| `vscode-test` | excalidraw/excalidraw-vscode `06bb63cea9b52d4759fc16606e95f48c0accf14c` | `examples/test.excalidraw` | (c) 2020 Excalidraw |
| `vscode-test2` | same | `examples/test2.excalidraw` | same |
| `jetbrains-demo` | bric3/excalidraw-jetbrains-plugin `b89773d433c03f01120ed07809bb048e971fb4f1` | `plugin/src/docs/demo.excalidraw` | (c) 2021 Brice Dutheil |
| `jetbrains-hello` | same | `project-fixture/hello.excalidraw` | same |
| `jetbrains-hello-read-only` | same | `project-fixture/hello-read-only.excalidraw` | same |
| `jetbrains-random` | same | `project-fixture/random.excalidraw` | same |
| `kroki-venn` | yuzutech/kroki `a44017677ba0cda568f5c2b24e60ea4c968bc907` | `ci/tests/diagrams/venn.excalidraw` | (c) 2020-present Kroki |
| `cli-frontend` | tommywalkie/excalidraw-cli `2d6f180a60a2e232e0f383e6599d75de5a0fe289` | `.github/assets/frontend.excalidraw` | (c) 2020 Tom Bazarnik |
| `cli-test` | same | `.github/assets/test.excalidraw` | same |
| `cli-circle` | same | `test/circle.excalidraw` | same |
| `cli-rectangle` | same | `test/rectangle.excalidraw` | same |
| `cli-rotated-rect` | same | `test/rotatedRect.excalidraw` | same |
| `converter-example` | sindrel/excalidraw-converter `0fe2e69b2d83c75d223adf1b07d6969e0bbaa0ed` | `assets/example.excalidraw` | (c) 2025 Sindre Lindstad |
| `converter-homebrew` | same | `test/data/test_homebrew.excalidraw` | same |
| `converter-mermaid` | same | `test/data/test_input_mermaid.excalidraw` | same |

Files that start with `made-` were made for these tests:

- `made-every-shape` and `made-empty`: written by the `@excalidraw/excalidraw` 0.18.0 package's own `serializeAsJSON`.
- `made-unknown-fields`: written by hand, with a field Excalidraw does not have at every level.
- `made-obsidian-…`: the drawings above inside Markdown written by hand. The compressed ones were packed with lz-string 1.5.0.

## Check in the real Excalidraw component, 2026-12-24

By hand, outside the test suite: every file above was opened with `BoardFile`, every shape was moved, six new shapes were added, and the file was saved, once directly and once through a merge. All 46 results were loaded with `loadFromBlob` into a running `@excalidraw/excalidraw` 0.18.0 component in headless Chrome and exported to SVG. The Obsidian blocks were unpacked with lz-string itself first.

All 46 opened. Every shape was there except types that version does not know: the two sticky notes in `excalidraw-banner`, and the made-up `future-shape`. The Obsidian app and excalidraw.com were not used.
