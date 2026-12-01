import AppKit
import SwiftUI
import WatchmanCore

enum Page: String, CaseIterable, Identifiable {
  case overview = "Overview"
  case trades = "Trades"
  case activity = "Activity"
  case wallet = "Wallet"
  case settings = "Settings"

  var id: String { rawValue }
  var icon: String {
    switch self {
    case .overview: return "chart.xyaxis.line"
    case .trades: return "list.bullet"
    case .activity: return "text.alignleft"
    case .wallet: return "wallet.pass"
    case .settings: return "gearshape"
    }
  }
}

/// The main window: a sidebar with the pages and, at its foot, the bot's state and its start/stop button.
struct MainWindow: View {
  let model: AppModel
  @Environment(\.openWindow) private var openWindow
  @SceneStorage("page") private var pageName = Page.overview.rawValue

  private var page: Page { Page(rawValue: pageName) ?? .overview }

  var body: some View {
    NavigationSplitView {
      sidebar
        .navigationSplitViewColumnWidth(min: 210, ideal: 224, max: 260)
        .toolbar(removing: .sidebarToggle)
    } detail: {
      ZStack(alignment: .topTrailing) {
        Theme.background.ignoresSafeArea()
        detail
        if let e = model.event {
          TradeToast(event: e).padding(.top, Theme.s16).padding(.trailing, Theme.s24)
            .transition(.opacity.combined(with: .move(edge: .top)))
        }
      }
    }
    .overlay(alignment: .top) { WindowDragArea().frame(height: 28) } // the hidden title bar's strip still moves the window
    .preferredColorScheme(model.appearance.colorScheme)
    .tint(Theme.accent)
    .frame(minWidth: 1000, minHeight: 660)
    .sheet(isPresented: Binding(get: { model.showNewSession }, set: { model.showNewSession = $0 })) {
      NewSessionSheet(model: model).preferredColorScheme(model.appearance.colorScheme)
    }
    .sheet(isPresented: Binding(get: { model.showKeySheet }, set: { if !$0 { model.cancelKeySheet() } })) {
      SigningKeySheet(model: model).preferredColorScheme(model.appearance.colorScheme)
    }
    .onAppear {
      model.openMainWindow = { openWindow(id: "main") }
      model.windowVisible = true
      model.refresh()
    }
    .onDisappear { model.windowVisible = false }
  }

  @ViewBuilder private var detail: some View {
    switch page {
    case .overview: OverviewScreen(model: model, showTrades: { pageName = Page.trades.rawValue })
    case .trades: TradesScreen(model: model)
    case .activity: ActivityScreen(model: model)
    case .wallet: WalletScreen(model: model)
    case .settings: SettingsScreen(model: model)
    }
  }

  private var sidebar: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: Theme.s8) {
        Theme.appIcon.resizable().frame(width: 28, height: 28)
        VStack(alignment: .leading, spacing: 0) {
          Text("The Watchman").font(Theme.bodyStrong).foregroundStyle(Theme.text)
          Text("Paper trading").font(Theme.caption).foregroundStyle(Theme.textTertiary)
        }
      }
      .padding(.horizontal, Theme.s16)
      .padding(.top, 44) // room for the window's close, minimise and zoom buttons
      .padding(.bottom, Theme.s16)

      VStack(spacing: 2) {
        ForEach(Page.allCases) { p in NavItem(page: p, selected: page == p) { pageName = p.rawValue } }
      }
      .padding(.horizontal, Theme.s8)

      Spacer(minLength: Theme.s16)
      BotControlCard(model: model).padding(Theme.s12)
    }
    .frame(maxHeight: .infinity, alignment: .top)
    .background(Theme.sidebar.ignoresSafeArea())
    .overlay(alignment: .trailing) { Rectangle().fill(Theme.border).frame(width: 1).ignoresSafeArea() }
  }
}

/// A page in the sidebar.
private struct NavItem: View {
  let page: Page
  let selected: Bool
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: Theme.s8) {
        Image(systemName: page.icon).font(.system(size: 12, weight: .medium)).frame(width: 18)
          .foregroundStyle(selected ? Theme.accent : Theme.textTertiary)
        Text(page.rawValue).font(Theme.body).foregroundStyle(selected ? Theme.text : Theme.textSecondary)
        Spacer()
      }
      .padding(.horizontal, Theme.s8)
      .frame(height: 30)
      .background(selected ? Theme.surfaceAlt : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(selected ? Theme.border : .clear, lineWidth: 1))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }
}

