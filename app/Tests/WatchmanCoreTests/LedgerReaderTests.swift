import Foundation
import SQLite3
import Testing
@testable import WatchmanCore

/// A small ledger with the bot's own table layout (src/ledger.ts), in WAL mode like the real one.
private final class TestLedger {
  let path: String
  private var db: OpaquePointer?

  init() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    path = dir.appendingPathComponent("ledger.sqlite").path
    #expect(sqlite3_open(path, &db) == SQLITE_OK)
    try exec("""
      PRAGMA journal_mode = WAL;
      CREATE TABLE positions (
        id INTEGER PRIMARY KEY AUTOINCREMENT, mint TEXT NOT NULL, symbol TEXT NOT NULL, strategy TEXT NOT NULL,
        status TEXT NOT NULL DEFAULT 'open', opened_at INTEGER NOT NULL, closed_at INTEGER,
        entry_price_sol REAL NOT NULL, entry_size_sol REAL NOT NULL, tokens REAL NOT NULL, tokens_initial REAL NOT NULL,
        cost_basis_sol REAL NOT NULL, fees_paid_sol REAL NOT NULL DEFAULT 0, realized_pnl_sol REAL NOT NULL DEFAULT 0,
        peak_price_sol REAL NOT NULL, recovered_initial INTEGER NOT NULL DEFAULT 0, exit_reason TEXT, gate_snapshot TEXT,
        last_price_sol REAL);
      CREATE TABLE halts (id INTEGER PRIMARY KEY AUTOINCREMENT, ts INTEGER NOT NULL, reason TEXT NOT NULL, cleared_at INTEGER);
      """)
  }

  deinit { close() }

  /// Like the bot stopping cleanly: SQLite folds the WAL back in and removes the -wal and -shm files. (Apple's
  /// own SQLite, which this test uses, keeps them after closing; the bot's SQLite deletes them, so do that here.)
  func close() {
    sqlite3_close(db)
    db = nil
    try? FileManager.default.removeItem(atPath: path + "-wal")
    try? FileManager.default.removeItem(atPath: path + "-shm")
  }

  func exec(_ sql: String) throws {
    var err: UnsafeMutablePointer<CChar>?
    if sqlite3_exec(db, sql, nil, nil, &err) != SQLITE_OK {
      defer { sqlite3_free(err) }
      throw LedgerError.sqlite(String(cString: err!))
    }
  }

  func add(_ symbol: String, opened: Double, closed: Double?, pnl: Double, cost: Double = 0.04, exit: String? = nil, peak: Double = 1.5, last: Double? = nil) throws {
    let status = closed == nil ? "open" : "closed"
    let closedSQL = closed.map { String(Int64($0)) } ?? "NULL"
    let exitSQL = exit.map { "'\($0)'" } ?? "NULL"
    let lastSQL = last.map { String($0) } ?? "NULL"
    try exec("""
      INSERT INTO positions (mint, symbol, strategy, status, opened_at, closed_at, entry_price_sol, entry_size_sol, tokens,
        tokens_initial, cost_basis_sol, realized_pnl_sol, peak_price_sol, exit_reason, last_price_sol)
      VALUES ('\(symbol)-mint', '\(symbol)', 'snipe', '\(status)', \(Int64(opened)), \(closedSQL), 1.0, 0.04, 100, 100,
        \(cost), \(pnl), \(peak), \(exitSQL), \(lastSQL));
      """)
  }
}

private let hour = 3_600_000.0

