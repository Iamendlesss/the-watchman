import Foundation

/// Where the project lives and how to run it. The build script writes both values into the app's Info.plist,
/// so nothing about this Mac is stored in the repository.
public struct AppSettings: Equatable, Sendable {
  public var projectDir: URL
  /// The folder that holds `node` and `npm`.
  public var nodeDir: String

  public init(projectDir: URL, nodeDir: String) {
    self.projectDir = projectDir
    self.nodeDir = nodeDir
  }

  /// `WATCHMAN_PROJECT_DIR` and `WATCHMAN_NODE_DIR` override the Info.plist values (handy while developing).
  public static func load(bundle: Bundle = .main, env: [String: String] = ProcessInfo.processInfo.environment) -> AppSettings? {
    let dir = env["WATCHMAN_PROJECT_DIR"] ?? bundle.object(forInfoDictionaryKey: "WatchmanProjectDir") as? String
    let node = env["WATCHMAN_NODE_DIR"] ?? bundle.object(forInfoDictionaryKey: "WatchmanNodeDir") as? String
    guard let dir, !dir.isEmpty, let node, !node.isEmpty else { return nil }
    return AppSettings(projectDir: URL(fileURLWithPath: dir, isDirectory: true), nodeDir: node)
  }

  public var dataDir: URL { projectDir.appendingPathComponent("data", isDirectory: true) }
  public var ledger: URL { dataDir.appendingPathComponent("ledger.sqlite") }
  public var statusFile: URL { dataDir.appendingPathComponent("status.json") }
  public var logsDir: URL { dataDir.appendingPathComponent("logs", isDirectory: true) }
  /// Used until the bot has written its own (resolved) STOP file path to status.json.
  public var defaultStopFile: URL { projectDir.appendingPathComponent("STOP") }
  public var npm: String { (nodeDir as NSString).appendingPathComponent("npm") }

  /// A clean environment for the bot: the app never passes its own environment on, and never reads `.env`
  /// (the bot loads that itself).
  public func environment(extra: [String: String] = [:]) -> [String: String] {
    let p = ProcessInfo.processInfo.environment
    var env: [String: String] = [
      "PATH": "\(nodeDir):/usr/bin:/bin:/usr/sbin:/sbin",
      "HOME": p["HOME"] ?? NSHomeDirectory(),
      "LANG": "en_US.UTF-8",
    ]
    for k in ["USER", "LOGNAME", "TMPDIR"] { if let v = p[k] { env[k] = v } }
    return env.merging(extra) { _, new in new }
  }
}

/// A process to start: the bot itself, or a test stand-in.
public struct LaunchSpec: Equatable, Sendable {
  public var executable: String
  public var arguments: [String]
  public var environment: [String: String]
  public var directory: String
  public var logFile: String

  public init(executable: String, arguments: [String], environment: [String: String], directory: String, logFile: String) {
    self.executable = executable
    self.arguments = arguments
    self.environment = environment
    self.directory = directory
    self.logFile = logFile
  }

  /// `caffeinate -i npm run paper`, the same command as in Terminal, with its output going to `logFile`.
  public static func paper(_ s: AppSettings, logFile: URL) -> LaunchSpec {
    LaunchSpec(
      executable: "/usr/bin/caffeinate", arguments: ["-i", s.npm, "run", "paper"],
      environment: s.environment(extra: ["WATCHMAN_LOG_FILE": logFile.path]),
      directory: s.projectDir.path, logFile: logFile.path)
  }
}

public enum ControlError: Error, Equatable, CustomStringConvertible {
  case spawn(String)
  public var description: String {
    switch self {
    case .spawn(let m): return "Could not start the bot: \(m)"
    }
  }
}

public enum BotControl {
  /// Starts a process in its own process group, so it keeps running when the app quits. Its input is
  /// /dev/null, its output and errors go to the log file, and it inherits no other open files from the app.
  /// Returns its pid, which is also its process group id.
  public static func spawn(_ spec: LaunchSpec) throws -> pid_t {
    var actions: posix_spawn_file_actions_t?
    var attr: posix_spawnattr_t?
    posix_spawn_file_actions_init(&actions)
    posix_spawnattr_init(&attr)
    defer {
      posix_spawn_file_actions_destroy(&actions)
      posix_spawnattr_destroy(&attr)
    }
    posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
    posix_spawn_file_actions_addopen(&actions, 1, spec.logFile, O_WRONLY | O_CREAT | O_APPEND, 0o644)
    posix_spawn_file_actions_adddup2(&actions, 1, 2)
    posix_spawn_file_actions_addchdir_np(&actions, spec.directory)
    // Ctrl+C and the other stop signals start out with their normal behaviour and unblocked, whatever the app's
    // own settings are, so the bot's clean-stop handlers always work.
    var stopSignals = sigset_t()
    sigemptyset(&stopSignals)
    for s in [SIGINT, SIGTERM, SIGHUP, SIGPIPE] { sigaddset(&stopSignals, s) }
    posix_spawnattr_setsigdefault(&attr, &stopSignals)
    var noneBlocked = sigset_t()
    sigemptyset(&noneBlocked)
    posix_spawnattr_setsigmask(&attr, &noneBlocked)
    let flags = POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK
    posix_spawnattr_setflags(&attr, Int16(flags))
    posix_spawnattr_setpgroup(&attr, 0)

    let argv: [UnsafeMutablePointer<CChar>?] = ([spec.executable] + spec.arguments).map { strdup($0) } + [nil]
    let envp: [UnsafeMutablePointer<CChar>?] = spec.environment.sorted { $0.key < $1.key }.map { strdup("\($0.key)=\($0.value)") } + [nil]
    defer {
      argv.forEach { free($0) }
      envp.forEach { free($0) }
    }
    var pid: pid_t = 0
    let rc = posix_spawn(&pid, spec.executable, &actions, &attr, argv, envp)
    guard rc == 0 else { throw ControlError.spawn(String(cString: strerror(rc))) }
    // Collect its exit status when it ends, so it never lingers as a zombie while the app runs.
    let child = pid
    DispatchQueue.global(qos: .utility).async {
      var status: Int32 = 0
      _ = waitpid(child, &status, 0)
    }
    return child
  }

