import Foundation

/// Disk use of a folder tree. macOS can hand over the sizes of many files in one call (getattrlistbulk),
/// which is several times faster than du on a library with 400,000 files.
enum FolderSize {
  /// Total bytes on disk under `root`, plus the bytes under each of `parts` (folders, relative to root).
  static func measure(_ root: String, parts: [String]) -> (total: Int64, parts: [Int64]) {
    var level: [(path: String, part: Int)] = [("", -1)]
    var sums = [Int64](repeating: 0, count: parts.count), total: Int64 = 0
    let lock = NSLock()
    while !level.isEmpty {
      let now = level, workers = min(4, now.count)   // more than 4 is slower: they wait on each other in the file system
      level = []
      DispatchQueue.concurrentPerform(iterations: workers) { w in
        var mine = [Int64](repeating: 0, count: parts.count), all: Int64 = 0, found: [(path: String, part: Int)] = []
        for i in stride(from: w, to: now.count, by: workers) {
          let r = list(root + now[i].path)
          all += r.bytes
          if now[i].part >= 0 { mine[now[i].part] += r.bytes }
          for d in r.dirs {
            let p = now[i].path + "/" + d
            found.append((p, now[i].part >= 0 ? now[i].part : parts.firstIndex(of: String(p.dropFirst())) ?? -1))
          }
        }
        lock.lock(); total += all; for i in mine.indices { sums[i] += mine[i] }; level += found; lock.unlock()
      }
    }
    return (total, sums)
  }

  static func file(_ path: String) -> Int64 { var s = stat(); return lstat(path, &s) == 0 ? Int64(s.st_blocks) * 512 : 0 }

  /// One folder: bytes of the files directly in it, and the names of its subfolders.
  private static func list(_ path: String) -> (bytes: Int64, dirs: [String]) {
    let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    guard fd >= 0 else { return (0, []) }
    defer { close(fd) }
    var want = attrlist()
    want.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
    want.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS) | attrgroup_t(ATTR_CMN_NAME) | attrgroup_t(ATTR_CMN_OBJTYPE)
    want.fileattr = attrgroup_t(ATTR_FILE_ALLOCSIZE)
    let size = 256 * 1024, buf = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 8)
    defer { buf.deallocate() }
    var bytes: Int64 = 0, dirs: [String] = []
    while true {
      let n = getattrlistbulk(fd, &want, buf, size, 0)
      guard n > 0 else { break }
      // Entry layout: length (4), returned attributes (20, file ones at 16), name reference (8), type (4), allocated size (8, files only).
      var e = buf
      for _ in 0..<n {
        if e.loadUnaligned(fromByteOffset: 32, as: UInt32.self) == VDIR.rawValue {
          let name = e + 24 + Int(e.loadUnaligned(fromByteOffset: 24, as: Int32.self))
          dirs.append(String(cString: name.assumingMemoryBound(to: CChar.self)))
        } else if e.loadUnaligned(fromByteOffset: 16, as: UInt32.self) & UInt32(ATTR_FILE_ALLOCSIZE) != 0 {
          bytes += e.loadUnaligned(fromByteOffset: 36, as: Int64.self)
        }
        e += Int(e.loadUnaligned(as: UInt32.self))
      }
    }
    return (bytes, dirs)
  }
}
