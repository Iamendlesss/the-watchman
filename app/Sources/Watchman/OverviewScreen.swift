import Charts
import SwiftUI
import WatchmanCore

/// The first thing you see: the wallet, how it has moved, and what happened lately.
struct OverviewScreen: View {
  let model: AppModel
  var showTrades: () -> Void = {}

  var body: some View {
    ScrollView { OverviewContent(model: model, showTrades: showTrades) }
      .scrollContentBackground(.hidden)
      .background(Theme.background)
  }
}

/// The overview's contents without the scroll view (so `--snapshot` can draw it).
struct OverviewContent: View {
  let model: AppModel
  var showTrades: () -> Void = {}

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.s16) {
      PageHeader(model: model, title: "Overview", subtitle: "Paper trading on pump.fun. No real money moves.")
      AlertBanners(model: model)
      if model.settings == nil {
        Card { EmptyState(icon: "folder.badge.questionmark", title: "The app doesn't know where the bot is", message: "Rebuild it from the project folder with npm run app.") }
      } else {
        EquityChartCard(model: model)
        if let s = model.lastSession, !model.state.isRunning { SessionCard(session: s) }
        HStack(alignment: .top, spacing: Theme.s12) {
          if model.sessionStart != nil { PeriodCard(title: "This session", stats: model.session) }
          PeriodCard(title: "Last 24 hours", stats: model.day)
          PeriodCard(title: "Last 7 days", stats: model.week)
          PeriodCard(title: "All time", stats: model.allTime)
        }
        HStack(alignment: .top, spacing: Theme.s12) {
          OpenPositionsCard(model: model).frame(maxWidth: .infinity)
          RunCard(model: model).frame(width: 320)
        }
        HStack(alignment: .top, spacing: Theme.s12) {
          RecentTradesCard(trades: Array(model.scopedTrades.prefix(8)), showAll: showTrades).frame(maxWidth: .infinity)
          ExitsCard(exits: model.exits).frame(maxWidth: .infinity)
        }
      }
    }
    .padding(.horizontal, Theme.s32)
    .padding(.top, Theme.s24)
    .padding(.bottom, Theme.s32)
    .frame(maxWidth: 1280)
    .frame(maxWidth: .infinity)
  }
}

/// A page title with the shared actions: refresh, new session, pause, start/stop.
struct PageHeader: View {
  let model: AppModel
  let title: String
  let subtitle: String

  var body: some View {
    HStack(alignment: .center, spacing: Theme.s8) {
      VStack(alignment: .leading, spacing: 2) {
        Text(title).font(Theme.title).foregroundStyle(Theme.text)
        HStack(spacing: Theme.s4) {
          Text(subtitle)
          if let t = model.lastRefresh { Text("· Updated \(t.formatted(date: .omitted, time: .standard))") }
        }
        .font(Theme.caption).foregroundStyle(Theme.textTertiary)
      }
      Spacer()
      Button { model.refreshNow() } label: { Image(systemName: "arrow.clockwise") }
        .buttonStyle(IconButtonStyle()).help("Refresh the balance and trade history (⌘R)")
      Button("New Session…") { model.showNewSession = true }
        .buttonStyle(SecondaryButtonStyle())
        .help("Set the paper balance for a fresh session. Trade history is kept. (⇧⌘N)")
      Button(model.entriesPaused ? "Allow Entries" : "Pause Entries") { model.setEntriesPaused(!model.entriesPaused) }
        .buttonStyle(SecondaryButtonStyle())
        .help("The STOP file: no new trades, open positions keep their exits (⇧⌘P)")
      MainControl(model: model)
    }
  }
}

/// Equity over time, as trading apps draw it: a range selector, line or candles, a price axis on the right,
/// a dotted reference at the range's starting value, the drawdown floor, and a crosshair on hover.
private struct EquityChartCard: View {
  let model: AppModel

