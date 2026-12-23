import SwiftUI
import Charts
import Photos

@main
struct LibraryLensApp: App {
  init() { if CommandLine.arguments.contains("--selftest") { SelfTest.run() } }
  var body: some Scene {
    WindowGroup("LibraryLens") { RootView().frame(minWidth: 860, minHeight: 620) }
      .defaultSize(width: 1000, height: 740)
  }
}

enum Page: String, CaseIterable, Identifiable {
  case library = "Library", photography = "Photography", ratings = "Ratings", importer = "Import"
  var id: String { rawValue }
  var icon: String { switch self { case .library: "photo.stack"; case .photography: "camera"; case .ratings: "star"; case .importer: "sdcard" } }
}

struct RootView: View {
  @State private var page: Page? = Page(rawValue: UserDefaults.standard.string(forKey: "page") ?? "") ?? .library   // `--args -page Photography` picks the first page
  @StateObject private var report = ReportModel()
  @StateObject private var photography = PhotographyModel()
  @StateObject private var imp = ImportModel()
  var body: some View {
    NavigationSplitView {
      List(Page.allCases, selection: $page) { p in
        HStack {
          Label(p.rawValue, systemImage: p.icon)
          if p == .importer { Spacer(); Text("BETA").font(.system(size: 9, weight: .bold)).padding(.horizontal, 5).padding(.vertical, 1).background(.orange.opacity(0.2), in: Capsule()).foregroundStyle(.orange) }
        }.tag(p)
      }
        .navigationSplitViewColumnWidth(min: 160, ideal: 180, max: 200)
        .safeAreaInset(edge: .top) {
          HStack(spacing: 8) {
            Image(systemName: "camera.aperture").font(.title3).foregroundStyle(.tint)
            Text("LibraryLens").font(.title3.weight(.semibold))
          }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).padding(.top, 6).padding(.bottom, 4)
        }
    } detail: {
      switch page ?? .library {
      case .library: ReportView(m: report)
      case .photography: PhotographyView(m: photography)
      case .ratings: RatingsView(m: photography)
      case .importer: ImportView(m: imp)
      }
    }
    // Read the Photography data ahead of time, once the Library numbers are in.
    .onChange(of: report.numbersReady) { if photography.data == nil { photography.load() } }
  }
}

// MARK: - Building blocks

struct Panel<Content: View>: View {
  var title: String? = nil
  var subtitle: String? = nil
  @ViewBuilder var content: Content
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      if let title {
        VStack(alignment: .leading, spacing: 2) {
          Text(title).font(.headline)
          if let subtitle { Text(subtitle).font(.callout).foregroundStyle(.secondary) }
        }
      }
      content
    }
    .padding(16)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)))
    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.primary.opacity(0.07)))
  }
}

struct Tile: View {
  let icon: String; let color: Color; let value: String; let label: String; var sub: String = ""
  var body: some View {
    HStack(spacing: 12) {
      Image(systemName: icon).font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
        .frame(width: 38, height: 38).background(color.gradient, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
      VStack(alignment: .leading, spacing: 1) {
        Text(value).font(.system(size: 22, weight: .bold, design: .rounded)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
        Text(label).font(.callout).foregroundStyle(.secondary).lineLimit(1)
        if !sub.isEmpty { Text(sub).font(.caption).foregroundStyle(.tertiary).lineLimit(1) }
      }
      Spacer(minLength: 0)
    }
    .padding(14).frame(maxWidth: .infinity, minHeight: 84, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)))
    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.primary.opacity(0.07)))
  }
}

struct Pill: View {
  let text: String; let color: Color
  var body: some View {
    Text(text).font(.caption.weight(.semibold)).foregroundStyle(color)
      .padding(.horizontal, 9).padding(.vertical, 3).background(color.opacity(0.14), in: Capsule())
  }
}

struct SegBar: View {
  let segs: [(String, Int64, Color)]
  var body: some View {
    GeometryReader { g in
      let total = max(Double(segs.reduce(0) { $0 + $1.1 }), 1)
      HStack(spacing: 2) {
        ForEach(segs.indices, id: \.self) { i in
          RoundedRectangle(cornerRadius: 4, style: .continuous).fill(segs[i].2)
            .frame(width: max(3, (g.size.width - CGFloat(segs.count - 1) * 2) * CGFloat(Double(segs[i].1) / total)))
        }
      }
    }.frame(height: 14)
  }
}