/// The bot's state and the start/stop button, always within reach at the foot of the sidebar.
struct BotControlCard: View {
  let model: AppModel

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.s8) {
      StatePill(state: model.state, working: model.working, paused: model.entriesPaused, halted: model.halt != nil)
      if let s = model.status?.scan, model.state.isRunning {
        Text("\(s.passed) passed of \(Fmt.count(s.judged)) judged").font(Theme.caption).foregroundStyle(Theme.textSecondary)
      }
      MainControl(model: model, fullWidth: true)
    }
    .padding(Theme.s12)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.border))
  }
}

/// Start, stop or force stop, depending on the state. No keyboard shortcut: starting a session is a deliberate click.
struct MainControl: View {
  let model: AppModel
  var fullWidth = false

  var body: some View {
    if model.state.isRunning {
      if model.stoppingTooLong {
        Button { model.forceStop() } label: { label("Force Stop", "xmark.octagon") }
          .buttonStyle(PrimaryButtonStyle(color: Theme.loss))
      } else {
        Button { model.stop() } label: { label("Stop Bot", "stop.fill") }
          .buttonStyle(SecondaryButtonStyle(color: Theme.loss))
          .disabled(model.working != nil)
      }
    } else {
      Button { model.start() } label: { label("Start Bot", "play.fill") }
        .buttonStyle(PrimaryButtonStyle())
        .disabled(model.working != nil || model.settings == nil)
    }
  }

  private func label(_ text: String, _ icon: String) -> some View {
    Label(text, systemImage: icon).labelStyle(.titleAndIcon).frame(maxWidth: fullWidth ? .infinity : nil)
  }
}

/// "Running 2h 14m", "Stopped", "Halted" … as a dot and a word.
struct StatePill: View {
  let state: BotState
  let working: String?
  var paused = false
  var halted = false

  var body: some View {
    TimelineView(.periodic(from: .now, by: 5)) { ctx in
      let (text, color) = describe(now: ctx.date)
      HStack(spacing: 6) {
        Circle().fill(color).frame(width: 7, height: 7)
        Text(text).font(Theme.captionStrong).foregroundStyle(Theme.text)
      }
    }
  }

  private func describe(now: Date) -> (String, Color) {
    if let working { return (working, Theme.accent) }
    switch state {
    case .running(let since):
      if halted { return ("Halted, no new trades", Theme.warning) }
      if paused { return ("Running, entries paused", Theme.warning) }
      return ("Running \(Fmt.duration(now.timeIntervalSince(since)))", Theme.gain)
    case .notResponding: return ("Not responding", Theme.warning)
    case .endedUnexpectedly: return ("Stopped unexpectedly", Theme.loss)
    case .stopped: return ("Stopped", Theme.textTertiary)
    case .neverRun: return ("Ready", Theme.textTertiary)
    }
  }
}

/// The moment a trade closes: its result, briefly, at the top right of the window.
struct TradeToast: View {
  let event: TradeEvent

  var body: some View {
    HStack(spacing: Theme.s12) {
      Rectangle().fill(Theme.result(event.pct)).frame(width: 3)
      VStack(alignment: .leading, spacing: 2) {
        Text("\(event.symbol) closed").font(Theme.bodyStrong).foregroundStyle(Theme.text)
        Text(event.reason).font(Theme.caption).foregroundStyle(Theme.textSecondary)
      }
      ResultText(pct: event.pct, font: Theme.titleNumber).padding(.trailing, Theme.s12)
    }
    .frame(height: 48)
    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.border))
    .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
  }
}

/// Halt, paused entries, a crash, a stale status, a ledger problem or a note, each as one line with its action.
struct AlertBanners: View {
  let model: AppModel

