import Foundation

/// What the bot writes to `data/status.json` every couple of seconds while it runs (see `src/status.ts`).
/// The keys must match the bot's; `tests/paper.e2e.test.ts` checks them against `Fixtures/status-sample.json`.
public struct RunStatus: Codable, Equatable, Sendable {
  public var version: Int
  public var kind: String
  public var state: String
  public var pid: Int32
  public var startedAt: Double
  public var updatedAt: Double
  public var stoppedAt: Double?
  public var mode: String
  public var stopFile: String
  public var stopFilePresent: Bool
  public var logFile: String?
  public var scan: ScanStatus?
  public var paper: PaperStatus?
  public var settings: [Setting]

  public var started: Date { Date(milliseconds: startedAt) }
  public var updated: Date { Date(milliseconds: updatedAt) }
  public var stopped: Date? { stoppedAt.map(Date.init(milliseconds:)) }
}

public struct ScanStatus: Codable, Equatable, Sendable {
  public var launches: Int
  public var skippedAtLaunch: Int
  public var droppedEarly: Int
  public var judged: Int
  public var passed: Int
  public var streamingCoins: Int
  public var dataMb: Double
  public var connections: Int
  public var openConnections: Int
  public var streamDrops: Int
  public var blindSec: Int
  public var backupUses: Int
  public var backupOpen: Bool
  public var backupSec: Int
  public var backupCredits: Int
  public var rpcCalls: Int
  public var creditsToday: Int
  public var creditBudget: Int
  public var decodeErrors: Int

  /// Share of the coins judged at the final gate that passed.
  public var passRate: Double? { judged > 0 ? Double(passed) / Double(judged) : nil }
}

public struct PaperStatus: Codable, Equatable, Sendable {
  public var equitySol: Double
  public var startingSol: Double
  /// Paper top-ups and the baseline equity is measured from. Optional: status files from before top-ups lack them.
  public var topUpsSol: Double?
  public var baselineSol: Double?
  public var baselineSince: String?
  public var openPositions: Int
  public var closed: Int
  public var wins: Int
  public var losses: Int
  public var realizedPnlSol: Double
  public var floorSol: Double?
  public var peakSol: Double?
  public var halt: String?
  public var enteredThisRun: Int
  public var exitsThisRun: Int

  /// Change since the baseline: the latest top-up, or the start when there has been none.
  public var sinceStart: Double {
    let base = baselineSol ?? startingSol
    return base > 0 ? equitySol / base - 1 : 0
  }
  /// How far equity is above the drawdown floor, as a share of equity.
  public var aboveFloor: Double? {
    guard let f = floorSol, equitySol > 0 else { return nil }
    return 1 - f / equitySol
  }
}

public struct Setting: Codable, Equatable, Sendable, Identifiable {
  public var group: String
  public var label: String
  public var value: String
  public var id: String { "\(group)/\(label)" }
}

public extension Date {
  init(milliseconds: Double) { self.init(timeIntervalSince1970: milliseconds / 1000) }
}

public enum StatusFile {
  public static func load(_ url: URL) -> RunStatus? {
    guard let data = try? Data(contentsOf: url) else { return nil }
    return try? JSONDecoder().decode(RunStatus.self, from: data)
  }
}

/// What the app shows about the bot process.
public enum BotState: Equatable, Sendable {
  /// No status file yet: the bot has not run since this version.
  case neverRun
  case running(since: Date)
  /// Its process is alive but it has not written its status for a while.
  case notResponding(lastUpdate: Date)
  case stopped(at: Date?)
  /// The status says running, but its process is gone (a crash, or the Mac restarted).
  case endedUnexpectedly(lastUpdate: Date)

  public var isRunning: Bool {
    switch self {
    case .running, .notResponding: return true
    default: return false
    }
  }

  /// `isBot` must say whether the pid is still the bot. Checking only that some process has the pid is not enough:
  /// after a crash or a restart another program can have it, and Stop would then signal that program.
  public static func of(
    _ status: RunStatus?, now: Date, freshSeconds: TimeInterval = 20, isBot: (Int32) -> Bool = processIsBot
  ) -> BotState {
    guard let s = status else { return .neverRun }
    if s.state != "running" { return .stopped(at: s.stopped) }
    guard isBot(s.pid) else { return .endedUnexpectedly(lastUpdate: s.updated) }
    return now.timeIntervalSince(s.updated) <= freshSeconds ? .running(since: s.started) : .notResponding(lastUpdate: s.updated)
  }
}

public func processIsAlive(_ pid: Int32) -> Bool {
  guard pid > 0 else { return false }
  return kill(pid, 0) == 0 || errno == EPERM
}

/// A process's arguments (argv), or nil when they can't be read (no such process, or another user's).
public func processArguments(_ pid: Int32) -> [String]? {
  guard pid > 0 else { return nil }
  var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
  var size = 0
  guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
  var buffer = [UInt8](repeating: 0, count: size)
  guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
  // Layout: argc, the executable path, padding zeros, then argc zero-terminated arguments.
  let argc = Int(buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
  var i = MemoryLayout<Int32>.size
  while i < size, buffer[i] != 0 { i += 1 }
  while i < size, buffer[i] == 0 { i += 1 }
  var args: [String] = []
  while args.count < argc, i < size {
    let start = i
    while i < size, buffer[i] != 0 { i += 1 }
    args.append(String(decoding: buffer[start..<i], as: UTF8.self))
    i += 1
  }
  return args
}

/// Whether `pid` is a live process running the bot: one of its arguments is the bot's `cli.ts`. The bot always runs
/// as this user, so its arguments are readable. Anything else with that pid is not the bot.
public func processIsBot(_ pid: Int32) -> Bool {
  guard processIsAlive(pid), let args = processArguments(pid) else { return false }
  return args.contains { $0 == "cli.ts" || $0.hasSuffix("/cli.ts") }
}
