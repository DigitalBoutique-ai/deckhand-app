import Foundation

public struct ProcResult: Sendable {
    public var status: Int32
    public var out: String
    public var err: String
    public var timedOut: Bool
    public init(status: Int32, out: String, err: String, timedOut: Bool) {
        self.status = status; self.out = out; self.err = err; self.timedOut = timedOut
    }
    public var ok: Bool { status == 0 && !timedOut }
    public var lastLine: String {
        out.split(whereSeparator: \.isNewline).last.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
    }
}

/// Runs a subprocess off the main thread and collects its output.
///
/// Output is read with readability handlers rather than blocking reads, and once the process
/// exits we wait at most `drain` seconds for EOF. A grandchild that daemonizes or is
/// backgrounded (`tmux` starting its server, `cmd &` in a shell button) can keep the pipe open
/// forever; that must never hang the caller.
public enum Proc {
    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var out = Data(), err = Data()
        var outEOF = false, errEOF = false
        var timedOut = false
        var finished = false
        func append(_ d: Data, err isErr: Bool) {
            lock.lock(); defer { lock.unlock() }
            if d.isEmpty { if isErr { errEOF = true } else { outEOF = true } }
            else if isErr { err.append(d) } else { out.append(d) }
        }
        var bothEOF: Bool { lock.lock(); defer { lock.unlock() }; return outEOF && errEOF }
        /// Returns true exactly once.
        func finish() -> Bool { lock.lock(); defer { lock.unlock() }; if finished { return false }; finished = true; return true }
    }

    public static func run(_ exe: String, _ args: [String] = [], stdin: Data? = nil,
                           timeout: TimeInterval = 30, cwd: String? = nil,
                           env: [String: String]? = nil, drain: TimeInterval = 1.0) async -> ProcResult {
        await withCheckedContinuation { (cont: CheckedContinuation<ProcResult, Never>) in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: exe)
            p.arguments = args
            if let cwd { p.currentDirectoryURL = URL(fileURLWithPath: cwd) }
            if let env { p.environment = env }
            let outPipe = Pipe(), errPipe = Pipe()
            let inPipe: Pipe? = stdin == nil ? nil : Pipe()
            p.standardOutput = outPipe
            p.standardError = errPipe
            p.standardInput = inPipe ?? FileHandle.nullDevice
            let st = State()

            outPipe.fileHandleForReading.readabilityHandler = { h in st.append(h.availableData, err: false) }
            errPipe.fileHandleForReading.readabilityHandler = { h in st.append(h.availableData, err: true) }

            @Sendable func complete(_ status: Int32) {
                guard st.finish() else { return }
                outPipe.fileHandleForReading.readabilityHandler = nil
                errPipe.fileHandleForReading.readabilityHandler = nil
                st.lock.lock()
                let r = ProcResult(status: status, out: String(decoding: st.out, as: UTF8.self),
                                   err: String(decoding: st.err, as: UTF8.self), timedOut: st.timedOut)
                st.lock.unlock()
                try? outPipe.fileHandleForReading.close()
                try? errPipe.fileHandleForReading.close()
                cont.resume(returning: r)
            }

            p.terminationHandler = { proc in
                let status = proc.terminationStatus
                // Give the pipes a moment to deliver the tail of the output, then move on.
                let deadline = Date().addingTimeInterval(drain)
                DispatchQueue.global(qos: .utility).async {
                    while !st.bothEOF && Date() < deadline { usleep(5_000) }
                    complete(status)
                }
            }

            do { try p.run() } catch {
                outPipe.fileHandleForReading.readabilityHandler = nil
                errPipe.fileHandleForReading.readabilityHandler = nil
                if st.finish() {
                    cont.resume(returning: ProcResult(status: -1, out: "", err: error.localizedDescription, timedOut: false))
                }
                return
            }
            if let stdin, let inPipe {
                DispatchQueue.global(qos: .utility).async {
                    inPipe.fileHandleForWriting.write(stdin)
                    try? inPipe.fileHandleForWriting.close()
                }
            }
            let pid = p.processIdentifier
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                guard p.isRunning else { return }
                st.lock.lock(); st.timedOut = true; st.lock.unlock()
                p.terminate()
                DispatchQueue.global().asyncAfter(deadline: .now() + 2) { if p.isRunning { kill(pid, SIGKILL) } }
            }
        }
    }

    /// Find an executable in the usual places a GUI app's PATH misses.
    public static func which(_ name: String) -> String? {
        let dirs = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin",
                    Paths.home.appendingPathComponent(".local/bin").path]
        for d in dirs {
            let p = "\(d)/\(name)"
            if FileManager.default.isExecutableFile(atPath: p) { return p }
        }
        return nil
    }
}
