import Foundation

struct Named: Codable { let name: String; let value: Int64 }

struct DeviceStat: Identifiable, Codable {
  let name: String; let category: String; var count: Int; var bytes: Int64
  var id: String { name }
}

struct StuckFile: Identifiable, Codable { let id: String; let name: String; let created: Date; let added: Date; let bytes: Int64; let device: String; let path: String; let savedType: Int
  /// Saved type 12 = "Shared with You" (received in Messages); Photos keeps these in scopes/syndication and does not upload them.
  var sharedWithYou: Bool { savedType == 12 }
  var url: URL {
    let main = LibDB.libURL.appendingPathComponent("originals/\(path)")
    if FileManager.default.fileExists(atPath: main.path) { return main }
    return LibDB.libURL.appendingPathComponent("scopes/syndication/originals/\(path)")
  }
  var exists: Bool { FileManager.default.fileExists(atPath: url.path) } }

struct Makeup: Codable { var live = 0, screenshots = 0, panoramas = 0, raw = 0, favorites = 0, edited = 0, located = 0; var videoHours = 0.0 }

struct LibraryReport: Codable {
  var date = Date()
  var devices: [DeviceStat] = []
  var neverUploaded: [StuckFile] = []
  var makeup = Makeup()
  var photos = 0, videos = 0, hidden = 0, trashed = 0
  var originalsTotalBytes: Int64 = 0       // all original files, in iCloud + local
  var iCloudBytes: Int64 = 0               // originals uploaded to iCloud
  var localOriginalCount = 0, localOriginalBytes: Int64 = 0
  var uploadedButLocalBytes: Int64 = 0     // uploaded and still on disk (evictable)
  var waitingUploadCount = 0, waitingUploadBytes: Int64 = 0   // local, not in iCloud, added in the last 2 days (uploading now)
  var neverUploadedCount = 0, neverUploadedBytes: Int64 = 0   // local, not in iCloud, older: not going to upload by waiting
  var futureDated = 0
  var unavailableCount = 0                 // neither local nor in iCloud (stale records)
  var byYear: [Named] = []
  var folders: [Named] = []                // bytes
  var libraryBytes: Int64 = 0
  var foldersDate: Date?                   // when the folders were measured
  var diskTotal: Int64 = 0, diskFree: Int64 = 0, diskFreeImportant: Int64 = 0
  var looksOptimized = false
  var error: String?

  /// "NIKON CORPORATION" + "NIKON D5200" -> "NIKON D5200"; keeps iPhone/iPad names as they are.
  static func deviceName(make: String, model: String) -> (String, String) {
    let m = model.trimmingCharacters(in: .whitespaces), mk = make.trimmingCharacters(in: .whitespaces)
    if m.isEmpty { return ("No camera info", "Other") }
    if m.hasPrefix("iPhone") || m.hasPrefix("iPad") { return (m, "Phones & tablets") }
    let first = mk.split(separator: " ").first.map(String.init) ?? ""
    let name = (!first.isEmpty && m.lowercased().hasPrefix(first.lowercased())) ? m : "\(first.count <= 3 ? first.uppercased() : first.capitalized) \(m)".trimmingCharacters(in: .whitespaces)
    return (name, mk.uppercased().contains("DJI") ? "Drones" : "Cameras")
  }

