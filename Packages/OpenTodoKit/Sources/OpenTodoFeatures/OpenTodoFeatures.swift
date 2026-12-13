// OpenTodoFeatures: `@Observable @MainActor` screen models with the same logic on
// every platform (TodayModel, InboxModel, ProjectModel, SearchModel, QuickAddModel,
// TaskDetailModel, SignInModel, RambleModel). They talk only to `Repository`.
// Guard `@Observable` with `#if canImport(Observation)` if a model must also build
// on Linux.
//
// Placeholder. Filled by the UI work packages (WP-11 to WP-15).

import OpenTodoRepository
