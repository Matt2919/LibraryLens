import SwiftUI
import Charts
import PhotosUI

struct RatingsView: View {
  /// An enlarged photo, with the data its scores are in.
  struct Opened: Identifiable { let x: Shot; let data: ShotData; var lookedUp = false; var id: String { x.uuid } }

  @ObservedObject var m: PhotographyModel
  @State private var group = RatingStats.Group.camera
  @State private var asList = false
  @State private var showLowest = false
  @State private var preview: Opened?
  @State private var picked: PhotosPickerItem?
  @State private var notFound = false
  // The list shows one stretch of the ranking, a page at a time.
  private static let page = 30, thumb: CGFloat = 64, gridThumb: CGFloat = 130
  @State private var shown = 0..<page
  @State private var target: String?      // a looked-up photo to go to
  @State private var marked: String?      // the one last gone to, highlighted
  @State private var listVersion = 0      // a new number starts the list over, scrolled to its top

  var body: some View {
    let s = m.ratings
    Group {
      if asList, s.rated > 0, let d = m.data {
        VStack(alignment: .leading, spacing: 16) { header; list(s, d) }.padding([.horizontal, .top], 24)
      } else {
        ScrollView {
          VStack(alignment: .leading, spacing: 16) {
            header
            if s.rated > 0, let d = m.data { content(s, s.rating, d) }
          }.padding(24)
        }
      }
    }
    .background(Color(nsColor: .windowBackgroundColor))
    .task { if m.data == nil { m.load() } }
    .sheet(item: $preview) { o in ShotPreview(x: o.x, data: o.data, showInList: o.lookedUp && canList(o.x) ? { goTo(o.x) } : nil) }
    .onChange(of: "\(m.rating.id)|\(m.filter.camera)|\(m.filter.year)|\(showLowest)") { if target == nil { restart() } }
    .onReceive(m.$ratings) { place(in: $0) }
    .onChange(of: picked) { if let p = picked { picked = nil; lookUp(p) } }
    .alert("Photo not found", isPresented: $notFound) {} message: { Text("That picture isn't in the Photos library on this Mac yet. If you just added it, give iCloud a moment to sync.") }
  }

  /// Title, buttons, filters, and what to say when there is nothing to show.
  @ViewBuilder var header: some View {
    HStack(alignment: .top) {
      PageHeader(title: "Ratings", subtitle: "The scores Apple Photos stores for your pictures")
      Spacer()
      if m.data?.hasRatings == true, m.data?.error == nil {
        Picker("", selection: $asList) { Text("Overview").tag(false); Text("List").tag(true) }.pickerStyle(.segmented).labelsHidden().fixedSize().controlSize(.large)
        PhotosPicker(selection: $picked, matching: .images, photoLibrary: .shared()) { Label("Look up a photo", systemImage: "magnifyingglass") }.controlSize(.large)
      }
      Button { m.load() } label: { Label(m.loading ? "Reading…" : "Refresh", systemImage: "arrow.clockwise") }.disabled(m.loading).controlSize(.large)
    }
    if let e = m.data?.error {
      message(e)
    } else if let d = m.data {
      if !d.hasRatings { message("This version of macOS stores the ratings differently, so they can't be shown. The other pages still work.") } else {
        if !asList {
          Panel {
            HStack(alignment: .top, spacing: 10) {
              Image(systemName: "info.circle").foregroundStyle(.blue).font(.title3)
              Text("Photos scores pictures automatically. Everything here is Apple's own number, times 100, under Apple's own name for it. Apple doesn't explain what the scores mean or how they are worked out.").fixedSize(horizontal: false, vertical: true)
            }
          }
        }
        HStack(spacing: 12) {
          ShotFilterBar(m: m)
          if d.hasDetails {
            Picker("Rating", selection: $m.rating) {
              Text(Rating.overall.name).tag(Rating.overall)
              Divider()
              ForEach(Rating.detailed) { Text($0.name).tag($0) }
            }.frame(maxWidth: 260)
          }
        }
        if m.ratings.rated == 0 {
          Panel { Text(m.ratings.total == 0 ? "No photos match this camera and year." : "Photos has no scores for these \(m.ratings.total.formatted()) photos.").foregroundStyle(.secondary) }
        }
      }
    } else { ProgressView().frame(maxWidth: .infinity).padding(40) }
  }

  var order: some View {
    Picker("", selection: $showLowest) { Text("Highest").tag(false); Text("Lowest").tag(true) }.pickerStyle(.segmented).labelsHidden().fixedSize()
  }

  func restart(at start: Int = 0) { shown = start..<start + Self.page; listVersion += 1 }

  /// Only photos in the ranking can be shown in it: not screenshots, hidden photos or ones without scores.
  func canList(_ x: Shot) -> Bool { m.data?.shots.contains { $0.uuid == x.uuid && $0.rated && !$0.hidden } ?? false }

