import Darwin
import Foundation

/// What a folder really holds. On APFS "size" has two honest answers: what it occupies,
/// and what deleting it would give back.
public struct Measure: Sendable, Equatable, Codable {
    public var allocated: Int64 = 0
    /// Bytes that return to free space if this folder alone is removed.
    public var recoverable: Int64 = 0
    public var files = 0
    public var newest: Date?
    /// Films, sounds, images, documents: things nobody's build system will make again.
    public var works = 0
    public var unreadable = 0
    public init() {}
    /// True when clones or hard links outside the folder keep a meaningful part of it alive.
    public var isShared: Bool { allocated - recoverable > max(50_000_000, allocated / 20) }
    mutating func add(_ m: Measure) {
        allocated += m.allocated; recoverable += m.recoverable; files += m.files; works += m.works; unreadable += m.unreadable
        if let n = m.newest, n > (newest ?? .distantPast) { newest = n }
    }
}

public enum ArtifactKind: String, Sendable, Codable {
    case derivedData, nodeModules, swiftBuild, pods, pythonEnv, cargoTarget, taggedCache
}

public struct StorageNode: Sendable, Identifiable, Codable, Equatable {
    public var path: String
    public var name: String
    public var measure = Measure()
    public var artifact: ArtifactKind?
    public var isRepository = false
    public var children: [StorageNode] = []
    /// Files and folders too small to list on their own.
    public var folded = Measure()
    public var id: String { path }
}

public struct ScanOptions: Sendable {
    public var minimumNode: Int64 = 25_000_000
    public var maximumDepth = 7
    public init() {}
}

public final class DiskScanner {
    /// Blocks shared by several files are counted once all of their owners have been seen in the same folder.
    private struct Shared { var seen: Int; let owners: Int; let size: Int64 }
    private struct Partial { var measure = Measure(); var shared: [UInt64: Shared] = [:] }

    private static let workExtensions: Set<String> = ["mp4", "mov", "m4v", "wav", "aiff", "mp3", "m4a", "png", "jpg", "jpeg", "heic", "psd", "sketch", "fig", "blend", "key", "pages", "numbers", "pdf", "docx", "xlsx", "ipa", "xcarchive"]
    static func isWork(_ name: String) -> Bool { workExtensions.contains((name as NSString).pathExtension.lowercased()) }
    private let buffer = UnsafeMutableRawPointer.allocate(byteCount: 262_144, alignment: 16)
    private let options: ScanOptions
    private let onProgress: (@Sendable (Int) -> Void)?
    private var visited = 0
    private var device: dev_t = 0

    public init(options: ScanOptions = ScanOptions(), onProgress: (@Sendable (Int) -> Void)? = nil) {
        self.options = options
        self.onProgress = onProgress
    }
    deinit { buffer.deallocate() }

    /// Never follows symlinks and never leaves the volume it started on.
    public func scan(_ path: String) throws -> StorageNode {
        var st = stat()
        guard lstat(path, &st) == 0 else { throw CocoaError(.fileReadNoSuchFile) }
        device = st.st_dev
        let (node, _) = try walk(path, name: (path as NSString).lastPathComponent, depth: 0, inArtifact: false)
        return node
    }

    private struct Entry { let name: String; let isDir: Bool }

