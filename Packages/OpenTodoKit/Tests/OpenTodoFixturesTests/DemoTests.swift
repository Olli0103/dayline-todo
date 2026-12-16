import OpenTodoFixtures
import OpenTodoModel
import Testing

@Suite("Onboarding demo")
struct DemoTests {
    @Test("Today highlights the blog alongside everyday tasks", arguments: FixtureLanguage.allCases)
    func demo(language: FixtureLanguage) throws {
        let data = Fixtures.demo(language)
        let blog = try #require(data.projects.first { $0.name == "Caschys Blog" })
        let buckets = TodayBucketing.buckets(
            for: data.tasks, now: Fixtures.referenceDate, calendar: Fixtures.referenceCalendar)
        let today = buckets.today.filter { $0.projectID == blog.id }
        let visit = language == .german ? "Caschys Blog besuchen" : "Visit Caschy’s blog"
        #expect(today.contains { $0.title == visit })
        #expect(today.contains { $0.notes?.contains("preferences/source?q=stadt-bremerhaven.de") == true })
        let socials = try #require(today.first { $0.notes?.contains("whatsapp.com/channel/") == true }?.notes)
        for channel in ["Threads", "Facebook", "X"] {
            #expect(socials.contains("[\(channel)](https://"))
        }
        #expect(data.tasks.contains { $0.id == Fixtures.SampleTask.buyMilk.id(language) })
        let ids = Set(data.tasks.map(\.id))
        #expect(ids.count == data.tasks.count)
        #expect(data.reminders.allSatisfy { ids.contains($0.taskID) })
        let projects = Set(data.projects.map(\.id))
        #expect(data.tasks.compactMap(\.projectID).allSatisfy { projects.contains($0) })
    }
}
