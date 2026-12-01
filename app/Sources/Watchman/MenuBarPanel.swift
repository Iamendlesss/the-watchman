import AppKit
import SwiftUI
import WatchmanCore

/// The quick look from the menu bar: state, equity, today, and the main controls.
struct MenuBarPanel: View {
  let model: AppModel

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.s12) {
      HStack(spacing: Theme.s8) {
        Theme.appIcon.resizable().frame(width: 24, height: 24)
        Text("The Watchman").font(Theme.bodyStrong).foregroundStyle(Theme.text)
        Spacer()
        StatePill(state: model.state, working: model.working, paused: model.entriesPaused, halted: model.halt != nil)
      }

      Hairline()

      if let eq = model.equity {
        VStack(alignment: .leading, spacing: 2) {
          Text(model.state.isRunning ? "Equity" : "Realized equity").font(Theme.caption).foregroundStyle(Theme.textTertiary)
          HStack(alignment: .firstTextBaseline, spacing: Theme.s8) {
            Text(Fmt.sol(eq)).font(Theme.titleNumber).foregroundStyle(Theme.text)
            if let base = model.baseline, base.sol > 0 {
              ResultText(pct: eq / base.sol - 1, font: Theme.captionNumber).help("since \(base.since)")
            }
          }
        }
      }

      HStack(spacing: 0) {
        tile("Session", model.sessionStart == nil || model.session.trades == 0 ? "–" : Fmt.pct(model.session.avgPct),
             model.sessionStart == nil ? "none" : "\(model.session.trades) trades", Theme.result(model.session.avgPct))
        Rectangle().fill(Theme.border).frame(width: 1, height: 32)
        tile("Open", "\(model.open.count)", model.open.first?.symbol ?? "none", Theme.text)
        if let s = model.status?.scan, model.state.isRunning {
          Rectangle().fill(Theme.border).frame(width: 1, height: 32)
          tile("Passed", "\(s.passed)", "of \(Fmt.count(s.judged))", Theme.text)
        }
      }

      if model.halt != nil || model.entriesPaused || model.ledgerProblem != nil {
        VStack(alignment: .leading, spacing: Theme.s4) {
          if let h = model.halt { line(Theme.warning, "Halted: \(h.split(separator: ":").first ?? "")") }
          if model.entriesPaused { line(Theme.warning, "New entries paused") }
          if model.ledgerProblem != nil { line(Theme.textTertiary, "Can't read the ledger") }
        }
      }

      HStack(spacing: Theme.s8) {
        MainControl(model: model, fullWidth: true)
        Button(model.entriesPaused ? "Allow" : "Pause") { model.setEntriesPaused(!model.entriesPaused) }
          .buttonStyle(SecondaryButtonStyle())
          .help(model.entriesPaused ? "Allow new entries" : "Pause new entries (STOP file)")
      }

      Hairline()
      HStack {
        Button("Open The Watchman") { model.openDashboard() }.buttonStyle(.plain).font(Theme.body).foregroundStyle(Theme.accent)
        Spacer()
        Button("Quit") { model.quit() }.buttonStyle(.plain).font(Theme.body).foregroundStyle(Theme.textSecondary)
      }
    }
    .padding(Theme.s16)
    .frame(width: 300)
    .background(Theme.surface)
    .focusEffectDisabled()
    .preferredColorScheme(model.appearance.colorScheme)
    .onAppear {
      model.panelVisible = true
      model.refresh()
    }
    .onDisappear { model.panelVisible = false }
  }

  private func tile(_ label: String, _ value: String, _ detail: String, _ color: Color) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(label).font(Theme.caption).foregroundStyle(Theme.textTertiary)
      Text(value).font(Theme.bodyNumber).fontWeight(.semibold).foregroundStyle(color)
      Text(detail).font(Theme.caption).foregroundStyle(Theme.textSecondary).lineLimit(1)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, Theme.s8)
  }

  private func line(_ color: Color, _ text: String) -> some View {
    HStack(spacing: 6) {
      Circle().fill(color).frame(width: 6, height: 6)
      Text(text).font(Theme.caption).foregroundStyle(Theme.textSecondary)
    }
  }
}
