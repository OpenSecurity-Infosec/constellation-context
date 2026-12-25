import Darwin
import Foundation

/// What `context-reader` may still do once it starts on a file, even if the
/// file takes it over. Everything is forbidden that isn't listed here: other
/// files, the pasteboard, the Keychain, Apple events, the network, other
/// programs. The document needs no rule, because it is mapped before the jail
/// closes.
///
/// `(deny default)` alone isn't enough: macOS goes on allowing a few things
/// that have to be denied by name, such as reading how another program was
/// started, or asking whether a file exists.
///
/// Four services stay reachable, because Vision and HEIC pictures don't work
/// without them. None of them opens a file by its name for us:
/// - `appleneuralengine`: runs Vision's models, and prepares them;
/// - `videodecoder`: decodes HEIC;
/// - the graphics processor, through its driver;
/// - `bsd.dirhelper`: says where the person's cache folder is, and nothing
///   more. Vision asks when it meets Chinese, Japanese, Korean or Thai, and
///   gives up on the whole picture without an answer. The folder itself stays
///   closed. macOS gives this service to every sandboxed program (`system.sb`).
enum ReaderJail {
    /// This program, without links in its path.
    static let program = Bundle.main.executableURL.flatMap { real($0.path) }

    /// False if it couldn't be closed. Then nothing may be read.
    ///
    /// Swift can't see `sandbox_init`, because its header calls it outdated.
    /// - Parameter canWrite: only for preparing Vision, which opens no file
    ///   of the person's. A reader that could write here might leave
    ///   something behind for the next one.
    static func close(canWrite: Bool) -> Bool {
        typealias Start = @convention(c) (UnsafePointer<CChar>, UInt64, UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?) -> Int32
        guard let program, let folder = PreparedRecognizer.folder, let rules = rules(program: program, models: folder.path, canWrite: canWrite),
              let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "sandbox_init") else { return false }
        return unsafeBitCast(symbol, to: Start.self)(rules, 0, nil) == 0
    }

    private static func rules(program: String, models: String, canWrite: Bool) -> String? {
        // Rules only match real paths.
        guard let models = real(models) ?? (canWrite ? nil : models),
              !(program + models).contains(where: { "\"\\".contains($0) }) else { return nil }
        let folder = (program as NSString).deletingLastPathComponent
        return """
            (version 1)
            (deny default)
            (deny process-info* file-test-existence ipc-sysv* file-map-executable dynamic-code-generation nvram*)
            (allow process-info* (target self))
            (allow file-read* file-test-existence file-map-executable
                (subpath "/System/Library") (subpath "/System/Cryptexes") (subpath "/System/Volumes/Preboot/Cryptexes")
                (subpath "/Library/Apple") (subpath "/usr/lib") (subpath "/usr/share"))
            (allow file-read* file-test-existence (literal "\(program)") (literal "\(folder)") (subpath "\(models)"))
            (allow file-read-metadata file-test-existence (path-ancestors "\(folder)") (literal "/System") (literal "/var"))
            (allow file-read* file-write-data (literal "/dev/null"))
            ; Vision finds nothing, without an error, if it can't ask for this.
            (allow file-test-existence (subpath "/Library/GPUBundles"))
            (allow sysctl-read (sysctl-name-prefix "hw.") (sysctl-name "kern.osversion"))
            (allow mach-lookup
                (global-name "com.apple.appleneuralengine") (global-name "com.apple.coremedia.videodecoder")
                (global-name "com.apple.bsd.dirhelper"))
            (allow iokit-open
                (iokit-connection "IOAccelerator")
                (iokit-user-client-class-regex #"^(IOSurfaceRootUserClient|H1[0-9x]ANE.*)$"))
            """ + (canWrite ? """

            (allow file-write* (subpath "\(models)"))
            (allow file-issue-extension
                (require-all (extension-class "com.apple.app-sandbox.read")
                    (require-any (subpath "/System/Library") (subpath "\(models)")))
                (require-all (extension-class "com.apple.app-sandbox.read-write") (subpath "\(models)")))
            """ : "")
    }

    private static func real(_ path: String) -> String? {
        guard let found = realpath(path, nil) else { return nil }
        defer { free(found) }
        return String(cString: found)
    }
}
