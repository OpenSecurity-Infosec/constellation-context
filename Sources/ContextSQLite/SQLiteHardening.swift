import Foundation
import SQLite3
import Synchronization

/// Hardening for reading a database file that came from someone else.
///
/// Additive only: nothing here changes what a normal connection does. Call
/// `applyUntrustedReadOnlyHardening()` on a connection opened on a private
/// copy, before any stranger's schema is touched. The order matters: the
/// three pragmas run first, while no authorizer is set yet, then limits,
/// defensive mode and an authorizer that allows a plain SELECT and a short
/// list of harmless built-in functions and nothing else — no writes, no
/// ATTACH, no extension loading, no unknown functions.
extension SQLiteDatabase {
    public func applyUntrustedReadOnlyHardening() throws {
        try execute("PRAGMA trusted_schema = OFF")
        try execute("PRAGMA cell_size_check = ON")
        try execute("PRAGMA mmap_size = 0")
        let box = AuthorizerBox()
        try withHandle { db in
            _ = sqlite3_limit(db, SQLITE_LIMIT_LENGTH, 10_000_000)
            _ = sqlite3_limit(db, SQLITE_LIMIT_SQL_LENGTH, 100_000)
            _ = sqlite3_limit(db, SQLITE_LIMIT_EXPR_DEPTH, 500)
            _ = sqlite3_limit(db, SQLITE_LIMIT_COMPOUND_SELECT, 50)
            _ = sqlite3_limit(db, SQLITE_LIMIT_VDBE_OP, 50_000_000)
            _ = sqlite3_limit(db, SQLITE_LIMIT_ATTACHED, 0)
            _ = dbConfig(db, SQLITE_DBCONFIG_DEFENSIVE, 1)
            _ = dbConfig(db, SQLITE_DBCONFIG_ENABLE_LOAD_EXTENSION, 0)
            let context = Unmanaged.passRetained(box).toOpaque()
            let code = sqlite3_set_authorizer(db, untrustedReadOnlyAuthorizer, context)
            guard code == SQLITE_OK else {
                Unmanaged<AuthorizerBox>.fromOpaque(context).release()
                throw SQLiteError.from(code: code, phase: .open)
            }
        }
        authorizerStorage = box
    }

    /// Sets one SQLite limit and returns the previous value. For tests that
    /// need to build a fixture the reader itself would refuse, such as a
    /// table with more columns than the reader will show.
    public func setLimit(_ limit: Int32, to value: Int32) throws -> Int32 {
        try withHandle { db in sqlite3_limit(db, limit, value) }
    }
}

/// What the authorizer decided for the last denied action, if anything.
/// Only an action code and a function or pragma name — never row data.
final class AuthorizerBox: @unchecked Sendable {
    static let harmlessFunctions: Set<String> = [
        "abs", "char", "coalesce", "date", "datetime", "format", "glob",
        "hex", "ifnull", "instr", "julianday", "length", "like", "likelihood",
        "likely", "lower", "ltrim", "max", "min", "nullif", "printf",
        "replace", "round", "rtrim", "sign", "strftime", "substr", "substring",
        "time", "total", "trim", "typeof", "unicode", "unhex", "unlikely",
        "upper"
    ]
    static let harmlessPragmas: Set<String> = [
        "cell_size_check", "encoding", "mmap_size", "quick_check",
        "schema_version", "table_info", "table_xinfo", "trusted_schema",
        "user_version"
    ]
}

/// `sqlite3_db_config` is a C variadic function, which Swift cannot call.
/// Its single-argument form passes one `int` in a register, so calling the
/// symbol through a plain function pointer is ABI-compatible for the two
/// options used here. Returns `SQLITE_ERROR` when the symbol is missing.
private func dbConfig(_ db: OpaquePointer, _ op: Int32, _ value: Int32) -> Int32 {
    typealias ConfigFunction = @convention(c) (OpaquePointer, Int32, Int32) -> Int32
    let anyDB = UnsafeMutableRawPointer(bitPattern: -2) // RTLD_DEFAULT
    guard let symbol = dlsym(anyDB, "sqlite3_db_config") else { return SQLITE_ERROR }
    let function = unsafeBitCast(symbol, to: ConfigFunction.self)
    return function(db, op, value)
}

private func untrustedReadOnlyAuthorizer(
    _ context: UnsafeMutableRawPointer?,
    _ action: Int32,
    _ first: UnsafePointer<CChar>?,
    _ second: UnsafePointer<CChar>?,
    _ database: UnsafePointer<CChar>?,
    _ source: UnsafePointer<CChar>?
) -> Int32 {
    switch action {
    case SQLITE_SELECT, SQLITE_READ, SQLITE_RECURSIVE:
        return SQLITE_OK
    case SQLITE_FUNCTION:
        guard let second else { return SQLITE_DENY }
        let name = String(cString: second).lowercased()
        return AuthorizerBox.harmlessFunctions.contains(name) ? SQLITE_OK : SQLITE_DENY
    case SQLITE_PRAGMA:
        guard let first else { return SQLITE_DENY }
        let name = String(cString: first).lowercased()
        return AuthorizerBox.harmlessPragmas.contains(name) ? SQLITE_OK : SQLITE_DENY
    default:
        return SQLITE_DENY
    }
}
