import CryptoKit
import Foundation
import Testing
@testable import OpenTodo

// Labs access (docs/labs-access.md): the code format, the signature check and the gate.
// Every key here is made for one test and thrown away; no real key is in the repository.

/// An owner with a throwaway key, an installation's preferences and a clock.
@MainActor
private final class LabsFixture {
    let owner = P256.Signing.PrivateKey()
    let defaults: UserDefaults
    private let suite = "LabsAccessTests.\(UUID().uuidString)"
    var time = Date(timeIntervalSince1970: 1_800_000_000)

    init() {
        defaults = UserDefaults(suiteName: suite) ?? .standard
    }

    deinit {
        UserDefaults.standard.removePersistentDomain(forName: suite)
    }

    var publicKey: LabsPublicKey { LabsPublicKey(key: owner.publicKey) }

    /// A gate as the app makes it at launch, on this fixture's preferences and clock.
    func gate(provisioned: Bool = true) -> LabsAccessGate {
        LabsAccessGate(publicKey: provisioned ? publicKey : nil, defaults: defaults, now: { [unowned self] in time })
    }

    /// What the owner's signing tool does.
    func code(
        for challenge: LabsChallenge, validFor interval: TimeInterval = 86400, features: LabsFeatures = .all,
        signedBy key: P256.Signing.PrivateKey? = nil
    ) throws -> String {
        let expires = time.addingTimeInterval(interval)
        let message = LabsUnlockCode.signedMessage(challenge: challenge, expires: expires, features: features)
        let signature = try (key ?? owner).signature(for: message).rawRepresentation
        return LabsUnlockCode(expires: expires, features: features, signature: signature).text
    }

    /// A revealed gate, unlocked with a fresh code.
    func unlockedGate(validFor interval: TimeInterval = 86400, features: LabsFeatures = .all) throws -> LabsAccessGate {
        let gate = gate()
        gate.reveal()
        let challenge = try #require(gate.challenge)
        #expect(gate.unlock(with: try code(for: challenge, validFor: interval, features: features)) == nil)
        return gate
    }
}

