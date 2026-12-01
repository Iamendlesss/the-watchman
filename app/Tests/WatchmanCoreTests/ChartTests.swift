import Foundation
import Testing
@testable import WatchmanCore

private let t0 = Date(timeIntervalSince1970: 1_764_547_200)  // 2025-12-01 00:00 UTC
private func point(_ id: Int, _ minutes: Double, _ equity: Double, topUp: Double? = nil) -> EquityPoint {
  EquityPoint(id: id, trade: id, date: t0.addingTimeInterval(minutes * 60), equity: equity, symbol: nil, topUp: topUp)
}
private var utc: Calendar {
  var c = Calendar(identifier: .gregorian)
  c.timeZone = TimeZone(identifier: "UTC")!
  return c
}

@Test func rangesStartWhereTradingAppsStartThem() {
  let now = t0.addingTimeInterval(10 * 86_400)
  #expect(ChartRange.day.start(now: now, sessionStart: nil) == now.addingTimeInterval(-86_400))
  #expect(ChartRange.week.start(now: now, sessionStart: nil) == now.addingTimeInterval(-7 * 86_400))
  #expect(ChartRange.session.start(now: now, sessionStart: t0) == t0)
  #expect(ChartRange.all.start(now: now, sessionStart: t0) == nil)
  #expect(ChartRange.day.candleUnit(span: 86_400) == .hour)
  #expect(ChartRange.all.candleUnit(span: 90 * 86_400) == .day)
  #expect(ChartRange.session.candleUnit(span: 86_400) == .hour)
}

@Test func sliceStartsAtTheRangeAndRunsToNow() {
  let pts = [point(0, 0, 3.0), point(1, 60, 2.8), point(2, 120, 2.9), point(3, 180, 3.1)]
  let now = t0.addingTimeInterval(300 * 60)
  let s = EquitySeries.slice(pts, from: t0.addingTimeInterval(90 * 60), now: now)
  #expect(s.map(\.equity) == [2.8, 2.9, 3.1, 3.1]) // equity at the range start, the points inside it, then now
  #expect(s.first?.date == t0.addingTimeInterval(90 * 60))
  #expect(s.last?.date == now)
  #expect(EquitySeries.slice(pts, from: nil, now: now).count == 5)
  // A range with no trades in it is a flat line at the equity of the time.
  let quiet = EquitySeries.slice(pts, from: t0.addingTimeInterval(240 * 60), now: now)
  #expect(quiet.map(\.equity) == [3.1, 3.1])
  #expect(EquitySeries.slice([], from: nil, now: now).isEmpty)
}

@Test func changeCountsTradesButNotTopUps() {
  let s = [point(0, 0, 1.0), point(1, 10, 0.9), point(2, 20, 5.0, topUp: 4.1), point(3, 30, 5.5)]
  let c = EquitySeries.change(s)
  #expect(abs(c.sol - 0.4) < 1e-12) // -0.1 then +0.5; the 4.1 SOL top-up is not a result
  #expect(abs(c.pct - 0.4) < 1e-12)
  #expect(EquitySeries.change([]).sol == 0)
}

@Test func candlesHaveOpenHighLowCloseAndBreakAtTopUps() {
  let s = [
    point(0, 0, 3.0), point(1, 20, 2.7), point(2, 40, 3.2),  // hour 0: open 3.0, low 2.7, high 3.2, close 3.2
    point(3, 70, 3.1),  // hour 1: opens at the previous close
    point(4, 80, 5.0, topUp: 1.9), point(5, 100, 4.8),  // a top-up starts a fresh candle in the same hour
  ]
  let c = EquitySeries.candles(s, unit: .hour, calendar: utc)
  #expect(c.count == 3)
  #expect(c[0] == Candle(id: 0, start: t0, open: 3.0, high: 3.2, low: 2.7, close: 3.2))
  #expect(c[1].open == 3.2 && c[1].close == 3.1 && !c[1].rising)
  #expect(c[2].open == 5.0 && c[2].close == 4.8 && c[2].low == 4.8 && c[2].high == 5.0)
  #expect(c.map(\.id) == [0, 1, 2])
}

@Test func aSessionStartsAtItsTopUpNotBeforeIt() {
  let pts = [point(0, 0, 3.0), point(1, 60, 1.1), point(2, 120, 5.0, topUp: 3.9), point(3, 180, 5.2)]
  let s = EquitySeries.slice(pts, from: t0.addingTimeInterval(120 * 60), now: t0.addingTimeInterval(240 * 60))
  #expect(s.map(\.equity) == [5.0, 5.2, 5.2]) // no jump up from 1.1 at the start
}
