import Foundation
import Testing
@testable import WatchmanCore

private func tempDir() throws -> URL {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  return dir
}

private func waitFor(_ seconds: Double = 5, _ cond: () -> Bool) async -> Bool {
  let end = Date().addingTimeInterval(seconds)
  while Date() < end {
    if cond() { return true }
    try? await Task.sleep(for: .milliseconds(50))
  }
  return cond()
}

@Test func settingsComeFromTheBundleOrTheEnvironment() {
  #expect(AppSettings.load(bundle: .main, env: [:]) == nil) // the test runner has no Watchman keys
  let s = AppSettings.load(env: ["WATCHMAN_PROJECT_DIR": "/p/the-watchman", "WATCHMAN_NODE_DIR": "/usr/local/bin"])
  #expect(s?.ledger.path == "/p/the-watchman/data/ledger.sqlite")
  #expect(s?.statusFile.path == "/p/the-watchman/data/status.json")
  #expect(s?.defaultStopFile.path == "/p/the-watchman/STOP")
  #expect(s?.npm == "/usr/local/bin/npm")
}

@Test func paperLaunchIsTheTerminalCommand() throws {
  let s = AppSettings(projectDir: URL(fileURLWithPath: "/p/the-watchman"), nodeDir: "/usr/local/bin")
  let spec = LaunchSpec.paper(s, logFile: URL(fileURLWithPath: "/p/the-watchman/data/logs/paper-x.log"))
  #expect(spec.executable == "/usr/bin/caffeinate")
  #expect(spec.arguments == ["-i", "/usr/local/bin/npm", "run", "paper"])
  #expect(spec.directory == "/p/the-watchman")
  #expect(spec.environment["PATH"] == "/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin")
  #expect(spec.environment["WATCHMAN_LOG_FILE"] == "/p/the-watchman/data/logs/paper-x.log")
  // Only a fixed, small environment is passed on: nothing like keys from the app's own environment.
  #expect(Set(spec.environment.keys).isSubset(of: ["PATH", "HOME", "LANG", "USER", "LOGNAME", "TMPDIR", "WATCHMAN_LOG_FILE"]))
}

@Test func spawnsInItsOwnGroupWithOutputInTheLogAndStopsOnCtrlC() async throws {
  let dir = try tempDir()
  let log = dir.appendingPathComponent("run.log")
  // Started like the bot (its arguments name src/cli.ts), because the app only ever signals the bot.
  let script = """
    trap 'echo got-ctrl-c; exit 0' INT
    echo "started in $(pwd)"
    echo "log is $WATCHMAN_LOG_FILE"
    echo oops >&2
    while true; do sleep 0.05; done
    """
  let spec = LaunchSpec(
    executable: "/bin/sh", arguments: ["-c", script, "src/cli.ts"],
    environment: ["PATH": "/usr/bin:/bin", "WATCHMAN_LOG_FILE": log.path], directory: dir.path, logFile: log.path)
  let pid = try BotControl.spawn(spec)
  #expect(getpgid(pid) == pid) // its own process group, apart from the app
  let started = await waitFor { LogTail.read(log).contains("oops") }
  #expect(started)
  let lines = LogTail.read(log)
  #expect(lines.contains { $0.hasPrefix("started in /") && $0.hasSuffix("/\(dir.lastPathComponent)") }) // ran in the folder it was given
  #expect(lines.contains("log is \(log.path)"))

  #expect(BotControl.interrupt(pid))
  let stopped = await waitFor { !processIsAlive(pid) }
  #expect(stopped)
  #expect(LogTail.read(log).last == "got-ctrl-c")
}

@Test func failsClearlyWhenTheProgramIsMissing() throws {
  let dir = try tempDir()
  let spec = LaunchSpec(executable: "/nonexistent/npm", arguments: [], environment: [:], directory: dir.path, logFile: dir.appendingPathComponent("l.log").path)
  #expect(throws: ControlError.self) { try BotControl.spawn(spec) }
}

@Test func pausingNewEntriesIsTheStopFile() throws {
  let stop = try tempDir().appendingPathComponent("STOP")
  try BotControl.setEntriesPaused(true, stopFile: stop)
  #expect(FileManager.default.fileExists(atPath: stop.path))
  #expect(try Data(contentsOf: stop).isEmpty)
  try BotControl.setEntriesPaused(true, stopFile: stop) // already paused: no change
  try BotControl.setEntriesPaused(false, stopFile: stop)
  #expect(!FileManager.default.fileExists(atPath: stop.path))
  try BotControl.setEntriesPaused(false, stopFile: stop) // already allowed: no error
}

@Test func logFilesAreNamedByStartTimeAndPruned() throws {
  let dir = try tempDir().appendingPathComponent("logs")
  var c = DateComponents()
  (c.year, c.month, c.day, c.hour, c.minute, c.second) = (2026, 12, 1, 9, 30, 5)
  let date = Calendar.current.date(from: c)!
  let f = try BotControl.newLogFile(in: dir, now: date)
  #expect(f.lastPathComponent == "paper-2026-12-01_09-30-05.log")
  for i in 1...5 { try Data().write(to: dir.appendingPathComponent("paper-2026-11-0\(i)_00-00-00.log")) }
  try Data().write(to: dir.appendingPathComponent("notes.txt"))
  BotControl.pruneLogs(in: dir, keep: 2)
  let left = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
  #expect(left == ["notes.txt", "paper-2026-11-04_00-00-00.log", "paper-2026-11-05_00-00-00.log"])
}

@Test func logTailKeepsTheLastLinesWithoutColorCodes() throws {
  let log = try tempDir().appendingPathComponent("run.log")
  let text = (1...2000).map { "line \($0) \u{1B}[32mgreen\u{1B}[0m" }.joined(separator: "\n") + "\n"
  try Data(text.utf8).write(to: log)
  let lines = LogTail.read(log, maxBytes: 10_000, maxLines: 100)
  #expect(lines.count == 100)
  #expect(lines.last == "line 2000 green")
  #expect(lines.first == "line 1901 green")
  #expect(LogTail.read(log.deletingLastPathComponent().appendingPathComponent("none.log")).isEmpty)
}

@Test func npmHeaderLinesAreDropped() {
  let out = "\n> the-watchman@0.4.0 resume\n> tsx src/cli.ts resume\n\nHalt cleared (DRAWDOWN: x). The bot may open positions again.\n"
  #expect(BotControl.botOutput(out) == "Halt cleared (DRAWDOWN: x). The bot may open positions again.")
}

@Test func runsAShortCommandAndReturnsItsOutput() async throws {
  let r = await BotControl.run("/bin/sh", ["-c", "echo hello; exit 3"], directory: try tempDir(), environment: ["PATH": "/usr/bin:/bin"])
  #expect(r.code == 3)
  #expect(r.output == "hello\n")
}

@Test func neverSignalsAProcessThatIsNotTheBot() async throws {
  let p = Process()
  p.executableURL = URL(fileURLWithPath: "/bin/sleep")
  p.arguments = ["5"]
  try p.run()
  defer { p.terminate() }
  #expect(!BotControl.interrupt(p.processIdentifier))
  BotControl.forceKill(pid: p.processIdentifier, group: nil)
  try await Task.sleep(for: .milliseconds(200))
  #expect(p.isRunning) // left alone
}
