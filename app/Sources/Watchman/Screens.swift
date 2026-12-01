import SwiftUI
import WatchmanCore

/// Closed trades for this session or all time, filterable, in percent of cost.
struct TradesScreen: View {
  let model: AppModel

  private var rows: [TradeRow] {
    let scoped = model.scopedTrades
    switch model.tradeFilter {
    case .all: return scoped
    case .wins: return scoped.filter { $0.pnlPct >= 0 }
    case .losses: return scoped.filter { $0.pnlPct < 0 }
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.s16) {
      PageHeader(model: model, title: "Trades", subtitle: "Closed trades, newest first. Results are percent of cost.")
      HStack(spacing: Theme.s8) {
        if model.sessionStart != nil {
          Picker("Scope", selection: Binding(get: { model.scope }, set: { model.chosenScope = $0 })) {
            ForEach(TradeScope.allCases) { Text($0.rawValue).tag($0) }
          }
          .pickerStyle(.segmented).labelsHidden().fixedSize()
        }
        Picker("Show", selection: Binding(get: { model.tradeFilter }, set: { model.tradeFilter = $0 })) {
          ForEach(TradeFilter.allCases) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented).labelsHidden().fixedSize()
        Spacer()
        if model.scope == .session, let s = model.sessionStart {
          Text("Session started \(s.formatted(date: .abbreviated, time: .shortened))").font(Theme.caption).foregroundStyle(Theme.textTertiary)
        }
      }

      let shown = rows
      HStack(spacing: Theme.s12) {
        summary("Trades", "\(shown.count)")
        summary("Won", shown.isEmpty ? "–" : Fmt.pct(Double(shown.filter { $0.pnlPct >= 0 }.count) / Double(shown.count), digits: 0, signed: false))
        let avg = shown.isEmpty ? 0 : shown.map(\.pnlPct).reduce(0, +) / Double(shown.count)
        summary("Per trade", shown.isEmpty ? "–" : Fmt.pct(avg), Theme.result(avg))
        let total = shown.map(\.pnlSol).reduce(0, +)
        summary("Total", "\(Fmt.signedSol(total)) SOL", Theme.result(total))
      }

      if shown.isEmpty {
        Card {
          EmptyState(
            icon: "tray", title: model.scope == .session ? "No trades this session yet" : "No trades here",
            message: "Closed trades appear as soon as the bot sells.")
        }
        Spacer()
      } else {
        Table(shown) {
          TableColumn("Coin") { t in Text(t.symbol).font(Theme.bodyStrong) }.width(min: 110, ideal: 150)
          TableColumn("Result") { t in ResultText(pct: t.pnlPct) }.width(min: 70, ideal: 80)
          TableColumn("P&L (SOL)") { t in Text(Fmt.signedSol(t.pnlSol)).font(Theme.bodyNumber).foregroundStyle(Theme.result(t.pnlSol)) }
            .width(min: 70, ideal: 80)
          TableColumn("Exit") { t in Text(t.exitReason ?? "").font(Theme.body).foregroundStyle(Theme.textSecondary) }
            .width(min: 130, ideal: 180)
          TableColumn("Size") { t in Text(Fmt.trim(t.entrySizeSol)).font(Theme.bodyNumber).foregroundStyle(Theme.textSecondary) }
            .width(min: 50, ideal: 60)
          TableColumn("Peak") { t in Text(Fmt.multiple(t.peakMultiple)).font(Theme.bodyNumber).foregroundStyle(Theme.textSecondary) }
            .width(min: 50, ideal: 55)
          TableColumn("Held") { t in Text(t.held.map(Fmt.duration) ?? "").font(Theme.bodyNumber).foregroundStyle(Theme.textSecondary) }
            .width(min: 45, ideal: 55)
          TableColumn("Closed") { t in
            Text(t.closedAt?.formatted(.dateTime.month(.abbreviated).day().hour().minute()) ?? "").font(Theme.bodyNumber).foregroundStyle(Theme.textTertiary)
          }
          .width(min: 105, ideal: 115)
        }
        .tableStyle(.inset(alternatesRowBackgrounds: true))
        .scrollContentBackground(.hidden)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous).strokeBorder(Theme.border))
      }
    }
    .padding(.horizontal, Theme.s32)
    .padding(.top, Theme.s24)
    .padding(.bottom, Theme.s24)
    .background(Theme.background)
  }

  private func summary(_ label: String, _ value: String, _ color: Color = Theme.text) -> some View {
    Card(padding: Theme.s12) { Stat(label: label, value: value, color: color) }
  }
}