struct Legend: View {
  let items: [(String, Int64, Color)]
  var body: some View {
    LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), alignment: .leading)], alignment: .leading, spacing: 8) {
      ForEach(items.indices, id: \.self) { i in
        HStack(spacing: 8) {
          Circle().fill(items[i].2).frame(width: 9, height: 9)
          Text(items[i].0).foregroundStyle(.secondary)
          Spacer(minLength: 4)
          Text(fmt(items[i].1)).monospacedDigit().fontWeight(.medium)
        }.font(.callout).padding(.trailing, 14)
      }
    }
  }
}

struct PageHeader: View {
  let title: String; let subtitle: String
  var body: some View {
    VStack(alignment: .leading, spacing: 3) {
      Text(title).font(.system(size: 28, weight: .bold, design: .rounded))
      Text(subtitle).font(.callout).foregroundStyle(.secondary)
    }
  }
}

// MARK: - Library

@MainActor
final class ReportModel: ObservableObject {
  @Published var r: LibraryReport?
  @Published var loading = false
  @Published var auth = ""
  @Published var updated: Date?
  @Published var history: [BatchLog] = []
  @Published var numbersReady = false   // this launch's own numbers are in (not just the saved ones)
  /// `measure`: also measure the library folders, even if that was done recently.
  func load(measure: Bool = false) {
    guard !loading else { return }
    loading = true
    if r == nil, let old = LibraryReport.cached() { r = old; updated = old.date; history = BatchLog.recent() }
    Task.detached {
      let s = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
      var rep = LibraryReport.build(withFolders: false)
      if let old = await self.r { rep.folders = old.folders; rep.libraryBytes = old.libraryBytes; rep.foldersDate = old.foldersDate }   // keep showing sizes while they are measured again
      let first = rep
      await MainActor.run {
        self.r = first; self.numbersReady = true; self.loading = first.error == nil; self.updated = Date(); self.history = BatchLog.recent()
        self.auth = s == .authorized ? "Full access" : (s == .limited ? "Limited" : "Not allowed")
      }
      guard first.error == nil else { return }
      if !measure, let d = first.foldersDate, Date().timeIntervalSince(d) < 6 * 3600 {   // seconds of disk work, and they change slowly
        await MainActor.run { self.loading = false; self.r?.save() }
        return
      }
      let (folders, pkg) = LibraryReport.folderSizes()
      await MainActor.run { self.r?.folders = folders; self.r?.libraryBytes = pkg; self.r?.foldersDate = Date(); self.loading = false; self.r?.save() }
    }
  }
}

