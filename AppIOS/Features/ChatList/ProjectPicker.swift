import SwiftUI

/// The row of project chips over the chat list. "All" shows every chat; a project narrows the list
/// and becomes the project a new chat starts in.
struct ProjectFilterBar: View {
    let projects: [(name: String, count: Int)]
    @Binding var selection: String?
    let total: Int

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip(title: String(localized: "All"), count: total, selected: selection == nil) { selection = nil }
                    .accessibilityIdentifier("chatList.project.all")
                ForEach(projects, id: \.name) { project in
                    chip(title: ChatGrouping.displayProject(project.name), count: project.count, selected: selection == project.name) {
                        selection = selection == project.name ? nil : project.name
                    }
                    .accessibilityIdentifier("chatList.project.\(project.name)")
                }
            }
            .padding(.horizontal, AdaSpace.gutter)
            .padding(.vertical, AdaSpace.xs)
        }
        .scrollClipDisabled()
        .sensoryFeedback(.selection, trigger: selection)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Projects")
    }

    private func chip(title: String, count: Int, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text(count, format: .number)
                    .font(.caption.weight(.bold).monospacedDigit())
                    .foregroundStyle(selected ? AdaTheme.onAccent.opacity(0.75) : AdaTheme.dim)
            }
            .foregroundStyle(selected ? AdaTheme.onAccent : AdaTheme.ink)
            .padding(.horizontal, 14)
            .frame(minHeight: 36)
            .background(selected ? AdaTheme.accent : AdaTheme.panel, in: Capsule())
            .overlay(Capsule().strokeBorder(selected ? Color.clear : AdaTheme.line2, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("\(title), ^[\(count) chat](inflect: true)"))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Picks the project a new chat goes in: the projects already used, or a new name.
struct ProjectMenu<Label: View>: View {
    let projects: [String]
    @Binding var selection: String
    @ViewBuilder var label: () -> Label

    @State private var naming = false
    @State private var newName = ""

    var body: some View {
        Menu {
            Picker("Project", selection: $selection) {
                ForEach(allProjects, id: \.self) { name in
                    Text(ChatGrouping.displayProject(name)).tag(name)
                }
            }
            Divider()
            Button {
                newName = ""
                naming = true
            } label: {
                SwiftUI.Label("New project…", systemImage: "folder.badge.plus")
            }
        } label: {
            label()
        }
        .alert("New project", isPresented: $naming) {
            TextField("Project name", text: $newName)
                .textInputAutocapitalization(.words)
            Button("Cancel", role: .cancel) {}
            Button("Use project") {
                let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty { selection = String(name.prefix(80)) }
            }
            .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: {
            Text("Chats in a project are grouped together. The project is saved with this chat's first message.")
        }
    }

    private var allProjects: [String] {
        var names = projects.map(ChatGrouping.projectName)
        if !names.contains("Personal") { names.insert("Personal", at: 0) }
        if !names.contains(selection) { names.append(selection) }
        return names
    }
}
