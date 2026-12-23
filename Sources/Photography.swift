import Foundation

/// One photo's shooting data. Names are indexes into `ShotData`, so 100k of these stay small.
struct Shot {
  let uuid: String
  let camera: Int, lens: Int          // lens -1 = not recorded
  let iso: Int, aperture: Double, shutter: Double, focal35: Double   // 0 = not recorded
  let year: Int, month: Int, day: Int, hour: Int
  let score: Double                   // Photos' overall rating, 0...1; only means something when `rated`
  let rated: Bool
  let detail: Int                     // row in ShotData.details, -1 = no detailed ratings
  let hidden: Bool
  var date: Int { year * 10_000 + month * 100 + day }
}

struct ShotData {
  var shots: [Shot] = []
  var cameras: [(name: String, category: String)] = []
  var lenses: [String] = []
  var details: [Float] = []           // detailed ratings, one row of Rating.detailed.count values per shot that has them
  var hasRatings = true, hasDetails = true   // false when this macOS version stores them differently
  var error: String?

  /// Photos only: screenshots, videos and files with no camera are left out.
  /// With `uuid`, just that one picture, whatever kind it is.
  static func load(only uuid: String? = nil) -> ShotData {
    var d = ShotData()
    guard LibDB.canRead(), let db = LibDB() else { d.error = LibDB.openError; return d }
    var cam: [String: Int] = [:], lens: [String: Int] = [:]
    var rawCam: [String: Int] = [:], rawLens: [String: Int] = [:]   // as recorded -> index; tidying a name is slow, so do it once per name
    let size = uuid == nil ? 100_000 : 1
    d.shots.reserveCapacity(size)
    // Ratings are optional: if Apple moves them, the rest of the page still works.
    let detailed = Rating.detailed, columns = detailed.map { "c." + $0.column }.joined(separator: ", ")
    d.hasRatings = db.supports("select ZOVERALLAESTHETICSCORE from ZASSET limit 1")
    d.hasDetails = d.hasRatings && db.supports("select c.ZASSET, \(columns) from ZCOMPUTEDASSETATTRIBUTES c limit 1")
    // Read in one pass and matched up below: looking them up photo by photo made the first load after a restart slower.
    var table: [Float] = [], place: [Int64: Int] = [:]   // asset -> row in table
    if d.hasDetails {
      table.reserveCapacity(size * detailed.count); place.reserveCapacity(size); d.details.reserveCapacity(size * detailed.count)
      db.rows("select c.ZASSET, \(columns) from ZCOMPUTEDASSETATTRIBUTES c" + (uuid == nil ? "" : " where c.ZASSET=(select Z_PK from ZASSET where ZUUID=?)"), uuid.map { [$0] } ?? []) { x in
        let start = table.count
        for i in detailed.indices { table.append(Float(x.dbl(Int32(1 + i)))) }
        if table[start...].allSatisfy({ $0 == 0 }) { table.removeLast(detailed.count) } else { place[x.int(0)] = start }
      }
    }
    db.rows("""
      select a.ZUUID, ifnull(e.ZCAMERAMAKE,''), ifnull(e.ZCAMERAMODEL,''), ifnull(e.ZLENSMODEL,''), e.ZISO, e.ZAPERTURE, e.ZSHUTTERSPEED, e.ZFOCALLENGTHIN35MM,
        case when x.ZEXIFTIMESTAMPSTRING like '____:__:__ __:%' then x.ZEXIFTIMESTAMPSTRING else strftime('%Y:%m:%d %H:%M:%S', a.ZDATECREATED+978307200+ifnull(x.ZTIMEZONEOFFSET,0), 'unixepoch') end,
        \(d.hasRatings ? "a.ZOVERALLAESTHETICSCORE" : "0"), a.ZHIDDEN, a.Z_PK
      from ZASSET a \(uuid == nil ? "" : "left") join ZEXTENDEDATTRIBUTES e on e.ZASSET=a.Z_PK \(uuid == nil ? "" : "left") join ZADDITIONALASSETATTRIBUTES x on x.ZASSET=a.Z_PK
      where \(uuid == nil ? "a.ZTRASHEDSTATE=0 and a.ZKIND=0 and ifnull(a.ZISDETECTEDSCREENSHOT,0)=0 and ifnull(e.ZCAMERAMODEL,'')<>'' and \(LibDB.notShared)" : "a.ZUUID=?")
      """, uuid.map { [$0] } ?? []) { x in
      // The camera's own clock ("2026:12:09 14:17:53"), so hours are local to where the photo was taken.
      let t = numbers(x.str(8))
      guard t.count == 4, t[0] > 1900, (1...12).contains(t[1]), (1...31).contains(t[2]), (0...23).contains(t[3]) else { return }
      let make = x.str(1), model = x.str(2), rawL = x.str(3)
      let c = rawCam[make + "|" + model] ?? {
        let (name, category) = LibraryReport.deviceName(make: make, model: model)
        let i = cam[name] ?? d.cameras.count
        if i == d.cameras.count { d.cameras.append((name, category)); cam[name] = i }
        rawCam[make + "|" + model] = i; return i
      }()
      let l = rawL.isEmpty ? -1 : rawLens[rawL] ?? {
        let name = lensName(rawL)
        let i = name.isEmpty ? -1 : lens[name] ?? d.lenses.count
        if i == d.lenses.count { d.lenses.append(name); lens[name] = i }
        rawLens[rawL] = i; return i
      }()
      // Photos stores exactly 0.5 for a photo it has not analyzed, with no detailed ratings (or all zeros). A 0 with details is a real, very low rating.
      let score = x.dbl(9)
      var rated = d.hasRatings && score > 0 && score != 0.5, detail = -1
      if d.hasDetails {
        let start = place[x.int(11)]
        rated = start != nil
        if let start { detail = d.details.count / detailed.count; d.details += table[start..<start + detailed.count] }
      }
      d.shots.append(Shot(uuid: x.str(0), camera: c, lens: l, iso: Int(x.int(4)), aperture: x.dbl(5), shutter: x.dbl(6), focal35: x.dbl(7),
                          year: t[0], month: t[1], day: t[2], hour: t[3], score: score, rated: rated, detail: detail, hidden: x.int(10) != 0))
    }
    if db.failed { d.error = "The shooting data could not be read completely. The Photos database may be busy, or this macOS version stores it differently." }
    return d
  }

