import Foundation
import Photos

@MainActor
final class ImportModel: ObservableObject {
  @Published var volumes: [URL] = []
  @Published var selected: URL?
  @Published var items: [CardItem] = []
  @Published var scanning = false
  @Published var running = false
  @Published var status = "Pick a card and scan."
  @Published var log: [String] = []
  @Published var doneBytes: Int64 = 0
  @Published var totalBytes: Int64 = 0
  @Published var floorGB = 10.0
  @Published var maxBatchGB = 5.0
  @Published var minFreeRun: Int64 = .max   // lowest free space seen this run
  private var task: Task<Void, Never>?

  func noteFree() { let f = LibraryReport.disk().2; if f < minFreeRun { minFreeRun = f } }
  func addLog(_ s: String) { log.append("\(DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium))  \(s)") }
  func refreshVolumes() { volumes = Card.volumes(); if selected == nil || !volumes.contains(selected!) { selected = volumes.first } }
  func count(_ s: CardItem.Status) -> Int { items.filter { $0.status == s }.count }

  func scan() {
    guard let vol = selected else { return }
    scanning = true; status = "Scanning card and library…"; items = []
    Task.detached {
      let found = Card.scan(vol)
      guard LibDB.canRead(), let db = LibDB() else {
        await MainActor.run { self.scanning = false; self.status = LibDB.openError }
        return
      }
      let ix = LibIndex.build(db), ledger = Ledger.load()
      guard !db.failed else {   // an incomplete index would make library photos look new
        await MainActor.run { self.scanning = false; self.status = "The Photos database was busy, so the comparison is incomplete. Scan again." }
        return
      }
      let result = found.map { ix.classify($0, ledger: ledger) }
      await MainActor.run {
        self.items = result; self.scanning = false
        self.status = "\(result.count) items on card: \(self.count(.new)) new, \(self.count(.already)) already in library, \(self.count(.ledger)) imported before, \(self.count(.uncertain)) uncertain. Library index: \(ix.assetCount) assets."
      }
    }
  }

  func start() {
    let todo = items.filter { $0.status == .new }
    guard !todo.isEmpty, !running else { return }
    running = true; doneBytes = 0; totalBytes = todo.reduce(0) { $0 + $1.bytes }
    let floor = Int64(max(floorGB, 1) * 1e9), cap = Int64(max(maxBatchGB, 0.1) * 1e9)
    task = Task { await self.run(todo, floor: floor, cap: cap); self.running = false }
  }
  func stop() { task?.cancel(); status = "Stopping after the current step…" }

  private func run(_ all: [CardItem], floor: Int64, cap: Int64) async {
    guard await PHPhotoLibrary.requestAuthorization(for: .readWrite) == .authorized else {
      status = "Photos access must be Full (not Limited). Fix in System Settings → Privacy → Photos."; return
    }
    var pending = all, ledger = Ledger.load(), waitStart: Date?
    var spaceWaited = 0
    minFreeRun = .max
    while !pending.isEmpty && !Task.isCancelled {
      let free = ReportDisk.important()
      let budget = min(free - floor, cap)
      var batch: [CardItem] = [], sum: Int64 = 0
      for it in pending { if sum + it.bytes <= budget { batch.append(it); sum += it.bytes } else { break } }
      if batch.isEmpty, let first = pending.first, first.bytes <= free - floor { batch = [first]; sum = first.bytes }  // oversized single item: ignore the batch cap
      if batch.isEmpty {
        if waitStart == nil { waitStart = Date(); addLog("Waiting for free space (\(fmt(free)) free, floor \(fmt(floor)))") }
        let mins = Int(Date().timeIntervalSince(waitStart!) / 60)
        status = mins >= 10 ? "Stuck \(mins) min: everything uploaded but Photos hasn't freed space. Free some disk space or lower the floor, then Start again." : "Waiting for Photos to free space (\(fmt(free)) free)…"
        noteFree(); spaceWaited += 15
        try? await Task.sleep(nanoseconds: 15_000_000_000); continue
      }
      waitStart = nil
      let freeBefore = free, t0 = Date(); var minImp = free, minPlain = LibraryReport.disk().1
      status = "Importing \(batch.count) items (\(fmt(sum)))…"; addLog(status)
      do {
        let uuids = try await Self.importBatch(batch)
        pending.removeFirst(batch.count)
        for it in batch { ledger.add(it.key) }
        // Mark them now, so pressing Import again after a stop or finish can't add them twice.
        let done = Set(batch.map(\.id))
        for i in items.indices where done.contains(items[i].id) { items[i].status = .ledger; items[i].note = "imported just now" }
        addLog("Imported; waiting for iCloud upload of \(uuids.count) assets")
        var waited = 0, uploaded = false
        while !Task.isCancelled {
          let d = LibraryReport.disk(); minImp = min(minImp, d.2); minPlain = min(minPlain, d.1); noteFree()
          let (up, total) = Self.uploadState(uuids)
          status = "Uploading to iCloud: \(up)/\(total) assets (\(fmt(ReportDisk.important())) free)"
          if total == uuids.count && up == total { uploaded = true; break }
          waited += 1
          if waited == 360 { addLog("Upload is taking over an hour. Is iCloud Photos paused?") }
          try? await Task.sleep(nanoseconds: 10_000_000_000)
        }
        guard uploaded else { addLog("Stopped before the upload finished. Photos keeps uploading this batch on its own."); break }
        let secs = Int(Date().timeIntervalSince(t0)), after = LibraryReport.disk()
        BatchLog(time: Date(), items: batch.count, bytes: sum, floor: floor, freeBefore: freeBefore, minFree: minImp, minFreePlain: minPlain, freeAfter: after.2, uploadSeconds: secs, waitedForSpaceSeconds: spaceWaited, stalled: secs > 1800).append()
        spaceWaited = 0
        addLog("Lowest free space during batch: \(fmt(minImp)) (plain \(fmt(minPlain))); upload took \(secs) s")
        doneBytes += sum; addLog("Batch uploaded (\(fmt(doneBytes)) of \(fmt(totalBytes)))")
      } catch { addLog("Import failed: \(error.localizedDescription)"); status = "Import failed: \(error.localizedDescription)"; return }
    }
    status = pending.isEmpty && !Task.isCancelled ? "Done. \(fmt(doneBytes)) imported and uploaded." : "Stopped. \(pending.count) items not imported yet."
    addLog(status)
  }

