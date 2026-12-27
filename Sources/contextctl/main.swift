import Foundation
import ContextAutomation
import ContextVault
import ContextStore

@main struct ContextCLI {
    static func main() async {
        var args = Array(CommandLine.arguments.dropFirst())
        if args.first == "--skills-root" || args.first == "--drive-skills" {
            await skills(Array(args.dropFirst()), drive: args.first == "--drive-skills")
            return
        }
        var explicitVault: String?
        var rest: [String] = []
        var index = args.startIndex
        while index < args.endIndex {
            if args[index] == "--vault" {
                guard index + 1 < args.endIndex else {
                    fail("contextctl: --vault needs a path. Usage: contextctl [--vault PATH] list-projects | print-context PROJECT | add-document PROJECT FILE | mcp")
                }
                explicitVault = args[index + 1]
                index += 2
            } else {
                rest = Array(args[index...])
                break
            }
        }
        args = rest

        let root: URL
        do {
            root = try VaultChoice.resolve(
                explicit: explicitVault,
                settingsURL: VaultChoice.settingsURL,
                defaultRoot: BaseVault.defaultRoot)
        } catch let error as ToolError {
            fail("contextctl: \(error.message)")
        } catch {
            fail("contextctl: the vault could not be opened.")
        }

        let automation = Automation(vault: BaseVault(root: root), levels: AILevels(settingsURL: VaultChoice.settingsURL))
        if args == ["mcp"] {
            await serve(automation)
            return
        }
        do {
            let name: String
            var parameters: [String: String] = [:]
            switch args.first {
            case "list-projects" where args.count == 1: name = "list_projects"
            case "print-context" where args.count == 2:
                name = "print_context"; parameters["project"] = args[1]
            case "add-document" where args.count == 3:
                name = "add_document"; parameters = ["project": args[1], "file": URL(fileURLWithPath: args[2]).path]
            default: throw AutomationError.unknownOperation
            }
            print(try await automation.execute(name, arguments: parameters))
        } catch let error as ToolError {
            fail("contextctl: \(error.message)")
        } catch {
            FileHandle.standardError.write(Data("contextctl: operation failed. Usage: contextctl [--vault PATH] list-projects | print-context PROJECT | add-document PROJECT FILE | mcp\nContext printing requires all linked references to be available.\n".utf8))
            exit(1)
        }
    }

    private static func serve(_ automation: Automation) async {
        while let line = readLine() {
            if let reply = await MCP.respond(Data(line.utf8), automation: automation) {
                FileHandle.standardOutput.write(reply + Data([10]))
            }
        }
    }

    /// A pipe from the broker, closed after one grant. Never read credentials
    /// from arguments, environment, MCP messages or the filesystem.
    private struct Grant: Decodable, Sendable {
        let scopes: Set<String>
        let accessToken: String
    }

    private static func boundedInput(_ handle: FileHandle, limit: Int) throws -> Data {
        var data = Data()
        while let chunk = try handle.read(upToCount: limit + 1 - data.count), !chunk.isEmpty {
            data += chunk
            guard data.count <= limit else { throw SkillError.tooLarge }
        }
        return data
    }

    private static func skills(_ args: [String], drive: Bool) async {
        let usage = "Usage: contextctl (--skills-root DIR | --drive-skills ID) list | read SLUG | add SLUG | update SLUG REV | remove SLUG REV | mcp. Supply SKILL.md on stdin for add/update."
        guard args.count >= 2 else { fail(usage) }
        let library: SkillLibrary
        if drive {
            var info = stat()
            guard fstat(3, &info) == 0, [S_IFIFO, S_IFSOCK].contains(info.st_mode & S_IFMT) else {
                fail("Drive requires a broker grant on descriptor 3.")
            }
            do {
                let pipe = FileHandle(fileDescriptor: 3, closeOnDealloc: true)
                let grant = try JSONDecoder().decode(Grant.self, from: boundedInput(pipe, limit: 16384))
                try pipe.close()
                library = try SkillLibrary(driveFolderID: args[0], scopes: grant.scopes,
                                           accessToken: { grant.accessToken })
            } catch { fail("Drive grant unavailable.") }
        } else {
            let root = URL(fileURLWithPath: args[0])
            guard args[0].hasPrefix("/"), (try? root.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            else { fail("Skills root unavailable.") }
            library = SkillLibrary(root: root)
        }
        // Workspace initialization performs note maintenance. Never run it on
        // the broker folder or open the user's notes in this process.
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let automation = Automation(vault: BaseVault(root: scratch), tools: .skills(library))
        if args.count == 2, args[1] == "mcp" { await serve(automation); return }
        let name = "skills_" + args[1]
        var arguments = [String: String]()
        switch (args[1], args.count) {
        case ("list", 2): break
        case ("read", 3), ("add", 3): arguments["slug"] = args[2]
        case ("update", 4), ("remove", 4): arguments = ["slug": args[2], "expected": args[3]]
        default: fail(usage)
        }
        do {
            if args[1] == "add" || args[1] == "update" {
                let data = try boundedInput(.standardInput, limit: BrokerSkill.limit)
                guard let source = String(data: data, encoding: .utf8) else { fail("Invalid SKILL.md.") }
                arguments["source"] = source
            }
            print(try await automation.execute(name, arguments: arguments))
        } catch let error as ToolError {
            fail(error.message)
        } catch { fail("Skill operation failed.") }
    }

    private static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        exit(1)
    }
}