@Suite("Labs unlock codes")
struct LabsUnlockCodeTests {
    @Test("Base32 round-trips every length and reads through case, separators, 0 and 1")
    func base32() throws {
        for count in 0...20 {
            let data = Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 37 &+ 11) })
            #expect(LabsBase32.decode(LabsBase32.encode(data)) == data)
        }
        #expect(LabsBase32.encode(Data("foobar".utf8)) == "MZXW6YTBOI")
        #expect(LabsBase32.decode("mzxw-6ytb oi\n") == Data("foobar".utf8))
        // 0 reads as O and 1 as I.
        #expect(LabsBase32.decode("0101") == LabsBase32.decode("OIOI"))
        #expect(LabsBase32.decode("MZXW8") == nil)
        #expect(LabsBase32.decode("MZXW6YTBOJ") == nil)
    }

    @Test("A request code is sixteen characters in groups of four and reads back")
    func challengeText() throws {
        let challenge = LabsChallenge.random()
        #expect(challenge.text.count == 19)
        #expect(LabsChallenge(text: challenge.text.lowercased().replacingOccurrences(of: "-", with: " ")) == challenge)
        #expect(LabsChallenge(text: "ABCD-EFGH") == nil)
        #expect(LabsChallenge.random() != challenge)
    }

    @Test("A code checks out only for its request code, its content and the owner's key")
    func signature() throws {
        let owner = P256.Signing.PrivateKey()
        let key = LabsPublicKey(key: owner.publicKey)
        let challenge = LabsChallenge.random()
        let expires = Date(timeIntervalSince1970: 1_800_086_400)
        let message = LabsUnlockCode.signedMessage(challenge: challenge, expires: expires, features: .multiServer)
        let signature = try owner.signature(for: message).rawRepresentation
        let code = LabsUnlockCode(expires: expires, features: .multiServer, signature: signature)

        let read = try #require(LabsUnlockCode(text: code.text.lowercased()))
        #expect(read == code)
        #expect(code.text.replacingOccurrences(of: "-", with: "").count == 112)
        #expect(read.isSigned(for: challenge, by: key))

        #expect(!read.isSigned(for: .random(), by: key))
        #expect(!read.isSigned(for: challenge, by: LabsPublicKey(key: P256.Signing.PrivateKey().publicKey)))
        let later = LabsUnlockCode(
            expires: expires.addingTimeInterval(86400), features: .multiServer, signature: signature)
        #expect(!later.isSigned(for: challenge, by: key))
        let more = LabsUnlockCode(expires: expires, features: LabsFeatures(rawValue: 0xFF), signature: signature)
        #expect(!more.isSigned(for: challenge, by: key))
    }

    @Test("Anything but a whole code of this version is refused")
    func malformedCodes() throws {
        #expect(LabsUnlockCode(text: "") == nil)
        #expect(LabsUnlockCode(text: "password") == nil)
        #expect(LabsUnlockCode(text: String(repeating: "A", count: 111)) == nil)
        #expect(LabsUnlockCode(text: String(repeating: "A", count: 120)) == nil)
        // Version 0 where 1 is expected.
        #expect(LabsUnlockCode(text: String(repeating: "A", count: 112)) == nil)
    }

    @Test("The public key is 66 hexadecimal digits; anything else means no Labs")
    func publicKeyConfiguration() throws {
        let key = LabsPublicKey(key: P256.Signing.PrivateKey().publicKey)
        #expect(key.configuration.count == 66)
        let read = try #require(LabsPublicKey(configuration: " \(key.configuration.uppercased())\n"))
        #expect(read.configuration == key.configuration)
        #expect(LabsPublicKey(configuration: "") == nil)
        #expect(LabsPublicKey(configuration: "$(DAYLINE_LABS_PUBLIC_KEY)") == nil)
        #expect(LabsPublicKey(configuration: String(key.configuration.dropLast(2))) == nil)
        #expect(LabsPublicKey(configuration: String(repeating: "0", count: 66)) == nil)
    }

    /// Issued by `scripts/labs/labs-sign issue --challenge ABCD-EFGH-IJKL-MNOP --expires 2027-01-31`
    /// (at UTC+1) with a key made for this vector and deleted afterwards.
    @Test("A code from the signing tool checks out in the app")
    func signingToolVector() throws {
        let key = try #require(
            LabsPublicKey(configuration: "03144f5114b7cc1e413f22a890e3189d3e97876646bd1ec1a151fd1caa2e0d47c3"))
        let challenge = try #require(LabsChallenge(text: "ABCD-EFGH-IJKL-MNOP"))
        let code = try #require(
            LabsUnlockCode(
                text: """
                    AFVV7PHP-AGCGNQPD-HFKEJ26P-I7R4CP44-HUKMLBOZ-KDXPG2AB-TWD7LKVM-
                    XT5S4PBO-LZYHVB7T-5HQGGEP5-PJRJBVP3-6HMZAPXZ-LYYEHTUJ-ADQHVOFH
                    """))
        #expect(code.expires == Date(timeIntervalSince1970: 1_801_436_399))
        #expect(code.features == .all)
        #expect(code.isSigned(for: challenge, by: key))
        #expect(!code.isSigned(for: try #require(LabsChallenge(text: "ABCD-EFGH-IJKL-MNOQ")), by: key))
    }
}

@Suite("Labs access gate")
@MainActor
struct LabsAccessGateTests {
    @Test("A build without the owner's key has no Labs and writes nothing")
    func unprovisioned() throws {
        let fixture = LabsFixture()
        let gate = fixture.gate(provisioned: false)
        #expect(!gate.isProvisioned)
        gate.reveal()
        #expect(!gate.isRevealed)
        #expect(gate.challenge == nil)
        #expect(gate.unlock(with: try fixture.code(for: .random())) != nil)
        gate.setMultiServerEnabled(true)
        #expect(!gate.isUnlocked)
        #expect(!gate.isMultiServerLabAvailable)
        #expect(!gate.presentMultiServerLab(from: UUID()))
        gate.lock()
        #expect(fixture.defaults.dictionaryRepresentation().keys.allSatisfy { !$0.hasPrefix("LabsAccess.") })
    }

    @Test("A code and switch left by a provisioned build open nothing without the key")
    func storedStateWithoutKey() throws {
        let fixture = LabsFixture()
        let unlocked = try fixture.unlockedGate()
        unlocked.setMultiServerEnabled(true)
        let gate = fixture.gate(provisioned: false)
        #expect(!gate.isUnlocked)
        #expect(!gate.isMultiServerLabAvailable)
    }

    @Test("The app's Info.plist has the key's entry, and the gate follows it")
    func infoPlistKey() throws {
        let value = Bundle(for: BundleToken.self).object(forInfoDictionaryKey: LabsAccessGate.infoDictionaryKey)
        // Empty from a clean clone; the owner's key with Config/Labs.xcconfig.
        let text = try #require(value as? String)
        #expect(LabsAccessGate.shared.isProvisioned == (LabsPublicKey(configuration: text) != nil))
        #expect(text.isEmpty || LabsPublicKey(configuration: text) != nil)
    }

