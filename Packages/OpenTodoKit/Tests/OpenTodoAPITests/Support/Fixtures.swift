import Foundation
@testable import OpenTodoAPI

/// Loads `Fixtures/<name>.headers` + `Fixtures/<name>.body` (see Fixtures/README.md).
enum Fixture {
    static func response(_ name: String, url: URL? = nil) throws -> HTTPResponse {
        let headerText = try String(contentsOf: try file(name, "headers"), encoding: .utf8)
        let body = try Data(contentsOf: try file(name, "body"))
        var lines = headerText.split(separator: "\n", omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
        }
        let statusLine = lines.removeFirst().split(separator: " ")
        guard statusLine.count >= 2, let status = Int(statusLine[1]) else {
            throw FixtureError.malformed(name)
        }
        var headers = HTTPHeaders()
        for line in lines where !line.isEmpty {
            guard let colon = line.firstIndex(of: ":") else { throw FixtureError.malformed(name) }
            headers.add(
                name: String(line[..<colon]),
                value: line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces))
        }
        return HTTPResponse(statusCode: status, headers: headers, body: body, url: url)
    }

    private static func file(_ name: String, _ ext: String) throws -> URL {
        guard let url = Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Fixtures") else {
            throw FixtureError.missing("\(name).\(ext)")
        }
        return url
    }

    enum FixtureError: Error {
        case missing(String)
        case malformed(String)
    }
}
