import Foundation
import Darwin
import CryptoKit

let fm = FileManager.default
let home = fm.homeDirectoryForCurrentUser
let support = home.appendingPathComponent("Library/Application Support/CloudShelf")
let cloudRoot = home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
let GiB: Int64 = 1 << 30
let MiB: Int64 = 1 << 20
func bytes(_ n: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
}
struct Problem: LocalizedError {
    let errorDescription: String?
    init(_ description: String) { errorDescription = description }
}
extension URL {
    var short: String { (path as NSString).abbreviatingWithTildeInPath }
    func under(_ root: URL) -> Bool {
        path == root.path || path.hasPrefix(root.path + "/")
    }
    func child(_ name: String) -> URL { appendingPathComponent(name, isDirectory: false) }
}
func directory(_ url: URL) throws {
    try fm.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
}
func info(_ url: URL) throws -> stat {
    var s = stat()
    guard lstat(url.path, &s) == 0 else { let code = errno; throw Problem("\(url.lastPathComponent) • \(String(cString: strerror(code)))") }
    return s
}
extension stat {
    var folder: Bool { st_mode & S_IFMT == S_IFDIR }
    var regular: Bool { st_mode & S_IFMT == S_IFREG }
    var placeholder: Bool { st_flags & UInt32(SF_DATALESS) != 0 }
    var modified: Date { Date(timeIntervalSince1970: Double(st_mtimespec.tv_sec) + Double(st_mtimespec.tv_nsec) * 1e-9) }
    var allocated: Int64 { st_blocks * 512 }
    var identity: String { "\(st_dev)-\(st_ino)-\(st_size)-\(st_mtimespec.tv_sec)-\(st_mtimespec.tv_nsec)-\(st_mode)" }
}
func exclusiveMove(_ from: URL, _ to: URL) throws {
    guard renamex_np(from.path, to.path, UInt32(RENAME_EXCL)) == 0 else {
        let code = errno
        throw Problem("Can't move to \(to.short) • \(String(cString: strerror(code))). Existing items are never replaced.")
    }
}

struct Item: Identifiable, Hashable {
    let url: URL
    var size: Int64
    let modified: Date
    let isFolder: Bool
    let fingerprint: String
    var id: String { url.path }
    var name: String { url.lastPathComponent }
    var isJunk: Bool { Policy.junkRoots.contains { url.under($0) } }
    var installer: Bool { !isFolder && ["pkg","dmg","xip","iso"].contains(url.pathExtension.lowercased()) }
    init(_ url: URL, _ s: stat) {
        self.url = url
        size = s.allocated
        modified = s.modified
        isFolder = s.folder
        fingerprint = s.identity
    }
}

enum Policy {
    static let junkRoots = ["Library/Caches", "Library/Logs"].map { home.child($0) }
    static let roots = ["Downloads","Movies","Music","Pictures","Documents","Desktop","Public","Applications"].map { home.child($0) }
    static let protected = ["Library", "Applications", ".Trash", "Dropbox", "OneDrive", "Google Drive"].map { home.child($0) }
    static let packages: Set<String> = ["app","bundle","photoslibrary","photolibrary","musiclibrary","framework","sparsebundle","vmwarevm","pvm","xcodeproj","xcworkspace","playground","fcpbundle","imovielibrary","lrcat","logicx","pages","key","numbers","rtfd"]
    static func cloud(_ u: URL) -> Bool {
        (try? u.resourceValues(forKeys: [.isUbiquitousItemKey]).isUbiquitousItem) == true
    }
    static func checkPath(_ u: URL, allowJunk: Bool = false, root: Bool = false) throws {
        let junk = allowJunk && junkRoots.contains { u.under($0) }
        let relative = u.pathComponents.dropFirst(home.pathComponents.count)
        guard u.under(home), u != home, u.path == u.standardizedFileURL.path,
              u.path == u.resolvingSymlinksInPath().path,
              (junk || (!protected.contains { u.under($0) } && !relative.contains { $0.hasPrefix(".") || packages.contains(($0 as NSString).pathExtension.lowercased()) })),
              root || !(roots + junkRoots).contains(where: { u.path == $0.path }),
              !cloud(u), !cloud(u.deletingLastPathComponent()) else {
            throw Problem("Protected location. Choose local personal files outside synced folders, app bundles and system libraries.")
        }
    }
    static func current(_ item: Item, allowJunk: Bool = false) throws {
        try checkPath(item.url, allowJunk: allowJunk)
        let s = try info(item.url)
        guard s.identity == item.fingerprint, !s.placeholder, s.regular || s.folder else {
            throw Problem("\(item.name) changed or is online-only. Scan again.")
        }
    }
    static func unique(_ items: [Item]) -> [Item] {
        var seen = Set<String>()
        return items.sorted { $0.id.count < $1.id.count }.filter { item in
            var p = item.url.deletingLastPathComponent()
            while p.path != "/" && !p.path.isEmpty {
                if seen.contains(p.path) { return false }
                p.deleteLastPathComponent()
            }
            return seen.insert(item.id).inserted
        }
    }
}

struct Scan {
    var locations: [Item] = []
    var children: [Item] = []
    var large: [Item] = []
    var skipped = 0
    var failures: [String] = []
    var cacheSize: Int64 { locations.filter { $0.isJunk }.reduce(0) { $0 + $1.size } }
}
final class Scanner {
    private var result = Scan()
    private var seen = Set<ino_t>()
    private let cancelled: () -> Bool
    init(cancelled: @escaping () -> Bool = { false }) { self.cancelled = cancelled }