    @Test("Revealing makes one request code per installation and keeps it")
    func reveal() throws {
        let fixture = LabsFixture()
        let gate = fixture.gate()
        #expect(!gate.isRevealed)
        #expect(gate.challenge == nil)
        gate.reveal()
        #expect(gate.isRevealed)
        let challenge = try #require(gate.challenge)
        gate.reveal()
        #expect(gate.challenge == challenge)

        let relaunched = fixture.gate()
        #expect(!relaunched.isRevealed)
        #expect(relaunched.challenge == challenge)
        // Another installation has another one.
        let other = LabsFixture().gate()
        other.reveal()
        #expect(other.challenge != challenge)
    }

    @Test("The owner's code for this installation unlocks, across launches, until its expiry")
    func unlock() throws {
        let fixture = LabsFixture()
        let gate = try fixture.unlockedGate(validFor: 3600)
        let expires = fixture.time.addingTimeInterval(3600)
        #expect(gate.access == .unlocked(expires: expires, features: .all))
        #expect(gate.notice == nil)

        #expect(fixture.gate().access == .unlocked(expires: expires, features: .all))

        fixture.time = expires.addingTimeInterval(-1)
        gate.refresh()
        #expect(gate.isUnlocked)
        fixture.time = expires
        gate.refresh()
        #expect(gate.access == .locked)
        #expect(gate.notice == .expired)
        // The section stays, with the request code for a new unlock code.
        #expect(gate.isRevealed)
        #expect(!fixture.gate().isUnlocked)
    }

    @Test("Codes that are malformed, expired, for another installation or from another key are refused")
    func refusals() throws {
        let fixture = LabsFixture()
        let gate = fixture.gate()
        // Before the installation has a request code, nothing can match.
        #expect(gate.unlock(with: try fixture.code(for: .random())) == .notForThisInstallation)
        gate.reveal()
        let challenge = try #require(gate.challenge)

        #expect(gate.unlock(with: "dayline") == .malformed)
        #expect(gate.unlock(with: "") == .malformed)
        #expect(gate.unlock(with: try fixture.code(for: .random())) == .notForThisInstallation)
        #expect(
            gate.unlock(with: try fixture.code(for: challenge, signedBy: P256.Signing.PrivateKey()))
                == .notForThisInstallation)
        #expect(gate.unlock(with: try fixture.code(for: challenge, validFor: 0)) == .expired)
        #expect(gate.unlock(with: try fixture.code(for: challenge, validFor: -86400)) == .expired)
        #expect(!gate.isUnlocked)
        #expect(fixture.defaults.string(forKey: "LabsAccess.unlockCode") == nil)