  var body: some View {
    let series = model.rangeSeries
    let change = EquitySeries.change(series)
    let candles = EquitySeries.candles(series, unit: model.range.candleUnit(span: span(series)))
    let hover = hovered(series, candles)
    Card(padding: Theme.s16) {
      HStack(alignment: .top) {
        VStack(alignment: .leading, spacing: Theme.s4) {
          Text(hover?.label ?? (model.state.isRunning ? "Equity" : "Realized equity")).font(Theme.caption).foregroundStyle(Theme.textTertiary)
          if let value = hover?.value ?? model.equity {
            Text(Fmt.sol(value)).font(Theme.hero).foregroundStyle(Theme.text)
          } else {
            Text("No trades yet").font(Theme.hero).foregroundStyle(Theme.textSecondary)
          }
          HStack(spacing: Theme.s8) {
            if !series.isEmpty {
              Text("\(Fmt.signedSol(change.sol)) SOL (\(Fmt.pct(change.pct)))").font(Theme.bodyNumber).foregroundStyle(Theme.result(change.sol))
              Text(rangeWords).font(Theme.caption).foregroundStyle(Theme.textTertiary)
            }
          }
        }
        Spacer()
        VStack(alignment: .trailing, spacing: Theme.s8) {
          Picker("Range", selection: Binding(get: { model.range }, set: { model.chosenRange = $0; model.fitChart() })) {
            ForEach(ChartRange.allCases.filter { $0 != .session || model.sessionStart != nil }) { Text($0.rawValue).tag($0) }
          }
          .pickerStyle(.segmented).labelsHidden().fixedSize()
          HStack(spacing: Theme.s4) {
            Button { model.zoomOut() } label: { Image(systemName: "minus.magnifyingglass") }
              .buttonStyle(IconButtonStyle()).help("Zoom out (⌘−)").disabled(model.chartZoom >= 1)
            Button { model.zoomIn() } label: { Image(systemName: "plus.magnifyingglass") }
              .buttonStyle(IconButtonStyle()).help("Zoom in (⌘=), or pinch on the trackpad")
            Button { model.fitChart() } label: { Image(systemName: "arrow.left.and.right") }
              .buttonStyle(IconButtonStyle()).help("Fit the whole range (⌘0)").disabled(model.chartZoom >= 1)
            Picker("Chart", selection: Binding(get: { model.chartKind }, set: { model.chartKind = $0; model.fitChart() })) {
              Image(systemName: "chart.xyaxis.line").help("Line").tag(ChartKind.line)
              Image(systemName: "chart.bar.xaxis").help("Candles").tag(ChartKind.candles)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
          }
        }
      }
      if series.count > 1 {
        GeometryReader { g in
          chart(series: series, candles: candles, up: change.sol >= 0, width: g.size.width)
        }
        .frame(height: 280)
        .simultaneousGesture(
          MagnifyGesture()
            .onChanged { v in model.chartZoom = min(1, max(0.04, model.pinchBase / v.magnification)) }
            .onEnded { _ in model.pinchBase = model.chartZoom })
        .onChange(of: model.chartZoom) { anchorToLatest(series: series, candles: candles) }
        .onAppear { anchorToLatest(series: series, candles: candles) }
        legend
      } else {
        EmptyState(icon: "chart.xyaxis.line", title: "Nothing to chart yet", message: "Equity appears here as trades close.").frame(height: 260)
      }
    }
  }

  private var rangeWords: String {
    switch model.range {
    case .day: return "past day"
    case .week: return "past week"
    case .month: return "past month"
    case .quarter: return "past 3 months"
    case .session: return model.baseline.map { "since \($0.since)" } ?? "this session"
    case .all: return "all time, trades only"
    }
  }

  private var legend: some View {
    HStack(spacing: Theme.s16) {
      if let floor = model.floor {
        HStack(spacing: 6) {
          Rectangle().fill(Theme.warning).frame(width: 12, height: 1.5)
          Text("Drawdown floor \(Fmt.sol(floor))").font(Theme.caption).foregroundStyle(Theme.textSecondary)
        }
      }
      HStack(spacing: 6) {
        Rectangle().fill(Theme.textTertiary).frame(width: 12, height: 1)
        Text("Value at the start of the range").font(Theme.caption).foregroundStyle(Theme.textSecondary)
      }
      if model.topUps.contains(where: { t in model.rangeSeries.first.flatMap(\.date).map { t.at >= $0 } ?? true }) {
        HStack(spacing: 6) {
          Circle().strokeBorder(Theme.accent, lineWidth: 1.5).frame(width: 8, height: 8)
          Text("New session").font(Theme.caption).foregroundStyle(Theme.textSecondary)
        }
      }
      Spacer()
    }
  }

  private func span(_ s: [EquityPoint]) -> TimeInterval {
    guard let a = s.first?.date, let b = s.last?.date else { return 0 }
    return b.timeIntervalSince(a)
  }

  /// What the crosshair points at, for the header.
  private func hovered(_ series: [EquityPoint], _ candles: [Candle]) -> (label: String, value: Double)? {
    switch model.chartKind {
    case .line:
      guard let d = model.hoveredDate, let p = series.last(where: { ($0.date ?? .distantFuture) <= d }) ?? series.first else { return nil }
      return (d.formatted(date: .abbreviated, time: .shortened), p.equity)
    case .candles:
      guard let i = model.hoveredCandle, candles.indices.contains(i) else { return nil }
      let c = candles[i]
      return ("\(c.start.formatted(date: .abbreviated, time: .shortened))   O \(Fmt.trim(c.open))  H \(Fmt.trim(c.high))  L \(Fmt.trim(c.low))  C \(Fmt.trim(c.close))", c.close)
    }
  }

  @ChartContentBuilder private func marks(series: [EquityPoint], candles: [Candle], up: Bool, bodyWidth: CGFloat) -> some ChartContent {
    let lineColor = up ? Theme.gain : Theme.loss
    switch model.chartKind {
    case .line:
      ForEach(series) { p in
        LineMark(x: .value("Time", p.date ?? .distantPast), y: .value("Equity", p.equity))
          .foregroundStyle(lineColor)
          .lineStyle(StrokeStyle(lineWidth: 1.5))
      }
      ForEach(series.filter { $0.topUp != nil }) { p in
        PointMark(x: .value("Time", p.date ?? .distantPast), y: .value("Equity", p.equity))
          .symbol(Circle().strokeBorder(lineWidth: 1.5))
          .foregroundStyle(Theme.accent).symbolSize(40)
      }
      if let d = model.hoveredDate {
        RuleMark(x: .value("Time", d)).foregroundStyle(Theme.textTertiary).lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
      }
    case .candles:
      ForEach(candles) { c in
        RuleMark(x: .value("Candle", c.id), yStart: .value("Low", c.low), yEnd: .value("High", c.high))
          .foregroundStyle(c.rising ? Theme.gain : Theme.loss).lineStyle(StrokeStyle(lineWidth: 1))
        BarMark(
          x: .value("Candle", c.id), yStart: .value("Open", c.open),
          yEnd: .value("Close", abs(c.close - c.open) < 1e-6 ? c.open + 0.0004 : c.close), width: .fixed(bodyWidth))
          .foregroundStyle(c.rising ? Theme.gain : Theme.loss)
      }
      if let i = model.hoveredCandle {
        RuleMark(x: .value("Candle", i)).foregroundStyle(Theme.textTertiary).lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
      }
    }
    if let first = series.first {
      RuleMark(y: .value("Start", first.equity)).foregroundStyle(Theme.textTertiary).lineStyle(StrokeStyle(lineWidth: 1, dash: [1, 3]))
    }
    if let floor = model.floor {
      RuleMark(y: .value("Floor", floor)).foregroundStyle(Theme.warning).lineStyle(StrokeStyle(lineWidth: 1, dash: [5, 4]))
    }
  }

  // MARK: zoom

  /// Candles on screen when zoomed (all of them at zoom 1, never fewer than 8).
  private func visibleCandles(_ candles: [Candle]) -> Int {
    max(min(8, candles.count), Int((Double(candles.count) * model.chartZoom).rounded()))
  }
  private func visibleSeconds(_ series: [EquityPoint]) -> TimeInterval { max(600, span(series) * model.chartZoom) }
  private var zoomed: Bool { model.chartZoom < 0.999 }

  /// Zooming keeps the latest data on screen, like a trading app: the view's right edge stays at "now".
  private func anchorToLatest(series: [EquityPoint], candles: [Candle]) {
    model.scrollCandle = max(0, candles.count - visibleCandles(candles))
    if let end = series.last?.date { model.scrollDate = end.addingTimeInterval(-visibleSeconds(series)) }
  }

  /// The price axis fits what is on screen (as trading apps auto-scale), plus the floor when it is close by.
  private func yDomain(_ values: [Double]) -> ClosedRange<Double> {
    var lo = values.min() ?? 0, hi = values.max() ?? 1
    if let f = model.floor, f >= lo - (hi - lo) * 0.6, f <= hi + (hi - lo) * 0.6 {
      lo = min(lo, f)
      hi = max(hi, f)
    }
    let pad = max((hi - lo) * 0.08, max(hi, 0.01) * 0.002)
    return (lo - pad)...(hi + pad)
  }

  @ViewBuilder private func chart(series: [EquityPoint], candles: [Candle], up: Bool, width: CGFloat) -> some View {
    switch model.chartKind {
    case .line:
      let secs = visibleSeconds(series)
      let from = zoomed ? model.scrollDate : (series.first?.date ?? .distantPast)
      let to = from.addingTimeInterval(zoomed ? secs : .greatestFiniteMagnitude / 4)
      let before = series.last { ($0.date ?? .distantPast) < from }
      let inView = series.filter { ($0.date ?? .distantPast) >= from && ($0.date ?? .distantPast) <= to }
      let values = (inView + [before].compactMap { $0 }).map(\.equity)
      let base = styled(Chart { marks(series: series, candles: candles, up: up, bodyWidth: 0) }, domain: yDomain(values.isEmpty ? series.map(\.equity) : values))
        .chartXSelection(value: Binding(get: { model.hoveredDate }, set: { model.hoveredDate = $0 }))
        .chartXAxis {
          AxisMarks(values: .automatic(desiredCount: 6)) { _ in
            AxisGridLine().foregroundStyle(Theme.border.opacity(0.6))
            AxisValueLabel(format: dateFormat(zoomed ? secs : span(series))).font(Theme.captionNumber).foregroundStyle(Theme.textTertiary)
          }
        }
      if zoomed {
        base
          .chartScrollableAxes(.horizontal)
          .chartXVisibleDomain(length: secs)
          .chartScrollPosition(x: Binding(get: { model.scrollDate }, set: { model.scrollDate = $0 }))
      } else {
        base.chartXScale(range: .plotDimension(endPadding: 24))
      }
    case .candles:
      let count = visibleCandles(candles)
      let first = zoomed ? min(max(0, model.scrollCandle), max(0, candles.count - count)) : 0
      let inView = candles.isEmpty ? [] : Array(candles[first..<min(candles.count, first + count)])
      let values = inView.flatMap { [$0.low, $0.high] }
      // Bodies sized to the space each candle has on screen, as trading apps draw them.
      let body = min(18, max(2, width / CGFloat(max(count, 1)) * 0.62))
      let base = styled(Chart { marks(series: series, candles: candles, up: up, bodyWidth: body) }, domain: yDomain(values.isEmpty ? [0, 1] : values))
        .chartXSelection(value: Binding(get: { model.hoveredCandle }, set: { model.hoveredCandle = $0 }))
        .chartXAxis {
          AxisMarks(values: candleTicks(candles, first: first, count: count)) { v in
            AxisGridLine().foregroundStyle(Theme.border.opacity(0.6))
            AxisValueLabel {
              // While scrolling, Charts hands back the axis values as Double rather than Int.
              if let i = v.as(Int.self) ?? v.as(Double.self).map({ Int($0.rounded()) }), candles.indices.contains(i) {
                Text(candles[i].start, format: dateFormat(candleSpan(inView)))
              }
            }
            .font(Theme.captionNumber).foregroundStyle(Theme.textTertiary)
          }
        }
      if zoomed {
        base
          .chartXScale(domain: -0.75...(Double(max(candles.count, 1)) - 0.25))
          .chartScrollableAxes(.horizontal)
          .chartXVisibleDomain(length: count)
          .chartScrollPosition(x: Binding(get: { model.scrollCandle }, set: { model.scrollCandle = $0 }))
      } else {
        base.chartXScale(domain: -0.75...(Double(max(candles.count, 1)) - 0.25), range: .plotDimension(endPadding: 24))
      }
    }
  }

  /// The shared look: the price axis on the right, its grid, and the plot clipped so off-screen lines stay hidden.
  private func styled<C: View>(_ chart: C, domain: ClosedRange<Double>) -> some View {
    chart
      .chartYScale(domain: domain)
      .chartYAxis {
        AxisMarks(position: .trailing, values: .automatic(desiredCount: 5)) { v in
          AxisGridLine(stroke: StrokeStyle(lineWidth: 1)).foregroundStyle(Theme.border)
          AxisValueLabel { if let d = v.as(Double.self) { Text(String(format: domain.upperBound - domain.lowerBound < 0.2 ? "%.4f" : "%.2f", d)) } }
            .font(Theme.captionNumber).foregroundStyle(Theme.textTertiary)
        }
      }
      .chartPlotStyle { $0.clipped() }
  }

  private func candleSpan(_ c: [Candle]) -> TimeInterval {
    guard let a = c.first?.start, let b = c.last?.start else { return 0 }
    return b.timeIntervalSince(a)
  }

  /// Dates on the time axis: hours and minutes for spans under two days, days and months beyond that.
  private func dateFormat(_ span: TimeInterval) -> Date.FormatStyle {
    span < 2 * 86_400 ? .dateTime.hour().minute() : .dateTime.month(.abbreviated).day()
  }

  /// About six evenly spaced candle labels.
  /// About six evenly spaced labels across the candles on screen.
  private func candleTicks(_ candles: [Candle], first: Int, count: Int) -> [Int] {
    guard !candles.isEmpty else { return [] }
    let step = max(1, count / 6)
    return Array(stride(from: 0, to: candles.count, by: step))
  }
}

/// How the last run went, once it has stopped.
private struct SessionCard: View {
  let session: SessionSummary

