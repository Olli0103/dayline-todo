// OpenTodoDesignSystem: the shared building blocks of the UI (WP-10).
//
// Components (SwiftUI, behind `#if canImport(SwiftUI)` so the package keeps building
// on Linux): TaskRow, TaskRowPlaceholder, CompletionButton, DueLabel, SyncStatusBadge,
// EmptyState, ErrorBanner, QuickAddField, plus the preview matrix helper
// (PreviewVariant, PreviewMatrix).
//
// Text logic (Presentation/, Localization/) is plain Swift and Linux-safe: what each
// component says, in English and German, and in which order VoiceOver reads it. The
// views only lay that out. All strings live in Resources/Localizable.xcstrings.
//
// Rules from docs/design.md ("Visual language"): semantic system colours and fonts,
// Dynamic Type, SF Symbols with text, no glass or material on content, and status
// never shown by colour alone. Status text that needs colour (overdue, failed or
// refused changes) uses StatusTint, which keeps 4.5:1 contrast in every mode
// (StatusPalette, tested on Linux). TaskRowContext tells a row what its list already
// says (Today, a project, an Upcoming day), so the row leaves it out.