  private final class Box: @unchecked Sendable { var ids: [String] = [] }

  static func importBatch(_ batch: [CardItem]) async throws -> [String] {
    let box = Box()
    try await PHPhotoLibrary.shared().performChanges {
      for it in batch {
        let req = PHAssetCreationRequest.forAsset()
        let hasPhoto = it.files.contains { Card.photoExt.contains($0.ext) }
        for f in it.files {
          let o = PHAssetResourceCreationOptions(); o.shouldMoveFile = false; o.originalFilename = f.url.lastPathComponent
          let type: PHAssetResourceType = Card.videoExt.contains(f.ext) ? .video : (Card.rawExt.contains(f.ext) && hasPhoto ? .alternatePhoto : .photo)
          req.addResource(with: type, fileURL: f.url, options: o)
        }
        if let p = req.placeholderForCreatedAsset { box.ids.append(p.localIdentifier.components(separatedBy: "/")[0]) }
      }
    }
    return box.ids
  }

  /// (assets whose originals are all in iCloud, assets found)
  static func uploadState(_ uuids: [String]) -> (Int, Int) {
    guard let db = LibDB() else { return (0, 0) }
    let ph = uuids.map { _ in "?" }.joined(separator: ",")
    var up = 0, total = 0
    db.rows("select a.ZUUID, count(*), sum(r.ZREMOTEAVAILABILITY=1) from ZASSET a join ZINTERNALRESOURCE r on r.ZASSET=a.Z_PK where a.ZUUID in (\(ph)) and \(LibDB.originalsSQL) group by 1", uuids) { x in
      total += 1; if x.int(1) == x.int(2) { up += 1 }
    }
    return (up, total)
  }
}

/// One line per imported batch in ~/Library/Application Support/LibraryLens/freespace-log.jsonl,
/// so the real "how much free space do I need" threshold can be learned from actual runs.
struct BatchLog: Codable, Identifiable {
  var time: Date
  var items: Int
  var bytes: Int64
  var floor: Int64
  var freeBefore: Int64      // free incl. purgeable, just before importing
  var minFree: Int64         // lowest free (incl. purgeable) seen until upload finished
  var minFreePlain: Int64    // lowest plain free seen
  var freeAfter: Int64
  var uploadSeconds: Int
  var waitedForSpaceSeconds: Int
  var stalled: Bool          // upload took over 30 min
  var id: Date { time }

  static var url: URL { Ledger.url.deletingLastPathComponent().appendingPathComponent("freespace-log.jsonl") }
  func append() {
    let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
    guard var line = try? enc.encode(self) else { return }
    line.append(10)
    if let h = try? FileHandle(forWritingTo: Self.url) { h.seekToEndOfFile(); h.write(line); try? h.close() } else { try? line.write(to: Self.url) }
  }
  static func recent(_ n: Int = 8) -> [BatchLog] {
    guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
    let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
    return text.split(separator: "\n").compactMap { try? dec.decode(BatchLog.self, from: Data($0.utf8)) }.suffix(n).reversed()
  }
}

enum ReportDisk { static func important() -> Int64 { LibraryReport.disk().2 } }
func fmt(_ b: Int64) -> String { ByteCountFormatter.string(fromByteCount: b, countStyle: .file) }