struct ReportView: View {
  @ObservedObject var m: ReportModel
  private let palette: [Color] = [.indigo, .purple, .pink, .orange, .teal, .mint, .gray]
  @State private var devMode = DevMode.count
  @State private var preview: StuckFile?
  @State private var stuckOpen = false
  enum DevMode: String, CaseIterable { case count = "Photos & videos", storage = "Storage" }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        HStack(alignment: .top) {
          PageHeader(title: "Library", subtitle: m.updated.map { "Updated \($0.formatted(date: Calendar.current.isDateInToday($0) ? .omitted : .abbreviated, time: .shortened)) · \(m.loading ? "checking for changes…" : "read-only")" } ?? "Reading your Photos library…")
          Spacer()
          Button { m.load(measure: true) } label: { Label(m.loading ? "Reading…" : "Refresh", systemImage: "arrow.clockwise") }
            .disabled(m.loading).controlSize(.large)
        }
        if let r = m.r {
          if let e = r.error {
            Panel { HStack(spacing: 10) { Image(systemName: "lock.trianglebadge.exclamationmark").foregroundStyle(.red).font(.title2); Text(e) } }
          } else { content(r) }
        } else if m.loading { ProgressView().frame(maxWidth: .infinity).padding(40) }
      }.padding(24)
    }
    .background(Color(nsColor: .windowBackgroundColor))
    .sheet(item: $preview) { StuckPreview(f: $0) }
    .task { if m.r == nil { m.load() } }
  }

  @ViewBuilder func content(_ r: LibraryReport) -> some View {
    let cols = Array(repeating: GridItem(.flexible(), spacing: 12), count: 4)
    LazyVGrid(columns: cols, spacing: 12) {
      Tile(icon: "photo.fill", color: .blue, value: r.photos.formatted(), label: "Photos", sub: r.hidden > 0 ? "\(r.hidden) hidden" : "")
      Tile(icon: "video.fill", color: .purple, value: r.videos.formatted(), label: "Videos")
      Tile(icon: "icloud.fill", color: .cyan, value: fmt(r.iCloudBytes), label: "In iCloud", sub: "uploaded originals")
      Tile(icon: "internaldrive.fill", color: .orange, value: fmt(r.localOriginalBytes), label: "On this Mac", sub: r.looksOptimized ? "originals · Optimize on" : "originals · downloaded")
    }

    HStack(alignment: .top, spacing: 12) {
      Panel(title: "Disk", subtitle: "\(fmt(r.diskFree)) free of \(fmt(r.diskTotal))") {
        SegBar(segs: [("Used", max(r.diskTotal - r.diskFree, 0), .blue), ("Free", r.diskFree, Color.gray.opacity(0.25))])
        HStack { Text("Free incl. purgeable").foregroundStyle(.secondary); Spacer(); Text(fmt(r.diskFreeImportant)).fontWeight(.medium).monospacedDigit() }.font(.callout)
        Text("The importer sizes batches from the purgeable-inclusive figure.").font(.caption).foregroundStyle(.tertiary)
        Spacer(minLength: 0)
      }.frame(maxHeight: .infinity)
      Panel(title: "Sync health", subtitle: "What iCloud still owes or can free") {
        health("arrow.up.circle.fill", .orange, "Uploading now (last 2 days)", "\(r.waitingUploadCount) files · \(fmt(r.waitingUploadBytes))", r.waitingUploadCount > 0)
        let shared = r.neverUploaded.filter(\.sharedWithYou), other = r.neverUploaded.filter { !$0.sharedWithYou }
        health("message.fill", .gray, "Shared with You (not uploaded)", "\(shared.count) photos · \(fmt(shared.reduce(0) { $0 + $1.bytes }))", false)
        health("icloud.slash.fill", .yellow, "Never uploaded (other)", "\(other.count) photos · \(fmt(other.reduce(0) { $0 + $1.bytes }))", !other.isEmpty)
        health("checkmark.icloud.fill", .green, "Uploaded, still on disk", fmt(r.uploadedButLocalBytes), false)
        health("questionmark.circle.fill", .gray, "Stale records", "\(r.unavailableCount)", false)
        health("calendar.badge.exclamationmark", .red, "Dated in the future", "\(r.futureDated)", r.futureDated > 0)
      }.frame(maxHeight: .infinity)
    }.fixedSize(horizontal: false, vertical: true)

    stuckPanel(r)
    historyPanel()
    devicesPanel(r)
    makeupPanel(r)

    Panel(title: "Library package", subtitle: r.folders.isEmpty ? "Measuring folders…" : "\(fmt(r.libraryBytes)) on disk, mostly caches Photos keeps for fast browsing" + (r.foldersDate.map { ". Measured \($0.formatted(.relative(presentation: .named)))" } ?? "")) {
      if r.folders.isEmpty { ProgressView().controlSize(.small) }
      let named = r.folders.map { ($0.name, $0.value) }
      let other = max(r.libraryBytes - named.reduce(0) { $0 + $1.1 }, 0)
      let items: [(String, Int64, Color)] = named.enumerated().map { ($1.0, $1.1, palette[$0 % palette.count]) } + [("Other", other, Color.gray.opacity(0.5))]
      if !r.folders.isEmpty { SegBar(segs: items); Legend(items: items) }
    }

    Panel(title: "Photos by year") {
      let data = r.byYear.reversed().map { YearCount(year: $0.name, count: Int($0.value)) }
      Chart(data) { d in
        BarMark(x: .value("Year", d.year), y: .value("Photos", d.count))
          .foregroundStyle(Int(d.year) ?? 0 > Calendar.current.component(.year, from: Date()) ? Color.red.gradient : Color.blue.gradient)
          .cornerRadius(4)
      }.frame(height: 190)
      if r.futureDated > 0 {
        Text("Red bars are dates in the future, usually a camera with its clock set wrong. Fix in Photos: select them, then Image → Adjust Date and Time.").font(.caption).foregroundStyle(.secondary)
      }
    }
    HStack(spacing: 6) {
      Image(systemName: "lock.shield").foregroundStyle(.secondary)
      Text("Photos access: \(m.auth). LibraryLens only reads here; nothing on this page changes your library.").font(.caption).foregroundStyle(.secondary)
    }
  }

  func catColor(_ c: String) -> Color { ["Phones & tablets": .blue, "Cameras": .orange, "Drones": .teal, "Other": .gray][c] ?? .gray }

  @ViewBuilder func stuckPanel(_ r: LibraryReport) -> some View {
    if !r.neverUploaded.isEmpty {
      Panel {
        DisclosureGroup(isExpanded: $stuckOpen) {
          VStack(spacing: 0) {
            ForEach(r.neverUploaded) { f in
              HStack(spacing: 10) {
                Button { preview = f } label: { AssetThumb(uuid: f.id, size: 52) }.buttonStyle(.plain).help("Click to enlarge")
                VStack(alignment: .leading, spacing: 2) {
                  HStack(spacing: 6) {
                    Text(f.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    Pill(text: f.sharedWithYou ? "Shared with You" : "Never uploaded", color: f.sharedWithYou ? .gray : .orange)
                  }
                  Text("\(f.device) · taken \(f.created.formatted(date: .abbreviated, time: .omitted)) · \(fmt(f.bytes))").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button { PhotoActions.open(f) } label: { Label("Open", systemImage: "arrow.up.forward.app") }.disabled(!f.exists).help("Opens a copy in your default viewer")
                Button { PhotoActions.reveal(f) } label: { Label("Show in Finder", systemImage: "folder") }.disabled(!f.exists).help("Reveal the file inside the Photos library")
              }.font(.callout).padding(.vertical, 6)
              Divider()
            }
          }.padding(.top, 8)
        } label: {
          VStack(alignment: .leading, spacing: 2) {
            Text("Not in iCloud Photos").font(.headline)
            Text("\(r.neverUploaded.filter(\.sharedWithYou).count) from Shared with You (Messages copies Photos doesn't upload) and \(r.neverUploaded.filter { !$0.sharedWithYou }.count) never uploaded. Click to \(stuckOpen ? "hide" : "see") them.").font(.callout).foregroundStyle(.secondary)
          }.contentShape(Rectangle()).onTapGesture { withAnimation { stuckOpen.toggle() } }
        }
      }
    }
  }

  @ViewBuilder func historyPanel() -> some View {
    if !m.history.isEmpty {
      Panel(title: "Import history", subtitle: "Free space seen during each batch, to learn how low it can safely go") {
        ForEach(m.history) { b in
          HStack(spacing: 10) {
            Image(systemName: b.stalled ? "exclamationmark.triangle.fill" : "checkmark.circle.fill").foregroundStyle(b.stalled ? .orange : .green)
            Text(b.time.formatted(date: .abbreviated, time: .shortened)).frame(width: 150, alignment: .leading)
            Text("\(b.items) items · \(fmt(b.bytes))").frame(width: 150, alignment: .leading)
            Text("upload \(b.uploadSeconds) s").foregroundStyle(.secondary).frame(width: 100, alignment: .leading)
            Spacer()
            Text("lowest free \(fmt(b.minFree))").monospacedDigit().fontWeight(.medium)
          }.font(.callout)
        }
        if let low = m.history.map(\.minFree).min() { Text("Lowest free space across these batches: \(fmt(low)). Uploads that took over 30 min are flagged.").font(.caption).foregroundStyle(.secondary) }
      }
    }
  }

  @ViewBuilder func devicesPanel(_ r: LibraryReport) -> some View {
    let byCount = devMode == .count
    let sorted = r.devices.sorted { byCount ? $0.count > $1.count : $0.bytes > $1.bytes }
    let top = Array(sorted.prefix(10))
    let rest = sorted.dropFirst(10)
    let cats = Dictionary(grouping: r.devices, by: \.category).map { (c, v) in (c, byCount ? Int64(v.reduce(0) { $0 + $1.count }) : v.reduce(0) { $0 + $1.bytes }) }.sorted { $0.1 > $1.1 }
    Panel(title: "Devices", subtitle: "Where your \(byCount ? "photos and videos" : "originals") came from, by camera make and model") {
      Picker("", selection: $devMode) { ForEach(DevMode.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 280)
      SegBar(segs: cats.map { ($0.0, $0.1, catColor($0.0)) })
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), alignment: .leading)], alignment: .leading, spacing: 8) {
        ForEach(cats, id: \.0) { c in
          HStack(spacing: 8) { Circle().fill(catColor(c.0)).frame(width: 9, height: 9); Text(c.0).foregroundStyle(.secondary); Spacer(minLength: 4)
            Text(byCount ? c.1.formatted() : fmt(c.1)).monospacedDigit().fontWeight(.medium) }.font(.callout).padding(.trailing, 14)
        }
      }
      Chart(top) { d in
        BarMark(x: .value("Value", byCount ? Double(d.count) : Double(d.bytes) / 1e9), y: .value("Device", d.name))
          .foregroundStyle(catColor(d.category).gradient).cornerRadius(4)
          .annotation(position: .trailing) { Text(byCount ? d.count.formatted() : fmt(d.bytes)).font(.caption).foregroundStyle(.secondary) }
      }
      .chartYScale(domain: top.map(\.name))
      .chartXAxis(.hidden)
      .frame(height: CGFloat(top.count) * 30 + 10)
      if !rest.isEmpty {
        Text("+ \(rest.count) more devices, \(byCount ? rest.reduce(0) { $0 + $1.count }.formatted() + " items" : fmt(rest.reduce(0) { $0 + $1.bytes }))").font(.caption).foregroundStyle(.secondary)
      }
    }
  }

  @ViewBuilder func makeupPanel(_ r: LibraryReport) -> some View {
    let m = r.makeup
    let items: [(String, String, String, Color)] = [
      ("livephoto", "Live Photos", m.live.formatted(), .yellow), ("camera.viewfinder", "Screenshots", m.screenshots.formatted(), .gray),
      ("camera.aperture", "RAW files", m.raw.formatted(), .orange), ("pano", "Panoramas", m.panoramas.formatted(), .teal),
      ("heart.fill", "Favorites", m.favorites.formatted(), .pink), ("slider.horizontal.3", "Edited", m.edited.formatted(), .purple),
      ("location.fill", "With location", m.located.formatted(), .blue), ("clock.fill", "Video length", String(format: "%.0f hours", m.videoHours), .indigo),
    ]
    Panel(title: "Library makeup") {
      LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4), spacing: 14) {
        ForEach(items.indices, id: \.self) { i in
          HStack(spacing: 10) {
            Image(systemName: items[i].0).foregroundStyle(items[i].3).frame(width: 22)
            VStack(alignment: .leading, spacing: 0) {
              Text(items[i].2).font(.system(size: 17, weight: .semibold, design: .rounded)).monospacedDigit()
              Text(items[i].1).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
          }
        }
      }
    }
  }

  func health(_ icon: String, _ color: Color, _ label: String, _ value: String, _ warn: Bool) -> some View {
    HStack(spacing: 10) {
      Image(systemName: icon).foregroundStyle(color).frame(width: 20)
      Text(label)
      Spacer()
      Text(value).monospacedDigit().fontWeight(.medium).foregroundStyle(warn ? color : .primary)
    }.font(.callout)
  }
}

