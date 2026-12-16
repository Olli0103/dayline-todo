import Foundation
import OpenTodoModel

extension Fixtures {
    /// The local onboarding demo. Public links are Markdown in notes, opened only on tap.
    public static func demo(
        _ language: FixtureLanguage,
        now: Date = referenceDate,
        calendar: Calendar = referenceCalendar
    ) -> FixtureDataset {
        let sample = sample(language, now: now, calendar: calendar)
        let everyday: [SampleTask] = [
            .buyMilk, .renewPassport, .callPlumber, .packGymBag, .dentist, .libraryBooks, .waterPlants,
        ]
        let ids = Set(everyday.map { $0.id(language) })
        let german = language == .german
        let today = CalendarDay(now, in: calendar)
        let blog = Project(id: ProjectID("demo-\(language.rawValue)-blog"), name: "Caschys Blog", position: 0)
        let homepage = "https://stadt-bremerhaven.de/"

        func task(_ key: String, _ de: String, _ en: String, notes: String, day: Int?, order: Int) -> TaskItem {
            TaskItem(
                id: TaskID("demo-\(language.rawValue)-\(key)"),
                title: german ? de : en,
                notes: notes,
                due: day.map { .allDay(today.adding(days: $0)) },
                projectID: blog.id,
                createdAt: now,
                position: Double(order * 1_000))
        }

        let google = "https://www.google.com/preferences/source?q=stadt-bremerhaven.de"
        let blogTasks = [
            task("visit", "Caschys Blog besuchen", "Visit Caschy’s blog",
                 notes: "[stadt-bremerhaven.de](\(homepage))", day: 0, order: 1),
            task("read", "Einen Artikel auf Caschys Blog lesen", "Read an article on Caschy’s blog",
                 notes: german ? "[Neueste Artikel](\(homepage))" : "[Latest articles](\(homepage))",
                 day: 0, order: 2),
            task("google", "Caschys Blog bei Google als bevorzugte Quelle festlegen",
                 "Add Caschy’s blog as a preferred source on Google",
                 notes: "[\(german ? "Quelle auswählen" : "Choose source")](\(google))",
                 day: 0, order: 3),
            task("social", "Socials von Caschys Blog abonnieren", "Follow Caschy’s blog on social media",
                 notes: """
                 - [WhatsApp](https://whatsapp.com/channel/0029VaClcb18vd1FzweP7r2p)
                 - [Threads](https://www.threads.net/caschysblog)
                 - [Facebook](https://www.facebook.com/CaschysBlog)
                 - [X](https://x.com/caschysblog)
                 """, day: 0, order: 4),
            task("review", "Einen Testbericht für die nächste Anschaffung lesen", "Read a review before my next purchase",
                 notes: "[\(german ? "Testberichte" : "Reviews")](\(homepage)tag/testberichte/)", day: 1, order: 5),
            task("rss", "Caschys Blog im RSS-Reader abonnieren", "Add Caschy’s blog to my RSS reader",
                 notes: "[\(german ? "RSS-Feed" : "RSS feed")](\(homepage)feed/)", day: nil, order: 6),
        ]

        return FixtureDataset(
            projects: [blog] + sample.projects.filter { $0.id == SampleProject.home.id(language) },
            tasks: blogTasks + sample.tasks.filter { ids.contains($0.id) },
            labels: sample.labels,
            places: sample.places,
            reminders: sample.reminders.filter { ids.contains($0.taskID) })
    }
}
