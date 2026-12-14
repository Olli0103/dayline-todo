// The owner's offline signing tool for Labs access (docs/labs-access.md). Built and run by
// scripts/labs/labs-sign together with App/Shared/LabsAccess/LabsUnlockCode.swift, the
// format the app verifies. Uses no network.
//
// The private key is a PEM file outside every git checkout; by default
// ~/Library/Application Support/DaylineLabs/labs-signing-key.pem.

import CryptoKit
import Foundation

let usage = """
    Usage: scripts/labs/labs-sign <command> [options]

      keygen                      Make the signing key. Once; never overwrites a key.
      public-key                  Print the line for Config/Labs.xcconfig.
      issue --challenge <code>    Sign an unlock code for a tester's request code.
            [--days <n>]          Valid for n days from now (default 30, at most 366).
            [--expires <date>]    Or valid until the end of that day, local time (YYYY-MM-DD).
      verify --challenge <code> --code <code>
                                  Check an unlock code as the app does.

    Every command takes --key <path>; without it, $DAYLINE_LABS_SIGNING_KEY, else
    ~/Library/Application Support/DaylineLabs/labs-signing-key.pem.
    The key file must be outside every git checkout.
    """

struct Failure: Error {
    let message: String
}

func fail(_ message: String) -> Failure { Failure(message: message) }

/// `--name value` pairs after the command.
func options(_ arguments: [String], allowed: Set<String>) throws -> [String: String] {
    var result: [String: String] = [:]
    var rest = arguments[...]
    while let name = rest.popFirst() {
        guard name.hasPrefix("--"), allowed.contains(name) else { throw fail("Unknown option: \(name)") }
        guard let value = rest.popFirst() else { throw fail("\(name) needs a value.") }
        result[name] = value
    }
    return result
}

func keyURL(_ options: [String: String]) -> URL {
    if let path = options["--key"] ?? ProcessInfo.processInfo.environment["DAYLINE_LABS_SIGNING_KEY"], !path.isEmpty {
        return URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
    }
    return FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/DaylineLabs/labs-signing-key.pem")
}

/// The private key never lives where `git add` could pick it up.
func requireOutsideCheckout(_ url: URL) throws {
    var folder = url.resolvingSymlinksInPath().deletingLastPathComponent()
    while folder.path != "/" {
        if FileManager.default.fileExists(atPath: folder.appendingPathComponent(".git").path) {
            throw fail(
                "\(url.path) is inside the git checkout \(folder.path). "
                    + "Keep the signing key outside every checkout.")
        }
        folder = folder.deletingLastPathComponent()
    }
}

func loadKey(_ url: URL) throws -> P256.Signing.PrivateKey {
    try requireOutsideCheckout(url)
    guard let pem = try? String(contentsOf: url, encoding: .utf8) else {
        throw fail("No signing key at \(url.path). Make one with: scripts/labs/labs-sign keygen")
    }
    let permissions = (try? FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?
        .intValue
    if let permissions, permissions & 0o077 != 0 {
        throw fail("\(url.path) is readable by other users. Run: chmod 600 '\(url.path)'")
    }
    guard let key = try? P256.Signing.PrivateKey(pemRepresentation: pem) else {
        throw fail("\(url.path) is not a P-256 private key in PEM form.")
    }
    return key
}

func configurationLine(_ key: P256.Signing.PrivateKey) -> String {
    "DAYLINE_LABS_PUBLIC_KEY = \(LabsPublicKey(key: key.publicKey).configuration)"
}

func keygen(_ options: [String: String]) throws {
    let url = keyURL(options)
    try requireOutsideCheckout(url)
    guard !FileManager.default.fileExists(atPath: url.path) else {
        throw fail(
            "\(url.path) exists. A new key locks out every build and unlock code made with the old one; "
                + "move the old key away first if that is what you want.")
    }
    let folder = url.deletingLastPathComponent()
    try FileManager.default.createDirectory(
        at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let key = P256.Signing.PrivateKey()
    let pem = Data((key.pemRepresentation + "\n").utf8)
    guard FileManager.default.createFile(atPath: url.path, contents: pem, attributes: [.posixPermissions: 0o600])
    else { throw fail("Could not write \(url.path).") }
    print("Signing key written to \(url.path)")
    print("Keep it private and back it up offline. Put this line into Config/Labs.xcconfig:")
    print("")
    print(configurationLine(key))
}

func expiry(_ options: [String: String], now: Date) throws -> Date {
    if options["--days"] != nil, options["--expires"] != nil { throw fail("Give --days or --expires, not both.") }
    let latest = now.addingTimeInterval(366 * 86400)
    if let text = options["--expires"] {
        let parts = text.split(separator: "-").compactMap { Int($0) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        guard parts.count == 3, text.count == 10,
            let day = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])),
            calendar.dateComponents([.year, .month, .day], from: day)
                == DateComponents(year: parts[0], month: parts[1], day: parts[2]),
            let nextDay = calendar.date(byAdding: .day, value: 1, to: day)
        else { throw fail("--expires needs a date as YYYY-MM-DD.") }
        let end = nextDay.addingTimeInterval(-1)
        guard end > now else { throw fail("--expires is in the past.") }
        guard end <= latest else { throw fail("--expires is more than 366 days away.") }
        return end
    }
    let days = try options["--days"].map { text -> Int in
        guard let days = Int(text), (1...366).contains(days) else { throw fail("--days needs a number from 1 to 366.") }
        return days
    }
    return now.addingTimeInterval(Double(days ?? 30) * 86400)
}

