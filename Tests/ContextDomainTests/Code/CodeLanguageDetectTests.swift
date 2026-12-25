import ContextDomain
import Foundation
import Testing

@Suite struct CodeLanguageDetectTests {
    @Test func byExtension() {
        #expect(CodeLanguage.detect(name: "a.json", headText: "{}") == .json)
        #expect(CodeLanguage.detect(name: "a.JSON", headText: "{}") == .json)
        #expect(CodeLanguage.detect(name: "a.ts", headText: "") == .typescript)
        #expect(CodeLanguage.detect(name: "a.mts", headText: "") == .typescript)
        #expect(CodeLanguage.detect(name: "a.cts", headText: "") == .typescript)
        #expect(CodeLanguage.detect(name: "a.tsx", headText: "") == .tsx)
        #expect(CodeLanguage.detect(name: "a.jsx", headText: "") == .javascript)
        #expect(CodeLanguage.detect(name: "a.mjs", headText: "") == .javascript)
        #expect(CodeLanguage.detect(name: "a.swift", headText: "") == .swift)
        #expect(CodeLanguage.detect(name: "a.pyi", headText: "") == .python)
        #expect(CodeLanguage.detect(name: "a.yml", headText: "") == .yaml)
        #expect(CodeLanguage.detect(name: "a.zsh", headText: "") == .shell)
        #expect(CodeLanguage.detect(name: ".zshrc", headText: "") == .shell)
        #expect(CodeLanguage.detect(name: ".bash_profile", headText: "") == .shell)
    }

    @Test func byShebang() {
        #expect(CodeLanguage.detect(name: "run", headText: "#!/bin/sh\necho hi") == .shell)
        #expect(CodeLanguage.detect(name: "run", headText: "#!/usr/bin/env python3\nprint(1)") == .python)
        #expect(CodeLanguage.detect(name: "run", headText: "#!/usr/bin/env python3.12\n") == .python)
        #expect(CodeLanguage.detect(name: "run", headText: "#!/usr/bin/env -S A=1 node --x\n") == .javascript)
        #expect(CodeLanguage.detect(name: "run", headText: "#!/usr/bin/env deno run\n") == .typescript)
        #expect(CodeLanguage.detect(name: "run", headText: "#!/usr/bin/swift\n") == .swift)
    }

    @Test func nameBeatsShebangLikeTheRecognizer() {
        #expect(CodeLanguage.detect(name: "run.sh", headText: "#!/usr/bin/env python3\n") == .shell)
    }

    @Test func byFirstBytes() {
        #expect(CodeLanguage.detect(name: "data", headText: "{\"a\": 1}") == .json)
        #expect(CodeLanguage.detect(name: "data", headText: "  \n [1, 2]") == .json)
        #expect(CodeLanguage.detect(name: "data", headText: "\u{FEFF}{\"a\":1}") == .json)
        #expect(CodeLanguage.detect(name: "data", headText: "42") == nil)
        #expect(CodeLanguage.detect(name: "notes.txt", headText: "hello\nworld") == nil)
        #expect(CodeLanguage.detect(name: "noext", headText: "") == nil)
    }

    @Test func jsonVariantsByName() {
        #expect(JSONVariant.forFileName("a.json") == .strict)
        #expect(JSONVariant.forFileName("a.jsonc") == .jsonc)
        #expect(JSONVariant.forFileName("tsconfig.json") == .jsonc)
        #expect(JSONVariant.forFileName("tsconfig.base.json") == .jsonc)
        #expect(JSONVariant.forFileName("jsconfig.json") == .jsonc)
        #expect(JSONVariant.forFileName("a.jsonl") == .jsonLines)
        #expect(JSONVariant.forFileName("a.ndjson") == .jsonLines)
    }
}
