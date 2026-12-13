import Foundation
import OpenTodoModel

/// Text and symbol for a ``SyncState``, as ``SyncStatusBadge`` shows it. Every state
/// has words and a symbol, never only a colour (docs/design.md). Pure, so it is tested
/// on Linux.
public struct SyncStatusPresentation: Hashable, Sendable {
    /// How the state should feel. Only adds colour; the text says the same.
    public enum Tone: String, Hashable, Sendable {
        /// Nothing to do (synced).
        case neutral
        /// On its way (not synced yet, saved on Watch, sent to iPhone).
        case pending
        /// Needs attention (failed, refused).
        case problem
    }

    /// The status in words, for example "Saved on Watch", "Waiting to sync" (pending) or
    /// "Not synced" (failed).
    public var label: String
    /// Why, for a failed or refused change: the error headline or the refusal.
    public var detail: String?
    /// SF Symbol name.
    public var symbolName: String
    public var tone: Tone
    /// `true` when the user can retry sending (``SyncState/failed(_:)``).
    public var canRetry: Bool
    /// `true` when the user can keep the server's version and clear the notice
    /// (``SyncState/rejected(reason:)``, issue #299). Retrying cannot help there.
    public var canKeepServerVersion: Bool

    /// What VoiceOver reads: the label, then the detail.
    public var accessibilityLabel: String {
        [label, detail].compactMap { $0 }.joined(separator: ", ")
    }

    public init(_ state: SyncState, locale: Locale = .current) {
        let text = Localizer(locale: locale)
        detail = nil
        canRetry = false
        canKeepServerVersion = false
        switch state {
        case .synced:
            label = text(.synced)
            symbolName = "checkmark"
            tone = .neutral
        case .notSynced:
            // Pending, not failed: its own words (design review E-2).
            label = text(.waitingToSync)
            symbolName = "arrow.triangle.2.circlepath"
            tone = .pending
        case .savedOnWatch:
            label = text(.savedOnWatch)
            symbolName = "applewatch"
            tone = .pending
        case .sentToPhone:
            label = text(.sentToPhone)
            symbolName = "iphone"
            tone = .pending
        case let .failed(error):
            // design.md "Write failed": the item stays, marked "Not synced", with Retry.
            label = text(.notSynced)
            detail = ErrorPresentation(error, locale: locale).title
            symbolName = "exclamationmark.triangle"
            tone = .problem
            canRetry = true
        case let .rejected(reason):
            label = text(.changeRefused)
            detail = switch reason {
            case "forbidden": text(.refusedForbidden)
            case "invalid": text(.refusedInvalid)
            case "not_a_member": text(.refusedNotAMember)
            case "scope_change": text(.refusedScopeChange)
            default: text(.refusedGeneric)
            }
            symbolName = "xmark.octagon"
            tone = .problem
            canKeepServerVersion = true
        }
    }
}
