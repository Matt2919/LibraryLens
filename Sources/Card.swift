import Foundation
import ImageIO

struct CardFile { let url: URL; let size: Int64; let ext: String }
struct CardItem: Identifiable {
  let id: String
  let stem: String
  var files: [CardFile]
  var status: Status = .new
  var note = ""
  var exif: String?      // EXIF DateTimeOriginal, "2026:12:09 14:17:53"
  var dims = ""         // "3000x4000" sorted, so rotation doesn't matter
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
    return groups.values.map { var it = $0; (it.exif, it.dims) = captureInfo(it.files); return it }.sorted { $0.id < $1.id }
  }

  /// EXIF capture time + pixel size from the first readable photo/RAW file (reads metadata only, no decode).
  static func captureInfo(_ files: [CardFile]) -> (String?, String) {
    for f in files where photoExt.contains(f.ext) || rawExt.contains(f.ext) {
      guard let src = CGImageSourceCreateWithURL(f.url as CFURL, nil), let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { continue }
      let dt = (p[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifDateTimeOriginal] as? String
      let w = p[kCGImagePropertyPixelWidth] as? Int ?? 0, h = p[kCGImagePropertyPixelHeight] as? Int ?? 0
      if let dt, w > 0, h > 0 { return (dt, "\(min(w, h))x\(max(w, h))") }
    }
    return (nil, "")
  }
}

/// Everything the library already holds, keyed for matching card files. Built from Photos.sqlite
/// (covers cloud-only photos too, in seconds).
struct LibIndex {
  struct Asset { var stem = ""; var sizes: Set<Int64> = []; var exifKey = "" }
  var byStem: [String: [Set<Int64>]] = [:]    // lowercased original stem -> size sets
  var byExif: [String: [Set<Int64>]] = [:]    // "capture time|WxH" -> size sets of assets taken at that moment
  var bySize: [Int64: Set<String>] = [:]
  var assetCount = 0

  static func build(_ db: LibDB) -> LibIndex {
    var per: [String: Asset] = [:]
    db.rows("select a.ZUUID, x.ZORIGINALFILENAME, r.ZDATALENGTH, ifnull(x.ZEXIFTIMESTAMPSTRING,''), x.ZORIGINALWIDTH, x.ZORIGINALHEIGHT from ZASSET a join ZADDITIONALASSETATTRIBUTES x on x.ZASSET=a.Z_PK join ZINTERNALRESOURCE r on r.ZASSET=a.Z_PK where \(LibDB.originalsSQL)") { x in
      let uuid = x.str(0)
      var a = per[uuid] ?? Asset()
      a.stem = ((x.str(1) as NSString).deletingPathExtension).lowercased()
      a.sizes.insert(x.int(2))
      let w = Int(x.int(4)), h = Int(x.int(5)), t = x.str(3)
      if !t.isEmpty, w > 0, h > 0 { a.exifKey = "\(t)|\(min(w, h))x\(max(w, h))" }
      per[uuid] = a
    }
    var ix = LibIndex(); ix.assetCount = per.count
    for (uuid, a) in per {
      ix.byStem[a.stem, default: []].append(a.sizes)
      if !a.exifKey.isEmpty { ix.byExif[a.exifKey, default: []].append(a.sizes) }
      for s in a.sizes where s >= 200_000 { ix.bySize[s, default: []].insert(uuid) }
    }
    return ix
  }

  /// Decides per card item. Order of evidence: exact name+size; then capture time + dimensions (+ size);
  /// size or name alone is never enough to skip a photo.
  func classify(_ it: CardItem, ledger: Ledger) -> CardItem {
    var it = it
    let sizes = Set(it.files.map { $0.size })
    let cands = byStem[it.stem.lowercased()] ?? []
    if cands.contains(where: { sizes.isSubset(of: $0) }) { it.status = .already; it.note = "same name and size"; return it }

    if let exif = it.exif, !it.dims.isEmpty {
      let same = byExif["\(exif)|\(it.dims)"] ?? []
      if same.contains(where: { !$0.isDisjoint(with: sizes) }) { it.status = .already; it.note = "same capture time, size and dimensions (name differs)"; return it }
      if ledger.has(it.key) { it.status = .ledger; it.note = "imported by LibraryLens earlier (maybe deleted since)"; return it }
      if !same.isEmpty { it.status = .uncertain; it.note = "same capture time and dimensions, different size: edited or re-exported copy?"; return it }
      it.status = .new
      if !cands.isEmpty { it.note = "name matches a library photo but it was taken at a different time" }
      return it
    }

    // No readable capture time (videos, odd files): fall back to the cautious rules.
    if sizes.allSatisfy({ $0 >= 200_000 }) {
      var common: Set<String>?
      for s in sizes { let u = bySize[s] ?? []; common = common.map { $0.intersection(u) } ?? u }
      if let c = common, !c.isEmpty, !ledger.has(it.key) { it.status = .uncertain; it.note = "same size as a library asset, different name (no capture time to compare)"; return it }
    }
    if ledger.has(it.key) { it.status = .ledger; it.note = "imported by LibraryLens earlier (maybe deleted since)"; return it }
    if !cands.isEmpty { it.status = .uncertain; it.note = "same name in library, different size (no capture time to compare)"; return it }
    it.status = .new
    return it
  }
}

struct Ledger {
  private(set) var d: [String: String] = [:]
  static var url: URL {
    let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("LibraryLens")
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