  /// The first four numbers of "2026:12:09 14:17:53": year, month, day, hour.
  static func numbers(_ s: String) -> [Int] {
    var out: [Int] = [], n = -1
    for b in s.utf8 {
      if b >= 48 && b <= 57 { n = max(n, 0) * 10 + Int(b - 48) } else if n >= 0 { out.append(n); n = -1; if out.count == 4 { break } }
    }
    return out
  }

  /// "iPhone 14 Pro back triple camera 6.86mm f/1.78" -> "iPhone 14 Pro main"; other lens names stay as recorded.
  static func lensName(_ s: String) -> String {
    let s = s.trimmingCharacters(in: .whitespaces)
    guard s.hasPrefix("iPhone") || s.hasPrefix("iPad"), let m = s.wholeMatch(of: #/(.+?) (front|back) .*?([\d.]+)mm f/([\d.]+)/#),
          let mm = Double(m.3), let f = Double(m.4) else { return s }
    if m.2 == "front" { return "\(m.1) front" }
    return "\(m.1) " + (mm < 3 ? "ultra wide" : mm >= 6 && f >= 2 ? "telephoto" : "main")
  }
}

struct Bucket: Identifiable { let label: String; let count: Int; var id: String { label } }

struct ShotFilter: Equatable {
  var camera = "All cameras"    // "All cameras", a category, or a camera name
  var year = 0                  // 0 = all years
  func apply(_ d: ShotData) -> [Shot] {
    let allowed = d.cameras.map { camera == "All cameras" || $0.category == camera || $0.name == camera }
    return d.shots.filter { allowed[$0.camera] && (year == 0 || $0.year == year) }
  }
}

/// The steps a setting is counted in: up to and including each limit; the last label takes the rest.
struct Scale {
  let limits: [Double], labels: [String]
  /// The 2% margin puts values like 1/16 or f/1.99 with their nominal stop.
  func index(_ x: Double) -> Int { limits.firstIndex { x <= $0 * 1.02 } ?? limits.count }
  func count(_ v: [Double]) -> [Bucket] {
    var n = [Int](repeating: 0, count: labels.count)
    for x in v { n[index(x)] += 1 }
    return zip(labels, n).map { Bucket(label: $0, count: $1) }
  }
  static let iso = Scale(limits: [100, 200, 400, 800, 1600, 3200, 6400], labels: ["≤100", "200", "400", "800", "1600", "3200", "6400", "Higher"])
  static let aperture = Scale(limits: [2, 2.8, 4, 5.6, 8, 11], labels: ["≤f/2", "f/2.8", "f/4", "f/5.6", "f/8", "f/11", "Smaller"])
  static let shutter = Scale(limits: [1, 15, 60, 125, 250, 500, 1000], labels: ["1s+", "1/15", "1/60", "1/125", "1/250", "1/500", "1/1000", "Faster"])
  static let focal = Scale(limits: [20, 35, 70, 135, 300], labels: ["Ultra wide\n≤20", "Wide\n21–35", "Normal\n36–70", "Short tele\n71–135", "Tele\n136–300", "Super tele\n300+"])
}

/// Everything the Photography page shows, for one filter.
struct PhotoStats {
  struct Lens: Identifiable { let name: String; let count: Int; let score: Double; var id: String { name } }
  struct Series: Identifiable { let period: String; let camera: String; let count: Int; var id: String { period + camera } }
  var count = 0, days = 0, perDay = 0, streak = 0
  var busiest: (date: Int, count: Int)?
  var medianISO = 0, medianAperture = 0.0, medianShutter = 0.0, medianFocal = 0.0
  var lenses: [Lens] = [], noLens = 0
  var focal: [Bucket] = [], iso: [Bucket] = [], aperture: [Bucket] = [], shutter: [Bucket] = []
  var hours = [Int](repeating: 0, count: 24), weekdays = [Int](repeating: 0, count: 7)   // weekdays: 0 = Sunday
  var byDate: [Int: Int] = [:]
  var usage: [Series] = [], usageOrder: [String] = []