/// The bot's own output, as it runs, with the important lines picked out.
struct ActivityScreen: View {
  let model: AppModel

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.s16) {
      PageHeader(model: model, title: "Activity", subtitle: model.logFile?.lastPathComponent ?? "The bot's log")
      HStack {
        Toggle("Follow new lines", isOn: Binding(get: { model.followLog }, set: { model.followLog = $0 }))
          .toggleStyle(.checkbox).font(Theme.caption)
        Spacer()
        if model.logFile != nil {
          Button("Show in Finder") { model.revealLog() }.buttonStyle(SecondaryButtonStyle())
        }
      }

      if model.logFile == nil {
        Card {
          EmptyState(
            icon: "text.alignleft",
            title: model.state.isRunning ? "This run was started in Terminal" : "No activity yet",
            message: model.state.isRunning
              ? "Its output is in that Terminal window. Runs started from this app show their output here."
              : "Start the bot and its output appears here as it happens: launches, passes, buys and sells.")
        }
        Spacer()
      } else {
        ScrollViewReader { proxy in
          ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
              ForEach(Array(model.logLines.enumerated()), id: \.offset) { _, line in
                Text(line).font(Theme.mono).foregroundStyle(color(for: line)).textSelection(.enabled)
                  .frame(maxWidth: .infinity, alignment: .leading)
              }
              Color.clear.frame(height: 1).id("end")
            }
            .padding(Theme.s12)
          }
          .scrollContentBackground(.hidden)
          .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
          .overlay(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous).strokeBorder(Theme.border))
          .onChange(of: model.logLines) { if model.followLog { proxy.scrollTo("end", anchor: .bottom) } }
          .onAppear { proxy.scrollTo("end", anchor: .bottom) }
        }
      }
    }
    .padding(.horizontal, Theme.s32)
    .padding(.top, Theme.s24)
    .padding(.bottom, Theme.s24)
    .background(Theme.background)
    .onAppear {
      model.showLog = true
      model.refresh()
    }
    .onDisappear { model.showLog = false }
  }

  /// Red only for real problems. Stream reconnects are routine, and counters such as "decode errors 0" are not errors.
  private func color(for line: String) -> Color {
    if line.contains("stream:") { return Theme.textTertiary }
    if line.contains("HALT") || line.contains("Error:") || line.contains("failed") || line.contains("Stopped early") { return Theme.loss }
    if line.contains("ENTER ") { return Theme.accent }
    if line.contains("EXIT ") || line.contains("PARTIAL ") { return line.contains("(-") ? Theme.loss : Theme.gain }
    if line.contains("PASS ") { return Theme.text }
    return Theme.textSecondary
  }
}

/// App preferences, the paper session, and the bot's own settings for reading.
struct SettingsScreen: View {
  let model: AppModel

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: Theme.s16) {
        PageHeader(model: model, title: "Settings", subtitle: "App preferences, and the settings the bot runs with.")

        Card(title: "The app") {
          HStack {
            label("Appearance", "Follows your Mac, or stays light or dark.")
            Spacer()
            Picker("Appearance", selection: Binding(get: { model.appearance }, set: { model.appearance = $0 })) {
              ForEach(Appearance.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
          }
          Hairline()
          toggle("Open at login", "The Watchman opens by itself when you log in to this Mac.",
                 Binding(get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) }))
          Hairline()
          toggle("Start the bot when the app opens", "Together with Open at login, the bot runs after every login without Terminal.",
                 Binding(get: { model.startBotWhenAppOpens }, set: { model.startBotWhenAppOpens = $0 }))
          if let s = model.settings {
            Hairline()
            HStack {
              label("Project folder", s.projectDir.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
              Spacer()
              Button("Show in Finder") { model.revealProject() }.buttonStyle(SecondaryButtonStyle())
            }
          }
        }

        Card(title: "Paper session") {
          HStack {
            label(
              model.baseline.map { "Measured from \($0.since)" } ?? "Measured from the start",
              "A new session sets the paper balance. Trade history is kept, and the drawdown floor restarts from the new balance.")
            Spacer()
            Button("New Session…") { model.showNewSession = true }.buttonStyle(SecondaryButtonStyle())
          }
        }

        Card(title: "The bot", trailing: AnyView(Chip(text: "read-only", icon: "lock.fill"))) {
          Text("These change only in config/config.json, after you approve each change. Live trading is off and blocked in code.")
            .font(Theme.caption).foregroundStyle(Theme.textSecondary)
          if let settings = model.status?.settings, !settings.isEmpty {
            let groups = settings.reduce(into: [String]()) { if !$0.contains($1.group) { $0.append($1.group) } }
            LazyVGrid(
              columns: [GridItem(.flexible(), spacing: Theme.s32, alignment: .top), GridItem(.flexible(), alignment: .top)],
              alignment: .leading, spacing: Theme.s24
            ) {
              ForEach(groups, id: \.self) { g in
                VStack(alignment: .leading, spacing: 6) {
                  Text(g.uppercased()).font(Theme.captionStrong).foregroundStyle(Theme.textTertiary).tracking(0.6)
                  ForEach(settings.filter { $0.group == g }) { s in
                    HStack(alignment: .firstTextBaseline) {
                      Text(s.label).font(Theme.body).foregroundStyle(Theme.textSecondary)
                      Spacer(minLength: Theme.s8)
                      Text(s.value).font(Theme.bodyNumber).foregroundStyle(Theme.text).multilineTextAlignment(.trailing)
                    }
                  }
                }
              }
            }
          } else {
            EmptyState(icon: "slider.horizontal.3", title: "Not known yet", message: "Start the bot once and its settings show here.")
          }
        }

        Text("The Watchman \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") · paper trading only")
          .font(Theme.caption).foregroundStyle(Theme.textTertiary)
      }
      .padding(.horizontal, Theme.s32)
      .padding(.top, Theme.s24)
      .padding(.bottom, Theme.s32)
      .frame(maxWidth: 1040, alignment: .leading)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .scrollContentBackground(.hidden)
    .background(Theme.background)
  }

  private func label(_ title: String, _ detail: String) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(title).font(Theme.body).foregroundStyle(Theme.text)
      Text(detail).font(Theme.caption).foregroundStyle(Theme.textTertiary).fixedSize(horizontal: false, vertical: true)
    }
  }

  private func toggle(_ title: String, _ detail: String, _ on: Binding<Bool>) -> some View {
    HStack {
      label(title, detail)
      Spacer()
      Toggle(title, isOn: on).toggleStyle(.switch).labelsHidden().controlSize(.small)
    }
  }
}