/// Thumbnail of a library asset, loaded through PhotoKit (never downloads from iCloud).
struct AssetThumb: View {
  let uuid: String
  var size: CGFloat = 56
  var fit = false
  @State private var img: NSImage?
  @State private var missing = false
  var body: some View {
    ZStack {
      RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.08))
      if let img { Image(nsImage: img).resizable().aspectRatio(contentMode: fit ? .fit : .fill).allowsHitTesting(false) } else if missing { Image(systemName: "photo").foregroundStyle(.secondary) } else { ProgressView().controlSize(.small) }
    }
    .frame(width: size, height: fit ? nil : size).frame(maxHeight: fit ? size : nil)
    .clipShape(RoundedRectangle(cornerRadius: 6))
    .contentShape(Rectangle())   // clipping hides the cropped part of a photo, but it would still take clicks meant for its neighbors
    .task(id: uuid) { load() }
  }
  func load() {
    guard let a = PHAsset.fetchAssets(withLocalIdentifiers: [uuid + "/L0/001"], options: nil).firstObject else { missing = true; return }
    let o = PHImageRequestOptions(); o.deliveryMode = .highQualityFormat; o.isNetworkAccessAllowed = false; o.resizeMode = .fast
    let px = size * 2
    PHImageManager.default().requestImage(for: a, targetSize: CGSize(width: px, height: px), contentMode: fit ? .aspectFit : .aspectFill, options: o) { image, _ in
      DispatchQueue.main.async { if let image { img = image } else { missing = true } }
    }
  }
}

