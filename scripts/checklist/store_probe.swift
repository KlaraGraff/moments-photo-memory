// The same read-only look at the store that Moments takes at launch
// (Models.swift, inspectLegacyStore), with SQLite's own result codes.
import Foundation
import SQLite3

let path = CommandLine.arguments[1]
var db: OpaquePointer?
let open = sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil)
print("STORE-PROBE open: \(open) \(String(cString: sqlite3_errstr(open)))")
if open == SQLITE_OK {
    sqlite3_busy_timeout(db, 2_000)
    for sql in ["SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = 'ZMEDIAITEM'",
                "SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = 'ZFAVORITE'"] {
        var statement: OpaquePointer?
        let prepare = sqlite3_prepare_v2(db, sql, -1, &statement, nil)
        let step = prepare == SQLITE_OK ? sqlite3_step(statement) : -1
        let value = step == SQLITE_ROW ? sqlite3_column_int64(statement, 0) : -1
        print("STORE-PROBE \(sql.suffix(14)) prepare \(prepare) step \(step) value \(value) \(String(cString: sqlite3_errmsg(db)))")
        sqlite3_finalize(statement)
    }
}
sqlite3_close(db)
