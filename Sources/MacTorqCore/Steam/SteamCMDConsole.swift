import Darwin
import Foundation

/// An interactive SteamCMD process attached to a pseudo-terminal.
///
/// SteamCMD is driven the way a person drives it: start it, wait for `Steam>`, type a
/// command, wait for the prompt again. A pseudo-terminal rather than pipes, because:
///
/// - SteamCMD writes prompts such as `password:` and `Two-factor code:` without a trailing
///   newline and only flushes them to a terminal; over a pipe they never arrive.
/// - Download progress lines are only emitted promptly to a terminal.
/// - Typed commands may contain paths with spaces (`force_install_dir "…/Program Files
///   (x86)/…"`). The console parser honours quotes; SteamCMD's `+command` argv handling does
///   not reliably.
///
/// Echo is switched off on the terminal, so text written with `send` — the password in
/// particular — is never reflected back into the captured output. As a second guard every
/// string in `redactions` is masked before output reaches `onLine` or `waitFor`.
final class SteamCMDConsole: @unchecked Sendable {

    private let executableURL: URL
    private let arguments: [String]
    private let workingDirectory: URL
    private let environment: [String: String]

    private let process = Process()
    private var masterFD: Int32 = -1
    private let condition = NSCondition()
    // Guarded by `condition`.
    private var pending = ""
    private var partialLine = ""
    private var exited = false
    private var redactions: [String] = []

    private var lineHandler: (@Sendable (String) -> Void)?

    /// Called on a background thread with each complete, sanitized output line.
    var onLine: (@Sendable (String) -> Void)? {
        get { condition.lock(); defer { condition.unlock() }; return lineHandler }
        set { condition.lock(); lineHandler = newValue; condition.unlock() }
    }

    init(executableURL: URL, arguments: [String], workingDirectory: URL, environment: [String: String]) {
        self.executableURL = executableURL
        self.arguments = arguments
        self.workingDirectory = workingDirectory
        self.environment = environment
    }

    deinit {
        if masterFD >= 0 { close(masterFD) }
    }

    func addRedaction(_ secret: String) {
        guard !secret.isEmpty else { return }
        condition.lock()
        redactions.append(secret)
        condition.unlock()
    }

    var isRunning: Bool {
        condition.lock()
        defer { condition.unlock() }
        return !exited
    }

    func start() throws {
        let master = posix_openpt(O_RDWR | O_NOCTTY)
        guard master >= 0, grantpt(master) == 0, unlockpt(master) == 0, let name = ptsname(master) else {
            throw RuntimeError.launchFailed("Could not open a pseudo-terminal for SteamCMD (errno \(errno))")
        }
        let slave = open(name, O_RDWR | O_NOCTTY)
        guard slave >= 0 else {
            close(master)
            throw RuntimeError.launchFailed("Could not open the SteamCMD terminal (errno \(errno))")
        }

        var attributes = termios()
        if tcgetattr(slave, &attributes) == 0 {
            attributes.c_lflag &= ~tcflag_t(ECHO | ECHONL)
            tcsetattr(slave, TCSANOW, &attributes)
        }
        // A wide terminal keeps SteamCMD from wrapping long progress lines.
        var size = winsize(ws_row: 50, ws_col: 400, ws_xpixel: 0, ws_ypixel: 0)
        _ = ioctl(slave, TIOCSWINSZ, &size)

        masterFD = master
        let slaveHandle = FileHandle(fileDescriptor: slave, closeOnDealloc: false)
        process.executableURL = executableURL
        process.arguments = arguments
        process.currentDirectoryURL = workingDirectory
        var env = ProcessInfo.processInfo.environment
        for (key, value) in environment { env[key] = value }
        process.environment = env
        process.standardInput = slaveHandle
        process.standardOutput = slaveHandle
        process.standardError = slaveHandle
        process.terminationHandler = { [weak self] _ in
            guard let self else { return }
            // Give the reader a moment to drain the terminal before declaring the end.
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) {
                self.condition.lock()
                self.exited = true
                self.condition.broadcast()
                self.condition.unlock()
            }
        }
        do {
            try process.run()
        } catch {
            close(slave)
            throw error
        }
        // The child holds its own copy; closing ours lets reads end with EIO when it exits.
        close(slave)

