import SwiftUI
import WatchmanCore

/// The Phantom account the bot will trade from once live trading exists. Paper trading never uses it.
struct WalletScreen: View {
  let model: AppModel

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: Theme.s16) {
        PageHeader(model: model, title: "Wallet", subtitle: "For live trading, later. Paper trading doesn't use it.")
        AlertBanners(model: model)
        accountCard
        keyCard
        Card(title: "Live trading", trailing: AnyView(Chip(text: "off", icon: "lock.fill"))) {
          Text("Live trading isn't built yet and is blocked in code: the bot refuses to start in live mode. When it is built, it checks every transaction before signing (only allowed programs, the fee payer is this account, no transfers anywhere else), and starts with tiny test trades. Nothing in the app or the bot can send funds out of the account.")
            .font(Theme.caption).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
        }
      }
      .padding(.horizontal, Theme.s32)
      .padding(.top, Theme.s24)
      .padding(.bottom, Theme.s32)
      .frame(maxWidth: 900, alignment: .leading)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .scrollContentBackground(.hidden)
    .background(Theme.background)
    .onAppear {
      model.loadWallet()
      if model.liveWallet != nil, model.walletBalance == nil { Task { await model.checkWalletBalance() } }
    }
  }

  @ViewBuilder private var accountCard: some View {
    Card(title: "Phantom account", trailing: AnyView(Chip(text: model.liveWallet == nil ? "not connected" : "watch-only", icon: model.liveWallet == nil ? nil : "eye"))) {
      if let w = model.liveWallet {
        HStack(alignment: .top) {
          VStack(alignment: .leading, spacing: Theme.s4) {
            Text("Address").font(Theme.caption).foregroundStyle(Theme.textTertiary)
            Text(w.address).font(Theme.mono).foregroundStyle(Theme.text).textSelection(.enabled)
            Text("Connected \(Date(milliseconds: w.connectedAt).formatted(date: .abbreviated, time: .shortened)). Kept on this Mac only, never on GitHub.")
              .font(Theme.caption).foregroundStyle(Theme.textTertiary)
          }
          Spacer()
          Button("Disconnect…") { Task { await model.disconnectWallet() } }.buttonStyle(SecondaryButtonStyle())
        }
        Hairline()
        HStack(alignment: .center) {
          if let b = model.walletBalance {
            Stat(label: "Balance", value: Fmt.sol(b.sol), detail: "\(b.tokens) token\(b.tokens == 1 ? "" : "s") · checked \(Date(milliseconds: b.checkedAt).formatted(date: .omitted, time: .standard))")
          } else {
            Stat(label: "Balance", value: "–", detail: model.walletBalanceError ?? "Not checked yet")
          }
          Spacer()
          Button("Check Balance") { Task { await model.checkWalletBalance() } }.buttonStyle(SecondaryButtonStyle())
        }
        if let b = model.walletBalance, b.sol > 1 {
          Text("This account holds \(Fmt.sol(b.sol)). Keep only what you're willing to lose in the bot's account; the plan is to start live trading small.")
            .font(Theme.caption).foregroundStyle(Theme.warning).fixedSize(horizontal: false, vertical: true)
        }
        if let e = model.walletBalanceError, model.walletBalance != nil {
          Text(e).font(Theme.caption).foregroundStyle(Theme.loss)
        }
      } else {
        VStack(alignment: .leading, spacing: Theme.s8) {
          step(1, "In Phantom, add a new account made only for the bot. Never use your main account.")
          step(2, "Click the new account's name to copy its address.")
          step(3, "Paste it here. This connects it watch-only: the app can see its balance but can't move anything.")
        }
        HStack(spacing: Theme.s8) {
          TextField("Phantom account address", text: Binding(get: { model.walletAddressInput }, set: { model.walletAddressInput = $0 }))
            .textFieldStyle(.roundedBorder).font(Theme.mono)
          Button("Connect") { Task { await model.connectWallet() } }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(model.walletAddressInput.trimmingCharacters(in: .whitespaces).isEmpty || model.working != nil)
        }
      }
    }
  }

  @ViewBuilder private var keyCard: some View {
    Card(title: "Signing key", trailing: AnyView(Chip(text: model.hasSigningKey ? "in Keychain" : "none", icon: model.hasSigningKey ? "key.fill" : nil))) {
      Text("Needed only for live trading. It is kept in your Mac's Keychain, encrypted, on this Mac only (not iCloud), never in a file, and never shown again. Nothing uses it until live trading is built and you turn it on.")
        .font(Theme.caption).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
      HStack {
        if model.hasSigningKey, let w = model.liveWallet {
          Label("Stored for \(w.short)", systemImage: "checkmark.seal").font(Theme.body).foregroundStyle(Theme.text)
          Spacer()
          Button("Remove Key…") { model.removeSigningKey() }.buttonStyle(SecondaryButtonStyle(color: Theme.loss))
        } else {
          Text(model.liveWallet == nil ? "Connect the Phantom account first." : "No key stored.").font(Theme.body).foregroundStyle(Theme.textSecondary)
          Spacer()
          Button("Add Signing Key…") { model.showKeySheet = true }
            .buttonStyle(SecondaryButtonStyle())
            .disabled(model.liveWallet == nil)
        }
      }
    }
  }

  private func step(_ n: Int, _ text: String) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: Theme.s8) {
      Text("\(n)").font(Theme.captionStrong).foregroundStyle(Theme.textSecondary).frame(width: 16, height: 16)
        .background(Theme.surfaceAlt, in: Circle())
      Text(text).font(Theme.body).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
    }
  }
}

/// Adding the signing key: pasted into a secure field, checked against the connected account, stored in the Keychain.
struct SigningKeySheet: View {
  let model: AppModel

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.s16) {
      Text("Add the signing key").font(Theme.title).foregroundStyle(Theme.text)
      Text("In Phantom, open Settings, then Manage Accounts, choose the bot's account (\(model.liveWallet?.short ?? "")), and Show Private Key. Copy it and paste it below. Only paste it here, never into a chat or a website.")
        .font(Theme.body).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
      SecureField("Private key", text: Binding(get: { model.keyInput }, set: { model.keyInput = $0 }))
        .textFieldStyle(.roundedBorder).font(Theme.mono)
      Toggle(isOn: Binding(get: { model.keyAcknowledged }, set: { model.keyAcknowledged = $0 })) {
        Text("This is a new account made only for the bot, not my main wallet, and it holds only what I'm willing to lose.")
          .font(Theme.caption).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
      }
      .toggleStyle(.checkbox)
      if let e = model.keyError {
        Text(e).font(Theme.caption).foregroundStyle(Theme.loss).fixedSize(horizontal: false, vertical: true)
      }
      HStack {
        Spacer()
        Button("Cancel") { model.cancelKeySheet() }.buttonStyle(SecondaryButtonStyle()).keyboardShortcut(.cancelAction)
        Button("Store in Keychain") { model.storeSigningKey() }
          .buttonStyle(PrimaryButtonStyle())
          .keyboardShortcut(.defaultAction)
          .disabled(model.keyInput.isEmpty || !model.keyAcknowledged)
      }
    }
    .padding(Theme.s24)
    .frame(width: 480)
    .background(Theme.surface)
  }
}
