import SwiftUI

/// Settings › Skills & specialists: routines Ada has learned, and the specialists she brings in.
struct SkillsView: View {
    @Bindable var model: SkillsModel

    var body: some View {
        List {
            Section {
                Text(settingsText("Routines Ada has learned, and the specialists she brings in for part of a job."))
                    .font(.callout)
                    .foregroundStyle(AdaTheme.secondaryText)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 4))
            }

            if !model.hasLoaded, model.isLoading {
                HStack {
                    Spacer()
                    ProgressView(settingsText("Loading skills…"))
                        .tint(AdaTheme.secondaryText)
                        .foregroundStyle(AdaTheme.secondaryText)
                    Spacer()
                }
                .listRowBackground(Color.clear)
            } else if let error = model.errorMessage, !model.hasLoaded {
                ContentUnavailableView {
                    Label(settingsText("Couldn't load skills"), systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error)
                } actions: {
                    Button(settingsText("Try again")) { Task { await model.refresh() } }
                        .buttonStyle(AdaSecondaryButtonStyle())
                }
                .listRowBackground(Color.clear)
            } else {
                Section {
                    if model.saved.isEmpty {
                        Text(settingsText("No saved skills yet. In any chat, ask Ada to remember how you like a kind of request done."))
                            .font(.callout)
                            .foregroundStyle(AdaTheme.secondaryText)
                            .padding(.vertical, 6)
                    }
                    ForEach(model.saved, id: \.listID) { skill in
                        NavigationLink(value: SettingsRoute.skill(skill.listID)) {
                            SkillRow(skill: skill)
                        }
                        .accessibilityIdentifier("skills.row")
                    }
                } header: {
                    Text(settingsText("Saved skills"))
                } footer: {
                    Text(settingsText("Your skills are only yours: other people's Ada doesn't see them. Skills marked shared are used by everyone."))
                }
                .listRowBackground(AdaTheme.panel)
                .listRowSeparatorTint(AdaTheme.line)

                Section {
                    if model.helpers.isEmpty {
                        Text(settingsText("No saved specialist roles yet. Specialists use their ready roles."))
                            .font(.callout)
                            .foregroundStyle(AdaTheme.secondaryText)
                            .padding(.vertical, 6)
                    }
                    ForEach(model.helpers) { helper in
                        NavigationLink(value: SettingsRoute.helper(helper.id)) {
                            HStack(spacing: 14) {
                                SettingsRowIcon(systemImage: "person.crop.circle.badge.checkmark", tint: AdaTheme.gold2)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(helper.name)
                                        .foregroundStyle(AdaTheme.ink)
                                    Text(SkillsView.helperLine(helper))
                                        .font(.footnote)
                                        .foregroundStyle(AdaTheme.secondaryText)
                                }
                            }
                            .padding(.vertical, 6)
                            .accessibilityElement(children: .combine)
                        }
                        .accessibilityIdentifier("helpers.row")
                    }
                } header: {
                    Text(settingsText("Ada's specialists"))
                } footer: {
                    Text(settingsText("When Ada learns a better way for a specialist to work, she proposes it on a card in the chat, and it changes only if you approve. Roles apply only to your own Ada."))
                }
                .listRowBackground(AdaTheme.panel)
                .listRowSeparatorTint(AdaTheme.line)
            }
        }
        .listSectionSpacing(20)
        .scrollContentBackground(.hidden)
        .background(AdaTheme.background)
        .navigationTitle(Text(settingsText("Skills & specialists")))
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await model.refresh() }
        .task { await model.refresh() }
        .accessibilityIdentifier("skills.list")
    }
}

extension SkillsView {
    static func helperLine(_ helper: SavedHelper) -> String {
        let version = String(helper.version)
        return "\(settingsText("Version \(version)")) · \(helper.updatedAt.formatted(date: .abbreviated, time: .omitted))"
    }
}

private struct SkillRow: View {
    let skill: ListedSkill

