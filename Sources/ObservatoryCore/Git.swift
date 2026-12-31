import Foundation

public struct Checkout: Sendable, Equatable, Hashable, Codable {
    /// Folder that contains `.git`.
    public let root: String
    /// Main repository when `root` is a linked worktree.
    public let mainRoot: String
    public let branch: String?
    public var isWorktree: Bool { root != mainRoot }
    public var projectName: String { (mainRoot as NSString).lastPathComponent }
}

public struct WorktreeReport: Sendable, Equatable, Codable {
    public var checkout: Checkout
    public var modified = 0
    public var untracked = 0
    /// Ignored files that a build would not recreate, such as `.env`.
    public var privateFiles: [String] = []
    /// Everything Git ignores here. Git deletes these with the worktree and says nothing about it.
    public var ignored: [String] = []
    /// Media and documents inside ignored folders. Counted only by a deep inspection.
    public var ignoredWorks = 0
    public var localOnlyCommits = 0
    /// Commits no branch points to. Removing the worktree would strand them.
    public var strandedCommits = 0
    public var locked = false
    public var lastCommit: Date?
    public var failed = false
    public var hasUnsavedWork: Bool { failed || modified + untracked + strandedCommits > 0 || !privateFiles.isEmpty || ignoredWorks > 0 }
}

public enum Git {
    static let tool = "/usr/bin/git"

    /// Read-only and inert: takes no locks and runs no hooks or monitors the repository configures.
    static func run(_ dir: String, _ args: [String], timeout: TimeInterval = 20) async throws -> ShellResult {
        try await Shell.run(tool, ["-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null", "-C", dir] + args, timeout: timeout,
                            env: ["GIT_OPTIONAL_LOCKS": "0", "GIT_TERMINAL_PROMPT": "0", "LC_ALL": "C"])
    }

    /// Finds the checkout by reading `.git` files, without starting a process.
    public static func checkout(containing path: String) -> Checkout? {
        var dir = path
        while dir.count > 1 {
            let dot = dir + "/.git"
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: dot, isDirectory: &isDir) {
                if isDir.boolValue { return Checkout(root: dir, mainRoot: dir, branch: branch(gitDir: dot)) }
                guard let text = try? String(contentsOfFile: dot, encoding: .utf8), text.hasPrefix("gitdir:") else { return nil }
                var gitDir = text.dropFirst(7).trimmingCharacters(in: .whitespacesAndNewlines)
                if !gitDir.hasPrefix("/") { gitDir = ((dir + "/" + gitDir) as NSString).standardizingPath }
                guard let r = gitDir.range(of: "/.git/worktrees/") else { return Checkout(root: dir, mainRoot: dir, branch: branch(gitDir: gitDir)) }
                return Checkout(root: dir, mainRoot: String(gitDir[..<r.lowerBound]), branch: branch(gitDir: gitDir))
            }
            dir = (dir as NSString).deletingLastPathComponent
        }
        return nil
    }

    private static func branch(gitDir: String) -> String? {
        guard let head = try? String(contentsOfFile: gitDir + "/HEAD", encoding: .utf8), head.hasPrefix("ref: refs/heads/") else { return nil }
        return head.dropFirst(16).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func worktrees(of repo: String) async -> [Checkout] {
        guard let r = try? await run(repo, ["worktree", "list", "--porcelain", "-z"]), r.status == 0 else { return [] }
        return r.stdout.components(separatedBy: "\0").compactMap { $0.hasPrefix("worktree ") ? String($0.dropFirst(9)) : nil }
            .filter { FileManager.default.fileExists(atPath: $0) }.compactMap(checkout)
    }

    private static let privateNames = [".env", ".pem", ".p8", ".p12", ".key", ".mobileprovision", "secrets", ".sqlite", ".db", "local.properties", ".xcconfig"]

    /// `deep` also opens ignored folders to look for media and documents, which takes as long as the folders are big.
    public static func inspect(_ c: Checkout, deep: Bool = false) async -> WorktreeReport {
        var w = WorktreeReport(checkout: c)
        guard let st = try? await run(c.root, ["status", "--porcelain=v1", "-z", "--untracked-files=all", "--ignored=matching"]), st.status == 0 else { w.failed = true; return w }
        for e in st.stdout.split(separator: "\0") where e.count > 3 {
            let path = String(e.dropFirst(3))
            switch e.prefix(2) {
            case "??": w.untracked += 1
            case "!!":
                if (path as NSString).lastPathComponent != ".DS_Store" { w.ignored.append(path) }
                if privateNames.contains(where: path.lowercased().hasSuffix) || (path as NSString).lastPathComponent.hasPrefix(".env") { w.privateFiles.append(path) }
            default: w.modified += 1
            }
        }
        if deep {
            for path in w.ignored {
                let full = c.root + "/" + (path.hasSuffix("/") ? String(path.dropLast()) : path), name = (full as NSString).lastPathComponent
                if ["node_modules", "Pods"].contains(name) { continue }
                var isDir: ObjCBool = false
                guard FileManager.default.fileExists(atPath: full, isDirectory: &isDir) else { continue }
                if isDir.boolValue {
                    guard let n = try? DiskScanner().scan(full), n.measure.unreadable == 0 else { w.failed = true; continue }
                    w.ignoredWorks += n.measure.works
                } else if DiskScanner.isWork(name) { w.ignoredWorks += 1 }
            }
        }
        w.localOnlyCommits = await count(c.root, ["rev-list", "--count", "HEAD", "--not", "--remotes"]) ?? 0
        if c.branch == nil {
            guard let n = await count(c.root, ["rev-list", "--count", "HEAD", "--not", "--branches", "--remotes", "--tags"]) else { w.failed = true; return w }
            w.strandedCommits = n
        }
        if let l = try? await run(c.root, ["log", "-1", "--format=%ct"]), let t = Double(l.stdout.trimmingCharacters(in: .whitespacesAndNewlines)) { w.lastCommit = Date(timeIntervalSince1970: t) }
        if let g = try? await run(c.root, ["rev-parse", "--absolute-git-dir"]), g.status == 0 {
            w.locked = FileManager.default.fileExists(atPath: g.stdout.trimmingCharacters(in: .whitespacesAndNewlines) + "/locked")
        }
        return w
    }

    private static func count(_ dir: String, _ args: [String]) async -> Int? {
        guard let r = try? await run(dir, args), r.status == 0 else { return nil }
        return Int(r.stdout.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// True when Git tracks anything inside `path`. Failing to find out counts as tracked.
    public static func tracksFiles(in path: String) async -> Bool {
        guard let c = checkout(containing: (path as NSString).deletingLastPathComponent) else { return false }
        guard let r = try? await run(c.root, ["ls-files", "-z", "--", path]), r.status == 0 else { return true }
        return !r.stdout.isEmpty
    }
}
