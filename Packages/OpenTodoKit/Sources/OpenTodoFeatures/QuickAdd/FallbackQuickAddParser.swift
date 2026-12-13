import Foundation
import OpenTodoAPI
import OpenTodoModel

/// Keeps the primary answer, including an empty answer. Uses local recognition when the
/// server cannot parse the line because of a transport, Access, rate-limit or response failure.
public struct FallbackQuickAddParser: QuickAddParsing {
    private let primary: any QuickAddParsing
    private let fallback: any QuickAddParsing

    public init(primary: any QuickAddParsing, fallback: any QuickAddParsing) {
        self.primary = primary
        self.fallback = fallback
    }

    public func parse(_ line: String) async throws -> QuickAddParseResult? {
        try Task.checkCancellation()
        do {
            return try await primary.parse(line)
        } catch {
            guard Self.shouldFallBack(after: error) else { throw error }
        }
        try Task.checkCancellation()
        return try await fallback.parse(line)
    }

    private static func shouldFallBack(after error: any Error) -> Bool {
        if error is DecodingError { return true }
        // The server normally throws AppError. An injected primary can expose the transport error.
        let failure = error is URLError ? ResponseClassifier.classify(transportError: error) : error as? AppError
        switch failure {
        case .offline, .tunnelUnavailable, .timeout, .accessGate, .accessExpired, .accessDenied,
            .challenge, .rateLimited, .server, .contract:
            return true
        case .unauthorized, .expired, .insufficientScope, nil:
            return false
        }
    }
}