enum PhotoActions {
  /// Opens a COPY in the default viewer, so nothing can be saved over the library original.
  static func open(_ f: StuckFile) {
    guard f.exists else { return }
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("LibraryLensPreview", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let copy = dir.appendingPathComponent(f.name)
    try? FileManager.default.removeItem(at: copy)
    guard (try? FileManager.default.copyItem(at: f.url, to: copy)) != nil else { return }
    NSWorkspace.shared.open(copy)
  }
  static func reveal(_ f: StuckFile) { if f.exists { NSWorkspace.shared.activateFileViewerSelecting([f.url]) } }
}

struct StuckPreview: View {
  let f: StuckFile
  @Environment(\.dismiss) private var dismiss
  var body: some View {
    VStack(spacing: 12) {
      AssetThumb(uuid: f.id, size: 620, fit: true)
      Text(f.name).font(.headline).textSelection(.enabled)
      Text("\(f.device) · taken \(f.created.formatted(date: .long, time: .shortened)) · \(fmt(f.bytes))").font(.callout).foregroundStyle(.secondary)
      HStack {
        Button { PhotoActions.open(f) } label: { Label("Open", systemImage: "arrow.up.forward.app") }.disabled(!f.exists)
        Button { PhotoActions.reveal(f) } label: { Label("Show in Finder", systemImage: "folder") }.disabled(!f.exists)
        Spacer()
        Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
      }
    }.padding(20).frame(width: 680)
  }
}

struct YearCount: Identifiable { let year: String; let count: Int; var id: String { year } }

// MARK: - Import

struct ImportView: View {
  @ObservedObject var m: ImportModel
  @State private var confirm = false
  @State private var filter = Filter.all
  enum Filter: String, CaseIterable { case all = "All", new = "New", already = "In library", other = "Needs a look" }