  var body: some View {
    Card(title: "Last run", trailing: AnyView(
      Text("\(session.started.formatted(date: .abbreviated, time: .shortened)) to \(session.ended.formatted(date: .omitted, time: .shortened))")
        .font(Theme.caption).foregroundStyle(Theme.textTertiary))) {
      HStack(alignment: .top, spacing: Theme.s24) {
        Stat(label: "Ran for", value: Fmt.duration(session.ended.timeIntervalSince(session.started)))
        Stat(label: "Trades closed", value: "\(session.stats.trades)", detail: session.stats.trades > 0 ? "\(Fmt.pct(session.stats.winRate, digits: 0, signed: false)) won" : nil)
        Stat(label: "Per trade", value: session.stats.trades > 0 ? Fmt.pct(session.stats.avgPct) : "–", color: Theme.result(session.stats.avgPct))
        Stat(label: "Passed the gate", value: "\(session.passed)", detail: "of \(Fmt.count(session.judged)) judged")
        Stat(label: "Best trade", value: session.best.map { Fmt.pct($0.pnlPct) } ?? "–",
             color: session.best.map { Theme.result($0.pnlPct) } ?? Theme.text, detail: session.best?.symbol)
      }
    }
  }
}

/// Expectancy for a period: the average result per trade, as a percent of cost.
private struct PeriodCard: View {
  let title: String
  let stats: PeriodStats

