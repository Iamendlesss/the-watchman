import Foundation

/// The chart's time ranges, as trading apps offer them.
public enum ChartRange: String, CaseIterable, Identifiable, Sendable {
  case day = "1D"
  case week = "1W"
  case month = "1M"
  case quarter = "3M"
  case session = "Session"
  case all = "All"

  public var id: String { rawValue }

  /// Where the range starts, or nil for all of it. `session` starts at the latest top-up (or covers everything).
  public func start(now: Date, sessionStart: Date?) -> Date? {
    switch self {
    case .day: return now.addingTimeInterval(-86_400)
    case .week: return now.addingTimeInterval(-7 * 86_400)
    case .month: return now.addingTimeInterval(-30 * 86_400)
    case .quarter: return now.addingTimeInterval(-91 * 86_400)
    case .session: return sessionStart
    case .all: return nil
    }
  }

  /// Candle size: hourly for short ranges, daily for long ones.
  public func candleUnit(span: TimeInterval) -> Calendar.Component {
    switch self {
    case .day, .week: return .hour
    case .session: return span < 4 * 86_400 ? .hour : .day
    case .month, .quarter, .all: return .day
    }
  }
}

/// One candle of equity: where it opened and closed in its hour or day, and its high and low.
public struct Candle: Identifiable, Equatable, Sendable {
  public var id: Int
  public var start: Date
  public var open: Double
  public var high: Double
  public var low: Double
  public var close: Double
  public var rising: Bool { close >= open }
}

public enum EquitySeries {
  /// The points inside a range, starting with the equity at the range's start and ending at `now`, so the line
  /// spans the whole range. Points need dates; the starting wallet has the first trade's date.
  public static func slice(_ points: [EquityPoint], from: Date?, now: Date) -> [EquityPoint] {
    let dated = points.filter { $0.date != nil }
    guard let last = dated.last else { return [] }
    var out: [EquityPoint]
    if let from {
      let before = dated.last { $0.date! < from }
      out = dated.filter { $0.date! >= from }
      // A range that begins exactly at a point (a session begins at its top-up) starts from that point, not from
      // the equity just before it.
      if let b = before, out.first?.date != from {
        out.insert(EquityPoint(id: -1, trade: b.trade, date: from, equity: b.equity, symbol: nil, topUp: nil), at: 0)
      }
    } else {
      out = dated
    }
    if out.isEmpty { out = [EquityPoint(id: -1, trade: last.trade, date: from ?? last.date, equity: last.equity, symbol: nil, topUp: nil)] }
    if let end = out.last, let d = end.date, d < now {
      out.append(EquityPoint(id: -2, trade: end.trade, date: now, equity: end.equity, symbol: nil, topUp: nil))
    }
    return out
  }

  /// Trading result over a slice: the change from trades only (top-ups left out), in SOL and as a share of the
  /// equity it started from.
  public static func change(_ slice: [EquityPoint]) -> (sol: Double, pct: Double) {
    guard let first = slice.first else { return (0, 0) }
    var sol = 0.0
    for (prev, p) in zip(slice, slice.dropFirst()) where p.topUp == nil { sol += p.equity - prev.equity }
    return (sol, first.equity > 0 ? sol / first.equity : 0)
  }

  /// Candles for a slice, one per hour or day with activity. A top-up starts a new candle, so it shows as a
  /// gap between candles rather than as a trading gain.
  public static func candles(_ slice: [EquityPoint], unit: Calendar.Component, calendar: Calendar = .current) -> [Candle] {
    var out: [Candle] = []
    var current: Candle?
    var currentKey: Date?
    for p in slice {
      guard let date = p.date else { continue }
      let key = calendar.dateInterval(of: unit, for: date)?.start ?? date
      if var c = current, key == currentKey, p.topUp == nil {
        c.high = max(c.high, p.equity)
        c.low = min(c.low, p.equity)
        c.close = p.equity
        current = c
        continue
      }
      if let c = current { out.append(c) }
      let open = p.topUp == nil ? (current?.close ?? p.equity) : p.equity
      current = Candle(id: out.count, start: key, open: open, high: max(open, p.equity), low: min(open, p.equity), close: p.equity)
      currentKey = key
    }
    if let c = current { out.append(c) }
    return out
  }
}
