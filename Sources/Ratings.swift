import Foundation

/// One of the scores Photos stores for a picture. The names are Apple's own column names, spelled out.
/// Apple doesn't document what they mean, so the app shows them as they are and adds no explanation.
struct Rating: Identifiable, Hashable {
  let name: String, column: String
  var id: String { column }

  static let overall = Rating(name: "Overall aesthetic", column: "ZOVERALLAESTHETICSCORE")
  static let detailed: [Rating] = [
    Rating(name: "Failure", column: "ZFAILURESCORE"),
    Rating(name: "Harmonious color", column: "ZHARMONIOUSCOLORSCORE"),
    Rating(name: "Immersiveness", column: "ZIMMERSIVENESSSCORE"),
    Rating(name: "Interesting subject", column: "ZINTERESTINGSUBJECTSCORE"),
    Rating(name: "Intrusive object presence", column: "ZINTRUSIVEOBJECTPRESENCESCORE"),
    Rating(name: "Lively color", column: "ZLIVELYCOLORSCORE"),
    Rating(name: "Low light", column: "ZLOWLIGHT"),
    Rating(name: "Noise", column: "ZNOISESCORE"),
    Rating(name: "Pleasant camera tilt", column: "ZPLEASANTCAMERATILTSCORE"),
    Rating(name: "Pleasant composition", column: "ZPLEASANTCOMPOSITIONSCORE"),
    Rating(name: "Pleasant lighting", column: "ZPLEASANTLIGHTINGSCORE"),
    Rating(name: "Pleasant pattern", column: "ZPLEASANTPATTERNSCORE"),
    Rating(name: "Pleasant perspective", column: "ZPLEASANTPERSPECTIVESCORE"),
    Rating(name: "Pleasant post-processing", column: "ZPLEASANTPOSTPROCESSINGSCORE"),
    Rating(name: "Pleasant reflections", column: "ZPLEASANTREFLECTIONSSCORE"),
    Rating(name: "Pleasant symmetry", column: "ZPLEASANTSYMMETRYSCORE"),
    Rating(name: "Sharply focused subject", column: "ZSHARPLYFOCUSEDSUBJECTSCORE"),
    Rating(name: "Tastefully blurred", column: "ZTASTEFULLYBLURREDSCORE"),
    Rating(name: "Well-chosen subject", column: "ZWELLCHOSENSUBJECTSCORE"),
    Rating(name: "Well-framed subject", column: "ZWELLFRAMEDSUBJECTSCORE"),
    Rating(name: "Well-timed shot", column: "ZWELLTIMEDSHOTSCORE"),
  ]

  /// 0.47 -> "47"; detailed ratings can be negative.
  static func text(_ v: Double) -> String { let n = Int((v * 100).rounded()); return n < 0 ? "−\(-n)" : String(n) }

  /// The rating of one shot, nil if Photos has not rated it.
  func value(_ x: Shot, _ d: ShotData) -> Double? {
    guard x.rated else { return nil }
    if self == .overall { return x.score }
    guard x.detail >= 0, let i = Self.detailed.firstIndex(of: self) else { return nil }
    return Double(d.details[x.detail * Self.detailed.count + i])
  }
}

/// Everything the Ratings page shows, for one filter and one rating.
struct RatingStats {
  enum Group: String, CaseIterable { case camera = "Camera", lens = "Lens", year = "Year", focal = "Focal length", iso = "ISO", aperture = "Aperture", hour = "Hour" }
  struct Average: Identifiable { let label: String; let count: Int; let value: Double; var id: String { label } }
  static let minimum = 100   // smaller groups are left out: a few photos can swing the average

  var rating = Rating.overall
  var total = 0, rated = 0, average = 0.0, median = 0.0
  var spread: [Bucket] = []
  var averages: [Group: [Average]] = [:], tooSmall: [Group: Int] = [:]
  var highest: [Shot] = [], lowest: [Shot] = []
  var ranked: [Shot] = []   // every photo with scores, lowest first, hidden ones left out

