import Foundation

public struct ShellResult: Sendable { public let status: Int32; public let stdout: String; public let stderr: String }
public enum ShellError: Error { case timedOut, notFound(String) }

/// Runs a tool directly with an argument list. Nothing ever goes through a shell, so paths need no quoting.
public enum Shell {
    private final class Box: @unchecked Sendable { var data = Data() }

    public static func runSync(_ tool: String, _ args: [String], timeout: TimeInterval = 30, env: [String: String] = [:]) throws -> ShellResult {
        guard FileManager.default.isExecutableFile(atPath: tool) else { throw ShellError.notFound(tool) }
        let p = Process(), out = Pipe(), err = Pipe(), o = Box(), e = Box()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.environment = ProcessInfo.processInfo.environment.merging(env) { $1 }
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = out
        p.standardError = err
        p.qualityOfService = .utility
        let done = DispatchSemaphore(value: 0), group = DispatchGroup()
        p.terminationHandler = { _ in done.signal() }
        try p.run()
        for (pipe, box) in [(out, o), (err, e)] {
            DispatchQueue.global(qos: .utility).async(group: group) { box.data = pipe.fileHandleForReading.readDataToEndOfFile() }
        }
        guard done.wait(timeout: .now() + timeout) == .success else { p.terminate(); throw ShellError.timedOut }
        group.wait()
        return ShellResult(status: p.terminationStatus, stdout: String(decoding: o.data, as: UTF8.self), stderr: String(decoding: e.data, as: UTF8.self))
    }

    public static func run(_ tool: String, _ args: [String], timeout: TimeInterval = 30, env: [String: String] = [:]) async throws -> ShellResult {
        try await withCheckedThrowingContinuation { c in
            DispatchQueue.global(qos: .utility).async { c.resume(with: Result { try runSync(tool, args, timeout: timeout, env: env) }) }
        }
    }
}
