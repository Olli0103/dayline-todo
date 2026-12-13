#if DEBUG
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import SwiftUI

/// A stand-in for the server's parse route, for previews only: it "recognises" a few
/// fixed words so the highlight and the chips' × can be judged. The app has no parser
/// until WP-05 (``QuickAddModel/parsing`` is `nil`); never use this outside previews.
private struct PreviewParser: QuickAddParsing {
    func parse(_ line: String) async throws -> QuickAddParseResult? {
        let tomorrow = CalendarDay(Date(), in: .current).adding(days: 1)
        let rules: [(String, QuickAddToken.Value)] = [
            ("tomorrow", .due(.allDay(tomorrow))), ("morgen", .due(.allDay(tomorrow))),
            ("p1", .priority(1)),
            ("#Home", .project("fixture-en-project-home")), ("#Zuhause", .project("fixture-de-project-home")),
        ]
        let characters = Array(line)
        var tokens: [QuickAddToken] = []
        for (words, value) in rules {
            let pattern = Array(words)
            guard pattern.count <= characters.count else { continue }
            for start in 0...(characters.count - pattern.count)
            where Array(characters[start..<start + pattern.count]) == pattern {
                if let token = QuickAddToken(value: value, range: start..<start + pattern.count, in: line) {
                    tokens.append(token)
                }
            }
        }
        return QuickAddParseResult(tokens: tokens)
    }
}

/// Quick Add on fixture data with a draft that lives only in memory.
private struct QuickAddPreview: View {
    var title = ""
    var context = QuickAddContext.inbox
    var rambleAvailable = false
    var failsSave = false
    var parses = false
    var style = QuickAddView.Style.sheet

    @State var lists = TaskLists(repository: FixtureScenario.sample.makeRepository())
    @State var model: QuickAddModel?

    var body: some View {
        Group {
            if let model {
                QuickAddView(model: model, style: style)
            } else {
                Color.clear
            }
        }
        .task {
            let model = QuickAddModel(
                repository: lists.repository, projects: lists.projects, store: InMemoryQuickAddDraftStore(),
                parsing: parses ? PreviewParser() : nil)
            model.present(in: context)
            model.title = title
            if parses { await model.parseNow() }
            if rambleAvailable { model.rambleAction = {} }
            self.model = model
            if failsSave, let repository = lists.repository.unscoped as? FixtureRepository {
                await repository.setFailure(.throwingOnce(.offline))
                await model.save()
            }
            await lists.run()
        }
    }
}

#Preview("Empty, Inbox") {
    QuickAddPreview()
}

#Preview("From a project, with Ramble") {
    QuickAddPreview(title: "Fix the garden gate", context: .project("fixture-en-project-home"), rambleAvailable: true)
}

#Preview("From Today, dark") {
    QuickAddPreview(title: "Call the bank", context: .today)
        .preferredColorScheme(.dark)
}

#Preview("Recognised words (fake parser)") {
    QuickAddPreview(title: "Call the plumber tomorrow p1 #Home", parses: true)
}

#Preview("Recognised words, German, largest text (fake parser)") {
    QuickAddPreview(title: "Klempner morgen anrufen p1", parses: true)
        .environment(\.locale, Locale(identifier: "de_DE"))
        .dynamicTypeSize(PreviewVariant.largestTextSize)
}

#Preview("Save failed, keeps the text") {
    QuickAddPreview(title: "Buy milk", failsSave: true)
}

#Preview("German, largest text, with Ramble") {
    QuickAddPreview(title: "Milch kaufen und danach den Keller aufräumen", rambleAvailable: true)
        .environment(\.locale, Locale(identifier: "de_DE"))
        .dynamicTypeSize(PreviewVariant.largestTextSize)
}

#Preview("Mac popover layout, with Ramble") {
    QuickAddPreview(title: "Book the dentist", rambleAvailable: true, style: .popover)
        .frame(width: 440)
}

#Preview("Increased contrast, reduced transparency") {
    QuickAddPreview(title: "Buy milk", rambleAvailable: true)
        .previewVariant(PreviewVariant(increasedContrast: true, reduceTransparency: true))
}
#endif
