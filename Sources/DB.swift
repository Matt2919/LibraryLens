import Foundation
import SQLite3

/// Read-only access to Photos.sqlite. Opened per query batch, never written.
final class LibDB {
  static let libURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Pictures/Photos Library.photoslibrary")
  static var dbPath: String { libURL.appendingPathComponent("database/Photos.sqlite").path }
  /// Main original files only (not thumbnails/renders): photo, RAW, video, live-photo video.
  static let originalsSQL = "r.ZRECIPEID=0 AND ((r.ZRESOURCETYPE=0 AND r.ZDATASTORESUBTYPE=1) OR (r.ZRESOURCETYPE=4 AND r.ZDATASTORESUBTYPE=17) OR (r.ZRESOURCETYPE=1 AND r.ZDATASTORESUBTYPE=1) OR (r.ZRESOURCETYPE=3 AND r.ZDATASTORESUBTYPE=18))"

  private var db: OpaquePointer?
  init?() {
    guard sqlite3_open_v2(Self.dbPath, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return nil }
    sqlite3_busy_timeout(db, 5000)
    // Safety check: the tables/columns we rely on must exist, else refuse (Apple may change the schema).
    var ok = false
    rows("select count(*) from ZINTERNALRESOURCE where ZRECIPEID=0 and ZREMOTEAVAILABILITY is not null and ZLOCALAVAILABILITY is not null and ZDATALENGTH is not null limit 1") { _ in ok = true }
    rows("select ZUUID from ZASSET limit 1") { _ in }
    rows("select ZORIGINALFILENAME from ZADDITIONALASSETATTRIBUTES limit 1") { _ in }
    if !ok { return nil }
  }
  deinit { sqlite3_close(db) }

  func rows(_ sql: String, _ bind: [String] = [], _ f: (Row) -> Void) {
    var st: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else { return }
    defer { sqlite3_finalize(st) }
    for (i, b) in bind.enumerated() { sqlite3_bind_text(st, Int32(i + 1), b, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
    while sqlite3_step(st) == SQLITE_ROW { f(Row(st: st!)) }
  }
  func int(_ sql: String) -> Int64 { var v: Int64 = 0; rows(sql) { v = $0.int(0) }; return v }

  struct Row {
    let st: OpaquePointer
    func int(_ i: Int32) -> Int64 { sqlite3_column_int64(st, i) }
    func dbl(_ i: Int32) -> Double { sqlite3_column_double(st, i) }
    func str(_ i: Int32) -> String { sqlite3_column_text(st, i).map { String(cString: $0) } ?? "" }
  }

  static func canRead() -> Bool { (try? FileManager.default.contentsOfDirectory(atPath: libURL.appendingPathComponent("database").path)) != nil }
}
