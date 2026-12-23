import SwiftUI
import Charts

struct RatingsView: View {
  @ObservedObject var m: PhotographyModel
  @State private var group = RatingStats.Group.camera
  @State private var showLowest = false
  @State private var preview: Shot?

  var body: some View {
    let s = m.ratings, r = s.rating
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        HStack(alignment: .top) {
          PageHeader(title: "Ratings", subtitle: "The scores Apple Photos stores for your pictures")
          Spacer()
          Button { m.load() } label: { Label(m.loading ? "Reading…" : "Refresh", systemImage: "arrow.clockwise") }.disabled(m.loading).controlSize(.large)
        }
        if let e = m.data?.error {
          message(e)
        } else if let d = m.data {
          if !d.hasRatings { message("This version of macOS stores the ratings differently, so they can't be shown. The other pages still work.") } else {
            Panel {
              HStack(alignment: .top, spacing: 10) {
                Image(systemName: "info.circle").foregroundStyle(.blue).font(.title3)
                Text("Photos scores pictures automatically. Everything here is Apple's own number, times 100, under Apple's own name for it. Apple doesn't explain what the scores mean or how they are worked out.").fixedSize(horizontal: false, vertical: true)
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
            if s.rated > 0 { content(s, r, d) } else {
              Panel { Text(s.total == 0 ? "No photos match this camera and year." : "Photos has no scores for these \(s.total.formatted()) photos.").foregroundStyle(.secondary) }
            }
          }
        } else { ProgressView().frame(maxWidth: .infinity).padding(40) }
      }.padding(24)
    }
    .background(Color(nsColor: .windowBackgroundColor))
    .task { if m.data == nil { m.load() } }
    .sheet(item: $preview) { ShotPreview(x: $0, data: m.data!) }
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
    Panel(title: (low ? "Lowest: " : "Highest: ") + r.name.lowercased(), subtitle: "One per day, hidden photos left out. Click a photo to see all its scores.") {
      Picker("", selection: $showLowest) { Text("Highest").tag(false); Text("Lowest").tag(true) }.pickerStyle(.segmented).labelsHidden().fixedSize()
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 10)], spacing: 10) {
        ForEach(low ? s.lowest : s.highest) { x in
          Button { preview = x } label: {
            VStack(spacing: 4) {
              AssetThumb(uuid: x.uuid, size: 130)
              Text("\(Rating.text(r.value(x, d) ?? 0)) · \(d.cameras[x.camera].name)").font(.caption).lineLimit(1)
              Text(PhotoStats.dateText(x.date)).font(.caption2).foregroundStyle(.secondary)
            }
          }.buttonStyle(.plain)
        }
      }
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