  static func disk() -> (Int64, Int64, Int64) {
    let u = URL(fileURLWithPath: NSHomeDirectory())
    let v = try? u.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey])
    return (Int64(v?.volumeTotalCapacity ?? 0), Int64(v?.volumeAvailableCapacity ?? 0), v?.volumeAvailableCapacityForImportantUsage ?? 0)
  }

  /// Sizes of the library's folders and of the whole package.
  static func folderSizes() -> ([Named], Int64) {
    let items = [("Thumbnails & previews", "resources/derivatives"), ("Search index", "database/search"), ("Photos.sqlite", "database/Photos.sqlite"), ("Local originals", "originals"), ("Cloud metadata", "resources/cpl"), ("Journals", "resources/journals"), ("Caches", "resources/caches")]
    let m = FolderSize.measure(LibDB.libURL.path, parts: items.map(\.1))
    return (zip(items, m.parts).map { Named(name: $0.0, value: $0.1 == "database/Photos.sqlite" ? FolderSize.file(LibDB.dbPath) : $1) }, m.total)
  }

  /// The last report, kept so the page can show something at once while a new one is read.
  static var cacheURL: URL { Ledger.url.deletingLastPathComponent().appendingPathComponent("last-report.json") }
  static func cached() -> LibraryReport? {
    guard let d = try? Data(contentsOf: cacheURL), var r = try? JSONDecoder().decode(LibraryReport.self, from: d) else { return nil }
    (r.diskTotal, r.diskFree, r.diskFreeImportant) = disk()
    return r
  }
  func save() { if error == nil, let d = try? JSONEncoder().encode(self) { try? d.write(to: Self.cacheURL, options: .atomic) } }

  static func build(withFolders: Bool = true) -> LibraryReport {
    var r = LibraryReport()
    (r.diskTotal, r.diskFree, r.diskFreeImportant) = disk()
    guard LibDB.canRead(), LibDB() != nil else { r.error = LibDB.openError; return r }
    // Queries are collected first, then run side by side, each on its own connection.
    var jobs: [(sql: String, row: (LibDB.Row) -> Void)] = []
    func q(_ sql: String, _ row: @escaping (LibDB.Row) -> Void) { jobs.append((sql, row)) }
    q("select ZKIND, ZTRASHEDSTATE, ZHIDDEN, count(*) from ZASSET a where \(LibDB.notShared) group by 1,2,3") { x in
      let n = Int(x.int(3))
      if x.int(1) != 0 { r.trashed += n; return }
      if x.int(2) != 0 { r.hidden += n }
      if x.int(0) == 1 { r.videos += n } else { r.photos += n }
    }
    let o = LibDB.originalsSQL
    q("select r.ZREMOTEAVAILABILITY=1, r.ZLOCALAVAILABILITY=1, a.ZADDEDDATE+978307200 > cast(strftime('%s','now') as integer)-172800, count(*), sum(r.ZDATALENGTH) from ZINTERNALRESOURCE r join ZASSET a on a.Z_PK=r.ZASSET where \(o) and (\(LibDB.notShared) or r.ZLOCALAVAILABILITY=1) group by 1,2,3") { x in
      let up = x.int(0) == 1, loc = x.int(1) == 1, recent = x.int(2) == 1, n = Int(x.int(3)), b = x.int(4)
      r.originalsTotalBytes += b
      if loc { r.localOriginalCount += n; r.localOriginalBytes += b }
      if up { r.iCloudBytes += b }
      if up && loc { r.uploadedButLocalBytes += b }
      if !up && loc { if recent { r.waitingUploadCount += n; r.waitingUploadBytes += b } else { r.neverUploadedCount += n; r.neverUploadedBytes += b } }
      if !up && !loc { r.unavailableCount += n }
    }
    q("select count(*) from ZASSET a where ZTRASHEDSTATE=0 and \(LibDB.notShared) and ZDATECREATED+978307200 > cast(strftime('%s','now') as integer)+86400") { r.futureDated = Int($0.int(0)) }
    q("select strftime('%Y', a.ZDATECREATED+978307200+ifnull(x.ZTIMEZONEOFFSET,0),'unixepoch') y, count(*) from ZASSET a left join ZADDITIONALASSETATTRIBUTES x on x.ZASSET=a.Z_PK where a.ZTRASHEDSTATE=0 and a.ZDATECREATED is not null and \(LibDB.notShared) group by 1 order by 1 desc") { x in r.byYear.append(Named(name: x.str(0), value: x.int(1))) }
    q("select a.ZUUID, x.ZORIGINALFILENAME, a.ZDATECREATED, a.ZADDEDDATE, sum(r.ZDATALENGTH), ifnull(e.ZCAMERAMODEL,''), a.ZDIRECTORY || '/' || a.ZFILENAME, a.ZSAVEDASSETTYPE from ZASSET a join ZADDITIONALASSETATTRIBUTES x on x.ZASSET=a.Z_PK join ZINTERNALRESOURCE r on r.ZASSET=a.Z_PK left join ZEXTENDEDATTRIBUTES e on e.ZASSET=a.Z_PK where \(o) and r.ZREMOTEAVAILABILITY<>1 and r.ZLOCALAVAILABILITY=1 and a.ZTRASHEDSTATE=0 and a.ZADDEDDATE+978307200 <= cast(strftime('%s','now') as integer)-172800 group by a.Z_PK order by a.ZDATECREATED") { x in
      r.neverUploaded.append(StuckFile(id: x.str(0), name: x.str(1), created: Date(timeIntervalSinceReferenceDate: x.dbl(2)), added: Date(timeIntervalSinceReferenceDate: x.dbl(3)), bytes: x.int(4), device: x.str(5), path: x.str(6), savedType: Int(x.int(7))))
    }
    var dev: [String: DeviceStat] = [:]
    q("select ifnull(e.ZCAMERAMAKE,''), ifnull(e.ZCAMERAMODEL,''), count(*) from ZASSET a join ZEXTENDEDATTRIBUTES e on e.ZASSET=a.Z_PK where a.ZTRASHEDSTATE=0 and \(LibDB.notShared) group by 1,2") { x in
      let (n, c) = deviceName(make: x.str(0), model: x.str(1))
      dev[n, default: DeviceStat(name: n, category: c, count: 0, bytes: 0)].count += Int(x.int(2))
    }
    q("select ifnull(e.ZCAMERAMAKE,''), ifnull(e.ZCAMERAMODEL,''), sum(r.ZDATALENGTH) from ZASSET a join ZEXTENDEDATTRIBUTES e on e.ZASSET=a.Z_PK join ZINTERNALRESOURCE r on r.ZASSET=a.Z_PK where a.ZTRASHEDSTATE=0 and \(LibDB.notShared) and \(o) group by 1,2") { x in
      let (n, c) = deviceName(make: x.str(0), model: x.str(1))
      dev[n, default: DeviceStat(name: n, category: c, count: 0, bytes: 0)].bytes += x.int(2)
    }
    q("select sum(ZKINDSUBTYPE=2), sum(ZISDETECTEDSCREENSHOT), sum(ZKINDSUBTYPE=1), sum(ZFAVORITE), sum(ZADJUSTMENTTIMESTAMP is not null), sum(ZLATITUDE is not null and ZLATITUDE>-180), sum(case when ZKIND=1 then ZDURATION else 0 end)/3600.0 from ZASSET a where ZTRASHEDSTATE=0 and \(LibDB.notShared)") { x in
      r.makeup.live = Int(x.int(0)); r.makeup.screenshots = Int(x.int(1)); r.makeup.panoramas = Int(x.int(2)); r.makeup.favorites = Int(x.int(3)); r.makeup.edited = Int(x.int(4)); r.makeup.located = Int(x.int(5)); r.makeup.videoHours = x.dbl(6)
    }
    q("select count(distinct r.ZASSET) from ZINTERNALRESOURCE r join ZASSET a on a.Z_PK=r.ZASSET where a.ZTRASHEDSTATE=0 and \(LibDB.notShared) and r.ZRESOURCETYPE=4 and r.ZDATASTORESUBTYPE=17 and r.ZRECIPEID=0") { r.makeup.raw = Int($0.int(0)) }

    let lock = NSLock(); var failed = false
    DispatchQueue.concurrentPerform(iterations: jobs.count) { i in
      let db = LibDB()
      db?.rows(jobs[i].sql) { x in lock.lock(); jobs[i].row(x); lock.unlock() }
      if db?.failed ?? true { lock.lock(); failed = true; lock.unlock() }
    }
    r.devices = dev.values.sorted { $0.count > $1.count }
    r.looksOptimized = r.originalsTotalBytes > 0 && Double(r.localOriginalBytes) < 0.5 * Double(r.originalsTotalBytes)
    if failed { r.error = "The Photos database was busy or could not be read completely. Try Refresh." }
    if withFolders { (r.folders, r.libraryBytes) = folderSizes() }
    return r
  }
}
