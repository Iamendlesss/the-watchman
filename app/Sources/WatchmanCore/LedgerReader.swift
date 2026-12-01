import Foundation
import SQLite3

/// One position from the ledger. Results are percent of cost, like the bot's reports.
public struct TradeRow: Identifiable, Equatable, Sendable {
  public var id: Int64
  public var symbol: String
  public var mint: String
  public var openedAt: Date
  public var closedAt: Date?
  public var exitReason: String?
  public var pnlSol: Double
  public var costSol: Double
  public var entrySizeSol: Double
  public var entryPrice: Double
  public var peakPrice: Double
  public var lastPrice: Double?
  public var recovered: Bool

  public var pnlPct: Double { costSol > 0 ? pnlSol / costSol : 0 }
  public var peakMultiple: Double { entryPrice > 0 ? peakPrice / entryPrice : 0 }
  /// The last seen price against the entry price (before any selling costs).
  public var priceMove: Double? {
    guard let p = lastPrice, entryPrice > 0 else { return nil }
    return p / entryPrice - 1
  }
  public var held: TimeInterval? { closedAt.map { $0.timeIntervalSince(openedAt) } }
}

public struct PeriodStats: Equatable, Sendable {
  public var trades: Int
  public var wins: Int
  /// Average result per trade, as a share of cost (the expectancy).
  public var avgPct: Double
  public var pnlSol: Double
  public var winRate: Double { trades > 0 ? Double(wins) / Double(trades) : 0 }

  public init(trades: Int, wins: Int, avgPct: Double, pnlSol: Double) {
    self.trades = trades
    self.wins = wins
    self.avgPct = avgPct
    self.pnlSol = pnlSol
  }

  public static let none = PeriodStats(trades: 0, wins: 0, avgPct: 0, pnlSol: 0)
}

public struct ClosedResult: Equatable, Sendable {
  public var closedAt: Date
  public var pnlSol: Double
  public var symbol: String
}

/// SOL added to the paper wallet between sessions (the bot's `top_ups` table).
public struct TopUp: Equatable, Sendable {
  public var at: Date
  public var amountSol: Double
  public var equityAfterSol: Double
  public init(at: Date, amountSol: Double, equityAfterSol: Double) {
    self.at = at
    self.amountSol = amountSol
    self.equityAfterSol = equityAfterSol
  }
}

/// One point of the equity curve: equity after the `trade`-th closed trade (0 is the starting wallet). A top-up
/// adds a point at the same trade count, so it shows as a step up.
public struct EquityPoint: Identifiable, Equatable, Sendable {
  public var id: Int
  public var trade: Int
  public var date: Date?
  public var equity: Double
  public var symbol: String?
  public var topUp: Double?
}

public enum EquityCurve {
  /// Realized equity: the starting wallet plus every closed trade's result and every top-up, in time order.
  public static func points(start: Double, results: [ClosedResult], topUps: [TopUp] = []) -> [EquityPoint] {
    var equity = start
    var trade = 0
    var out = [EquityPoint(id: 0, trade: 0, date: results.first?.closedAt ?? topUps.first?.at, equity: start, symbol: nil, topUp: nil)]
    var pending = topUps.sorted { $0.at < $1.at }[...]
    func addTopUps(through date: Date?) {
      while let u = pending.first, date.map({ u.at <= $0 }) ?? true {
        equity += u.amountSol
        out.append(EquityPoint(id: out.count, trade: trade, date: u.at, equity: equity, symbol: nil, topUp: u.amountSol))
        pending.removeFirst()
      }
    }
    for r in results {
      addTopUps(through: r.closedAt)
      equity += r.pnlSol
      trade += 1
      out.append(EquityPoint(id: out.count, trade: trade, date: r.closedAt, equity: equity, symbol: r.symbol, topUp: nil))
    }
    addTopUps(through: nil)
    return out
  }
}

public struct ExitStat: Identifiable, Equatable, Sendable {
  public var reason: String
  public var count: Int
  public var avgPct: Double
  public var id: String { reason }
}

public enum LedgerError: Error, Equatable, CustomStringConvertible {
  case missing(String)
  case sqlite(String)

  public var description: String {
    switch self {
    case .missing(let p): return "No ledger at \(p) yet. It is created the first time the bot runs."
    case .sqlite(let m): return "Ledger error: \(m)"
    }
  }
}

/// Reads the bot's SQLite ledger. The connection is opened read-only and set to query-only: the app never
/// writes to the ledger. Open one for each refresh and let it go afterwards.
public final class LedgerReader {
  private var db: OpaquePointer?
  /// True when the ledger was read in SQLite's immutable mode (see `init`).
  public private(set) var immutable = false

