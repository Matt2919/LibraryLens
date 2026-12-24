import SwiftUI
import Charts

@MainActor
final class PhotographyModel: ObservableObject {
  @Published var data: ShotData?
  @Published var stats = PhotoStats()
  @Published var loading = false
  @Published var filter = ShotFilter() { didSet { if filter != oldValue { update() } } }
  @Published var ratings = RatingStats()
  @Published var rating = Rating.overall { didSet { if rating != oldValue { update() } } }
  private(set) var years: [Int] = [], cameras: [String] = []
  private var job: Task<Void, Never>?

  func load() {
    guard !loading else { return }
    loading = true
    Task.detached {
      let d = ShotData.load()
      var n: [Int: Int] = [:]
      for s in d.shots { n[s.camera, default: 0] += 1 }
      let cams = n.sorted { $0.value > $1.value }.prefix(25).map { d.cameras[$0.key].name }
      let yrs = Set(d.shots.map(\.year)).sorted(by: >)
      await MainActor.run {
        self.years = yrs; self.cameras = cams; self.data = d; self.loading = false
        self.update()
      }
    }
  }

  private func update() {
    guard let d = data else { return }
    let f = filter, r = rating
    job?.cancel()
    job = Task {
      async let s = Task.detached { PhotoStats.build(d, f) }.value
      async let q = Task.detached { RatingStats.build(d, f, r) }.value
      let (a, b) = await (s, q)
      if !Task.isCancelled { stats = a; ratings = b }
    }
  }
}

struct PhotographyView: View {
  @ObservedObject var m: PhotographyModel
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        HStack(alignment: .top) {
          PageHeader(title: "Photography", subtitle: m.data == nil ? "Reading your shooting data…" : "How you shoot: \(m.stats.count.formatted()) photos with camera info, screenshots and videos left out")
          Spacer()
          Button { m.load() } label: { Label(m.loading ? "Reading…" : "Refresh", systemImage: "arrow.clockwise") }.disabled(m.loading).controlSize(.large)
        }
        if let e = m.data?.error {
          Panel { HStack(spacing: 10) { Image(systemName: "exclamationmark.triangle").foregroundStyle(.red).font(.title2); Text(e) } }
        } else if m.data != nil {
          HStack(spacing: 12) {
            ShotFilterBar(m: m)
            Spacer()
          }
          if m.stats.count > 0 { PhotographyContent(s: m.stats, filter: m.filter) } else {
            Panel { Text("No photos match this camera and year.").foregroundStyle(.secondary) }
          }
        } else { ProgressView().frame(maxWidth: .infinity).padding(40) }
      }.padding(24)
    }
    .background(Color(nsColor: .windowBackgroundColor))
    .task { if m.data == nil { m.load() } }
  }
}