    private func walk(_ path: String, name: String, depth: Int, inArtifact: Bool) throws -> (StorageNode, Partial) {
        try Task.checkCancellation()
        var node = StorageNode(path: path, name: name), total = Partial(), subs: [String] = [], names: Set<String> = []
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { total.measure.unreadable = 1; node.measure = total.measure; return (node, total) }
        var st = stat()
        if fstat(fd, &st) == 0, st.st_dev != device { close(fd); return (node, total) }

        var al = attrlist()
        al.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        al.commonattr = attrgroup_t(UInt32(ATTR_CMN_RETURNED_ATTRS)) | attrgroup_t(ATTR_CMN_NAME) | attrgroup_t(ATTR_CMN_OBJTYPE) | attrgroup_t(ATTR_CMN_MODTIME) | attrgroup_t(ATTR_CMN_FILEID)
        al.fileattr = attrgroup_t(ATTR_FILE_LINKCOUNT) | attrgroup_t(ATTR_FILE_ALLOCSIZE)
        al.forkattr = attrgroup_t(ATTR_CMNEXT_PRIVATESIZE) | attrgroup_t(ATTR_CMNEXT_CLONEID) | attrgroup_t(ATTR_CMNEXT_CLONE_REFCNT)
        while true {
            let n = getattrlistbulk(fd, &al, buffer, 262_144, UInt64(FSOPT_ATTR_CMN_EXTENDED))
            if n < 0 { total.measure.unreadable += 1 }
            if n <= 0 { break }
            var p = buffer
            for _ in 0..<n {
                read(p, into: &total, subs: &subs, names: &names, countWorks: !inArtifact)
                p += Int(p.loadUnaligned(as: UInt32.self))
            }
        }
        close(fd)
        visited += total.measure.files
        if visited > 20_000 { onProgress?(visited); visited = 0 }

        node.isRepository = names.contains(".git") || subs.contains(".git")
        node.artifact = Self.artifact(name: name, files: names, dirs: Set(subs), path: path)
        for sub in subs {
            let (child, part) = try walk(path + "/" + sub, name: sub, depth: depth + 1, inArtifact: inArtifact || node.artifact != nil)
            total.measure.add(part.measure)
            if (sub as NSString).pathExtension == "xcarchive", !inArtifact { total.measure.works += 1 }
            for (id, s) in part.shared {
                // Another name for a file this folder already counted.
                if id >> 63 == 1, total.shared[id] != nil { total.measure.allocated -= s.size }
                merge(id, s, into: &total)
            }
            let keep = child.artifact != nil && child.measure.allocated > 1_000_000 || child.isRepository
                || (depth < options.maximumDepth && child.measure.allocated >= options.minimumNode)
            if keep { node.children.append(child) } else {
                node.folded.add(child.measure)
                node.children += Self.findings(in: child)
            }
        }
        node.children.sort { $0.measure.allocated > $1.measure.allocated }
        node.measure = total.measure
        return (node, total)
    }

    /// Artifacts and repositories stay reachable even below folders too small or deep to list.
    private static func findings(in n: StorageNode) -> [StorageNode] {
        n.children.flatMap { $0.artifact != nil || $0.isRepository ? [$0] : findings(in: $0) }
    }

    private func merge(_ id: UInt64, _ s: Shared, into t: inout Partial) {
        var cur = t.shared[id] ?? Shared(seen: 0, owners: s.owners, size: s.size)
        cur.seen += s.seen
        if cur.seen >= cur.owners { t.measure.recoverable += cur.size; t.shared[id] = nil } else { t.shared[id] = cur }
    }