  var shown: [CardItem] {
    switch filter {
    case .all: return m.items
    case .new: return m.items.filter { $0.status == .new }
    case .already: return m.items.filter { $0.status == .already }
    case .other: return m.items.filter { $0.status == .uncertain || $0.status == .ledger }
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      PageHeader(title: "Import (beta)", subtitle: "Copy new photos from an SD card into Photos, in batches that never fill your disk.")
      HStack(alignment: .top, spacing: 8) {
        Image(systemName: "flask.fill").foregroundStyle(.orange)
        Text("Experimental. The importer is not reliable yet: duplicate detection can miss, and Photos decides when to free space, so this cannot reduce disk use. Check results in Photos. The Library tab is the stable part of LibraryLens.").font(.callout)
      }.padding(10).frame(maxWidth: .infinity, alignment: .leading).background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))

      Panel {
        HStack(spacing: 12) {
          Image(systemName: "sdcard.fill").font(.title2).foregroundStyle(.tint)
          Picker("Card", selection: $m.selected) {
            if m.volumes.isEmpty { Text("No card with a DCIM folder found").tag(URL?.none) }
            ForEach(m.volumes, id: \.self) { Text($0.lastPathComponent).tag(URL?.some($0)) }
          }.labelsHidden().frame(maxWidth: 320)
          Button { m.refreshVolumes() } label: { Image(systemName: "arrow.clockwise") }.help("Look for cards again")
          Spacer()
          Button { m.scan() } label: { Label(m.scanning ? "Scanning…" : "Scan card", systemImage: "magnifyingglass") }
            .buttonStyle(.borderedProminent).controlSize(.large).disabled(m.selected == nil || m.scanning || m.running)
        }
        if !m.items.isEmpty || m.scanning { Divider() }
        if m.scanning { ProgressView().controlSize(.small) }
        Text(m.status).font(.callout).foregroundStyle(.secondary)
      }