struct PhotographyContent: View {
  let s: PhotoStats; let filter: ShotFilter
  private let colors: [Color] = [.blue, .orange, .teal, .purple, .pink, .green, .gray]

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4), spacing: 12) {
        Tile(icon: "camera.fill", color: .blue, value: s.count.formatted(), label: "Photos")
        Tile(icon: "calendar", color: .teal, value: s.days.formatted(), label: "Days shot", sub: "about \(s.perDay) on each")
        Tile(icon: "flame.fill", color: .orange, value: "\(s.streak) days", label: "Longest streak")
        Tile(icon: "trophy.fill", color: .pink, value: s.busiest?.count.formatted() ?? "–", label: "Busiest day", sub: s.busiest.map { PhotoStats.dateText($0.date) } ?? "")
      }
      lensPanel
      Panel(title: "Settings", subtitle: "Typical shot: \(typical)") {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 24), GridItem(.flexible())], spacing: 20) {
          bars("Focal length (35 mm equivalent)", s.focal, .indigo)
          bars("ISO", s.iso, .orange)
          bars("Aperture", s.aperture, .teal)
          bars("Shutter speed", s.shutter, .purple)
        }
        Text("Each bar covers values up to its label. Photos without the setting recorded are left out.").font(.caption).foregroundStyle(.secondary)
      }
      Panel(title: filter.year == 0 ? "Cameras by year" : "Cameras by month in \(String(filter.year))") {
        Chart(s.usage) { u in
          BarMark(x: .value("Period", u.period), y: .value("Photos", u.count)).foregroundStyle(by: .value("Camera", u.camera))
        }
        .chartForegroundStyleScale(domain: s.usageOrder, range: s.usageOrder.enumerated().map { $1 == "Other" ? Color.gray : colors[$0 % colors.count] })
        .chartLegend(position: .bottom, alignment: .leading, spacing: 10).frame(height: 230)
      }
      Panel(title: "When you shoot", subtitle: "By the camera's own clock") {
        Heatmap(byDate: s.byDate, year: filter.year)
        HStack(alignment: .top, spacing: 24) {
          bars("Hour of day", s.hours.enumerated().map { Bucket(label: String($0), count: $1) }, .blue)
          bars("Day of week", zip(["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"], s.weekdays).map { Bucket(label: $0, count: $1) }, .green)
        }
      }
    }
  }

  var typical: String {
    var p: [String] = []
    if s.medianFocal > 0 { p.append("\(Int(s.medianFocal.rounded())) mm") }
    if s.medianAperture > 0 { p.append(String(format: "f/%.1f", s.medianAperture)) }
    if s.medianShutter > 0 { p.append(PhotoStats.shutterText(s.medianShutter)) }
    if s.medianISO > 0 { p.append("ISO \(s.medianISO)") }
    return p.isEmpty ? "not recorded" : p.joined(separator: " · ") + " (medians)"
  }

  @ViewBuilder var lensPanel: some View {
    if !s.lenses.isEmpty {
      let top = Array(s.lenses.prefix(10)), rated = s.lenses.filter { $0.count >= 100 && $0.score > 0 }.max { $0.score < $1.score }
      Panel(title: "Lenses", subtitle: "Your most used, from \(s.lenses.count) recorded") {
        Chart(top) { l in
          BarMark(x: .value("Photos", l.count), y: .value("Lens", l.name)).foregroundStyle(Color.blue.gradient).cornerRadius(4)
            .annotation(position: .trailing) { Text(l.count.formatted()).font(.caption).foregroundStyle(.secondary) }
        }
        .chartYScale(domain: top.map(\.name)).chartXAxis(.hidden).frame(height: CGFloat(top.count) * 30 + 10)
        if let r = rated { Text("Highest average Photos rating (100+ photos): \(r.name), \(Int((r.score * 100).rounded())) out of 100.").font(.caption).foregroundStyle(.secondary) }
        if s.noLens > 0 { Text("\(s.noLens.formatted()) photos have no lens recorded.").font(.caption).foregroundStyle(.secondary) }
      }
    }
  }

  func bars(_ title: String, _ b: [Bucket], _ color: Color) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(title).font(.callout.weight(.medium))
      Chart(b) { BarMark(x: .value("Range", $0.label), y: .value("Photos", $0.count)).foregroundStyle(color.gradient).cornerRadius(3) }
        .chartXScale(domain: b.map(\.label))
        .chartXAxis {
          AxisMarks(values: b.map(\.label)) { v in
            AxisValueLabel { if let t = v.as(String.self) { Text(t).font(.system(size: 9)).multilineTextAlignment(.center) } }
          }
        }
        .frame(height: 150)
    }.frame(maxWidth: .infinity)
  }
}

/// One year: a day grid, weeks across. All years: a month grid, one row per year.
struct Heatmap: View {
  let byDate: [Int: Int]; let year: Int
  private struct Cell: Identifiable { let id: Int; let col: Int; let row: Int; let count: Int; let help: String }