  static func build(_ d: ShotData, _ f: ShotFilter, _ r: Rating) -> RatingStats {
    var s = RatingStats()
    s.rating = r
    let shots = f.apply(d), k = Rating.detailed.count, col = Rating.detailed.firstIndex(of: r)
    s.total = shots.count
    var list: [(x: Shot, v: Double)] = []
    list.reserveCapacity(shots.count)
    for x in shots where x.rated {
      if let col { if x.detail >= 0 { list.append((x, Double(d.details[x.detail * k + col]))) } } else { list.append((x, x.score)) }
    }
    s.rated = list.count
    guard !list.isEmpty else { return s }
    s.average = list.reduce(0) { $0 + $1.v } / Double(list.count)
    s.median = PhotoStats.median(list.map(\.v))

    // Even steps over the range these photos cover, 10 points wide, or 20 when they cover more than 100.
    let values = list.map(\.v), least = values.min()!, most = values.max()!
    let step = most - least > 1 ? 0.2 : 0.1
    let first = Int((least / step + 1e-6).rounded(.down)), last = max(Int((most / step - 1e-6).rounded(.up)), first + 1)
    var n = [Int](repeating: 0, count: last - first)
    for v in values { n[min(max(Int((v / step + 1e-6).rounded(.down)) - first, 0), n.count - 1)] += 1 }
    s.spread = n.enumerated().map { Bucket(label: "\(Rating.text(Double(first + $0) * step)) to \(Rating.text(Double(first + $0 + 1) * step))", count: $1) }

    // Averages. A key is the group's place in its natural order; nil = not recorded.
    func group(_ g: Group, _ key: (Shot) -> Int?, _ label: (Int) -> String) {
      var sum: [Int: (n: Int, v: Double)] = [:]
      for e in list { if let k = key(e.x) { sum[k, default: (0, 0)].n += 1; sum[k]!.v += e.v } }
      let big = sum.filter { $0.value.n >= minimum }
      s.tooSmall[g] = sum.count - big.count
      let rows = big.sorted { $0.key < $1.key }.map { Average(label: label($0.key), count: $0.value.n, value: $0.value.v / Double($0.value.n)) }
      s.averages[g] = g == .camera || g == .lens ? rows.sorted { ($0.value, $1.label) > ($1.value, $0.label) } : rows
    }
    func flat(_ t: String) -> String { t.replacingOccurrences(of: "\n", with: " ") }
    group(.camera, { $0.camera }) { d.cameras[$0].name }
    group(.lens, { $0.lens < 0 ? nil : $0.lens }) { d.lenses[$0] }
    group(.year, { $0.year }) { String($0) }
    group(.focal, { $0.focal35 > 0 ? Scale.focal.index($0.focal35) : nil }) { flat(Scale.focal.labels[$0]) + " mm" }
    group(.iso, { $0.iso > 0 ? Scale.iso.index(Double($0.iso)) : nil }) { Scale.iso.labels[$0] }
    group(.aperture, { $0.aperture > 0 ? Scale.aperture.index($0.aperture) : nil }) { Scale.aperture.labels[$0] }
    group(.hour, { $0.hour }) { "\($0):00" }

    // One per day, so a burst can't fill the list. Hidden photos never appear.
    func pick(_ sorted: [(x: Shot, v: Double)]) -> [Shot] {
      var day: Set<Int> = [], out: [Shot] = []
      for e in sorted where !e.x.hidden && day.insert(e.x.date).inserted { out.append(e.x); if out.count == 18 { break } }
      return out
    }
    let up = list.sorted { ($0.v, $0.x.uuid) < ($1.v, $1.x.uuid) }
    s.highest = pick(up.reversed())
    s.lowest = pick(up)
    s.ranked = up.lazy.map(\.x).filter { !$0.hidden }
    return s
  }
}