  var body: some View {
    Card {
      VStack(alignment: .leading, spacing: Theme.s4) {
        Text(title).font(Theme.caption).foregroundStyle(Theme.textTertiary)
        if stats.trades == 0 {
          Text("–").font(Theme.titleNumber).foregroundStyle(Theme.textSecondary)
          Text("No closed trades").font(Theme.caption).foregroundStyle(Theme.textTertiary)
        } else {
          HStack(alignment: .firstTextBaseline, spacing: Theme.s4) {
            Text(Fmt.pct(stats.avgPct)).font(Theme.titleNumber).foregroundStyle(Theme.result(stats.avgPct))
            Text("per trade").font(Theme.caption).foregroundStyle(Theme.textTertiary)
          }
          Text("\(stats.trades) trades · \(Fmt.pct(stats.winRate, digits: 0, signed: false)) won · \(Fmt.signedSol(stats.pnlSol)) SOL")
            .font(Theme.captionNumber).foregroundStyle(Theme.textSecondary)
        }
      }
    }
  }
}

/// A small table header row.
private struct ColumnHeader: View {
  let columns: [(String, Alignment)]
  var body: some View {
    HStack {
      ForEach(Array(columns.enumerated()), id: \.offset) { _, c in
        Text(c.0).font(Theme.caption).foregroundStyle(Theme.textTertiary).frame(maxWidth: .infinity, alignment: c.1)
      }
    }
  }
}

private struct OpenPositionsCard: View {
  let model: AppModel