  var body: some View {
    VStack(spacing: Theme.s8) {
      if let halt = model.halt {
        banner(Theme.warning, "Halted, no new trades", halt) {
          Button("Clear Halt…") { Task { await model.resume() } }.buttonStyle(SecondaryButtonStyle())
            .disabled(model.working != nil)
        }
      }
      if model.entriesPaused {
        banner(Theme.warning, "New entries are paused", "The STOP file is in place. Open positions keep their exits.") {
          Button("Allow New Entries") { model.setEntriesPaused(false) }.buttonStyle(SecondaryButtonStyle())
        }
      }
      switch model.state {
      case .endedUnexpectedly(let at):
        banner(Theme.loss, "The bot stopped unexpectedly",
               "Last update \(at.formatted(date: .abbreviated, time: .shortened)). Open positions are closed at their last price minus 10% on the next start.") { EmptyView() }
      case .notResponding(let at):
        banner(Theme.warning, "No update from the bot", "Last one at \(at.formatted(date: .omitted, time: .standard)).") { EmptyView() }
      default:
        EmptyView()
      }
      if let p = model.ledgerProblem {
        banner(Theme.textTertiary, "Can't read the ledger", p) { EmptyView() }
      }
      if let n = model.notice {
        banner(Theme.accent, n, nil) {
          Button("Dismiss") { model.notice = nil }.buttonStyle(.plain).font(Theme.caption).foregroundStyle(Theme.textSecondary)
        }
      }
    }
  }

  private func banner<A: View>(_ color: Color, _ title: String, _ detail: String?, @ViewBuilder action: () -> A) -> some View {
    HStack(alignment: .center, spacing: Theme.s12) {
      Rectangle().fill(color).frame(width: 3)
      VStack(alignment: .leading, spacing: 2) {
        Text(title).font(Theme.bodyStrong).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
        if let detail { Text(detail).font(Theme.caption).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true) }
      }
      .padding(.vertical, Theme.s12)
      Spacer(minLength: Theme.s8)
      action().padding(.trailing, Theme.s12)
    }
    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.border))
  }
}

/// Starting a new paper session: a new balance, with the trade history kept.
struct NewSessionSheet: View {
  let model: AppModel

  var body: some View {
    let target = Double(model.newSessionBalance.replacingOccurrences(of: ",", with: "."))
    VStack(alignment: .leading, spacing: Theme.s16) {
      Text("Start a new session").font(Theme.title).foregroundStyle(Theme.text)
      Text("Sets the paper wallet to a new balance. Your trade history stays as it is. The drawdown floor restarts from the new balance, and results are measured from here.")
        .font(Theme.body).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
      HStack(spacing: Theme.s8) {
        Text("Balance").font(Theme.body).foregroundStyle(Theme.text)
        TextField("5", text: Binding(get: { model.newSessionBalance }, set: { model.newSessionBalance = $0 }))
          .textFieldStyle(.roundedBorder).font(Theme.bodyNumber).frame(width: 110)
        Text("SOL").font(Theme.body).foregroundStyle(Theme.textSecondary)
      }
      if let eq = model.equity, let t = target {
        Text("Equity is \(Fmt.sol(eq)). This \(t >= eq ? "adds" : "takes off") \(Fmt.sol(abs(t - eq))).")
          .font(Theme.caption).foregroundStyle(Theme.textSecondary)
      }
      if model.state.isRunning {
        Text("Stop the bot first. A new session starts between runs.").font(Theme.caption).foregroundStyle(Theme.warning)
      }
      HStack {
        Spacer()
        Button("Cancel") { model.showNewSession = false }.buttonStyle(SecondaryButtonStyle()).keyboardShortcut(.cancelAction)
        Button("Start New Session") { Task { await model.startNewSession() } }
          .buttonStyle(PrimaryButtonStyle())
          .keyboardShortcut(.defaultAction)
          .disabled(model.state.isRunning || model.working != nil || target == nil)
      }
    }
    .padding(Theme.s24)
    .frame(width: 440)
    .background(Theme.surface)
  }
}

/// A transparent strip that moves the window when dragged, where the hidden title bar used to be. The close,
/// minimise and zoom buttons sit above it and still work.
struct WindowDragArea: NSViewRepresentable {
  final class DragView: NSView {
    override var mouseDownCanMoveWindow: Bool { true }
    override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
  }
  func makeNSView(context: Context) -> NSView { DragView() }
  func updateNSView(_ nsView: NSView, context: Context) {}
}