  public init(path: String) throws {
    guard FileManager.default.fileExists(atPath: path) else { throw LedgerError.missing(path) }
    // The ledger is in WAL mode. While the bot runs, its -wal and -shm files exist and a plain read-only open
    // works. After a clean stop SQLite removes them, and a read-only connection may not create them again, so
    // the open fails. The bot is not writing then, so the file is read as immutable instead: no locks, no side
    // files, nothing written.
    do {
      try open(path, flags: SQLITE_OPEN_READONLY)
      _ = try query("SELECT COUNT(*) FROM sqlite_master") { $0.int(0) }
    } catch {
      sqlite3_close_v2(db)
      db = nil
      // Immutable mode ignores the -wal file. That is only safe when the -wal is gone or empty, as after a clean
      // stop. With changes still waiting in it, reading the main file alone would show old numbers as current.
      let wal = (try? FileManager.default.attributesOfItem(atPath: path + "-wal")[.size] as? NSNumber)?.intValue ?? 0
      guard wal == 0 else {
        throw LedgerError.sqlite("the ledger can't be read right now (its -wal file has changes not yet merged). It reads again once the bot runs or stops cleanly.")
      }
      let uri = URL(fileURLWithPath: path).absoluteString + "?immutable=1"
      try open(uri, flags: SQLITE_OPEN_READONLY | SQLITE_OPEN_URI)
      immutable = true
    }
    sqlite3_busy_timeout(db, 2000)
    try execute("PRAGMA query_only = 1")
  }

  private func open(_ name: String, flags: Int32) throws {
    if sqlite3_open_v2(name, &db, flags, nil) != SQLITE_OK {
      let msg = db.map { String(cString: sqlite3_errmsg($0)) } ?? "cannot open"
      sqlite3_close_v2(db)
      db = nil
      throw LedgerError.sqlite(msg)
    }
  }

  deinit { sqlite3_close_v2(db) }

  /// Runs a statement with no results. Internal: only used for the query-only pragma (and by tests to prove
  /// that writes are refused).
  func execute(_ sql: String) throws {
    var err: UnsafeMutablePointer<CChar>?
    if sqlite3_exec(db, sql, nil, nil, &err) != SQLITE_OK {
      let msg = err.map { String(cString: $0) } ?? "unknown"
      sqlite3_free(err)
      throw LedgerError.sqlite(msg)
    }
  }

