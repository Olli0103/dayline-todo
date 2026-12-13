import Foundation
import OpenTodoAPI
import OpenTodoFeatures
import OpenTodoModel
import Testing

@Suite("Quick Add: parser fallback")
struct FallbackQuickAddParserTests {
    private struct Parser: QuickAddParsing {
        let run: @Sendable (String) async throws -> QuickAddParseResult?
        func parse(_ line: String) async throws -> QuickAddParseResult? { try await run(line) }
    }

    private static let localResult = QuickAddParseResult(tokens: [
        QuickAddToken(value: .priority(1), range: 7..<9, text: "p1")
    ])

    @Test(
        "Transport, Access gate, server and decode failures trigger local parsing",
        arguments: [
            AppError.offline, .tunnelUnavailable(cfRay: "test"), .timeout(cfRay: "test"),
            .accessGate, .accessExpired, .accessDenied(cfRay: "test"), .challenge(cfRay: "test"),
            .rateLimited(retryAfter: 3), .server(statusCode: 500), .contract(),
        ])
    func eligibleFailure(error: AppError) async throws {
        let parser = FallbackQuickAddParser(
            primary: Parser { _ in throw error },
            fallback: Parser { line in
                #expect(line == "Sketch p1")
                return Self.localResult
            })
        #expect(try await parser.parse("Sketch p1") == Self.localResult)
    }

    @Test(
        "An injected primary can expose raw network errors",
        arguments: [
            URLError.Code.notConnectedToInternet, .timedOut, .cannotDecodeContentData,
        ])
    func rawNetworkError(code: URLError.Code) async throws {
        let parser = FallbackQuickAddParser(
            primary: Parser { _ in throw URLError(code) },
            fallback: Parser { _ in Self.localResult })
        #expect(try await parser.parse("Sketch p1") == Self.localResult)
    }

    @Test("The decoder's error also triggers local parsing")
    func rawDecodingError() async throws {
        let parser = FallbackQuickAddParser(
            primary: Parser { _ in
                throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Invalid test response"))
            },
            fallback: Parser { _ in Self.localResult })
        #expect(try await parser.parse("Sketch p1") == Self.localResult)
    }

    @Test("A successful server answer wins, even with no matches")
    func serverWins() async throws {
        let serverResult = QuickAddParseResult(tokens: [
            QuickAddToken(value: .priority(2), range: 7..<9, text: "p1")
        ])
        for result in [serverResult, QuickAddParseResult(), nil] {
            let parser = FallbackQuickAddParser(
                primary: Parser { _ in result },
                fallback: Parser { _ in
                    Issue.record("Fallback was called after a successful server answer")
                    return Self.localResult
                })
            #expect(try await parser.parse("Sketch p1") == result)
        }
    }

    @Test(
        "OpenTodo sign-in and scope failures propagate",
        arguments: [
            AppError.unauthorized, .expired, .insufficientScope,
        ])
    func ineligibleFailure(error: AppError) async {
        let parser = FallbackQuickAddParser(
            primary: Parser { _ in throw error },
            fallback: Parser { _ in
                Issue.record("Fallback was called for an OpenTodo sign-in or scope error")
                return Self.localResult
            })
        await #expect(throws: error) { try await parser.parse("Sketch p1") }
    }

    @Test("Cancellation and unrelated errors propagate without fallback")
    func otherErrors() async {
        let refusal = OpenTodoRefusal(statusCode: 400, code: .invalidInput)
        let urlCancellation = URLError(.cancelled)
        for error: any Error in [CancellationError(), urlCancellation, refusal] {
            let parser = FallbackQuickAddParser(
                primary: Parser { _ in throw error },
                fallback: Parser { _ in
                    Issue.record("Fallback was called for an unrelated error")
                    return Self.localResult
                })
            do {
                _ = try await parser.parse("Sketch p1")
                Issue.record("Expected the primary parser to throw")
            } catch let thrown {
                #expect(type(of: thrown) == type(of: error))
            }
        }
    }

    @Test("A fallback that finds no match returns no answer")
    func noLocalAnswer() async throws {
        let parser = FallbackQuickAddParser(
            primary: Parser { _ in throw AppError.offline },
            fallback: LocalQuickAddParser())
        #expect(try await parser.parse("Sketch ordinary text") == nil)
    }

    @Test("The fallback's own error propagates")
    func fallbackFailure() async {
        let parser = FallbackQuickAddParser(
            primary: Parser { _ in throw AppError.offline },
            fallback: Parser { _ in throw AppError.timeout() })
        await #expect(throws: AppError.timeout()) { try await parser.parse("Sketch p1") }
    }
}