        #expect(gate.unlock(with: try fixture.code(for: challenge)) == nil)
        #expect(gate.isUnlocked)
    }

    @Test("Editing the preferences opens nothing")
    func tamperedPreferences() throws {
        let fixture = LabsFixture()
        let gate = try fixture.unlockedGate()
        let stored = try #require(fixture.defaults.string(forKey: "LabsAccess.unlockCode"))

        // Another installation's request code under the same unlock code.
        fixture.defaults.set(LabsChallenge.random().text, forKey: "LabsAccess.challenge")
        #expect(!fixture.gate().isUnlocked)

        // A later expiry written into the stored code.
        let code = try #require(LabsUnlockCode(text: stored))
        let longer = LabsUnlockCode(
            expires: code.expires.addingTimeInterval(86400 * 365), features: code.features, signature: code.signature)
        fixture.defaults.set(try #require(gate.challenge).text, forKey: "LabsAccess.challenge")
        fixture.defaults.set(longer.text, forKey: "LabsAccess.unlockCode")
        #expect(!fixture.gate().isUnlocked)

        // The switch alone.
        fixture.defaults.set(true, forKey: "LabsAccess.multiServerEnabled")
        let locked = fixture.gate()
        #expect(!locked.isMultiServerLabAvailable)
        #expect(!locked.presentMultiServerLab(from: UUID()))
    }

    @Test("Setting the clock back does not bring an expired code back")
    func clockSetBack() throws {
        let fixture = LabsFixture()
        let gate = try fixture.unlockedGate(validFor: 3600)
        let challenge = try #require(gate.challenge)
        let code = try fixture.code(for: challenge, validFor: 3600)
        let start = fixture.time

        fixture.time = start.addingTimeInterval(7200)
        gate.refresh()
        #expect(!gate.isUnlocked)

        fixture.time = start
        #expect(gate.unlock(with: code) == .expired)
        #expect(!fixture.gate().isUnlocked)
    }

    @Test("The Multi-Server Lab needs the unlock, the grant and the switch")
    func multiServerSwitch() throws {
        let fixture = LabsFixture()
        let gate = try fixture.unlockedGate()
        #expect(gate.grantsMultiServer)
        #expect(!gate.isMultiServerEnabled)
        #expect(!gate.isMultiServerLabAvailable)
        #expect(!gate.presentMultiServerLab(from: UUID()))

        gate.setMultiServerEnabled(true)
        #expect(gate.isMultiServerLabAvailable)
        #expect(fixture.gate().isMultiServerLabAvailable)

        gate.setMultiServerEnabled(false)
        #expect(!gate.isMultiServerLabAvailable)
        #expect(!fixture.gate().isMultiServerLabAvailable)

        // A code that grants no feature unlocks Labs, not the lab.
        let other = LabsFixture()
        let plain = try other.unlockedGate(features: [])
        #expect(plain.isUnlocked)
        plain.setMultiServerEnabled(true)
        #expect(!plain.isMultiServerEnabled)
        #expect(!plain.isMultiServerLabAvailable)
    }

    @Test("One view presents the lab at a time, and switching it off closes it")
    func onePresenter() throws {
        let fixture = LabsFixture()
        let gate = try fixture.unlockedGate()
        gate.setMultiServerEnabled(true)
        let (first, second) = (UUID(), UUID())

        #expect(gate.presentMultiServerLab(from: first))
        #expect(gate.multiServerLabPresenter == first)
        // A second view takes the lab over; the first one's closes.
        #expect(gate.presentMultiServerLab(from: second))
        #expect(gate.multiServerLabPresenter == second)
        gate.dismissMultiServerLab(from: first)
        #expect(gate.multiServerLabPresenter == second)
        gate.dismissMultiServerLab(from: second)
        #expect(gate.multiServerLabPresenter == nil)

        #expect(gate.presentMultiServerLab(from: first))
        gate.setMultiServerEnabled(false)
        #expect(gate.multiServerLabPresenter == nil)
    }

    @Test("Lock Labs closes the lab, forgets the code and the switch, and hides the section")
    func lock() throws {
        let fixture = LabsFixture()
        let gate = try fixture.unlockedGate()
        let challenge = try #require(gate.challenge)
        gate.setMultiServerEnabled(true)
        let presenter = UUID()
        #expect(gate.presentMultiServerLab(from: presenter))

        gate.lock()
        #expect(gate.access == .locked)
        #expect(gate.multiServerLabPresenter == nil)
        #expect(!gate.isMultiServerLabAvailable)
        #expect(!gate.isRevealed)
        #expect(gate.notice == nil)
        #expect(fixture.defaults.string(forKey: "LabsAccess.unlockCode") == nil)

        let relaunched = fixture.gate()
        #expect(!relaunched.isUnlocked)
        #expect(!relaunched.isRevealed)
        // Unlocking again starts with the switch off.
        relaunched.reveal()
        #expect(relaunched.challenge == challenge)
        #expect(relaunched.unlock(with: try fixture.code(for: challenge)) == nil)
        #expect(!relaunched.isMultiServerEnabled)
        #expect(!relaunched.isMultiServerLabAvailable)
    }

    @Test("The lab closes when the code expires while it is open")
    func expiryClosesLab() throws {
        let fixture = LabsFixture()
        let gate = try fixture.unlockedGate(validFor: 600)
        gate.setMultiServerEnabled(true)
        let presenter = UUID()
        #expect(gate.presentMultiServerLab(from: presenter))

        fixture.time = fixture.time.addingTimeInterval(601)
        gate.refresh()
        #expect(gate.multiServerLabPresenter == nil)
        #expect(!gate.isMultiServerLabAvailable)
        // Opening checks the time itself.
        #expect(!gate.presentMultiServerLab(from: presenter))
    }

    @Test("The gate locks by itself at the expiry, without anyone asking")
    func expiryTimer() async throws {
        let fixture = LabsFixture()
        fixture.time = Date()
        let gate = LabsAccessGate(publicKey: fixture.publicKey, defaults: fixture.defaults)
        gate.reveal()
        let challenge = try #require(gate.challenge)
        #expect(gate.unlock(with: try fixture.code(for: challenge, validFor: 2)) == nil)
        gate.setMultiServerEnabled(true)
        #expect(gate.presentMultiServerLab(from: UUID()))

        for _ in 0..<100 where gate.isUnlocked {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(gate.access == .locked)
        #expect(gate.multiServerLabPresenter == nil)
        #expect(gate.notice == .expired)
    }
}
