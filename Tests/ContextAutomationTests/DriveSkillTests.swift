import ContextStore
import Foundation
import Testing

/// A single skills folder. No network or credentials.
private actor FakeDrive {
    var created = false
    var file: Data?
    var stale = false
    var offline = false
    var duplicate = false
    var tag: String? = "\"version\""

    func configure(stale: Bool = false, offline: Bool = false, duplicate: Bool = false, noTag: Bool = false) {
        self.stale = stale
        self.offline = offline
        self.duplicate = duplicate
        tag = noTag ? nil : "\"version\""
    }

    func respond(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        let url = try #require(request.url)
        #expect(url.host == "www.googleapis.com")
        #expect(url.scheme == "https")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        func reply(_ text: String, _ code: Int = 200) throws -> (Data, HTTPURLResponse) {
            let headers = tag.map { ["ETag": $0] }
            let response = try #require(HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: headers))
            return (Data(text.utf8), response)
        }
        if offline { return try reply("{}", 503) }
        switch (request.httpMethod, url.path) {
        case ("GET", "/drive/v3/files/rootID"):
            return try reply(#"{"id":"rootID","name":"skills","mimeType":"application/vnd.google-apps.folder","trashed":false}"#)
        case ("GET", "/drive/v3/files"):
            let query = url.query?.removingPercentEncoding ?? ""
            #expect(query.contains("trashed = false"))
            if query.contains("rootID"), created {
                let folder = #"{"id":"dir","name":"den","mimeType":"application/vnd.google-apps.folder"}"#
                let other = folder.replacingOccurrences(of: "den", with: "other")
                let extra = duplicate && !query.contains("name =") ? ",\(other),\(other)" : ""
                return try reply("{\"files\":[\(folder)\(extra)]}")
            }
            if query.contains("'dir'"), let file {
                return try reply(#"{"files":[{"id":"doc","name":"SKILL.md","mimeType":"text/markdown","size":"\#(file.count)"}]}"#)
            }
            return try reply(#"{"files":[]}"#)
        case ("POST", "/drive/v3/files"):
            created = true
            return try reply("{}")
        case ("POST", "/upload/drive/v3/files"):
            #expect(url.query == "uploadType=multipart")
            let body = String(decoding: try #require(request.httpBody), as: UTF8.self)
            let parts = body.components(separatedBy: "\r\n\r\n")
            #expect(parts.count == 3)
            let content = try #require(parts.last?.components(separatedBy: "\r\n--").first)
            file = Data(content.utf8)
            return try reply("{}")
        case ("GET", "/drive/v3/files/doc"):
            #expect(url.query == "alt=media")
            return try reply(String(decoding: try #require(file), as: UTF8.self))
        case ("PATCH", "/upload/drive/v3/files/doc"), ("PATCH", "/drive/v3/files/doc"):
            #expect(request.value(forHTTPHeaderField: "If-Match") == tag)
            if stale { return try reply("{}", 412) }
            if url.query == "uploadType=media" {
                file = request.httpBody
            } else {
                #expect(request.httpBody == Data(#"{"trashed":true}"#.utf8))
                file = nil
            }
            return try reply("{}")
        default: throw SkillError.unavailable
        }
    }
}

struct DriveSkillTests {
    @Test func conditionalDriveOperations() async throws {
        let drive = FakeDrive()
        let transport: SkillLibrary.DriveTransport = { try await drive.respond($0) }
        #expect(throws: SkillError.unavailable) {
            try SkillLibrary(driveFolderID: "rootID", scopes: ["drive"], send: transport)
        }
        let library = try SkillLibrary(driveFolderID: "rootID", scopes: [SkillLibrary.driveScope], send: transport)
        let bytes = Data("---\nname: den\ntitle: Lights\ndescription: Turn on lights.\n---\nGo".utf8)
        guard case .document(let original) = try await library.apply(.add("den", bytes)),
              case .list(let items) = try await library.apply(.list)
        else { Issue.record("Missing Drive result"); return }
        #expect(items.skills.map(\.name) == ["den"])
        await #expect(throws: SkillError.conflict) { try await library.apply(.add("den", bytes)) }
        let update = SkillOperation.update("den", bytes + Data("!".utf8), expected: original.summary.revision)
        await drive.configure(stale: true)
        await #expect(throws: SkillError.conflict) { try await library.apply(update) }

        await drive.configure(duplicate: true)
        guard case .list(let mixed) = try await library.apply(.list) else {
            Issue.record("Missing mixed catalog"); return
        }
        #expect(mixed.skills.map(\.name) == ["den"])
        #expect(mixed.invalid.map(\.name) == ["other"])
        #expect(mixed.invalid.map(\.error) == ["conflict"])
        await drive.configure(offline: true)
        await #expect(throws: SkillError.unavailable) { try await library.apply(.list) }
        await drive.configure(noTag: true)
        _ = try await library.apply(update)
        guard case .document(let latest) = try await library.apply(.read("den")) else {
            Issue.record("Missing Drive document"); return
        }
        #expect(latest.source.hasSuffix("Go!"))
        _ = try await library.apply(.remove("den", expected: latest.summary.revision))
        await #expect(throws: SkillError.missing) { try await library.apply(.read("den")) }
    }
}
