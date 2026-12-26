import Darwin
import Foundation

/// The caller selects an existing trusted parent. Never follow a link below it.
/// Lock the skills directory across processes, including separate CLI calls.
struct LocalSkillFolder: SkillFolder {
    let root: URL
    private let file = "SKILL.md"

    func names() throws -> [String] {
        try locked(create: false) { directory in
            guard directory >= 0 else { return [] }
            return try FileManager.default.contentsOfDirectory(atPath: root.path).filter {
                var info = stat()
                guard fstatat(directory, $0, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
                    throw SkillError.unavailable
                }
                return info.st_mode & S_IFMT == S_IFDIR
            }
        }
    }

    func load(_ slug: String) throws -> SkillSnapshot? {
        try locked(create: false) { directory in
            guard directory >= 0 else { return nil }
            return try inFolder(slug, under: directory, create: false) { fd in
                guard fd >= 0 else { return nil }
                return try readFile(fd).map { SkillSnapshot(data: $0) }
            }
        }
    }

    func commit(_ slug: String, replacing old: SkillSnapshot?, with data: Data?) throws {
        try locked(create: old == nil) { directory in
            guard directory >= 0 else { throw SkillError.conflict }
            try inFolder(slug, under: directory, create: old == nil) { fd in
                guard fd >= 0, try readFile(fd) == old?.data else { throw SkillError.conflict }
                guard let data else {
                    guard unlinkat(fd, file, 0) == 0 else { throw SkillError.unavailable }
                    // Leave unrelated files alone.
                    _ = unlinkat(directory, slug, AT_REMOVEDIR)
                    return
                }
                let temporary = ".\(UUID().uuidString)"
                let output = openat(fd, temporary, O_WRONLY | O_CREAT | O_EXCL, 0o600)
                guard output >= 0 else { throw SkillError.unavailable }
                defer { unlinkat(fd, temporary, 0) }
                let handle = FileHandle(fileDescriptor: output, closeOnDealloc: true)
                try handle.write(contentsOf: data)
                try handle.close()
                if old == nil {
                    guard linkat(fd, temporary, fd, file, 0) == 0 else {
                        throw errno == EEXIST ? SkillError.conflict : SkillError.unavailable
                    }
                } else if renameat(fd, temporary, fd, file) != 0 {
                    throw SkillError.unavailable
                }
            }
        }
    }

    private func locked<T>(create: Bool, _ body: (Int32) throws -> T) throws -> T {
        if create, mkdir(root.path, 0o700) != 0, errno != EEXIST { throw SkillError.unavailable }
        let fd = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        if fd < 0, errno == ENOENT, !create { return try body(-1) }
        guard fd >= 0 else { throw SkillError.unavailable }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw SkillError.unavailable }
        return try body(fd)
    }

    private func inFolder<T>(_ slug: String, under directory: Int32, create: Bool,
                             _ body: (Int32) throws -> T) throws -> T {
        if create, mkdirat(directory, slug, 0o700) != 0, errno != EEXIST { throw SkillError.unavailable }
        let fd = openat(directory, slug, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        if fd < 0, errno == ENOENT, !create { return try body(-1) }
        guard fd >= 0 else { throw SkillError.unavailable }
        defer { close(fd) }
        return try body(fd)
    }

    private func readFile(_ directory: Int32) throws -> Data? {
        let fd = openat(directory, file, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        if fd < 0, errno == ENOENT { return nil }
        if fd < 0, errno == ELOOP { throw SkillError.invalidDocument }
        guard fd >= 0 else { throw SkillError.unavailable }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1
        else { throw SkillError.invalidDocument }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        let data = try handle.read(upToCount: BrokerSkill.limit + 1) ?? Data()
        guard data.count <= BrokerSkill.limit else { throw SkillError.tooLarge }
        return data
    }
}