      if !m.items.isEmpty {
        let cols = [GridItem(.adaptive(minimum: 170), spacing: 12)]
        LazyVGrid(columns: cols, spacing: 12) {
          Tile(icon: "plus.circle.fill", color: .green, value: "\(m.count(.new))", label: "New", sub: fmt(m.items.filter { $0.status == .new }.reduce(0) { $0 + $1.bytes }))
          Tile(icon: "checkmark.circle.fill", color: .blue, value: "\(m.count(.already))", label: "Already in library")
          Tile(icon: "clock.arrow.circlepath", color: .gray, value: "\(m.count(.ledger))", label: "Imported before")
          Tile(icon: "questionmark.circle.fill", color: .orange, value: "\(m.count(.uncertain))", label: "Needs a look")
        }

        Panel {
          Picker("", selection: $filter) { ForEach(Filter.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
            .pickerStyle(.segmented).labelsHidden()
          List(shown) { it in row(it) }.listStyle(.plain).frame(minHeight: 150)
        }.frame(maxHeight: .infinity)

        Panel {
          HStack(alignment: .center, spacing: 18) {
            VStack(alignment: .leading, spacing: 2) {
              Text("Space guard").font(.headline)
              Text("Each batch stays within free space minus the reserve.").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            gb("Keep free", $m.floorGB)
            gb("Max batch", $m.maxBatchGB)
            if m.running {
              Button(role: .destructive) { m.stop() } label: { Label("Stop", systemImage: "stop.fill") }.controlSize(.large)
            } else {
              Button { confirm = true } label: { Label("Import \(m.count(.new)) new", systemImage: "square.and.arrow.down") }
                .buttonStyle(.borderedProminent).controlSize(.large).disabled(m.count(.new) == 0 || m.scanning)
            }
          }
          if m.running || m.doneBytes > 0 {
            ProgressView(value: Double(m.doneBytes), total: Double(max(m.totalBytes, 1)))
            Text("\(fmt(m.doneBytes)) of \(fmt(m.totalBytes)) uploaded" + (m.minFreeRun == .max ? "" : " · lowest free space this run: \(fmt(m.minFreeRun))")).font(.caption).foregroundStyle(.secondary)
          }
          if !m.log.isEmpty {
            DisclosureGroup("Activity log") {
              ScrollView { Text(m.log.joined(separator: "\n")).font(.system(.caption, design: .monospaced)).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled) }.frame(height: 90)
            }.font(.callout)
          }
        }
      } else { Spacer() }
    }
    .padding(24)
    .background(Color(nsColor: .windowBackgroundColor))
    .onAppear { m.refreshVolumes() }
    .alert("Import \(m.count(.new)) new items?", isPresented: $confirm) {
      Button("Import") { m.start() }
      Button("Cancel", role: .cancel) {}
    } message: { Text("They're copied into your Photos library in batches, each waiting for its iCloud upload. Nothing on the card is changed or deleted.") }
  }

  func gb(_ label: String, _ v: Binding<Double>) -> some View {
    HStack(spacing: 6) {
      Text(label).font(.callout).foregroundStyle(.secondary)
      TextField("", value: v, format: .number).textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).frame(width: 52)
      Text("GB").font(.callout).foregroundStyle(.secondary)
    }
  }

  func row(_ it: CardItem) -> some View {
    let isVideo = it.files.contains { Card.videoExt.contains($0.ext) }
    let color: Color = it.status == .new ? .green : (it.status == .uncertain ? .orange : (it.status == .already ? .blue : .gray))
    return HStack(spacing: 12) {
      Image(systemName: isVideo ? "video.fill" : "photo.fill").foregroundStyle(.secondary).frame(width: 20)
      VStack(alignment: .leading, spacing: 2) {
        Text(it.stem).fontWeight(.medium)
        if !it.note.isEmpty { Text(it.note).font(.caption).foregroundStyle(.secondary) }
      }
      Spacer()
      HStack(spacing: 4) { ForEach(it.files.map { $0.ext.uppercased() }.sorted(), id: \.self) { Text($0).font(.caption2.weight(.semibold)).padding(.horizontal, 6).padding(.vertical, 2).background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 4)) } }
      Text(fmt(it.bytes)).monospacedDigit().foregroundStyle(.secondary).frame(width: 74, alignment: .trailing)
      Pill(text: it.status.rawValue, color: color).frame(width: 130, alignment: .trailing)
    }.padding(.vertical, 3)
  }
}
