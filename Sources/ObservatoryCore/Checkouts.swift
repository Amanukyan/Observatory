import Foundation
import Synchronization

/// Which project a folder belongs to, answered from memory. Reading a `.git` file can wait on a macOS permission dialog,
/// so it happens on a queue of its own and nothing that draws or samples ever waits for it.
public final class Checkouts: Sendable {
    public static let shared = Checkouts()
    private struct Entry { var checkout: Checkout?; var at: Date }
    private struct State { var known: [String: Entry] = [:]; var pending: Set<String> = []; var allowed = false }
    private let state = Mutex(State())
    private let queue = DispatchQueue(label: "checkouts", qos: .utility)
    private let guarded: [String]
    public init(home: String = NSHomeDirectory()) { guarded = ["Desktop", "Documents", "Downloads"].map { home + "/" + $0 } }

    /// macOS guards these folders. They stay closed until the person asks for something that needs them.
    public func isGuarded(_ path: String) -> Bool { guarded.contains { path == $0 || path.hasPrefix($0 + "/") } }
    public func allowGuarded(_ yes: Bool) { state.withLock { $0.allowed = yes } }

    public func lookup(_ path: String, maxAge: TimeInterval = 30) -> Checkout? {
        let (answer, ask) = state.withLock { s -> (Checkout?, Bool) in
            let e = s.known[path]
            if e.map({ $0.at.timeIntervalSinceNow > -maxAge }) ?? false || s.pending.contains(path) || isGuarded(path) && !s.allowed { return (e?.checkout, false) }
            s.pending.insert(path)
            return (e?.checkout, true)
        }
        if ask {
            queue.async { [self] in
                let c = Git.checkout(containing: path)
                state.withLock { $0.known[path] = Entry(checkout: c, at: Date()); $0.pending.remove(path) }
            }
        }
        return answer
    }
}
