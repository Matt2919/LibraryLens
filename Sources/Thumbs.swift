import SwiftUI
import Photos

/// Loads library pictures in the background, cut to the exact size shown, and remembers recent ones.
/// Finding and shrinking a picture takes several milliseconds, too long to do while scrolling.
enum Thumbs {
  struct Key: Hashable {
    let uuid: String, pixels: Int, fit: Bool
    init(_ uuid: String, size: CGFloat, fit: Bool = false) { self.uuid = uuid; pixels = Int(size * 2); self.fit = fit }
    var text: NSString { "\(uuid)|\(pixels)|\(fit)" as NSString }
  }

  private static let cache: NSCache<NSString, CGImage> = { let c = NSCache<NSString, CGImage>(); c.totalCostLimit = 150_000_000; return c }()   // bytes
  private static let queue: OperationQueue = { let q = OperationQueue(); q.maxConcurrentOperationCount = 4; q.qualityOfService = .userInitiated; return q }()

  static func cached(_ k: Key) -> CGImage? { cache.object(forKey: k.text) }

  private final class Job: Operation, @unchecked Sendable {
    let key: Key; var image: CGImage?
    init(_ k: Key) { key = k }
    override func main() {   // never called if the job was cancelled first
      image = cached(key) ?? autoreleasepool { read(key) }
      if let image { cache.setObject(image, forKey: key.text, cost: image.bytesPerRow * image.height) }
    }
  }

  /// nil if there is no local copy, or if the view went away before its turn came.
  static func load(_ k: Key) async -> CGImage? {
    if let i = cached(k) { return i }
    let job = Job(k)
    return await withTaskCancellationHandler {
      await withCheckedContinuation { done in
        job.completionBlock = { done.resume(returning: job.image) }
        queue.addOperation(job)
      }
    } onCancel: { job.cancel() }
  }

  /// Puts square thumbnails in the cache, a few at a time so rows on screen don't have to wait behind them.
  static func preload(_ uuids: [String], size: CGFloat) async {
    await withTaskGroup(of: Void.self) { g in
      for (n, u) in uuids.enumerated() {
        if n >= 2 { await g.next() }
        if Task.isCancelled { return }
        g.addTask { _ = await load(Key(u, size: size)) }
      }
    }
  }

  /// Never downloads from iCloud.
  private static func read(_ k: Key) -> CGImage? {
    guard let a = PHAsset.fetchAssets(withLocalIdentifiers: [k.uuid + "/L0/001"], options: nil).firstObject else { return nil }
    let o = PHImageRequestOptions()
    o.isSynchronous = true; o.deliveryMode = .highQualityFormat; o.isNetworkAccessAllowed = false; o.resizeMode = .fast
    var found: CGImage?
    PHImageManager.default().requestImage(for: a, targetSize: CGSize(width: k.pixels, height: k.pixels), contentMode: k.fit ? .aspectFit : .aspectFill, options: o) { image, _ in
      found = image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }
    return found.flatMap { cut($0, k) }
  }

  /// Photos often returns a picture two or three times larger than asked. This also decodes it, so drawing costs nothing extra.
  private static func cut(_ i: CGImage, _ k: Key) -> CGImage? {
    let w = Double(i.width), h = Double(i.height), side = Double(k.pixels)
    let scale = k.fit ? min(side / max(w, h), 1) : side / min(w, h)
    let size = k.fit ? CGSize(width: (w * scale).rounded(), height: (h * scale).rounded()) : CGSize(width: side, height: side)
    let space = i.colorSpace.flatMap { $0.model == .rgb && $0.supportsOutput ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
    guard size.width >= 1, size.height >= 1,
          let c = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0, space: space,
                            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return i }
    c.interpolationQuality = .high
    c.draw(i, in: CGRect(x: (size.width - w * scale) / 2, y: (size.height - h * scale) / 2, width: w * scale, height: h * scale))
    return c.makeImage()
  }
}

/// Picture of a library asset: a square thumbnail, or the whole photo with `fit`.
struct AssetThumb: View {
  let uuid: String
  var size: CGFloat = 56
  var fit = false
  /// What this view shows now. A plain object, so a picture that was already in memory doesn't draw the row twice.
  private final class Held { var key: Thumbs.Key?; var image: CGImage?; var failed = false }
  @State private var held = Held()
  @State private var arrivals = 0   // a new number draws the view again

  var body: some View {
    let k = Thumbs.Key(uuid, size: size, fit: fit), _ = arrivals
    if held.key != k { held.key = k; held.image = Thumbs.cached(k); held.failed = false }
    return ZStack {
      RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.08))
      if let image = held.image {
        Image(decorative: image, scale: 2).resizable().aspectRatio(contentMode: .fit)
      } else if held.failed { Image(systemName: "photo").foregroundStyle(.secondary) } else if fit { ProgressView().controlSize(.small) }
    }
    .frame(width: size, height: fit ? nil : size).frame(maxHeight: fit ? size : nil)
    .clipShape(RoundedRectangle(cornerRadius: 6))
    .task(id: k) {
      if held.key == k, held.image != nil { return }
      let i = await Thumbs.load(k)
      if !Task.isCancelled, held.key == k { held.image = i; held.failed = i == nil; arrivals += 1 }
    }
  }
}
