import Foundation
import OpenTodoModel

#if canImport(SwiftUI)
import SwiftUI
#endif

/// What a name belongs to: a project, a section or a label (issue #32).
public enum StructureNameKind: String, Hashable, Sendable, CaseIterable {
    case project
    case section
    case label

    /// The kind of item a refused change is about.
    public init(_ kind: RefusedStructureChange.Kind) {
        switch kind {
        case .project: self = .project
        case .section: self = .section
        case .label: self = .label
        }
    }

    /// "Encrypted project", "Encrypted section" or "Encrypted label".
    var placeholderKey: DesignString {
        switch self {
        case .project: .projectNameEncrypted
        case .section: .sectionNameEncrypted
        case .label: .labelNameEncrypted
        }
    }
}

/// The name of a project, a section or a label as it is shown and read anywhere: the name,
/// or "Encrypted project", "Encrypted section" or "Encrypted label" for an end-to-end
/// encrypted one (`enc:v1:…` and any later version, ``OpenTodoModel/EncryptedValue``).
/// This client cannot decrypt, and the stored value is never shown, read out, copied or
/// handed on: not in a list, a picker, a menu, a sentence about it ("Delete “…”?"), an
/// Undo text or to VoiceOver (issue #32). Pure, so it is tested on Linux.
///
/// An encrypted name is never offered for editing either: where it would be edited, the
/// app shows ``placeholder`` and ``explanation`` instead of a field
/// (``EncryptedNameNotice``), and a Rename action explains why it isn't available
/// (``renameTitle``). A readable name is shown and edited as before.
public struct StructureNamePresentation: Hashable, Sendable {
    public let kind: StructureNameKind
    /// What to show and to read: the name as stored, or the placeholder.
    public let text: String
    /// The name is encrypted, and ``text`` is the placeholder; shown with a lock.
    public let isEncrypted: Bool

    public init(_ kind: StructureNameKind, name: String, locale: Locale = .current) {
        self.kind = kind
        isEncrypted = EncryptedValue.isEncrypted(name)
        text = isEncrypted ? Localizer(locale: locale)(kind.placeholderKey) : name
    }

    /// ``text`` of `name`: for a sentence that names the item ("Delete “…”?").
    public static func text(_ kind: StructureNameKind, _ name: String, locale: Locale = .current) -> String {
        StructureNamePresentation(kind, name: name, locale: locale).text
    }

    /// ``text`` of `name`, `nil` when there is no name.
    public static func text(_ kind: StructureNameKind, _ name: String?, locale: Locale = .current) -> String? {
        name.map { text(kind, $0, locale: locale) }
    }

    /// `true` when `name` is end-to-end encrypted, so it can't be shown or changed here.
    public static func isEncrypted(_ name: String?) -> Bool {
        EncryptedValue.isEncrypted(name)
    }

    /// "Encrypted project", "Encrypted section" or "Encrypted label".
    public static func placeholder(_ kind: StructureNameKind, locale: Locale = .current) -> String {
        Localizer(locale: locale)(kind.placeholderKey)
    }

    /// Why an encrypted name has no field and can't be renamed here, and where it can be.
    public static func explanation(locale: Locale = .current) -> String {
        Localizer(locale: locale)(.encryptedNameExplanation)
    }

    /// The title of the explanation a Rename action shows for an encrypted name.
    public static func renameTitle(locale: Locale = .current) -> String {
        Localizer(locale: locale)(.encryptedNameRenameTitle)
    }

    /// The button that closes that explanation.
    public static func okTitle(locale: Locale = .current) -> String {
        Localizer(locale: locale)(.encryptedNameOK)
    }

    /// What VoiceOver reads where an encrypted name would be edited: the placeholder, then
    /// the explanation.
    public static func noticeAccessibilityLabel(_ kind: StructureNameKind, locale: Locale = .current) -> String {
        placeholder(kind, locale: locale) + ". " + explanation(locale: locale)
    }

