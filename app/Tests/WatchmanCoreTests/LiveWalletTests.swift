import CryptoKit
import Foundation
import Testing
@testable import WatchmanCore

private let alphabet = Array("123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz")
/// Base58 encoding, for building test keys (the app itself only ever decodes).
private func encode(_ bytes: [UInt8]) -> String {
  var digits: [Int] = []
  for b in bytes {
    var carry = Int(b)
    for i in digits.indices {
      carry += digits[i] << 8
      digits[i] = carry % 58
      carry /= 58
    }
    while carry > 0 {
      digits.append(carry % 58)
      carry /= 58
    }
  }
  let zeros = bytes.prefix { $0 == 0 }.count
  return String(repeating: "1", count: zeros) + String(digits.reversed().map { alphabet[$0] })
}

/// A throwaway keypair made for the test, in Phantom's export format. Never a real wallet.
private func testKeypair() -> (secret: String, address: String, bytes: [UInt8]) {
  let key = Curve25519.Signing.PrivateKey()
  let pub = Array(key.publicKey.rawRepresentation)
  let bytes = Array(key.rawRepresentation) + pub
  return (encode(bytes), encode(pub), bytes)
}

@Test func decodesBase58AsSolanaWritesIt() {
  #expect(Base58.decode("11111111111111111111111111111111") == [UInt8](repeating: 0, count: 32))
  #expect(Base58.decode("TokenkegQfeZyiNwAJbNbGKPFXCWuBvf9Ss623VQ5DA")?.count == 32)
  #expect(Base58.decode("0OIl") == nil)
  #expect(Base58.decode("") == nil)
  let k = testKeypair()
  #expect(Base58.decode(k.secret) == k.bytes)
}

@Test func acceptsOnlyTheConnectedAccountsKey() {
  let k = testKeypair(), other = testKeypair()
  let secret = SigningKey.parse("  \(k.secret)\n")!
  #expect(secret.count == 64)
  #expect(SigningKey.matches(secret, address: k.address))
  #expect(!SigningKey.matches(secret, address: other.address)) // another account's address
  // A key whose two halves disagree (tampered or mistyped) is refused.
  var mixed = secret
  mixed.replaceSubrange(32..<64, with: Base58.decode(other.address)!)
  #expect(!SigningKey.matches(mixed, address: other.address))
  #expect(SigningKey.parse("hello") == nil)
  #expect(SigningKey.parse(k.address) == nil) // an address is not a key
  // The Solana CLI's keypair file format works too.
  let json = "[" + k.bytes.map(String.init).joined(separator: ",") + "]"
  #expect(SigningKey.parse(json) == k.bytes)
  #expect(SigningKey.parse("[1,2,3]") == nil)
}

@Test func readsTheConnectedAccountFile() throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  let file = dir.appendingPathComponent("wallet.json")
  #expect(LiveWalletInfo.load(file) == nil)
  try Data(#"{"address":"TokenkegQfeZyiNwAJbNbGKPFXCWuBvf9Ss623VQ5DA","connectedAt":1,"label":"Phantom"}"#.utf8).write(to: file)
  #expect(LiveWalletInfo.load(file)?.short == "Tokenk…Q5DA")
  try Data(#"{"address":"nope","connectedAt":1,"label":"Phantom"}"#.utf8).write(to: file)
  #expect(LiveWalletInfo.load(file) == nil)
}

/// Uses the real login Keychain under a test-only service name, and cleans up. Skipped on CI, whose Keychain is locked.
@Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
func storesChecksAndRemovesTheKeyInTheKeychain() throws {
  let service = "app.thewatchman.trading-key.test-\(UUID().uuidString)"
  let k = testKeypair(), other = testKeypair()
  defer { try? KeychainKey.remove(address: k.address, service: service) }
  #expect(!KeychainKey.exists(address: k.address, service: service))

  var wrong = SigningKey.parse(other.secret)!
  #expect(throws: SigningKeyError.wrongAccount) { try KeychainKey.store(&wrong, address: k.address, service: service) }
  #expect(wrong.allSatisfy { $0 == 0 }) // zeroed even when refused
  #expect(!KeychainKey.exists(address: k.address, service: service))

  var secret = SigningKey.parse(k.secret)!
  try KeychainKey.store(&secret, address: k.address, service: service)
  #expect(secret.allSatisfy { $0 == 0 }) // the caller's copy is wiped
  #expect(KeychainKey.exists(address: k.address, service: service))
  try KeychainKey.remove(address: k.address, service: service)
  #expect(!KeychainKey.exists(address: k.address, service: service))
  try KeychainKey.remove(address: k.address, service: service) // removing twice is fine
}
