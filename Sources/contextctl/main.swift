import Foundation
import ContextAutomation
import ContextIndex
import ContextVault

@main struct ContextCLI {
    static func main() async {
        var args = Array(CommandLine.arguments.dropFirst())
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

        // Tests point this at a temporary index; production uses the app's folder.
        let indexURL = ProcessInfo.processInfo.environment["CONTEXTCTL_INDEX_URL"]
            .map { URL(fileURLWithPath: $0) } ?? IndexStore.defaultDatabaseURL()
        let automation = Automation(vault: BaseVault(root: root), indexURL: indexURL)
        if args == ["mcp"] {
            while let line = readLine() {
                if let reply = await MCP.respond(Data(line.utf8), automation: automation) {
                    FileHandle.standardOutput.write(reply + Data([10]))
                }
            }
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

    private static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        exit(1)
    }
}