  var body: some View {
    Card(title: "Open positions", trailing: AnyView(Chip(text: "\(model.open.count) open"))) {
      if model.open.isEmpty {
        EmptyState(icon: "tray", title: "No open positions", message: "The bot buys only coins that pass every gate.")
      } else {
        VStack(spacing: 0) {
          ColumnHeader(columns: [("Coin", .leading), ("Opened", .leading), ("Size", .trailing), ("Price vs entry", .trailing), ("Peak", .trailing)])
            .padding(.bottom, Theme.s8)
          ForEach(model.open) { t in
            Hairline()
            HStack {
              Text(t.symbol).font(Theme.bodyStrong).foregroundStyle(Theme.text).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
              Text(t.openedAt.formatted(date: .omitted, time: .shortened)).font(Theme.bodyNumber).foregroundStyle(Theme.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
              Text(Fmt.sol(t.entrySizeSol)).font(Theme.bodyNumber).foregroundStyle(Theme.text).frame(maxWidth: .infinity, alignment: .trailing)
              Group { if let m = t.priceMove { ResultText(pct: m) } else { Text("–") } }.frame(maxWidth: .infinity, alignment: .trailing)
              Text(Fmt.multiple(t.peakMultiple)).font(Theme.bodyNumber).foregroundStyle(Theme.textSecondary).frame(maxWidth: .infinity, alignment: .trailing)
            }
            .padding(.vertical, Theme.s8)
          }
          if !model.state.isRunning {
            Text("The bot isn't running, so these prices are from when it last saw them. The next start closes them at that price minus 10%.")
              .font(Theme.caption).foregroundStyle(Theme.warning).padding(.top, Theme.s8).fixedSize(horizontal: false, vertical: true)
          }
        }
      }
    }
  }
}

/// This run's funnel and the stream's health.
private struct RunCard: View {
  let model: AppModel