  static func build(_ d: ShotData, _ f: ShotFilter) -> PhotoStats {
    var s = PhotoStats()
    let shots = f.apply(d)
    s.count = shots.count
    guard !shots.isEmpty else { return s }

    var lens: [Int: (n: Int, sum: Double, scored: Int)] = [:], cams: [Int: Int] = [:]
    for x in shots {
      s.hours[x.hour] += 1; s.byDate[x.date, default: 0] += 1; cams[x.camera, default: 0] += 1
      if x.lens < 0 { s.noLens += 1 } else {
        var l = lens[x.lens] ?? (0, 0, 0); l.n += 1
        if x.rated { l.sum += x.score; l.scored += 1 }
        lens[x.lens] = l
      }
    }
    s.lenses = lens.map { Lens(name: d.lenses[$0], count: $1.n, score: $1.scored > 0 ? $1.sum / Double($1.scored) : 0) }.sorted { ($0.count, $1.name) > ($1.count, $0.name) }

    let numbers = s.byDate.compactMap { (k, n) -> (Int, Int)? in dayNumber(k).map { ($0, n) } }.sorted { $0.0 < $1.0 }
    s.days = s.byDate.count; s.perDay = Int((Double(s.count) / Double(s.days)).rounded())
    s.busiest = s.byDate.max { ($0.value, $1.key) < ($1.value, $0.key) }.map { ($0.key, $0.value) }
    var run = 0, last = Int.min
    for (n, c) in numbers { run = n - 1 == last ? run + 1 : 1; last = n; s.streak = max(s.streak, run); s.weekdays[((n + 4) % 7 + 7) % 7] += c }   // day 0 (1970-01-01) was a Thursday

    let iso = shots.lazy.map(\.iso).filter { $0 > 0 }.map(Double.init), ap = shots.map(\.aperture).filter { $0 > 0 }
    let sh = shots.map(\.shutter).filter { $0 > 0 }, fo = shots.map(\.focal35).filter { $0 > 0 }
    s.medianISO = Int(median(Array(iso))); s.medianAperture = median(ap); s.medianShutter = median(sh); s.medianFocal = median(fo)
    s.iso = Scale.iso.count(Array(iso))
    s.aperture = Scale.aperture.count(ap)
    s.shutter = Scale.shutter.count(sh.map { 1 / $0 })
    s.focal = Scale.focal.count(fo)

    // Cameras over time: the six most used, by year (or by month inside one year).
    let top = cams.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.prefix(6).map(\.key)
    var use: [String: [String: Int]] = [:]
    for x in shots {
      let p = f.year == 0 ? String(x.year) : months[x.month - 1]
      use[p, default: [:]][top.contains(x.camera) ? d.cameras[x.camera].name : "Other", default: 0] += 1
    }
    s.usageOrder = top.map { d.cameras[$0].name } + (cams.count > top.count ? ["Other"] : [])
    let periods = f.year == 0 ? use.keys.sorted() : months
    s.usage = periods.flatMap { p in s.usageOrder.map { Series(period: p, camera: $0, count: use[p]?[$0] ?? 0) } }
    return s
  }

  static let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

  static func median(_ v: [Double]) -> Double { v.isEmpty ? 0 : v.sorted()[v.count / 2] }

  static var utc: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
  static func toDate(_ k: Int) -> Date? { utc.date(from: DateComponents(year: k / 10_000, month: k / 100 % 100, day: k % 100)) }
  static func dayNumber(_ k: Int) -> Int? { toDate(k).map { Int(($0.timeIntervalSince1970 / 86400).rounded(.down)) } }
  static func dateText(_ k: Int) -> String { "\(months[k / 100 % 100 - 1]) \(k % 100), \(k / 10_000)" }
  static func shutterText(_ s: Double) -> String { s <= 0 ? "–" : s >= 0.4 ? String(format: "%g s", (s * 10).rounded() / 10) : "1/\(Int((1 / s).rounded())) s" }
}
