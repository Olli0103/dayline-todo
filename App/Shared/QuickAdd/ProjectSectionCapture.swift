import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

extension ProjectSectionsModel {
    func toggle(_ item: ProjectSectionItem, quickAdd: QuickAddModel?) {
        if isExpanded(item), quickAdd?.inlineHeading == .section(projectID, item.section?.id) {
            quickAdd?.leaveInlineEditor(in: projectID)
        }
        toggle(item)
    }
}

struct ProjectSectionHeader: View {
    let model: ProjectSectionsModel
    let item: ProjectSectionItem
    @Environment(\.quickAdd) private var add
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let expanded = model.isExpanded(item)
        // An encrypted name is a lock and its placeholder; VoiceOver reads the placeholder.
        let title = item.section.map { Text(sectionName: $0.name) } ?? Text("No section", tableName: "Projects")
        let spokenTitle =
            item.section.map { Text(verbatim: StructureNamePresentation.text(.section, $0.name)) }
            ?? Text("No section", tableName: "Projects")
        let count = Text("\(item.count) open tasks", tableName: "Projects")
        Button {
            model.toggle(item, quickAdd: add)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: expanded ? "chevron.down" : "chevron.forward")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 16)
                title
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(DesignColor.headingText)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Text(item.count, format: .number)
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(.secondaryText)
            }
            .padding(.vertical, 6)
            .frame(minHeight: CompletionButton.minimumHitSize)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        // One pixel along the bottom. A `Divider` in an overlay has no stack to take its
        // direction from and drew a vertical line (audit E-3).
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(.separator)
                .frame(height: 1 / displayScale)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .textCase(nil)
        .accessibilityLabel(Text("\(spokenTitle), \(count)", tableName: "Projects"))
        .accessibilityValue(expanded ? Text("Expanded", tableName: "QuickAdd") : Text("Collapsed", tableName: "QuickAdd"))
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("section-heading-\(item.id)")
    }
}

struct SectionCapture: View {
    let model: ProjectSectionsModel
    let item: ProjectSectionItem
    let lists: TaskLists
    @Environment(\.quickAdd) private var add

    var body: some View {
        if let add, lists.team.canWriteTasks(in: model.projectID), model.project?.isArchived == false {
            if add.inlineHeading == .section(model.projectID, item.section?.id) {
                QuickAddView(model: add, style: .inline)
                    .buttonStyle(.borderless)
                    .padding(12)
                    .background(.quaternary.opacity(0.35), in: .rect(cornerRadius: 12))
                    .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.separator) }
            } else {
                Button {
                    add.presentInline(in: model.projectID, section: item.section)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "plus.circle").foregroundStyle(.tint)
                        Text("Add Task", tableName: "QuickAdd").foregroundStyle(.secondaryText)
                    }
                    .frame(maxWidth: .infinity, minHeight: max(34, CompletionButton.minimumHitSize), alignment: .leading)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                // Button Shapes: grey behind the row's whole target (audit H-17).
                .buttonShapeWhenShown(in: .rect(cornerRadius: Radius.small))
                .disabled(add.isPresented)
                .accessibilityValue(
                    Text(
                        verbatim: StructureNamePresentation.text(.section, item.section?.name)
                            ?? StructureNamePresentation.text(.project, model.project?.name) ?? ""))
                .accessibilityIdentifier("section-add-\(item.id)")
            }
        } else if item.tasks.isEmpty {
            Text("No open tasks", tableName: "Projects")
                .font(.subheadline)
                .foregroundStyle(.secondaryText)
                .accessibilityIdentifier("section-empty-\(item.id)")
        }
    }
}
