import Foundation

struct CardFile { let url: URL; let size: Int64; let ext: String }
struct CardItem: Identifiable {
  let id: String
  let stem: String
  var files: [CardFile]
  var status: Status = .new
  var note = ""
  enum Status: String { case new = "New", already = "Already in library", ledger = "Imported before", uncertain = "Uncertain" }
  var bytes: Int64 { files.reduce(0) { $0 + $1.size } }
  var key: String { stem.lowercased() + "|" + files.map { String($0.size) }.sorted().joined(separator: ",") }
}

enum Card {
  static let photoExt: Set<String> = ["jpg", "jpeg", "heic", "heif", "png", "tif", "tiff"]
  static let rawExt: Set<String> = ["rw2", "arw", "nef", "nrw", "cr2", "cr3", "crw", "dng", "raf", "orf", "pef", "srw", "rwl", "3fr", "iiq"]
  static let videoExt: Set<String> = ["mov", "mp4", "m4v", "mts", "avi"]
  static var all: Set<String> { photoExt.union(rawExt).union(videoExt) }

  static func volumes() -> [URL] {
    (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) ?? [])
      .filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent("DCIM").path) }
  }

  static func scan(_ vol: URL) -> [CardItem] {
    let root = vol.appendingPathComponent("DCIM")
    guard let en = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey], options: [.skipsHiddenFiles]) else { return [] }
    var groups: [String: CardItem] = [:]
    for case let u as URL in en {
      let ext = u.pathExtension.lowercased()
      guard all.contains(ext), let v = try? u.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), v.isRegularFile == true else { continue }
      let stem = u.deletingPathExtension().lastPathComponent
      let id = u.deletingLastPathComponent().lastPathComponent + "/" + stem.lowercased()
      groups[id, default: CardItem(id: id, stem: stem, files: [])].files.append(CardFile(url: u, size: Int64(v.fileSize ?? 0), ext: ext))
    }
    return groups.values.sorted { $0.id < $1.id }
  }
}

/// Everything the library already holds, keyed for matching card files. Built from Photos.sqlite
/// (covers cloud-only photos too, in seconds).
struct LibIndex {
  var byStem: [String: [Set<Int64>]] = [:]   // lowercased original stem -> size sets of each asset with that name
  var bySize: [Int64: Set<String>] = [:]     // original file size -> asset UUIDs
  var assetCount = 0

  static func build(_ db: LibDB) -> LibIndex {
    var per: [String: (stem: String, sizes: Set<Int64>)] = [:]
    db.rows("select a.ZUUID, x.ZORIGINALFILENAME, r.ZDATALENGTH from ZASSET a join ZADDITIONALASSETATTRIBUTES x on x.ZASSET=a.Z_PK join ZINTERNALRESOURCE r on r.ZASSET=a.Z_PK where \(LibDB.originalsSQL)") { x in
      let uuid = x.str(0)
      let stem = ((x.str(1) as NSString).deletingPathExtension).lowercased()
      per[uuid, default: (stem, [])].sizes.insert(x.int(2))
    }
    var ix = LibIndex(); ix.assetCount = per.count
    for (uuid, v) in per {
      ix.byStem[v.stem, default: []].append(v.sizes)
      for s in v.sizes where s >= 200_000 { ix.bySize[s, default: []].insert(uuid) }
    }
    return ix
  }

  func classify(_ it: CardItem, ledger: Ledger) -> CardItem {
    var it = it
    let sizes = Set(it.files.map { $0.size })
    let cands = byStem[it.stem.lowercased()] ?? []
    if cands.contains(where: { sizes.isSubset(of: $0) }) { it.status = .already; it.note = "name and size match"; return it }
    if sizes.allSatisfy({ $0 >= 200_000 }) {
      var common: Set<String>?
      for s in sizes { let u = bySize[s] ?? []; common = common.map { $0.intersection(u) } ?? u }
      // Sizes collide often (camera files cluster on a narrow, 512-aligned size band), so a size-only match is never trusted to skip a photo.
      if let c = common, !c.isEmpty, !ledger.has(it.key) { it.status = .uncertain; it.note = "same size as a library asset, different name"; return it }
    }
    if ledger.has(it.key) { it.status = .ledger; it.note = "imported by PhotoFerry earlier (maybe deleted since)"; return it }
    if !cands.isEmpty { it.status = .uncertain; it.note = "same name in library, different size"; return it }
    it.status = .new
    return it
  }
}

struct Ledger {
  private(set) var d: [String: String] = [:]
  static var url: URL {
    let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("PhotoFerry")
    try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u.appendingPathComponent("ledger.json")
  }
  static func load() -> Ledger {
    var l = Ledger()
    if let data = try? Data(contentsOf: url), let m = try? JSONDecoder().decode([String: String].self, from: data) { l.d = m }
    return l
  }
  func has(_ k: String) -> Bool { d[k] != nil }
  mutating func add(_ k: String) {
    d[k] = ISO8601DateFormatter().string(from: Date())
    if let data = try? JSONEncoder().encode(d) { try? data.write(to: Self.url, options: .atomic) }
  }
}