        let thread = Thread { [weak self] in self?.readLoop(fd: master) }
        thread.name = "SteamCMD output"
        thread.start()
    }

    private func readLoop(fd: Int32) {
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while true {
            let count = read(fd, &buffer, buffer.count)
            if count <= 0 {
                if count < 0 && errno == EINTR { continue }
                break
            }
            ingest(String(decoding: buffer[0..<count], as: UTF8.self))
        }
        condition.lock()
        exited = exited || !process.isRunning
        condition.broadcast()
        condition.unlock()
    }

    private func ingest(_ chunk: String) {
        condition.lock()
        var text = SteamCMDOutput.sanitize(chunk)
        for secret in redactions {
            text = text.replacingOccurrences(of: secret, with: "••••••")
        }
        pending += text
        partialLine += text
        var completed: [String] = []
        while let newline = partialLine.firstIndex(of: "\n") {
            completed.append(String(partialLine[..<newline]))
            partialLine = String(partialLine[partialLine.index(after: newline)...])
        }
        condition.broadcast()
        let handler = lineHandler
        condition.unlock()
        for line in completed where !line.trimmingCharacters(in: .whitespaces).isEmpty {
            handler?(line)
        }
    }

    /// Types `line` followed by Return.
    func send(_ line: String) {
        guard masterFD >= 0 else { return }
        let bytes = Array((line + "\n").utf8)
        bytes.withUnsafeBufferPointer { pointer in
            var offset = 0
            while offset < pointer.count {
                let written = write(masterFD, pointer.baseAddress! + offset, pointer.count - offset)
                if written <= 0 { break }
                offset += written
            }
        }
    }

    /// Clears the text collected so far, so the next `waitFor` only sees new output.
    func mark() {
        condition.lock()
        pending = ""
        condition.unlock()
    }

    /// Output since the last `mark`.
    var collected: String {
        condition.lock()
        defer { condition.unlock() }
        return pending
    }

    /// Blocks until `match` accepts the output collected since the last `mark`, the process
    /// exits, `timeout` passes, or `isCancelled` returns true. Returns the collected text
    /// only on a match.
    func waitFor(
        timeout: TimeInterval,
        isCancelled: () -> Bool = { false },
        _ match: (String) -> Bool
    ) -> String? {
        let deadline = Date().addingTimeInterval(timeout)
        condition.lock()
        defer { condition.unlock() }
        while true {
            if match(pending) { return pending }
            if exited || Date() >= deadline || isCancelled() { return nil }
            condition.wait(until: min(deadline, Date().addingTimeInterval(0.5)))
        }
    }

    /// Waits for the next `Steam>` prompt.
    func waitForPrompt(timeout: TimeInterval, isCancelled: () -> Bool = { false }) -> String? {
        waitFor(timeout: timeout, isCancelled: isCancelled, SteamCMDOutput.endsAtPrompt)
    }

    /// Asks SteamCMD to quit, then makes sure it and its children are gone.
    func shutdown() {
        if isRunning {
            send("quit")
            _ = waitFor(timeout: 10) { _ in false }
        }
        terminate()
    }

    /// Stops SteamCMD immediately. `steamcmd.sh` runs the real binary as a child, so the
    /// children are signalled too or a cancelled download would keep running.
    func terminate() {
        guard process.isRunning else { return }
        let pid = process.processIdentifier
        for child in Self.childPIDs(of: pid) {
            kill(child, SIGTERM)
        }
        process.terminate()
    }

    static func childPIDs(of pid: Int32) -> [Int32] {
        let pgrep = Process()
        pgrep.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        pgrep.arguments = ["-P", String(pid)]
        let pipe = Pipe()
        pgrep.standardOutput = pipe
        pgrep.standardError = FileHandle.nullDevice
        guard (try? pgrep.run()) != nil else { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        pgrep.waitUntilExit()
        let direct = String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { Int32($0) }
        return direct.flatMap { [$0] + childPIDs(of: $0) }
    }
}
