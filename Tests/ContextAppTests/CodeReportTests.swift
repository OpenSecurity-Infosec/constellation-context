import Foundation
@testable import ContextApp
import ContextDomain
import Testing

@Suite struct CodeReportTests {
    @Test func onlyJSONIsChecked() {
        #expect(CodeReport.check("def (", language: .python, fileName: "a.py").isEmpty)
        #expect(CodeReport.check("[1 2]", language: .json, fileName: "a.json").error?.line == 1)
    }

    @Test func commentsAreFineInAConfigAndNotInPlainJSON() {
        let text = "{\n  // paths\n  \"a\": 1,\n}\n"
        #expect(CodeReport.check(text, language: .json, fileName: "tsconfig.json").isEmpty)
        #expect(CodeReport.check(text, language: .json, fileName: "data.json").error != nil)
    }

    @Test func theErrorSurvivesACutOfWarnings() {
        // 200 half characters, then a missing comma: the error is still there.
        let text = "[" + String(repeating: "\"\\ud800\",\n", count: 200) + "1\n2]"
        let report = CodeReport.check(text, language: .json, fileName: "a.json")
        #expect(report.marks.count == CodeReport.mostMarks)
        #expect(report.error != nil && report.warningCount == 200)
        #expect(report.marks.last?.isError == true || report.marks.contains(where: \.isError))
        #expect(report.summary == "1 problem · 200 warnings")
    }

    @Test func underlinesStayInsideTheText() {
        #expect(CodeLook.underline(NSRange(location: 3, length: 0), textLength: 10) == NSRange(location: 3, length: 1))
        #expect(CodeLook.underline(NSRange(location: 10, length: 0), textLength: 10) == NSRange(location: 9, length: 1))
        #expect(CodeLook.underline(NSRange(location: 8, length: 50), textLength: 10) == NSRange(location: 8, length: 2))
        #expect(CodeLook.underline(NSRange(location: 0, length: 0), textLength: 0) == nil)
    }
}