func challenge(_ options: [String: String]) throws -> LabsChallenge {
    guard let text = options["--challenge"] else { throw fail("--challenge <request code> is missing.") }
    guard let challenge = LabsChallenge(text: text) else {
        throw fail("That is not a request code. It has 16 letters and digits, like ABCD-EFGH-IJKL-MNOP.")
    }
    return challenge
}

func describe(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd HH:mm:ss zzz"
    return formatter.string(from: date)
}

func issue(_ options: [String: String]) throws {
    let key = try loadKey(keyURL(options))
    let challenge = try challenge(options)
    let expires = try expiry(options, now: Date())
    let features = LabsFeatures.all
    let message = LabsUnlockCode.signedMessage(challenge: challenge, expires: expires, features: features)
    let signature = try key.signature(for: message).rawRepresentation
    let code = LabsUnlockCode(expires: expires, features: features, signature: signature)
    guard code.isSigned(for: challenge, by: LabsPublicKey(key: key.publicKey)), LabsUnlockCode(text: code.text) == code
    else { throw fail("The new code did not verify. Nothing was issued.") }
    // The code alone on standard output, so it can be piped to pbcopy.
    print(code.text)
    FileHandle.standardError.write(
        Data("For request code \(challenge.text), valid until \(describe(code.expires)).\n".utf8))
}

func verify(_ options: [String: String]) throws {
    let key = try loadKey(keyURL(options))
    let challenge = try challenge(options)
    guard let text = options["--code"] else { throw fail("--code <unlock code> is missing.") }
    guard let code = LabsUnlockCode(text: text) else { throw fail("Not a complete unlock code.") }
    guard code.isSigned(for: challenge, by: LabsPublicKey(key: key.publicKey)) else {
        throw fail("Not signed with this key for request code \(challenge.text).")
    }
    guard code.expires > Date() else {
        throw fail("Signed for this request code, but expired \(describe(code.expires)).")
    }
    print("Valid for request code \(challenge.text) until \(describe(code.expires)).")
}

do {
    let arguments = Array(CommandLine.arguments.dropFirst())
    guard let command = arguments.first else { throw fail(usage) }
    let rest = Array(arguments.dropFirst())
    switch command {
    case "keygen": try keygen(options(rest, allowed: ["--key"]))
    case "public-key": print(configurationLine(try loadKey(keyURL(options(rest, allowed: ["--key"])))))
    case "issue": try issue(options(rest, allowed: ["--key", "--challenge", "--days", "--expires"]))
    case "verify": try verify(options(rest, allowed: ["--key", "--challenge", "--code"]))
    case "help", "--help", "-h": print(usage)
    default: throw fail("Unknown command: \(command)\n\n\(usage)")
    }
} catch let failure as Failure {
    FileHandle.standardError.write(Data("labs-sign: \(failure.message)\n".utf8))
    exit(1)
} catch {
    FileHandle.standardError.write(Data("labs-sign: \(error.localizedDescription)\n".utf8))
    exit(1)
}
