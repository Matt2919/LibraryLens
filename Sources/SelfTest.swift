import Foundation
import Photos

/// Headless check: `LibraryLens --selftest` prints a report and exits. Read-only.
enum SelfTest {
  static func run() {
    DispatchQueue.global().async {
      var out = ""
      let auth = PHPhotoLibrary.authorizationStatus(for: .readWrite)
      if auth == .notDetermined { let sem = DispatchSemaphore(value: 0); PHPhotoLibrary.requestAuthorization(for: .readWrite) { _ in sem.signal() }; sem.wait() }
      out += "photos auth: \(PHPhotoLibrary.authorizationStatus(for: .readWrite).rawValue) (3 = full)\n"
      let r = LibraryReport.build()
      out += "error: \(r.error ?? "none")\nphotos \(r.photos) videos \(r.videos) hidden \(r.hidden) trashed \(r.trashed)\n"
      out += "originals total \(fmt(r.originalsTotalBytes)); in iCloud \(fmt(r.iCloudBytes)); local \(fmt(r.localOriginalBytes)) (\(r.localOriginalCount)); uploaded-but-local \(fmt(r.uploadedButLocalBytes)); uploading-now \(r.waitingUploadCount) / \(fmt(r.waitingUploadBytes)); never-uploaded \(r.neverUploadedCount) / \(fmt(r.neverUploadedBytes)); stale \(r.unavailableCount); optimized \(r.looksOptimized)\n"
      out += "folders: \(r.folders.map { "\($0.name)=\(fmt($0.value))" }.joined(separator: ", ")); package \(fmt(r.libraryBytes))\n"
      out += "disk free \(fmt(r.diskFree)) / important \(fmt(r.diskFreeImportant))\n"
      out += "devices: \(r.devices.prefix(12).map { "\($0.name) [\($0.category)] \($0.count) / \(fmt($0.bytes))" }.joined(separator: "; "))\n"
      out += "never uploaded:\n" + r.neverUploaded.map { "  \($0.sharedWithYou ? "SWY" : "OTHER") exists=\($0.exists) \($0.name) | \($0.device) | taken \($0.created.formatted(date: .abbreviated, time: .omitted)) | added \($0.added.formatted(date: .abbreviated, time: .omitted)) | \(fmt($0.bytes))" }.joined(separator: "\n") + "\n"
      out += "by year: \(r.byYear.map { "\($0.name)=\($0.value)" })\nfuture \(r.futureDated)\n"
      out += "makeup: \(r.makeup)\n"
      let t2 = Date(), shots = ShotData.load(), t1 = Date(), ps = PhotoStats.build(shots, ShotFilter())
      out += "photography: \(shots.error ?? "ok") \(ps.count) shots, loaded in \(String(format: "%.2f", t1.timeIntervalSince(t2)))s, stats in \(String(format: "%.2f", Date().timeIntervalSince(t1)))s; days \(ps.days) streak \(ps.streak) busiest \(ps.busiest.map { "\($0)" } ?? "-")\n"
      out += "  median iso \(ps.medianISO) f/\(ps.medianAperture) \(PhotoStats.shutterText(ps.medianShutter)) \(ps.medianFocal)mm; no lens \(ps.noLens); lenses \(ps.lenses.prefix(6).map { "\($0.name)=\($0.count)" })\n"
      out += "  hours \(ps.hours)\n  weekdays \(ps.weekdays)\n"
      for (n, b) in [("iso", ps.iso), ("aperture", ps.aperture), ("shutter", ps.shutter), ("focal", ps.focal)] { out += "  \(n) \(b.map { "\($0.label)=\($0.count)" })\n" }
      out += ratings(shots)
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
          let items = Card.compare(Card.scan(v), ix, ledger)
          out += "card \(v.lastPathComponent): \(items.count) items\n"
          for it in items { out += "  \(it.stem) \(it.files.map { $0.ext }.sorted().joined(separator: "+")) [\(it.exif ?? "capture time not read") \(it.dims)] \(it.status.rawValue) \(it.note)\n" }
        }
      }
      print(out)
      exit(0)
    }
    RunLoop.main.run()
  }

  /// Rating averages, for checking against separate SQL.
  static func ratings(_ d: ShotData) -> String {
    var out = "ratings: overall \(d.hasRatings) detailed \(d.hasDetails)\n"
    let runs: [(ShotFilter, Rating)] = [(ShotFilter(), .overall), (ShotFilter(camera: "Cameras", year: 2025), .overall)] + Rating.detailed.map { (ShotFilter(), $0) }
    for (f, r) in runs {
      let t = Date(), s = RatingStats.build(d, f, r)
      out += "  \(r.name) [\(f.camera), \(f.year)]: rated \(s.rated) of \(s.total), average \(String(format: "%.4f", s.average)), median \(String(format: "%.4f", s.median)), \(String(format: "%.2f", Date().timeIntervalSince(t)))s; spread \(s.spread.map(\.count))\n"
      if r == .overall { for g in RatingStats.Group.allCases { out += "    \(g.rawValue) (\(s.tooSmall[g] ?? 0) too small): \((s.averages[g] ?? []).map { "\($0.label)=\(String(format: "%.4f", $0.value))/\($0.count)" }.joined(separator: "; "))\n" } }
    }
    // Looking up one picture must agree with the full load.
    for x in [d.shots.first { $0.rated }, d.shots.first { !$0.rated }].compactMap({ $0 }) {
      let t = Date(), one = ShotData.load(only: x.uuid), y = one.shots.first
      let same = y.map { y in y.score == x.score && y.rated == x.rated && Rating.detailed.allSatisfy { $0.value(y, one) == $0.value(x, d) } && one.cameras[y.camera].name == d.cameras[x.camera].name } ?? false
      out += "  lookup (rated \(x.rated)): \(same ? "ok" : "FAILED") in \(String(format: "%.2f", Date().timeIntervalSince(t)))s\n"
    }
    return out
  }
}
