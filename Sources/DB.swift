import Foundation
import SQLite3

/// Read-only access to Photos.sqlite. Opened per query batch, never written.
final class LibDB {
  static let libURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Pictures/Photos Library.photoslibrary")
  static var dbPath: String { libURL.appendingPathComponent("database/Photos.sqlite").path }
  /// Main original files only (not thumbnails/renders): photo, RAW, video, live-photo video.
  static let originalsSQL = "r.ZRECIPEID=0 AND ((r.ZRESOURCETYPE=0 AND r.ZDATASTORESUBTYPE=1) OR (r.ZRESOURCETYPE=4 AND r.ZDATASTORESUBTYPE=17) OR (r.ZRESOURCETYPE=1 AND r.ZDATASTORESUBTYPE=1) OR (r.ZRESOURCETYPE=3 AND r.ZDATASTORESUBTYPE=18))"

  /// Shared with You items (Messages) sit in the same tables but are not part of the user's library.
  static let notShared = "ifnull(a.ZSAVEDASSETTYPE,0)<>12"

  private var db: OpaquePointer?
  private(set) var failed = false   // a query could not be prepared or stopped early, so results may be incomplete
  init?() {
    guard sqlite3_open_v2(Self.dbPath, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { sqlite3_close(db); db = nil; return nil }
    sqlite3_busy_timeout(db, 5000)
    // Safety check: the tables/columns we rely on must exist, else refuse (Apple may change the schema).
    rows("select ZASSET, ZRECIPEID, ZRESOURCETYPE, ZDATASTORESUBTYPE, ZREMOTEAVAILABILITY, ZLOCALAVAILABILITY, ZDATALENGTH from ZINTERNALRESOURCE limit 1") { _ in }
    rows("select Z_PK, ZUUID, ZKIND, ZKINDSUBTYPE, ZTRASHEDSTATE, ZHIDDEN, ZFAVORITE, ZADDEDDATE, ZDATECREATED, ZSAVEDASSETTYPE, ZDIRECTORY, ZFILENAME, ZDURATION, ZLATITUDE, ZADJUSTMENTTIMESTAMP, ZISDETECTEDSCREENSHOT from ZASSET limit 1") { _ in }
    rows("select ZASSET, ZORIGINALFILENAME, ZEXIFTIMESTAMPSTRING, ZORIGINALWIDTH, ZORIGINALHEIGHT, ZTIMEZONEOFFSET from ZADDITIONALASSETATTRIBUTES limit 1") { _ in }
    rows("select ZASSET, ZCAMERAMAKE, ZCAMERAMODEL from ZEXTENDEDATTRIBUTES limit 1") { _ in }
    if failed { return nil }
  }
  deinit { sqlite3_close(db) }

  func rows(_ sql: String, _ bind: [String] = [], _ f: (Row) -> Void) {
    var st: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else { failed = true; return }
    defer { sqlite3_finalize(st) }
    for (i, b) in bind.enumerated() { sqlite3_bind_text(st, Int32(i + 1), b, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
    var rc = sqlite3_step(st)
    while rc == SQLITE_ROW { f(Row(st: st!)); rc = sqlite3_step(st) }
    if rc != SQLITE_DONE { failed = true }
  }
  /// Whether a query can run here. For optional columns: a no does not count as a failure.
  func supports(_ sql: String) -> Bool {
    var st: OpaquePointer?
    defer { sqlite3_finalize(st) }
    return sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK
  }
  func int(_ sql: String) -> Int64 { var v: Int64 = 0; rows(sql) { v = $0.int(0) }; return v }

  struct Row {
    let st: OpaquePointer
    func int(_ i: Int32) -> Int64 { sqlite3_column_int64(st, i) }
    func dbl(_ i: Int32) -> Double { sqlite3_column_double(st, i) }
    func str(_ i: Int32) -> String { sqlite3_column_text(st, i).map { String(cString: $0) } ?? "" }
  }

  /// Why the library can't be opened, in words the user can act on.
  static var openError: String {
    if !canRead() {
      return (try? libURL.checkResourceIsReachable()) == true
        ? "Can't read the Photos library. Grant LibraryLens Full Disk Access (System Settings → Privacy & Security → Full Disk Access), then reopen."
        : "No Photos library at ~/Pictures/Photos Library.photoslibrary. LibraryLens only reads the library in its default place."
    }
    return "The Photos database could not be read, or its layout is different from what LibraryLens knows. This version of macOS may not be supported yet."
  }
  static func canRead() -> Bool { (try? FileManager.default.contentsOfDirectory(atPath: libURL.appendingPathComponent("database").path)) != nil }
}
