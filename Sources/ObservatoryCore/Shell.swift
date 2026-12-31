import Foundation

public struct ShellResult: Sendable { public let status: Int32; public let stdout: String; public let stderr: String }
public enum ShellError: Error { case timedOut, notFound(String) }

/// Runs a tool directly with an argument list. Nothing ever goes through a shell, so paths need no quoting.
public enum Shell {
    /// Reads the output on the calling thread. Handing that to a queue can wait forever when every thread is already waiting for a tool.
    public static func runSync(_ tool: String, _ args: [String], timeout: TimeInterval = 30, env: [String: String] = [:]) throws -> ShellResult {
        guard FileManager.default.isExecutableFile(atPath: tool) else { throw ShellError.notFound(tool) }
        let p = Process(), out = Pipe(), err = Pipe(), done = DispatchSemaphore(value: 0)
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.environment = ProcessInfo.processInfo.environment.merging(env) { $1 }
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = out
        p.standardError = err
        p.qualityOfService = .utility
        p.terminationHandler = { _ in done.signal() }
        let end = ProcessInfo.processInfo.systemUptime + timeout
        try p.run()

        var pipes = [out, err].map { pollfd(fd: $0.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0) }
        var data = [Data(), Data()], buffer = [UInt8](repeating: 0, count: 65_536)
        while pipes.contains(where: { $0.fd >= 0 }) {
            let left = end - ProcessInfo.processInfo.systemUptime
            guard left > 0 else { p.terminate(); throw ShellError.timedOut }
            // Asked before looking at the pipes: whatever a finished tool wrote is already in them, so an empty look afterwards means everything is read.
            let finished = !p.isRunning
            let ready = poll(&pipes, 2, Int32(min(left, 0.25) * 1000) + 1)
            // A helper the tool left behind may keep the pipe open much longer.
            if ready == 0, finished { break }
            guard ready > 0 else { continue }
            for i in pipes.indices where pipes[i].fd >= 0 && pipes[i].revents != 0 {
                let n = read(pipes[i].fd, &buffer, buffer.count)
                if n > 0 { data[i].append(contentsOf: buffer[..<n]) } else if n == 0 || errno != EINTR { pipes[i].fd = -1 }
            }
        }
        guard done.wait(timeout: .now() + max(0.1, end - ProcessInfo.processInfo.systemUptime)) == .success else { p.terminate(); throw ShellError.timedOut }
        return withExtendedLifetime((out, err)) { ShellResult(status: p.terminationStatus, stdout: String(decoding: data[0], as: UTF8.self), stderr: String(decoding: data[1], as: UTF8.self)) }
    }

    public static func run(_ tool: String, _ args: [String], timeout: TimeInterval = 30, env: [String: String] = [:]) async throws -> ShellResult {
        try await withCheckedThrowingContinuation { c in
            DispatchQueue.global(qos: .utility).async { c.resume(with: Result { try runSync(tool, args, timeout: timeout, env: env) }) }
        }
    }
}
