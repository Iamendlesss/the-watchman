import CryptoKit
import Foundation
import Security

/// The Phantom account the bot will trade from once live trading exists. The address lives in `data/wallet.json`
/// (private and git-ignored, written by `npm run wallet -- connect`). The signing key, if added, lives only in the
/// macOS Keychain: this Mac only, never synced, never in a file. Nothing here signs or sends anything.
public struct LiveWalletInfo: Codable, Equatable, Sendable {
  public var address: String
  public var connectedAt: Double
  public var label: String

  public var short: String { address.count > 12 ? "\(address.prefix(6))…\(address.suffix(4))" : address }

  public static func load(_ url: URL) -> LiveWalletInfo? {
    guard let data = try? Data(contentsOf: url), let w = try? JSONDecoder().decode(LiveWalletInfo.self, from: data),
      Base58.decode(w.address)?.count == 32
    else { return nil }
    return w
  }
}

public struct WalletBalance: Codable, Equatable, Sendable {
  public var sol: Double
  public var tokens: Int
  public var checkedAt: Double
  public init(sol: Double, tokens: Int, checkedAt: Double) {
    self.sol = sol
    self.tokens = tokens
    self.checkedAt = checkedAt
  }
}

public enum Base58 {
  private static let alphabet = Array("123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz")

  /// Base58 (as Solana writes keys and addresses) to bytes, or nil if the text isn't base58.
  public static func decode(_ text: String) -> [UInt8]? {
    guard !text.isEmpty else { return nil }
    var bytes: [UInt8] = []  // little-endian base-256 number
    for ch in text {
      guard let digit = alphabet.firstIndex(of: ch) else { return nil }
      var carry = digit
      for i in bytes.indices {
        carry += Int(bytes[i]) * 58
        bytes[i] = UInt8(carry & 0xFF)
        carry >>= 8
      }
      while carry > 0 {
        bytes.append(UInt8(carry & 0xFF))
        carry >>= 8
      }
    }
    let zeros = text.prefix { $0 == "1" }.count  // each leading "1" is a leading zero byte
    return [UInt8](repeating: 0, count: zeros) + bytes.reversed()
  }
}

public enum SigningKeyError: Error, Equatable, CustomStringConvertible {
  case notAKey
  case wrongAccount
  case keychain(Int32)

  public var description: String {
    switch self {
    case .notAKey: return "That isn't a Phantom private key. In Phantom it's a long line of letters and numbers."
    case .wrongAccount: return "That key belongs to a different account than the connected address. Copy the private key of the bot's account."
    case .keychain(let s): return "The Keychain refused it (error \(s))."
    }
  }
}

public enum SigningKey {
  /// The 64-byte secret key from what Phantom exports (base58) or a Solana CLI keypair file (a JSON array of 64 numbers).
  public static func parse(_ text: String) -> [UInt8]? {
    let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if t.hasPrefix("[") {
      guard let data = t.data(using: .utf8), let numbers = try? JSONDecoder().decode([Int].self, from: data),
        numbers.count == 64, numbers.allSatisfy({ (0...255).contains($0) })
      else { return nil }
      return numbers.map { UInt8($0) }
    }
    guard let bytes = Base58.decode(t), bytes.count == 64 else { return nil }
    return bytes
  }

  /// Whether the secret key really is the key of `address`: its seed must produce that public key, and its second
  /// half must be that public key. So a wrong or mistyped key is never stored against the account.
  public static func matches(_ secret: [UInt8], address: String) -> Bool {
    guard secret.count == 64, let pub = Base58.decode(address), pub.count == 32,
      let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: Data(secret[0..<32]))
    else { return false }
    return Array(key.publicKey.rawRepresentation) == pub && Array(secret[32..<64]) == pub
  }
}

/// The signing key in the login Keychain: readable only after this Mac is unlocked, kept on this Mac only (not
/// iCloud Keychain). There is deliberately no way to read the key back out here: only to store, check and remove.
/// Reading it to sign is Phase 5 work, behind the live-trading checks.
public enum KeychainKey {
  public static let service = "app.thewatchman.trading-key"

  private static func query(_ address: String, _ service: String) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: address,
    ]
  }

  /// Stores (or replaces) the key for `address`, after checking that it is that account's key. The caller's copy is
  /// zeroed afterwards.
  public static func store(_ secret: inout [UInt8], address: String, service: String = service) throws {
    defer { secret.withUnsafeMutableBufferPointer { $0.update(repeating: 0) } }
    guard SigningKey.matches(secret, address: address) else { throw SigningKeyError.wrongAccount }
    SecItemDelete(query(address, service) as CFDictionary)
    var item = query(address, service)
    item[kSecValueData as String] = Data(secret)
    item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    item[kSecAttrSynchronizable as String] = false
    item[kSecAttrLabel as String] = "The Watchman trading key"
    item[kSecAttrDescription as String] = "Solana signing key for the bot's Phantom account (live trading only)"
    let status = SecItemAdd(item as CFDictionary, nil)
    guard status == errSecSuccess else { throw SigningKeyError.keychain(status) }
  }

  /// Whether a key is stored for `address` (asks for its attributes only, never the key).
  public static func exists(address: String, service: String = service) -> Bool {
    var q = query(address, service)
    q[kSecReturnAttributes as String] = true
    q[kSecMatchLimit as String] = kSecMatchLimitOne
    return SecItemCopyMatching(q as CFDictionary, nil) == errSecSuccess
  }

  public static func remove(address: String, service: String = service) throws {
    let status = SecItemDelete(query(address, service) as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound else { throw SigningKeyError.keychain(status) }
  }
}
