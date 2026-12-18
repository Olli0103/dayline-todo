import Foundation
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoDesignSystem

/// The names of projects, sections and labels wherever they are shown or read: an end-to-end
/// encrypted one (`enc:v1:…` and any later version) is "Encrypted project", "Encrypted
/// section" or "Encrypted label", never the stored value, and where it would be edited the
/// app explains why it can't be (issue #32). A readable name is shown as stored.
@Suite("StructureNamePresentation")
struct StructureNamePresentationTests {
    static let english = Locale(identifier: "en_GB")
    static let german = Locale(identifier: "de_DE")
    static let secret = "enc:v1:bm9uY2U:Y2lwaGVydGV4dA"
    /// Every format version is encrypted, also one this client doesn't know yet.
    static let secrets = [secret, "enc:v2:abc", "enc:v12:", "enc:v1:a:b:c"]

    @Test("If sync locks an open field, only a new readable draft can be copied")
    func interruptedEdit() throws {
        typealias Edit = StructureNamePresentation.InterruptedEdit
        let draft = " Neue Idee "
        let edit = try #require(Edit(original: "Idee", draft: draft, locale: Self.german))
        #expect(edit.draft == draft)
        #expect(edit.copyTitle == "Namen kopieren")
        #expect(Edit(original: "Idee", draft: " Idee ") == nil)
        #expect(Edit(original: "Idee", draft: "  ") == nil)
        for secret in Self.secrets {
            #expect(Edit(original: secret, draft: draft) == nil)
            #expect(Edit(original: "Idee", draft: " " + secret) == nil)
        }
    }

    @Test(
        "A readable name is shown as stored",
        arguments: StructureNameKind.allCases,
        ["Work", "", "  spaced  ", "Größe ändern", "enc:", "Enc:v1:x", " enc:v1:x"])
    func readable(kind: StructureNameKind, name: String) {
        let presentation = StructureNamePresentation(kind, name: name, locale: Self.english)
        #expect(!presentation.isEncrypted)
        #expect(presentation.text == name)
        #expect(presentation.kind == kind)
        #expect(StructureNamePresentation.text(kind, name, locale: Self.german) == name)
    }

    @Test("An encrypted name is its placeholder, in English and German", arguments: secrets)
    func encrypted(name: String) {
        let expected: [(StructureNameKind, String, String)] = [
            (.project, "Encrypted project", "Verschlüsseltes Projekt"),
            (.section, "Encrypted section", "Verschlüsselter Abschnitt"),
            (.label, "Encrypted label", "Verschlüsseltes Label"),
        ]
        for (kind, english, german) in expected {
            let presentation = StructureNamePresentation(kind, name: name, locale: Self.english)
            #expect(presentation.isEncrypted)
            #expect(presentation.text == english)
            #expect(StructureNamePresentation.text(kind, name, locale: Self.german) == german)
            #expect(StructureNamePresentation.placeholder(kind, locale: Self.german) == german)
            #expect(StructureNamePresentation.isEncrypted(name))
        }
    }

    @Test("No name stays no name")
    func absent() {
        #expect(StructureNamePresentation.text(.project, String?.none, locale: Self.english) == nil)
        let section = StructureNamePresentation.text(.section, Self.secret as String?, locale: Self.english)
        #expect(section == "Encrypted section")
        #expect(!StructureNamePresentation.isEncrypted(nil))
    }

    @Test("Where an encrypted name would be edited, the app says why it can't be, in English and German")
    func explanation() {
        let english =
            "This name is end-to-end encrypted, so it can't be shown or changed here. "
            + "Rename it in the OpenTodo web app."
        let german =
            "Dieser Name ist Ende-zu-Ende-verschlüsselt und kann hier weder angezeigt noch geändert werden. "
            + "Benenne ihn in der OpenTodo-Web-App um."
        #expect(StructureNamePresentation.explanation(locale: Self.english) == english)
        #expect(StructureNamePresentation.explanation(locale: Self.german) == german)
        #expect(StructureNamePresentation.renameTitle(locale: Self.english) == "Can't Rename")
        #expect(StructureNamePresentation.renameTitle(locale: Self.german) == "Umbenennen nicht möglich")
        #expect(StructureNamePresentation.okTitle(locale: Self.german) == "OK")
        // VoiceOver hears the placeholder, then why: one element, nothing to edit.
        let spoken = StructureNamePresentation.noticeAccessibilityLabel(.label, locale: Self.german)
        #expect(spoken.hasPrefix("Verschlüsseltes Label. Dieser Name ist Ende-zu-Ende-verschlüsselt"))
        #expect(!spoken.contains("enc:"))
    }

    @Test("A task row names an encrypted project and labels by their placeholders, also to VoiceOver")
    func taskRow() {
        let task = TaskItem(id: "t", title: "Buy milk", projectID: "p", createdAt: Fixtures.referenceDate)
        for (locale, project, label) in [
            (Self.english, "Encrypted project", "Encrypted label"),
            (Self.german, "Verschlüsseltes Projekt", "Verschlüsseltes Label"),
        ] {
            let row = TaskRowPresentation(
                task: task, projectName: Self.secret, labelNames: [Self.secret, "Errands", "enc:v2:x"],
                now: Fixtures.referenceDate, calendar: Fixtures.referenceCalendar, locale: locale)
            #expect(row.projectName == project)
            #expect(row.labelChips == [label, "Errands"])
            #expect(row.accessibilityLabel.contains(project))
            #expect(row.accessibilityLabel.contains(label))
            #expect(!row.accessibilityLabel.contains("enc:"))
            #expect(!row.accessibilityLabel.contains("Y2lwaGVydGV4dA"))
        }
        let plain = TaskRowPresentation(
            task: task, projectName: "Home", labelNames: ["Errands"], now: Fixtures.referenceDate,
            calendar: Fixtures.referenceCalendar, locale: Self.english)
        #expect(plain.projectName == "Home")
        #expect(plain.labelChips == ["Errands"])
    }