    var body: some View {
        HStack(spacing: 14) {
            SettingsRowIcon(systemImage: skill.general ? "person.3" : "sparkles")
            VStack(alignment: .leading, spacing: 3) {
                Text(skill.name)
                    .foregroundStyle(skill.enabled ? AdaTheme.ink : AdaTheme.secondaryText)
                    .lineLimit(2)
                Text(subtitle)
                    .font(.footnote)
                    .foregroundStyle(AdaTheme.secondaryText)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }

    private var subtitle: String {
        var parts = [SkillsModel.sharingText(for: skill)]
        if !skill.enabled { parts.append(settingsText("Off")) }
        parts.append(skill.updatedAt.formatted(date: .abbreviated, time: .omitted))
        return parts.joined(separator: " · ")
    }
}

/// One skill: when Ada uses it, its steps, and sharing for admins.
struct SkillDetailView: View {
    @Bindable var model: SkillsModel
    let listID: String

    @State private var reviewing = false
    @State private var ticked: Set<Int> = []

    var body: some View {
        Group {
            if let skill = model.skill(listID: listID) {
                content(skill)
            } else {
                ContentUnavailableView(settingsText("This skill is gone"), systemImage: "sparkles")
            }
        }
        .scrollContentBackground(.hidden)
        .background(AdaTheme.background)
        .navigationTitle(Text(model.skill(listID: listID)?.name ?? settingsText("Skill")))
        .navigationBarTitleDisplayMode(.inline)
        .sensoryFeedback(.success, trigger: model.successCount)
        .accessibilityIdentifier("skill.detail")
    }

    private func content(_ skill: ListedSkill) -> some View {
        Form {
            Section {
                Text(skill.whenToUse)
                    .foregroundStyle(AdaTheme.ink)
                LabeledContent(settingsText("Who uses it"), value: SkillsModel.sharingText(for: skill))
                if !skill.enabled {
                    LabeledContent(settingsText("Status"), value: settingsText("Off"))
                }
            } header: {
                Text(settingsText("When Ada uses it"))
            }
            .listRowBackground(AdaTheme.panel)

            if !skill.procedure.isEmpty {
                Section {
                    ForEach(Array(skill.procedure.enumerated()), id: \.offset) { index, step in
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text("\(index + 1)")
                                .font(.footnote.monospacedDigit().weight(.semibold))
                                .foregroundStyle(AdaTheme.accent2)
                                .frame(minWidth: 18, alignment: .trailing)
                            Text(step)
                                .foregroundStyle(AdaTheme.ink)
                        }
                        .padding(.vertical, 2)
                    }
                } header: {
                    Text(settingsText("Steps"))
                } footer: {
                    Text(settingsText("To change a skill, tell Ada in any chat what to do differently."))
                }
                .listRowBackground(AdaTheme.panel)
            }

            if model.canShare {
                sharing(skill)
            }

            if let error = model.errorMessage {
                Section { AdaErrorMessage(message: error) }
                    .listRowBackground(AdaTheme.panel)
            }
        }
    }

    @ViewBuilder
    private func sharing(_ skill: ListedSkill) -> some View {
        if skill.general {
            Section {
                Button(settingsText("Stop sharing")) { Task { await model.share(skill, general: false) } }
                    .disabled(model.isSharing)
                    .accessibilityIdentifier("skill.stopSharing")
            } footer: {
                Text(settingsText("Everyone's Ada uses this skill."))
            }
            .listRowBackground(AdaTheme.panel)
        } else if reviewing {
            Section {
                ForEach(Array(SkillsModel.shareChecks.enumerated()), id: \.offset) { index, check in
                    Toggle(isOn: Binding(
                        get: { ticked.contains(index) },
                        set: { on in if on { ticked.insert(index) } else { ticked.remove(index) } }
                    )) {
                        Text(check).foregroundStyle(AdaTheme.ink)
                    }
                    .accessibilityIdentifier("skill.check.\(index)")
                }
                Button(skill.sharedCopy ? settingsText("Update the shared copy") : settingsText("Share with everyone")) {
                    Task {
                        if await model.share(skill, general: true) {
                            reviewing = false
                            ticked = []
                        }
                    }
                }
                .disabled(model.isSharing || ticked.count != SkillsModel.shareChecks.count)
                .accessibilityIdentifier("skill.confirmShare")
                Button(settingsText("Cancel"), role: .cancel) {
                    reviewing = false
                    ticked = []
                }
            } header: {
                Text(settingsText("Everyone's Ada will use this skill. Check the text above first:"))
            }
            .listRowBackground(AdaTheme.panel)
        } else {
            Section {
                Button(skill.sharedCopy ? settingsText("Update the shared copy…") : settingsText("Share with everyone…")) {
                    ticked = []
                    reviewing = true
                }
                .accessibilityIdentifier("skill.share")
                if skill.sharedCopy {
                    Button(settingsText("Stop sharing")) { Task { await model.share(skill, general: false) } }
                        .disabled(model.isSharing)
                }
            } footer: {
                Text(settingsText("Sharing makes a copy for everyone. Your own stays private."))
            }
            .listRowBackground(AdaTheme.panel)
        }
    }
}

/// One specialist's saved role, read-only.
struct HelperDetailView: View {
    let model: SkillsModel
    let helperID: String

    var body: some View {
        Group {
            if let helper = model.helper(id: helperID) {
                Form {
                    Section {
                        Text(helper.role)
                            .foregroundStyle(AdaTheme.ink)
                            .textSelection(.enabled)
                    } header: {
                        Text(settingsText("Role"))
                    }
                    .listRowBackground(AdaTheme.panel)

                    if !helper.reason.isEmpty {
                        Section {
                            Text(helper.reason).foregroundStyle(AdaTheme.ink)
                        } header: {
                            Text(settingsText("Why it changed"))
                        }
                        .listRowBackground(AdaTheme.panel)
                    }

                    Section {
                        LabeledContent(settingsText("Version"), value: String(helper.version))
                        LabeledContent(settingsText("Updated"), value: helper.updatedAt.formatted(date: .abbreviated, time: .shortened))
                        LabeledContent(settingsText("Tools"), value: helper.groups.map(SkillsModel.toolName).joined(separator: ", "))
                    } footer: {
                        Text(settingsText("To undo a change, ask Ada in any chat."))
                    }
                    .listRowBackground(AdaTheme.panel)
                }
            } else {
                ContentUnavailableView(settingsText("This specialist is gone"), systemImage: "person.crop.circle")
            }
        }
        .scrollContentBackground(.hidden)
        .background(AdaTheme.background)
        .navigationTitle(Text(model.helper(id: helperID)?.name ?? settingsText("Specialist")))
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("helper.detail")
    }
}