    private func read(_ entry: UnsafeMutableRawPointer, into t: inout Partial, subs: inout [String], names: inout Set<String>, countWorks: Bool) {
        var q = entry + 4
        let got = q.loadUnaligned(as: attribute_set_t.self)
        q += MemoryLayout<attribute_set_t>.size
        var name = ""
        if got.commonattr & attrgroup_t(ATTR_CMN_NAME) != 0 {
            let ref = q.loadUnaligned(as: attrreference_t.self)
            name = String(cString: (q + Int(ref.attr_dataoffset)).assumingMemoryBound(to: CChar.self))
            q += 8
        }
        var type: UInt32 = 0
        if got.commonattr & attrgroup_t(ATTR_CMN_OBJTYPE) != 0 { type = q.loadUnaligned(as: UInt32.self); q += 4 }
        var mod = timespec()
        if got.commonattr & attrgroup_t(ATTR_CMN_MODTIME) != 0 { mod = q.loadUnaligned(as: timespec.self); q += MemoryLayout<timespec>.size }
        var fileID: UInt64 = 0
        if got.commonattr & attrgroup_t(ATTR_CMN_FILEID) != 0 { fileID = q.loadUnaligned(as: UInt64.self); q += 8 }
        guard type != UInt32(VDIR.rawValue) else { subs.append(name); return }
        names.insert(name)
        var links: UInt32 = 1, alloc: Int64 = 0, priv: Int64 = 0, clone: UInt64 = 0, owners: UInt32 = 1
        if got.fileattr & attrgroup_t(ATTR_FILE_LINKCOUNT) != 0 { links = q.loadUnaligned(as: UInt32.self); q += 4 }
        if got.fileattr & attrgroup_t(ATTR_FILE_ALLOCSIZE) != 0 { alloc = q.loadUnaligned(as: Int64.self); q += 8 }
        if got.forkattr & attrgroup_t(ATTR_CMNEXT_PRIVATESIZE) != 0 { priv = q.loadUnaligned(as: Int64.self); q += 8 } else { priv = alloc }
        if got.forkattr & attrgroup_t(ATTR_CMNEXT_CLONEID) != 0 { clone = q.loadUnaligned(as: UInt64.self); q += 8 }
        if got.forkattr & attrgroup_t(ATTR_CMNEXT_CLONE_REFCNT) != 0 { owners = q.loadUnaligned(as: UInt32.self); q += 4 }

        t.measure.files += 1
        let date = Date(timeIntervalSince1970: Double(mod.tv_sec))
        if date > (t.measure.newest ?? .distantPast), date.timeIntervalSinceNow < 86_400 { t.measure.newest = date }
        if countWorks, alloc > 65_536, Self.isWork(name) { t.measure.works += 1 }
        if links > 1 {
            // The same file under several names: count its blocks once, and as recoverable only with every name.
            let id = fileID | 1 << 63
            if t.shared[id] == nil { t.measure.allocated += alloc }
            merge(id, Shared(seen: 1, owners: Int(links), size: alloc), into: &t)
        } else {
            t.measure.allocated += alloc
            t.measure.recoverable += max(0, min(priv, alloc))
            if owners > 1, alloc > priv { merge(clone, Shared(seen: 1, owners: Int(owners), size: alloc - priv), into: &t) }
        }
    }

    /// Recognised by what is inside, never by a folder's name alone.
    static func artifact(name: String, files: Set<String>, dirs: Set<String>, path: String) -> ArtifactKind? {
        let parent = (path as NSString).deletingLastPathComponent
        func beside(_ f: String) -> Bool { access(parent + "/" + f, F_OK) == 0 }
        if dirs.contains("Build"), !dirs.isDisjoint(with: ["ModuleCache.noindex", "SDKStatCaches.noindex", "CompilationCache.noindex", "Index.noindex"]),
           dirs.isSubset(of: derivedDataNames), files.isSubset(of: ["info.plist", "scm.plist", ".DS_Store", "OpenQuickly-ReferencedFrameworks.index-v1"]) { return .derivedData }
        if name == "node_modules", beside("package.json") { return .nodeModules }
        if name == ".build", beside("Package.swift") { return .swiftBuild }
        if name == "Pods", beside("Podfile.lock") { return .pods }
        if files.contains("pyvenv.cfg"), dirs.contains("bin") { return .pythonEnv }
        if files.contains("CACHEDIR.TAG") { return name == "target" && beside("Cargo.toml") ? .cargoTarget : .taggedCache }
        return nil
    }
    private static let derivedDataNames: Set<String> = ["Build", "Logs", "Index.noindex", "Index", "SourcePackages", "TestResults", "TextIndex", "ModuleCache.noindex", "SDKStatCaches.noindex", "CompilationCache.noindex", "SymbolCache.noindex", "SDKExplicitPrecompiledModules", "ExplicitPrecompiledModules"]
}
