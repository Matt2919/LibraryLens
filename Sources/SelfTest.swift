import Foundation
import Photos

/// Headless check: `LibraryLens --selftest` writes build/selftest.txt and exits. Read-only.
enum SelfTest {
  static func run() {
    DispatchQueue.global().async {
      var out = ""
      let auth = PHPhotoLibrary.authorizationStatus(for: .readWrite)
      if auth == .notDetermined { let sem = DispatchSemaphore(value: 0); PHPhotoLibrary.requestAuthorization(for: .readWrite) { _ in sem.signal() }; sem.wait() }
      out += "photos auth: \(PHPhotoLibrary.authorizationStatus(for: .readWrite).rawValue) (3 = full)\n"
      let r = LibraryReport.build()
      out += "error: \(r.error ?? "none")\nphotos \(r.photos) videos \(r.videos) hidden \(r.hidden) trashed \(r.trashed)\n"
      out += "originals total \(fmt(r.originalsTotalBytes)); local \(fmt(r.localOriginalBytes)) (\(r.localOriginalCount)); uploaded-but-local \(fmt(r.uploadedButLocalBytes)); uploading-now \(r.waitingUploadCount) / \(fmt(r.waitingUploadBytes)); never-uploaded \(r.neverUploadedCount) / \(fmt(r.neverUploadedBytes)); stale \(r.unavailableCount); optimized \(r.looksOptimized)\n"
      out += "folders: \(r.folders.map { "\($0.0)=\(fmt($0.1))" }.joined(separator: ", ")); package \(fmt(r.libraryBytes))\n"
      out += "disk free \(fmt(r.diskFree)) / important \(fmt(r.diskFreeImportant))\n"
      out += "devices: \(r.devices.prefix(12).map { "\($0.name) [\($0.category)] \($0.count) / \(fmt($0.bytes))" }.joined(separator: "; "))\n"
      out += "never uploaded:\n" + r.neverUploaded.map { "  \($0.sharedWithYou ? "SWY" : "OTHER") exists=\($0.exists) \($0.name) | \($0.device) | taken \($0.created.formatted(date: .abbreviated, time: .omitted)) | added \($0.added.formatted(date: .abbreviated, time: .omitted)) | \(fmt($0.bytes))" }.joined(separator: "\n") + "\n"
      out += "makeup: \(r.makeup)\n"
      do {  // in-memory round trip of the batch log format (writes nothing)
        let b = BatchLog(time: Date(), items: 3, bytes: 1_000_000, floor: 10_000_000_000, freeBefore: 25_000_000_000, minFree: 24_000_000_000, minFreePlain: 20_000_000_000, freeAfter: 24_500_000_000, uploadSeconds: 90, waitedForSpaceSeconds: 0, stalled: false)
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
        let back = try? d.decode(BatchLog.self, from: e.encode(b))
        out += "batchlog roundtrip: \(back?.minFree == b.minFree && back?.items == 3 ? "ok" : "FAILED"); existing records: \(BatchLog.recent().count)\n"
      }
      if let db = LibDB() {
        let t0 = Date(); let ix = LibIndex.build(db); let ledger = Ledger.load()
        out += "index: \(ix.assetCount) assets in \(String(format: "%.1f", Date().timeIntervalSince(t0)))s\n"
        var vols = Card.volumes()
        if let i = CommandLine.arguments.firstIndex(of: "--root"), i + 1 < CommandLine.arguments.count { vols = [URL(fileURLWithPath: CommandLine.arguments[i + 1])] }
        for v in vols {
          let items = Card.scan(v).map { ix.classify($0, ledger: ledger) }
          out += "card \(v.lastPathComponent): \(items.count) items\n"
          for it in items { out += "  \(it.stem) \(it.files.map { $0.ext }.sorted().joined(separator: "+")) [\(it.exif ?? "no exif") \(it.dims)] \(it.status.rawValue) \(it.note)\n" }
        }
      }
      try? out.write(toFile: NSHomeDirectory() + "/LibraryLens/build/selftest.txt", atomically: true, encoding: .utf8)
      exit(0)
    }
    RunLoop.main.run()
  }
}