  private func query<T>(_ sql: String, _ args: [Double] = [], row: (Statement) -> T) throws -> [T] {
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
      throw LedgerError.sqlite(String(cString: sqlite3_errmsg(db)))
    }
    defer { sqlite3_finalize(stmt) }
    for (i, a) in args.enumerated() { sqlite3_bind_double(stmt, Int32(i + 1), a) }
    var out: [T] = []
    while true {
      let rc = sqlite3_step(stmt)
      if rc == SQLITE_ROW { out.append(row(Statement(stmt: stmt))) }
      else if rc == SQLITE_DONE { break }
      else { throw LedgerError.sqlite(String(cString: sqlite3_errmsg(db))) }
    }
    return out
  }

  private static let tradeColumns = """
    id, symbol, mint, opened_at, closed_at, exit_reason, realized_pnl_sol, cost_basis_sol, entry_size_sol,
    entry_price_sol, peak_price_sol, last_price_sol, recovered_initial
    """

  private static func trade(_ s: Statement) -> TradeRow {
    TradeRow(
      id: s.int(0), symbol: s.text(1), mint: s.text(2), openedAt: Date(milliseconds: s.double(3)),
      closedAt: s.isNull(4) ? nil : Date(milliseconds: s.double(4)), exitReason: s.isNull(5) ? nil : s.text(5),
      pnlSol: s.double(6), costSol: s.double(7), entrySizeSol: s.double(8), entryPrice: s.double(9),
      peakPrice: s.double(10), lastPrice: s.isNull(11) ? nil : s.double(11), recovered: s.int(12) != 0)
  }

  public func openPositions() throws -> [TradeRow] {
    try query("SELECT \(Self.tradeColumns) FROM positions WHERE status = 'open' ORDER BY opened_at", row: Self.trade)
  }

  public func recentClosed(limit: Int = 200) throws -> [TradeRow] {
    try query(
      "SELECT \(Self.tradeColumns) FROM positions WHERE status = 'closed' ORDER BY closed_at DESC LIMIT ?",
      [Double(limit)], row: Self.trade)
  }

  /// Closed trades between two times (all of them when both are nil). A trade at break-even or better counts as a
  /// win, as in `npm run report`.
  public func stats(since: Date? = nil, until: Date? = nil) throws -> PeriodStats {
    let from = (since?.timeIntervalSince1970 ?? 0) * 1000
    let to = (until?.timeIntervalSince1970 ?? 1e13) * 1000
    let rows = try query(
      """
      SELECT COUNT(*), COALESCE(SUM(realized_pnl_sol >= 0), 0), COALESCE(AVG(realized_pnl_sol / cost_basis_sol), 0),
             COALESCE(SUM(realized_pnl_sol), 0)
      FROM positions WHERE status = 'closed' AND closed_at >= ? AND closed_at <= ? AND cost_basis_sol > 0
      """, [from, to]
    ) { s in PeriodStats(trades: Int(s.int(0)), wins: Int(s.int(1)), avgPct: s.double(2), pnlSol: s.double(3)) }
    return rows.first ?? PeriodStats(trades: 0, wins: 0, avgPct: 0, pnlSol: 0)
  }

  public func exitBreakdown(since: Date? = nil) throws -> [ExitStat] {
    let from = (since?.timeIntervalSince1970 ?? 0) * 1000
    return try query(
      """
      SELECT COALESCE(exit_reason, 'unknown'), COUNT(*), AVG(realized_pnl_sol / cost_basis_sol)
      FROM positions WHERE status = 'closed' AND closed_at >= ? AND cost_basis_sol > 0
      GROUP BY 1 ORDER BY 2 DESC, 1
      """, [from]
    ) { s in ExitStat(reason: s.text(0), count: Int(s.int(1)), avgPct: s.double(2)) }
  }

  /// Every closed trade's result in the order they closed, for the equity curve.
  public func closedResults() throws -> [ClosedResult] {
    try query(
      "SELECT closed_at, realized_pnl_sol, symbol FROM positions WHERE status = 'closed' ORDER BY closed_at, id"
    ) { s in ClosedResult(closedAt: Date(milliseconds: s.double(0)), pnlSol: s.double(1), symbol: s.text(2)) }
  }

  /// The best closed trade (by percent of cost) between two times.
  public func best(since: Date, until: Date? = nil) throws -> TradeRow? {
    let to = (until?.timeIntervalSince1970 ?? 1e13) * 1000
    return try query(
      """
      SELECT \(Self.tradeColumns) FROM positions WHERE status = 'closed' AND closed_at >= ? AND closed_at <= ?
        AND cost_basis_sol > 0 ORDER BY realized_pnl_sol / cost_basis_sol DESC LIMIT 1
      """, [since.timeIntervalSince1970 * 1000, to], row: Self.trade
    ).first
  }

  /// Paper top-ups in time order. Ledgers from before top-ups have no such table, which reads as none.
  public func topUps() throws -> [TopUp] {
    let exists = try query("SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = 'top_ups'") { $0.int(0) }.first ?? 0
    guard exists > 0 else { return [] }
    return try query("SELECT ts, amount_sol, equity_after_sol FROM top_ups ORDER BY ts, id") {
      TopUp(at: Date(milliseconds: $0.double(0)), amountSol: $0.double(1), equityAfterSol: $0.double(2))
    }
  }

  /// The drawdown floor's high-water mark (the bot's `equity_peak`), or nil before the floor was ever used.
  public func peakEquity() throws -> Double? {
    let exists = try query("SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = 'equity_peak'") { $0.int(0) }.first ?? 0
    guard exists > 0 else { return nil }
    return try query("SELECT peak_sol FROM equity_peak WHERE id = 1") { $0.double(0) }.first
  }

  /// The halt that is blocking new trades, if any.
  public func activeHalt() throws -> String? {
    try query("SELECT reason FROM halts WHERE cleared_at IS NULL ORDER BY id DESC LIMIT 1") { $0.text(0) }.first
  }
}

/// A row of a running statement.
struct Statement {
  let stmt: OpaquePointer
  func isNull(_ i: Int32) -> Bool { sqlite3_column_type(stmt, i) == SQLITE_NULL }
  func double(_ i: Int32) -> Double { sqlite3_column_double(stmt, i) }
  func int(_ i: Int32) -> Int64 { sqlite3_column_int64(stmt, i) }
  func text(_ i: Int32) -> String { sqlite3_column_text(stmt, i).map { String(cString: $0) } ?? "" }
}