@Test func readsTradesAsPercentOfCost() throws {
  let t = try TestLedger()
  let now = Date().timeIntervalSince1970 * 1000
  try t.add("OLD", opened: now - 50 * hour, closed: now - 49 * hour, pnl: -0.012, exit: "hard stop-loss", peak: 1.0)
  try t.add("WIN", opened: now - 3 * hour, closed: now - 2 * hour, pnl: 0.02, exit: "trailing stop", peak: 2.4)
  try t.add("LOSS", opened: now - 2 * hour, closed: now - 1 * hour, pnl: -0.016, exit: "hard stop-loss", peak: 1.1)
  try t.add("EVEN", opened: now - 1 * hour, closed: now - 0.5 * hour, pnl: 0, exit: "time stop")
  try t.add("OPEN", opened: now - 0.1 * hour, closed: nil, pnl: 0, peak: 1.3, last: 1.2)

  let r = try LedgerReader(path: t.path)
  let open = try r.openPositions()
  #expect(open.map(\.symbol) == ["OPEN"])
  #expect(abs(open[0].priceMove! - 0.2) < 1e-9)
  #expect(open[0].closedAt == nil)

  let recent = try r.recentClosed(limit: 3)
  #expect(recent.map(\.symbol) == ["EVEN", "LOSS", "WIN"]) // newest first
  #expect(abs(recent[2].pnlPct - 0.5) < 1e-9) // 0.02 SOL on 0.04 SOL of cost
  #expect(recent[2].peakMultiple == 2.4)
  #expect(recent[1].held == 3600)

  let all = try r.stats()
  #expect(all.trades == 4)
  #expect(all.wins == 2) // break-even counts as a win, as in npm run report
  #expect(abs(all.avgPct - (-0.3 + 0.5 - 0.4 + 0) / 4) < 1e-9)
  #expect(abs(all.pnlSol - (-0.008)) < 1e-12)

  let day = try r.stats(since: Date().addingTimeInterval(-24 * 3600))
  #expect(day.trades == 3)
  #expect(abs(day.winRate - 2.0 / 3.0) < 1e-12)

  let exits = try r.exitBreakdown()
  #expect(exits.map(\.reason) == ["hard stop-loss", "time stop", "trailing stop"])
  #expect(exits[0].count == 2)
  #expect(abs(exits[0].avgPct - (-0.35)) < 1e-9)
}

@Test func emptyLedgerGivesZeros() throws {
  let t = try TestLedger()
  let r = try LedgerReader(path: t.path)
  #expect(try r.stats() == PeriodStats(trades: 0, wins: 0, avgPct: 0, pnlSol: 0))
  #expect(try r.exitBreakdown().isEmpty)
  #expect(try r.openPositions().isEmpty)
  #expect(try r.activeHalt() == nil)
}

@Test func findsTheActiveHalt() throws {
  let t = try TestLedger()
  try t.exec("INSERT INTO halts (ts, reason, cleared_at) VALUES (1, 'DAILY_LOSS: old', 2)")
  try t.exec("INSERT INTO halts (ts, reason) VALUES (3, 'DRAWDOWN: equity 0.95 is 30% below the mark')")
  let r = try LedgerReader(path: t.path)
  #expect(try r.activeHalt() == "DRAWDOWN: equity 0.95 is 30% below the mark")
}

@Test func neverWritesToTheLedger() throws {
  let t = try TestLedger()
  try t.add("A", opened: 1, closed: 2, pnl: 0.01, exit: "trailing stop")
  let r = try LedgerReader(path: t.path)
  #expect(throws: LedgerError.self) { try r.execute("DELETE FROM positions") }
  #expect(throws: LedgerError.self) { try r.execute("INSERT INTO halts (ts, reason) VALUES (1, 'x')") }
  #expect(try r.stats().trades == 1)
}

@Test func missingLedgerSaysSo() {
  #expect(throws: LedgerError.missing("/nonexistent/ledger.sqlite")) { try LedgerReader(path: "/nonexistent/ledger.sqlite") }
}