  var body: some View {
    Card(title: model.state.isRunning ? "This run" : "Last run") {
      if let s = model.status?.scan {
        VStack(spacing: Theme.s8) {
          funnel("Launches", s.launches, of: s.launches)
          funnel("Judged at 180s", s.judged, of: s.launches)
          funnel("Passed the gate", s.passed, of: s.launches, note: s.passRate.map { "\(Fmt.pct($0, signed: false)) of judged" })
        }
        Hairline()
        VStack(spacing: Theme.s8) {
          row("Stream", "\(s.openConnections) of \(s.connections) connected", s.openConnections > 0 || !model.state.isRunning ? Theme.text : Theme.loss)
          row("Drops", "\(s.streamDrops), blind \(Fmt.duration(Double(s.blindSec)))", Theme.text)
          row("Helius backup", s.backupOpen ? "open now" : s.backupUses > 0 ? "\(Fmt.duration(Double(s.backupSec))), \(Fmt.count(s.backupCredits)) credits" : "not needed", s.backupOpen ? Theme.warning : Theme.text)
          row("Helius today", "\(Fmt.count(s.creditsToday)) of \(Fmt.count(s.creditBudget))", Theme.text)
        }
      } else {
        EmptyState(icon: "antenna.radiowaves.left.and.right", title: "Not watching yet", message: "Start the bot to see launches, the coins it judges and the ones that pass.")
      }
    }
  }