    /// A sync can replace the field with the lock while the person is typing. Offer
    /// only their own unsaved edit, never a stored name or an encrypted value.
    public struct InterruptedEdit {
        public let title: String
        public let draft: String
        public let copyTitle: String

        public init?(original: String, draft: String, locale: Locale = .current) {
            let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed != original, !EncryptedValue.isEncrypted(original),
                !EncryptedValue.isEncrypted(trimmed)
            else { return nil }
            let text = Localizer(locale: locale)
            title = text(.refusedChangeYours)
            self.draft = draft
            copyTitle = text(.refusedStructureCopy)
        }
    }
}

#if canImport(SwiftUI)
extension Text {
    /// A project's name where a name stands (``StructureNamePresentation``): the name, or a
    /// lock and "Encrypted project", which VoiceOver reads as "Encrypted project".
    public init(projectName name: String, locale: Locale = .current) {
        self.init(structureName: StructureNamePresentation(.project, name: name, locale: locale))
    }

    /// A section's name, or a lock and "Encrypted section".
    public init(sectionName name: String, locale: Locale = .current) {
        self.init(structureName: StructureNamePresentation(.section, name: name, locale: locale))
    }

    /// A label's name, or a lock and "Encrypted label".
    public init(labelName name: String, locale: Locale = .current) {
        self.init(structureName: StructureNamePresentation(.label, name: name, locale: locale))
    }

    private init(structureName presentation: StructureNamePresentation) {
        if presentation.isEncrypted {
            self = Text("\(Image(systemName: "lock")) \(presentation.text)")
                .accessibilityLabel(Text(verbatim: presentation.text))
        } else {
            self = Text(verbatim: presentation.text)
        }
    }
}

/// Where the name of a project, a section or a label would be edited and the name is
/// end-to-end encrypted (issue #32): a lock, "Encrypted project" (or section, label) and
/// why it can't be shown or changed here, in place of a text field. Read by VoiceOver as one
/// element; nothing in it can be edited, so no placeholder can be saved as a name.
public struct EncryptedNameNotice: View {
    private let kind: StructureNameKind

    @Environment(\.locale) private var locale

    public init(_ kind: StructureNameKind) {
        self.kind = kind
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label {
                Text(verbatim: StructureNamePresentation.placeholder(kind, locale: locale))
            } icon: {
                Image(systemName: "lock")
            }
            .foregroundStyle(Color.primary)
            Text(verbatim: StructureNamePresentation.explanation(locale: locale))
                .font(.footnote)
                .foregroundStyle(.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: StructureNamePresentation.noticeAccessibilityLabel(kind, locale: locale)))
        .accessibilityAddTraits(.isStaticText)
    }
}

extension View {
    /// While `kind` holds one, says why an encrypted name can't be renamed here ("Can't
    /// Rename", issue #32): what a Rename action shows for an encrypted name in place of a
    /// field, before anything is edited.
    public func encryptedNameRenameAlert(_ kind: Binding<StructureNameKind?>) -> some View {
        modifier(EncryptedNameRenameAlert(kind: kind))
    }
}

private struct EncryptedNameRenameAlert: ViewModifier {
    @Binding var kind: StructureNameKind?
    @Environment(\.locale) private var locale

    func body(content: Content) -> some View {
        content.alert(
            Text(verbatim: StructureNamePresentation.renameTitle(locale: locale)),
            isPresented: Binding(get: { kind != nil }, set: { if !$0 { kind = nil } }),
            presenting: kind
        ) { _ in
            Button(role: .cancel) {
                kind = nil
            } label: {
                Text(verbatim: StructureNamePresentation.okTitle(locale: locale))
            }
        } message: { kind in
            Text(
                verbatim: StructureNamePresentation.placeholder(kind, locale: locale) + "\n"
                    + StructureNamePresentation.explanation(locale: locale))
        }
    }
}
#endif