@Test func readsTheLedgerAfterTheBotHasStopped() throws {
  let t = try TestLedger()
  try t.add("A", opened: 1, closed: 2, pnl: 0.01, exit: "trailing stop")
  t.close()
  #expect(!FileManager.default.fileExists(atPath: t.path + "-shm")) // what a clean stop leaves behind
  let r = try LedgerReader(path: t.path)
  #expect(r.immutable)
  #expect(try r.stats().trades == 1)
  #expect(throws: LedgerError.self) { try r.execute("DELETE FROM positions") }
  #expect(!FileManager.default.fileExists(atPath: t.path + "-wal")) // reading created nothing
  #expect(!FileManager.default.fileExists(atPath: t.path + "-shm"))
}

@Test func readsNormallyWhileTheBotRuns() throws {
  let t = try TestLedger()
  try t.add("A", opened: 1, closed: 2, pnl: 0.01, exit: "trailing stop")
  let r = try LedgerReader(path: t.path)
  #expect(!r.immutable)
  try t.add("B", opened: 3, closed: 4, pnl: -0.01, exit: "hard stop-loss")
  #expect(try r.stats().trades == 2) // sees new writes
}

@Test func equityCurveAddsEachResultInOrder() throws {
  let t = try TestLedger()
  try t.add("FIRST", opened: 1000, closed: 2000, pnl: 0.5, exit: "trailing stop")
  try t.add("SECOND", opened: 1500, closed: 3000, pnl: -0.25, exit: "hard stop-loss")
  let r = try LedgerReader(path: t.path)
  let results = try r.closedResults()
  #expect(results.map(\.symbol) == ["FIRST", "SECOND"])
  let curve = EquityCurve.points(start: 3.75, results: results)
  #expect(curve.map(\.equity) == [3.75, 4.25, 4.0])
  #expect(curve.map(\.trade) == [0, 1, 2])
  #expect(curve.last?.symbol == "SECOND")
  #expect(EquityCurve.points(start: 1, results: []).map(\.equity) == [1])
}

@Test func sessionStatsAndBestTradeStayInsideTheWindow() throws {
  let t = try TestLedger()
  let now = Date().timeIntervalSince1970 * 1000
  try t.add("BEFORE", opened: now - 10 * hour, closed: now - 9 * hour, pnl: 0.04, exit: "trailing stop")
  try t.add("IN1", opened: now - 3 * hour, closed: now - 2 * hour, pnl: 0.02, exit: "trailing stop")
  try t.add("IN2", opened: now - 2 * hour, closed: now - 1.5 * hour, pnl: -0.01, exit: "hard stop-loss")
  try t.add("AFTER", opened: now - 0.5 * hour, closed: now - 0.2 * hour, pnl: 0.03, exit: "trailing stop")
  let r = try LedgerReader(path: t.path)
  let start = Date(milliseconds: now - 4 * hour), end = Date(milliseconds: now - 1 * hour)
  let s = try r.stats(since: start, until: end)
  #expect(s.trades == 2)
  #expect(try r.best(since: start, until: end)?.symbol == "IN1")
  #expect(try r.best(since: Date()) == nil)
}

@Test func readsTheStartingWalletFromTheConfigOnly() throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: dir.appendingPathComponent("config"), withIntermediateDirectories: true)
  #expect(ConfigPeek.startingSol(projectDir: dir) == nil)
  try Data(#"{"mode":"paper","wallet":{"startingSol":3.75}}"#.utf8).write(to: dir.appendingPathComponent("config/config.json"))
  #expect(ConfigPeek.startingSol(projectDir: dir) == 3.75)
}