    func run(_ urls: [URL]) -> Scan {
        for root in urls where !cancelled() {
            do {
                try Policy.checkPath(root, allowJunk: true, root: true)
                let s = try info(root)
                guard s.folder, !s.placeholder else { throw Problem("Not a local directory") }
                var item = Item(root, s)
                item.size = walk(root, level: 0, junk: item.isJunk, device: s.st_dev)
                result.locations.append(item)
            } catch { result.failures.append("\(root.short) • \(error.localizedDescription)") }
        }
        result.large.sort { $0.size > $1.size }
        result.large = Array(result.large.prefix(3000))
        result.children.sort { $0.size > $1.size }
        result.locations.sort { $0.size > $1.size }
        return result
    }

    // A separate read-only pass. Never hand these entries to backup or cleanup.
    func measure(_ root: URL) -> Scan {
        do {
            let s = try info(root)
            guard s.folder && !s.placeholder else { throw Problem("Unavailable") }
            var item = Item(root,s)
            item.size = walk(root,level:0,junk:true,device:s.st_dev)
            result.locations = [item]
        } catch { result.failures.append(root.short) }
        result.children.sort { $0.size > $1.size }
        return result
    }

    private func walk(_ url: URL, level: Int, junk: Bool, device: dev_t) -> Int64 {
        guard level < 120, !cancelled() else { result.skipped += 1; return 0 }
        guard let names = try? fm.contentsOfDirectory(atPath: url.path) else {
            result.skipped += 1
            if level == 0 { result.failures.append("Can't read \(url.short). Allow access in Privacy & Security.") }
            return 0
        }
        var total: Int64 = 0
        for name in names {
            if cancelled() { break }
            autoreleasepool {
                let u = url.child(name)
                guard let s = try? info(u), s.regular || s.folder, !s.placeholder, s.st_dev == device else {
                    result.skipped += 1
                    return
                }
                if s.regular && s.st_nlink > 1 && !seen.insert(s.st_ino).inserted { return }
                var item = Item(u, s)
                let hidden = name.hasPrefix(".") || (s.folder && Policy.packages.contains(u.pathExtension.lowercased()))
                if s.folder { item.size = walk(u, level: level+1, junk: junk || hidden, device: device) }
                total += item.size
                if level == 0 && !name.hasPrefix(".") { result.children.append(item) }
                if !junk && !hidden && s.regular && (item.size >= 10 * MiB || item.installer) {
                    result.large.append(item)
                    if result.large.count > 6000 {
                        result.large = Array(result.large.sorted { $0.size > $1.size }.prefix(3000))
                    }
                }
            }
        }
        return total
    }
}

struct Digest: Hashable, Codable {
    let sha256: String
    let length: Int64
    static func file(_ url: URL) throws -> Digest {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw Problem("Can't read \(url.short).") }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var before = stat()
        guard fstat(fd,&before) == 0, before.regular, !before.placeholder else {
            throw Problem("Expected a downloaded regular file at \(url.short).")
        }
        var hash = SHA256()
        var count: Int64 = 0
        while let data = try autoreleasepool(invoking: { try handle.read(upToCount: 1024 * 1024) }), !data.isEmpty {
            hash.update(data: data)
            count += Int64(data.count)
        }
        guard count == before.st_size, try info(url).identity == before.identity else { throw Problem("File changed while reading. Try again.") }
        return Digest(sha256: hash.finalize().hex, length: count)
    }
    // Include relative names, empty folders and resource forks in the tree signature.
    static func tree(_ root: URL) throws -> Digest {
        var hash = SHA256()
        var length: Int64 = 0
        let device = try info(root).st_dev
        func visit(_ u: URL, _ relative: String) throws {
            let s = try info(u)
            guard (s.regular || s.folder), !s.placeholder, s.st_dev == device,
                  !s.folder || !Policy.packages.contains(u.pathExtension.lowercased()) else {
                throw Problem("Unsupported item at \(u.short). Links, packages, mounts and online-only files are excluded.")
            }
            hash.update(data: Data("\(s.folder ? "D" : "F")\(relative.utf8.count):\(relative)".utf8))
            if s.folder {
                let names = try fm.contentsOfDirectory(atPath: u.path).sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
                for name in names { try autoreleasepool { try visit(u.child(name), relative + "/" + name) } }
            } else {
                let data = try file(u)
                hash.update(data: Data(data.sha256.utf8))
                length += data.length
                if hasFork(u) {
                    let fork = try file(u.child("..namedfork/rsrc"))
                    hash.update(data: Data(("R" + fork.sha256).utf8))
                    length += fork.length
                }
            }
            guard try info(u).identity == s.identity else { throw Problem("Contents changed during verification.") }
        }
        try visit(root, "")
        return Digest(sha256: hash.finalize().hex, length: length)
    }
    static func hasFork(_ u: URL) -> Bool {
        getxattr(u.path, "com.apple.ResourceFork", nil, 0, 0, XATTR_NOFOLLOW) > 0
    }
}
extension SHA256.Digest {
    var hex: String { map { String(format: "%02x", $0) }.joined() }
}