    @Test("A printout names an encrypted project by its placeholder")
    func printout() {
        let task = TaskItem(id: "t", title: "Buy milk", projectID: "p", createdAt: Fixtures.referenceDate)
        let context = TaskPrintout.Context(
            now: Fixtures.referenceDate, calendar: Fixtures.referenceCalendar, locale: Self.german,
            projectNames: ["p": Self.secret])
        #expect(TaskPrintout.rows([.init(task)], context: context).first?.details == ["Verschlüsseltes Projekt"])
    }

    // MARK: Refused changes (issue #26)

    @Test("A refused change to an item with an encrypted name names its placeholder and offers no correction")
    func refusedStructure() {
        let change = RefusedStructureChange(
            id: "c", kind: .section, entityID: "s", currentName: Self.secret, reason: "forbidden", name: "Kitchen")
        #expect(RefusedStructurePresentation.protectsName(change))
        let english = RefusedStructurePresentation(change, canCorrect: false, locale: Self.english)
        #expect(english.title == "Your change to the section “Encrypted section” was refused.")
        #expect(english.enteredName == "Kitchen")
        #expect(english.canCopyName, "The name the user typed is theirs to copy")
        #expect(english.notAllowedText == nil, "Not a question of the user's role")
        #expect(english.encryptedNameText == StructureNamePresentation.explanation(locale: Self.english))
        let german = RefusedStructurePresentation(change, canCorrect: false, locale: Self.german)
        #expect(german.title == "Deine Änderung am Abschnitt „Verschlüsselter Abschnitt“ wurde abgelehnt.")
        #expect(german.encryptedNameText?.hasPrefix("Dieser Name ist Ende-zu-Ende-verschlüsselt") == true)
        #expect(!english.accessibilityLabel.contains("enc:"))
    }

    @Test("An encrypted name that was entered is never shown or copied")
    func refusedEncryptedEntry() {
        let change = RefusedStructureChange(
            id: "c", kind: .label, entityID: "l", currentName: "Errands", reason: "invalid", name: Self.secret)
        let presentation = RefusedStructurePresentation(change, canCorrect: false, locale: Self.english)
        #expect(presentation.enteredName == "Encrypted label")
        #expect(!presentation.canCopyName)
        #expect(presentation.encryptedNameText != nil)
    }

    @Test("A refused colour of an item with an encrypted name can still be entered again")
    func refusedColour() {
        let change = RefusedStructureChange(
            id: "c", kind: .project, entityID: "p", currentName: Self.secret, reason: "forbidden", color: "#22c55e")
        #expect(!RefusedStructurePresentation.protectsName(change))
        let presentation = RefusedStructurePresentation(change, canCorrect: true, locale: Self.english)
        #expect(presentation.encryptedNameText == nil)
        #expect(presentation.enteredName == nil)
        #expect(presentation.title == "Your change to the project “Encrypted project” was refused.")
        // The app may know more than the change: then it says so too.
        let known = RefusedStructurePresentation(
            RefusedStructureChange(
                id: "c", kind: .project, entityID: "p", currentName: "Garden", reason: "forbidden", name: "Yard"),
            canCorrect: false, protectsName: true, locale: Self.english)
        #expect(known.encryptedNameText != nil)
        #expect(known.notAllowedText == nil)
    }

    @Test("Ordinary refused changes are explained as before")
    func refusedReadable() {
        let change = RefusedStructureChange(
            id: "c", kind: .project, entityID: "p", currentName: "Garden", reason: "forbidden", name: "Yard")
        #expect(!RefusedStructurePresentation.protectsName(change))
        let presentation = RefusedStructurePresentation(change, canCorrect: false, locale: Self.english)
        #expect(presentation.encryptedNameText == nil)
        #expect(presentation.notAllowedText != nil)
        #expect(presentation.enteredName == "Yard")
        #expect(presentation.canCopyName)
    }

    @Test("A refused archive names encrypted sub-projects by their placeholder")
    func refusedArchiveOthers() {
        let change = RefusedStructureChange(
            id: "c", kind: .project, entityID: "p", currentName: "Report", reason: "forbidden", archived: true,
            otherNames: ["Travel", Self.secret])
        let presentation = RefusedStructurePresentation(change, canCorrect: false, locale: Self.english)
        #expect(
            presentation.noValueText
                == "The server didn't archive this project. Also not archived: Travel, Encrypted project.")
    }

    @Test("A refused task change names an encrypted project, section and labels by their placeholders")
    func refusedTaskValues() {
        let items = [
            RefusedChangeItem(field: .project, value: .text(Self.secret)),
            RefusedChangeItem(field: .section, value: .text("enc:v3:x")),
            RefusedChangeItem(field: .labels, value: .text("Errands, \(Self.secret)")),
            RefusedChangeItem(field: .labels, value: .text("Me, myself, and I")),
        ]
        let presentation = RefusedChangePresentation(
            items: items, reason: "forbidden", now: Fixtures.referenceDate, calendar: Fixtures.referenceCalendar,
            locale: Self.german)
        let expected = [
            "Verschlüsseltes Projekt", "Verschlüsselter Abschnitt", "Errands, Verschlüsseltes Label",
            "Me, myself, and I",
        ]
        #expect(presentation.rows.map(\.value) == expected)
    }
}