@Test func refusesToShowOldNumbersWhenTheWalHasChanges() throws {
  let t = try TestLedger()
  try t.add("IN_WAL", opened: 1, closed: 2, pnl: 0.01, exit: "trailing stop") // still in the -wal file
  // A copy with the -wal but no -shm: what a crash can leave behind.
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  let copy = dir.appendingPathComponent("ledger.sqlite").path
  try FileManager.default.copyItem(atPath: t.path, toPath: copy)
  try FileManager.default.copyItem(atPath: t.path + "-wal", toPath: copy + "-wal")
  #expect((try FileManager.default.attributesOfItem(atPath: copy + "-wal")[.size] as? NSNumber)?.intValue ?? 0 > 0)
  // Where SQLite can add its -shm file, it reads the -wal properly and sees the trade.
  #expect(try LedgerReader(path: copy).stats().trades == 1)
  try? FileManager.default.removeItem(atPath: copy + "-shm")
  // Where it can't, the plain read-only open fails, and the reader must refuse rather than read old data.
  try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
  defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path) }
  #expect(throws: LedgerError.self) { try LedgerReader(path: copy) }
}

@Test func topUpsStepTheEquityCurveUp() throws {
  let t = try TestLedger()
  try t.add("A", opened: 1000, closed: 2000, pnl: -0.5, exit: "hard stop-loss")
  try t.add("B", opened: 5000, closed: 6000, pnl: 0.25, exit: "trailing stop")
  let r = try LedgerReader(path: t.path)
  #expect(try r.topUps().isEmpty) // a ledger from before top-ups has no such table
  try t.exec("""
    CREATE TABLE top_ups (id INTEGER PRIMARY KEY AUTOINCREMENT, ts INTEGER NOT NULL, amount_sol REAL NOT NULL,
      equity_after_sol REAL NOT NULL, note TEXT);
    INSERT INTO top_ups (ts, amount_sol, equity_after_sol, note) VALUES (3000, 1.75, 5, 'top-up to 5 SOL');
    """)
  let ups = try LedgerReader(path: t.path).topUps()
  #expect(ups == [TopUp(at: Date(milliseconds: 3000), amountSol: 1.75, equityAfterSol: 5)])
  let curve = EquityCurve.points(start: 3.75, results: try r.closedResults(), topUps: ups)
  #expect(curve.map(\.equity) == [3.75, 3.25, 5.0, 5.25])
  #expect(curve.map(\.trade) == [0, 1, 1, 2]) // the top-up sits between trade 1 and trade 2
  #expect(curve.map(\.id) == [0, 1, 2, 3])
  #expect(curve[2].topUp == 1.75)
  // A top-up after the last trade still shows.
  #expect(EquityCurve.points(start: 1, results: [], topUps: [TopUp(at: Date(), amountSol: 4, equityAfterSol: 5)]).map(\.equity) == [1, 5])
}

@Test func olderStatusFilesWithoutTopUpFieldsStillDecode() throws {
  let json = #"{"version":1,"kind":"paper","state":"stopped","pid":1,"startedAt":1,"updatedAt":2,"stoppedAt":2,"mode":"paper","stopFile":"/x/STOP","stopFilePresent":false,"logFile":null,"scan":null,"paper":{"equitySol":1.5,"startingSol":3,"openPositions":0,"closed":1,"wins":0,"losses":1,"realizedPnlSol":-1.5,"floorSol":null,"peakSol":null,"halt":null,"enteredThisRun":0,"exitsThisRun":0},"settings":[]}"#
  let s = try JSONDecoder().decode(RunStatus.self, from: Data(json.utf8))
  #expect(s.paper?.baselineSol == nil)
  #expect(s.paper?.sinceStart == -0.5) // falls back to the starting wallet
  #expect(Fmt.trim(5) == "5")
  #expect(Fmt.trim(3.75) == "3.75")
}

@Test func readsTheHighWaterMark() throws {
  let t = try TestLedger()
  #expect(try LedgerReader(path: t.path).peakEquity() == nil) // no floor table yet
  try t.exec("""
    CREATE TABLE equity_peak (id INTEGER PRIMARY KEY CHECK (id = 1), peak_sol REAL NOT NULL, set_at INTEGER NOT NULL, reset_at INTEGER NOT NULL);
    INSERT INTO equity_peak VALUES (1, 5.0, 1, 1);
    """)
  #expect(try LedgerReader(path: t.path).peakEquity() == 5.0)
}