  /// Like pressing Ctrl+C: the bot stops cleanly, prints its summary and sends its "stopped" alert. Only a process
  /// that is still the bot is signalled.
  @discardableResult
  public static func interrupt(_ pid: pid_t) -> Bool { processIsBot(pid) && kill(pid, SIGINT) == 0 }

  /// Ctrl+C to a whole process group (the one `spawn` made), for when the bot never wrote its own pid.
  @discardableResult
  public static func interruptGroup(_ pgid: pid_t) -> Bool { pgid > 1 && kill(-pgid, SIGINT) == 0 }

  /// Last resort when the bot does not stop. Its open positions stay open and are closed on the next start.
  /// The pid is signalled only while it is still the bot.
  public static func forceKill(pid: pid_t?, group: pid_t?) {
    if let pid, processIsBot(pid) { kill(pid, SIGKILL) }
    if let group, group > 1 { kill(-group, SIGKILL) }
  }

  /// The STOP file blocks new entries (the bot's kill switch). Open positions keep their exits.
  public static func setEntriesPaused(_ paused: Bool, stopFile: URL) throws {
    let fm = FileManager.default
    if paused {
      if !fm.fileExists(atPath: stopFile.path) { try Data().write(to: stopFile) }
    } else if fm.fileExists(atPath: stopFile.path) {
      try fm.removeItem(at: stopFile)
    }
  }

  /// A new log file for a run, named by its start time: data/logs/paper-2026-12-01_09-30-05.log.
  public static func newLogFile(in dir: URL, now: Date = Date()) throws -> URL {
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd_HH-mm-ss"
    return dir.appendingPathComponent("paper-\(f.string(from: now)).log")
  }

  /// Keeps the newest `keep` run logs and deletes older ones.
  public static func pruneLogs(in dir: URL, keep: Int) {
    let fm = FileManager.default
    guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return }
    let logs = files.filter { $0.lastPathComponent.hasPrefix("paper-") && $0.pathExtension == "log" }
      .sorted { $0.lastPathComponent > $1.lastPathComponent }
    for old in logs.dropFirst(keep) { try? fm.removeItem(at: old) }
  }

  /// Runs a short command (such as `npm run resume`) and returns its exit code and output.
  public static func run(_ executable: String, _ arguments: [String], directory: URL, environment: [String: String]) async -> (code: Int32, output: String) {
    await withCheckedContinuation { cont in
      DispatchQueue.global(qos: .userInitiated).async {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = arguments
        p.currentDirectoryURL = directory
        p.environment = environment
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        p.standardInput = FileHandle.nullDevice
        do {
          try p.run()
          let data = pipe.fileHandleForReading.readDataToEndOfFile()
          p.waitUntilExit()
          cont.resume(returning: (p.terminationStatus, String(decoding: data, as: UTF8.self)))
        } catch {
          cont.resume(returning: (-1, error.localizedDescription))
        }
      }
    }
  }

  /// npm prints its own "> the-watchman@0.4.0 resume" header; only the bot's lines are worth showing.
  public static func botOutput(_ npmOutput: String) -> String {
    npmOutput.split(separator: "\n", omittingEmptySubsequences: false)
      .filter { !$0.hasPrefix(">") }
      .joined(separator: "\n")
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }
}

public enum LogTail {
  /// The last lines of a log, without terminal color codes. Reads at most `maxBytes` from the end.
  public static func read(_ url: URL, maxBytes: Int = 256_000, maxLines: Int = 600) -> [String] {
    guard let h = try? FileHandle(forReadingFrom: url) else { return [] }
    defer { try? h.close() }
    let size = (try? h.seekToEnd()) ?? 0
    let start = size > UInt64(maxBytes) ? size - UInt64(maxBytes) : 0
    try? h.seek(toOffset: start)
    let data = (try? h.readToEnd()) ?? Data()
    var lines = String(decoding: data, as: UTF8.self).components(separatedBy: "\n")
    if start > 0, !lines.isEmpty { lines.removeFirst() } // the first line was cut in the middle
    if lines.last == "" { lines.removeLast() }
    return lines.suffix(maxLines).map(stripANSI)
  }

  public static func stripANSI(_ s: String) -> String {
    s.replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[ -/]*[@-~]", with: "", options: .regularExpression)
  }
}