  private var layout: (cells: [Cell], cols: Int, rows: [String]) {
    if year == 0 {
      var n: [Int: Int] = [:]
      for (k, c) in byDate { n[k / 100, default: 0] += c }
      let years = Set(n.keys.map { $0 / 100 }).sorted(by: >)
      let cells = years.enumerated().flatMap { r, y in (0..<12).map { m -> Cell in
        let c = n[y * 100 + m + 1] ?? 0
        return Cell(id: y * 100 + m, col: m, row: r, count: c, help: "\(PhotoStats.months[m]) \(y): \(c.formatted()) photos")
      } }
      return (cells, 12, years.map(String.init))
    }
    guard let first = PhotoStats.dayNumber(year * 10_000 + 101), let end = PhotoStats.dayNumber((year + 1) * 10_000 + 101) else { return ([], 1, []) }
    let shift = ((first + 4) % 7 + 7) % 7   // weekday of Jan 1, 0 = Sunday
    let cells = (first..<end).map { n -> Cell in
      let p = PhotoStats.utc.dateComponents([.month, .day], from: Date(timeIntervalSince1970: Double(n) * 86400))
      let k = year * 10_000 + p.month! * 100 + p.day!, c = byDate[k] ?? 0, i = n - first + shift
      return Cell(id: k, col: i / 7, row: i % 7, count: c, help: "\(PhotoStats.dateText(k)): \(c.formatted()) photos")
    }
    return (cells, 54, ["Sun", "", "Tue", "", "Thu", "", "Sat"])
  }

  var body: some View {
    let l = layout, peak = Double(max(l.cells.map(\.count).max() ?? 1, 1))
    let h: CGFloat = 14, gap: CGFloat = 2, side: CGFloat = 38, head: CGFloat = 16
    VStack(alignment: .leading, spacing: 6) {
      GeometryReader { g in
        let w = (g.size.width - side) / CGFloat(l.cols)
        ZStack(alignment: .topLeading) {
          ForEach(0..<12, id: \.self) { m in
            let col = year == 0 ? m : l.cells.first { $0.id / 100 % 100 == m + 1 }?.col ?? 0
            Text(PhotoStats.months[m]).font(.system(size: 10)).foregroundStyle(.secondary).offset(x: side + CGFloat(col) * w)
          }
          ForEach(l.rows.indices, id: \.self) { r in
            Text(l.rows[r]).font(.system(size: 10)).foregroundStyle(.secondary).offset(y: head + CGFloat(r) * (h + gap))
          }
          ForEach(l.cells) { c in
            // Log scale: one huge day would otherwise wash out every normal one.
            RoundedRectangle(cornerRadius: 3).fill(c.count == 0 ? Color.primary.opacity(0.06) : Color.green.opacity(0.2 + 0.8 * log(Double(c.count) + 1) / log(peak + 1)))
              .frame(width: max(w - gap, 1), height: h).help(c.help)
              .offset(x: side + CGFloat(c.col) * w, y: head + CGFloat(c.row) * (h + gap))
          }
        }
      }.frame(height: head + CGFloat(l.rows.count) * (h + gap))
      Text("Darker means fewer photos, brighter means more. Point at a square for the count.").font(.caption).foregroundStyle(.secondary)
    }
  }
}

extension Shot: Identifiable {
  var id: String { uuid }
  var settings: [String] {
    [focal35 > 0 ? "\(Int(focal35)) mm" : nil, aperture > 0 ? String(format: "f/%.1f", aperture) : nil,
     shutter > 0 ? PhotoStats.shutterText(shutter) : nil, iso > 0 ? "ISO \(iso)" : nil].compactMap { $0 }
  }
}

struct ShotPreview: View {
  let x: Shot; let data: ShotData
  var showInList: (() -> Void)? = nil
  @Environment(\.dismiss) private var dismiss
  var body: some View {
    VStack(spacing: 12) {
      AssetThumb(uuid: x.uuid, size: 480, fit: true)
      Text(data.cameras[x.camera].name + (x.lens >= 0 ? " · \(data.lenses[x.lens])" : "")).font(.headline)
      Text(([PhotoStats.dateText(x.date)] + x.settings).joined(separator: " · ")).font(.callout).foregroundStyle(.secondary)
      Divider()
      ShotScores(x: x, data: data)
      HStack { if let go = showInList { Button("Show in list") { dismiss(); go() } }; Spacer(); Button("Close") { dismiss() }.keyboardShortcut(.cancelAction) }
    }.padding(20).frame(width: 680).closesOnOutsideClick()
  }
}
