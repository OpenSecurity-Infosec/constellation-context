#if DEBUG
import AppKit
import Darwin

/// Tries from inside the jail what a hostile file would try. Not in the
/// release build. Each answer is "got it" or "refused".
enum ReaderProbe {
    static func run(_ arguments: [String]) -> String {
        let what = arguments.count > 1 ? arguments[1] : "", target = arguments.count > 2 ? arguments[2] : ""
        let worked: Bool = switch what {
        case "read": open(target, O_RDONLY) >= 0
        case "look": access(target, F_OK) == 0
        case "list": opendir(target) != nil
        case "write": open(target, O_WRONLY | O_CREAT, 0o600) >= 0
        case "run": spawn(target)
        case "fork": forks()
        case "connect": connects(port: UInt16(target) ?? 0)
        case "pasteboard": NSPasteboard(name: .init(target)).string(forType: .string) != nil
        case "service": looksUp(target)
        case "arguments": otherArguments(of: pid_t(target) ?? 0)
        case "may": sandboxAllows(target)
        case "memory": attaches(Int32(target) ?? -1)
        default: true // A wrong question must not look like a closed door.
        }
        return worked ? "got it" : "refused"
    }

    /// Asks the jail without doing it, for what would bother the person.
    private static func sandboxAllows(_ operation: String) -> Bool {
        typealias Check = @convention(c) (pid_t, UnsafePointer<CChar>, Int32) -> Int32
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "sandbox_check") else { return true }
        return unsafeBitCast(symbol, to: Check.self)(getpid(), operation, 0) == 0
    }

    private static func attaches(_ id: Int32) -> Bool {
        guard let memory = shmat(id, nil, SHM_RDONLY), Int(bitPattern: memory) != -1 else { return false }
        return true
    }

    private static func forks() -> Bool {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "fork") else { return true }
        let id = unsafeBitCast(symbol, to: (@convention(c) () -> pid_t).self)()
        if id == 0 { _exit(0) }
        if id > 0 { waitpid(id, nil, 0) }
        return id > 0
    }

    private static func spawn(_ path: String) -> Bool {
        var id: pid_t = 0
        return posix_spawn(&id, path, nil, nil, [strdup(path), nil], nil) == 0
    }

    private static func connects(port: UInt16) -> Bool {
        let handle = socket(AF_INET, SOCK_STREAM, 0)
        var place = sockaddr_in()
        place.sin_family = sa_family_t(AF_INET)
        place.sin_port = port.bigEndian
        place.sin_addr.s_addr = inet_addr("127.0.0.1")
        return handle >= 0 && withUnsafePointer(to: &place) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(handle, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        } == 0
    }

    private static func looksUp(_ name: String) -> Bool {
        typealias LookUp = @convention(c) (mach_port_t, UnsafePointer<CChar>, UnsafeMutablePointer<mach_port_t>) -> kern_return_t
        var bootstrap: mach_port_t = 0, port: mach_port_t = 0
        task_get_special_port(mach_task_self_, TASK_BOOTSTRAP_PORT, &bootstrap)
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "bootstrap_look_up") else { return true }
        return unsafeBitCast(symbol, to: LookUp.self)(bootstrap, name, &port) == 0
    }

    private static func otherArguments(of id: pid_t) -> Bool {
        var name = [CTL_KERN, KERN_PROCARGS2, id], size = 100_000
        var bytes = [CChar](repeating: 0, count: size)
        return sysctl(&name, 3, &bytes, &size, nil, 0) == 0
    }
}
#endif