  private func funnel(_ label: String, _ n: Int, of total: Int, note: String? = nil) -> some View {
    VStack(alignment: .leading, spacing: Theme.s4) {
      HStack {
        Text(label).font(Theme.caption).foregroundStyle(Theme.textSecondary)
        Spacer()
        if let note { Text(note).font(Theme.captionNumber).foregroundStyle(Theme.textTertiary) }
        Text(Fmt.count(n)).font(Theme.bodyNumber).foregroundStyle(Theme.text)
      }
      GeometryReader { g in
        ZStack(alignment: .leading) {
          Rectangle().fill(Theme.surfaceAlt)
          Rectangle().fill(Theme.accent.opacity(0.75)).frame(width: total > 0 ? max(2, g.size.width * Double(n) / Double(total)) : 0)
        }
      }
      .frame(height: 4)
      .clipShape(RoundedRectangle(cornerRadius: 2))
    }
  }

  private func row(_ label: String, _ value: String, _ color: Color) -> some View {
    HStack {
      Text(label).font(Theme.caption).foregroundStyle(Theme.textSecondary)
      Spacer()
      Text(value).font(Theme.captionNumber).foregroundStyle(color)
    }
  }
}

private struct RecentTradesCard: View {
  let trades: [TradeRow]
  let showAll: () -> Void

  var body: some View {
    Card(title: "Recent trades", trailing: AnyView(Button("See all", action: showAll).buttonStyle(.plain).font(Theme.captionStrong).foregroundStyle(Theme.accent))) {
      if trades.isEmpty {
        EmptyState(icon: "clock", title: "No trades yet", message: "Closed trades appear here, newest first.")
      } else {
        VStack(spacing: 0) {
          ColumnHeader(columns: [("Coin", .leading), ("Exit", .leading), ("Closed", .leading), ("Result", .trailing)]).padding(.bottom, Theme.s8)
          ForEach(trades) { t in
            Hairline()
            HStack {
              Text(t.symbol).font(Theme.bodyStrong).foregroundStyle(Theme.text).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
              Text(t.exitReason ?? "closed").font(Theme.body).foregroundStyle(Theme.textSecondary).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
              Text(t.closedAt?.formatted(.dateTime.month(.abbreviated).day().hour().minute()) ?? "").font(Theme.bodyNumber)
                .foregroundStyle(Theme.textSecondary).frame(maxWidth: .infinity, alignment: .leading)
              ResultText(pct: t.pnlPct).frame(maxWidth: .infinity, alignment: .trailing)
            }
            .padding(.vertical, Theme.s8)
          }
        }
      }
    }
  }
}

/// How trades have ended, all time: count per exit, with its average result.
private struct ExitsCard: View {
  let exits: [ExitStat]

  var body: some View {
    Card(title: "How trades end", trailing: AnyView(Text("all time").font(Theme.caption).foregroundStyle(Theme.textTertiary))) {
      if exits.isEmpty {
        EmptyState(icon: "chart.bar", title: "No exits yet", message: "Once trades close, this shows which exit rules do the work.")
      } else {
        let top = Double(exits.map(\.count).max() ?? 1)
        VStack(spacing: Theme.s8) {
          ColumnHeader(columns: [("Exit", .leading), ("Trades", .trailing), ("Avg result", .trailing)])
          ForEach(exits) { e in
            VStack(spacing: Theme.s4) {
              HStack {
                Text(e.reason).font(Theme.body).foregroundStyle(Theme.text).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                Text("\(e.count)").font(Theme.bodyNumber).foregroundStyle(Theme.textSecondary).frame(maxWidth: .infinity, alignment: .trailing)
                ResultText(pct: e.avgPct).frame(maxWidth: .infinity, alignment: .trailing)
              }
              GeometryReader { g in
                Rectangle().fill(Theme.textTertiary.opacity(0.35)).frame(width: max(2, g.size.width * Double(e.count) / top))
              }
              .frame(height: 3)
            }
          }
        }
      }
    }
  }
}