  /// Opens the list at one photo, clearing the camera and year filters if they leave it out.
  func goTo(_ x: Shot) {
    target = x.uuid; asList = true
    if m.ratings.ranked.contains(where: { $0.uuid == x.uuid }) { place(in: m.ratings) } else { m.filter = ShotFilter() }
  }

  func place(in s: RatingStats) {
    guard let t = target, let i = s.ranked.firstIndex(where: { $0.uuid == t }) else { return }
    let rank = showLowest ? i : s.ranked.count - 1 - i
    marked = t; target = nil
    restart(at: max(rank - 3, 0))   // a few better ones above it, for context
  }

  /// Photos with scores, best or worst first.
  @ViewBuilder func list(_ s: RatingStats, _ d: ShotData) -> some View {
    let total = s.ranked.count, now = shown.clamped(to: 0..<total)
    let shot = { (i: Int) in s.ranked[showLowest ? i : total - 1 - i] }
    HStack(spacing: 12) {
      order
      Text("\((now.lowerBound + 1).formatted())–\(now.upperBound.formatted()) of \(total.formatted()) by \(s.rating.name.lowercased()), hidden photos left out").font(.callout).foregroundStyle(.secondary).lineLimit(1)
      Spacer()
      if now.lowerBound > 0 { Button("Back to start") { restart() } }
    }
    List {
      if now.lowerBound > 0 { more("Show earlier") { shown = max(now.lowerBound - Self.page, 0)..<now.upperBound } }
      ForEach(now, id: \.self) { i in row(i, shot(i), s, d) }
      if now.upperBound < total { more("Show more") { shown = now.lowerBound..<now.upperBound + Self.page } }
    }
    .id(listVersion)
    .task(id: now.map { shot($0).uuid }) { await Thumbs.preload(now.map { shot($0).uuid }, size: Self.thumb) }   // ready before they scroll into view
    .scrollContentBackground(.hidden).padding(.horizontal, -8)
  }

  func more(_ title: String, _ action: @escaping () -> Void) -> some View {
    Button(title, action: action).controlSize(.large).frame(maxWidth: .infinity).padding(.vertical, 8).listRowSeparator(.hidden)
  }

