import Foundation

extension SkillLibrary {
    public static let driveScope = "https://www.googleapis.com/auth/drive.file"

    /// OS Chat mints a short-lived token under its own OAuth client.
    public init(driveFolderID: String, scopes: Set<String>,
                accessToken: @escaping @Sendable () async throws -> String) throws {
        let session = URLSession(configuration: .ephemeral, delegate: NoDriveRedirects(), delegateQueue: nil)
        try self.init(driveFolderID: driveFolderID, scopes: scopes, send: { request in
            let token = try await accessToken()
            guard !token.isEmpty, token.utf8.allSatisfy({ (33...126).contains($0) }) else {
                throw SkillError.unavailable
            }
            var authenticated = request
            authenticated.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
            let (bytes, response) = try await session.bytes(for: authenticated)
            guard let http = response as? HTTPURLResponse else { throw SkillError.unavailable }
            let media = request.url?.query == "alt=media"
            let limit = media ? BrokerSkill.limit : 2 * 1024 * 1024
            var data = Data()
            for try await byte in bytes {
                guard data.count < limit else {
                    bytes.task.cancel()
                    throw media ? SkillError.tooLarge : SkillError.unavailable
                }
                data.append(byte)
            }
            return (data, http)
        })
    }

    /// For tests and hosts which supply their own authenticated HTTP client.
    public typealias DriveTransport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    public init(driveFolderID: String, scopes: Set<String>, send: @escaping DriveTransport) throws {
        guard scopes == [Self.driveScope], DriveSkillFolder.validID(driveFolderID) else {
            throw SkillError.unavailable
        }
        folder = DriveSkillFolder(root: driveFolderID, send: send)
    }
}

private final class NoDriveRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private struct DriveSkillFolder: SkillFolder {
    let root: String
    let send: SkillLibrary.DriveTransport
    private let folderType = "application/vnd.google-apps.folder"
    private struct Entry: Decodable {
        let id, name, mimeType: String
        var trashed: Bool?
        var size: String?
    }
    private struct Page: Decodable {
        let files: [Entry]
        var nextPageToken: String?
        var incompleteSearch: Bool?
    }

    static func validID(_ id: String) -> Bool { id.wholeMatch(of: /[A-Za-z0-9_-]+/) != nil }

    private func request(_ method: String, id: String? = nil, query: [String: String] = [:],
                         body: Data? = nil, type: String = "application/json", etag: String? = nil)
        async throws -> (Data, HTTPURLResponse) {
        var url = URLComponents()
        url.scheme = "https"
        url.host = "www.googleapis.com"
        url.path = (query["uploadType"] == nil ? "" : "/upload") + "/drive/v3/files"
        if let id {
            guard Self.validID(id) else { throw SkillError.unavailable }
            url.path += "/" + id
        }
        url.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let endpoint = url.url else { throw SkillError.unavailable }
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = method
        request.httpBody = body
        if body != nil { request.setValue(type, forHTTPHeaderField: "Content-Type") }
        request.setValue(etag, forHTTPHeaderField: "If-Match")
        let result: (Data, HTTPURLResponse)
        do { result = try await send(request) }
        catch SkillError.tooLarge { throw SkillError.tooLarge }
        catch { throw SkillError.unavailable }
        switch result.1.statusCode {
        case 200..<300: return result
        case 409, 412: throw SkillError.conflict
        default: throw SkillError.unavailable
        }
    }

    private func children(_ parent: String, named name: String? = nil) async throws -> [Entry] {
        guard Self.validID(parent) else { throw SkillError.unavailable }
        var query = [
            "q": "'\(parent)' in parents and trashed = false" + (name.map { " and name = '\($0)'" } ?? ""),
            "fields": "nextPageToken,incompleteSearch,files(id,name,mimeType,size)",
            "spaces": "drive",
        ]
        var entries = [Entry]()
        repeat {
            let (data, _) = try await request("GET", query: query)
            let page = try JSONDecoder().decode(Page.self, from: data)
            guard page.incompleteSearch != true else { throw SkillError.unavailable }
            entries += page.files
            query["pageToken"] = page.nextPageToken
        } while query["pageToken"] != nil
        guard Set(entries.map(\.name)).count == entries.count else { throw SkillError.conflict }
        return entries
    }

    private func checkRoot() async throws {
        let (data, _) = try await request("GET", id: root, query: ["fields": "id,name,mimeType,trashed"])
        let entry = try JSONDecoder().decode(Entry.self, from: data)
        guard entry.id == root, entry.name == "skills", entry.trashed == false, entry.mimeType == folderType
        else { throw SkillError.unavailable }
    }

    func names() async throws -> [String] {
        try await checkRoot()
        return try await children(root).filter { $0.mimeType == folderType }.map(\.name)
    }

    private func directory(_ slug: String, create: Bool) async throws -> String? {
        try await checkRoot()
        if let entry = try await children(root, named: slug).first {
            guard entry.mimeType == folderType else { throw SkillError.conflict }
            return entry.id
        }
        guard create else { return nil }
        let metadata = try JSONSerialization.data(withJSONObject: [
            "name": slug, "parents": [root], "mimeType": folderType,
        ])
        _ = try await request("POST", body: metadata)
        // Drive permits duplicate names. Never choose one after a race.
        guard let id = try await directory(slug, create: false) else { throw SkillError.unavailable }
        return id
    }

    func load(_ slug: String) async throws -> SkillSnapshot? {
        guard let parent = try await directory(slug, create: false),
              let entry = try await children(parent, named: "SKILL.md").first else { return nil }
        guard let size = entry.size.flatMap(Int.init), size <= BrokerSkill.limit else { throw SkillError.tooLarge }
        let (data, response) = try await request("GET", id: entry.id, query: ["alt": "media"])
        return SkillSnapshot(data: data, id: entry.id, etag: response.value(forHTTPHeaderField: "ETag"))
    }

    func commit(_ slug: String, replacing old: SkillSnapshot?, with data: Data?) async throws {
        if let old {
            // Drive has no atomic compare-and-set on SHA-256. Re-resolve the
            // path and compare exact bytes immediately before the PATCH.
            guard let id = old.id, let latest = try await load(slug),
                  latest.id == id, latest.data == old.data else { throw SkillError.conflict }
            let etag = latest.etag.flatMap { $0.hasPrefix("\"") && $0.hasSuffix("\"") ? $0 : nil }
            if let data {
                _ = try await request("PATCH", id: id, query: ["uploadType": "media"],
                                      body: data, type: "text/markdown", etag: etag)
            } else {
                _ = try await request("PATCH", id: id, body: Data(#"{"trashed":true}"#.utf8), etag: etag)
            }
            guard try await load(slug)?.data == data else { throw SkillError.conflict }
            return
        }
        guard let data, let parent = try await directory(slug, create: true),
              try await children(parent, named: "SKILL.md").isEmpty else { throw SkillError.conflict }
        let boundary = UUID().uuidString
        var body = Data("--\(boundary)\r\nContent-Type: application/json\r\n\r\n".utf8)
        body += try JSONSerialization.data(withJSONObject: ["name": "SKILL.md", "parents": [parent]])
        body += Data("\r\n--\(boundary)\r\nContent-Type: text/markdown\r\n\r\n".utf8)
        body += data
        body += Data("\r\n--\(boundary)--\r\n".utf8)
        _ = try await request("POST", query: ["uploadType": "multipart"], body: body,
                              type: "multipart/related; boundary=\(boundary)")
        guard try await load(slug)?.data == data else { throw SkillError.conflict }
    }
}