  func row(_ i: Int, _ x: Shot, _ s: RatingStats, _ d: ShotData) -> some View {
    Button { preview = Opened(x: x, data: d) } label: {
      HStack(spacing: 14) {
        Text((i + 1).formatted()).font(.caption).foregroundStyle(.secondary).monospacedDigit().frame(width: 48, alignment: .trailing)
        AssetThumb(uuid: x.uuid, size: Self.thumb)
        VStack(alignment: .leading, spacing: 3) {
          Text(d.cameras[x.camera].name).lineLimit(1)
          Text(([PhotoStats.dateText(x.date)] + x.settings).joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        Spacer()
        Text(Rating.text(s.rating.value(x, d) ?? 0)).font(.title2.weight(.semibold)).monospacedDigit()
      }.contentShape(Rectangle())
    }.buttonStyle(.plain)
      .listRowBackground(x.uuid == marked ? Color.accentColor.opacity(0.22) : Color.clear)
  }

  /// Photos in iCloud are already in the library on this Mac, so a picked one only has to be looked up. Nothing is imported.
  func lookUp(_ p: PhotosPickerItem) {
    guard let id = p.itemIdentifier?.split(separator: "/").first.map(String.init) else { notFound = true; return }
    Task {
      let d = await Task.detached { ShotData.load(only: id) }.value
      try? await Task.sleep(for: .milliseconds(400))   // the picker has to be gone before another sheet can open
      if let x = d.shots.first { preview = Opened(x: x, data: d, lookedUp: true) } else { notFound = true }
    }
  }

  func message(_ t: String) -> some View {
    Panel { HStack(spacing: 10) { Image(systemName: "exclamationmark.triangle").foregroundStyle(.red).font(.title2); Text(t) } }
  }

  @ViewBuilder func content(_ s: RatingStats, _ r: Rating, _ d: ShotData) -> some View {
    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 12) {
      Tile(icon: "checkmark.seal.fill", color: .blue, value: s.rated.formatted(), label: "Photos with scores", sub: s.total > s.rated ? "\((s.total - s.rated).formatted()) without" : "all of them")
      Tile(icon: "star.fill", color: .orange, value: Rating.text(s.average), label: "Average", sub: r.name)
      Tile(icon: "chart.bar.fill", color: .teal, value: Rating.text(s.median), label: "Middle photo", sub: "half score higher, half lower")
    }
    Panel(title: "Spread", subtitle: r.name) {
      Chart(s.spread) { b in
        BarMark(x: .value("Rating", b.label), y: .value("Photos", b.count)).foregroundStyle(Color.orange.gradient).cornerRadius(3)
          .annotation(position: .top) { Text(b.count.formatted()).font(.caption2).foregroundStyle(.secondary) }
      }
      .chartXScale(domain: s.spread.map(\.label)).frame(height: 200)
    }
    averages(s, r)
    photos(s, r, d)
  }

  @ViewBuilder func averages(_ s: RatingStats, _ r: Rating) -> some View {
    let rows = Array((s.averages[group] ?? []).prefix(24)), small = s.tooSmall[group] ?? 0
    Panel(title: "Average by \(group == .iso ? "ISO" : group.rawValue.lowercased())", subtitle: r.name) {
      Picker("", selection: $group) { ForEach(RatingStats.Group.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented).labelsHidden()
      if rows.isEmpty { Text("No group has \(RatingStats.minimum) photos with scores.").foregroundStyle(.secondary) } else {
        // Room for the labels past the end of the bars, on whichever side of 0 they fall.
        let top = max(rows.map(\.value).max()!, 0), bottom = min(rows.map(\.value).min()!, 0), room = max(top - bottom, 0.01) * 0.35
        Chart(rows) { a in
          BarMark(x: .value("Average", a.value), y: .value(group.rawValue, a.label)).foregroundStyle(Color.blue.gradient).cornerRadius(4)
            .annotation(position: a.value < 0 ? .leading : .trailing) { Text("\(precise(a.value))  ·  \(a.count.formatted())").font(.caption).foregroundStyle(.secondary) }
        }
        .chartYScale(domain: rows.map(\.label)).chartXScale(domain: (bottom < 0 ? bottom - room : 0)...(top > 0 ? top + room : 0)).chartXAxis(.hidden)
        .frame(height: CGFloat(rows.count) * 26 + 10)
      }
      Text("Average rating, then the number of photos." + (rows.contains { $0.value < 0 } ? " Bars to the left are below 0." : "") + (small > 0 ? " \(small) smaller group\(small == 1 ? " is" : "s are") left out (under \(RatingStats.minimum) photos with scores)." : "")).font(.caption).foregroundStyle(.secondary)
    }
  }

  /// One decimal: group averages sit close together.
  func precise(_ v: Double) -> String { String(format: "%.1f", v * 100).replacingOccurrences(of: "-", with: "−") }

  @ViewBuilder func photos(_ s: RatingStats, _ r: Rating, _ d: ShotData) -> some View {
    let low = showLowest
    let ids = ((low ? s.lowest : s.highest) + (low ? s.highest : s.lowest)).map(\.uuid)
    Panel(title: (low ? "Lowest: " : "Highest: ") + r.name.lowercased(), subtitle: "One per day, hidden photos left out. Click a photo to see all its scores, or switch to List for more.") {
      order
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 10)], spacing: 10) {
        ForEach(low ? s.lowest : s.highest) { x in
          Button { preview = Opened(x: x, data: d) } label: {
            VStack(spacing: 4) {
              AssetThumb(uuid: x.uuid, size: Self.gridThumb)
              Text("\(Rating.text(r.value(x, d) ?? 0)) · \(d.cameras[x.camera].name)").font(.caption).lineLimit(1)
              Text(PhotoStats.dateText(x.date)).font(.caption2).foregroundStyle(.secondary)
            }
          }.buttonStyle(.plain)
        }
      }
      .task(id: ids) { await Thumbs.preload(ids, size: Self.gridThumb) }   // the order not shown comes last, so switching is instant
    }
  }
}

/// Camera and year, shared by the Photography and Ratings pages.
struct ShotFilterBar: View {
  @ObservedObject var m: PhotographyModel
  var body: some View {
    Picker("Camera", selection: $m.filter.camera) {
      ForEach(["All cameras", "Cameras", "Phones & tablets", "Drones"], id: \.self) { Text($0 == "Cameras" ? "Cameras only" : $0).tag($0) }
      Divider()
      ForEach(m.cameras, id: \.self) { Text($0).tag($0) }
    }.frame(maxWidth: 280)
    Picker("Year", selection: $m.filter.year) {
      Text("All years").tag(0)
      Divider()
      ForEach(m.years, id: \.self) { Text(String($0)).tag($0) }
    }.frame(maxWidth: 170)
  }
}

/// Every score Photos stores for one picture, under the enlarged photo.
struct ShotScores: View {
  let x: Shot; let data: ShotData
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      if let overall = Rating.overall.value(x, data) {
        row(Rating.overall.name, overall).font(.callout.weight(.semibold))
        if x.detail >= 0 {
          let columns = Array(repeating: GridItem(.flexible(), spacing: 24), count: 3)
          LazyVGrid(columns: columns, spacing: 5) { ForEach(Rating.detailed) { r in row(r.name, r.value(x, data) ?? 0) } }.font(.caption)
        }
        Text("Apple's own scores, times 100.").font(.caption).foregroundStyle(.secondary)
      } else { Text("Photos has no scores for this picture.").foregroundStyle(.secondary) }
    }.frame(maxWidth: .infinity, alignment: .leading)
  }

  func row(_ name: String, _ v: Double) -> some View {
    HStack(spacing: 6) { Text(name).lineLimit(1); Spacer(minLength: 4); Text(Rating.text(v)).monospacedDigit().foregroundStyle(.secondary) }
  }
}
