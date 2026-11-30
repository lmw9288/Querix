import SwiftUI
import TableForgeCore

struct ConnectionOrganizationSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    enum OrganizerTab: String, CaseIterable, Identifiable {
        case groups
        case tags
        var id: String { rawValue }
    }

    @State private var selectedTab: OrganizerTab = .groups
    @State private var newGroupInput: String = ""
    @State private var newTagInput: String = ""
    @State private var selectedGroup: String?
    @State private var selectedTag: String?
    @State private var renamingTarget: String?
    @State private var renameDraft: String = ""

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Label(appState.t("连接分组与标签管理", "Connection Groups & Tags"), systemImage: "folder.badge.gearshape")
                    .font(.headline)

                Picker("", selection: $selectedTab) {
                    Text(appState.t("分组管理", "Groups")).tag(OrganizerTab.groups)
                    Text(appState.t("标签管理", "Tags")).tag(OrganizerTab.tags)
                }
                .pickerStyle(.segmented)
                .frame(width: 210)

                Spacer()

                Button(appState.t("完成", "Done")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding()

            Divider()

            if selectedTab == .groups {
                groupsPane
            } else {
                tagsPane
            }
        }
        .frame(width: 700, height: 480)
        .onAppear {
            if selectedGroup == nil {
                selectedGroup = appState.allConnectionGroups.first
            }
            if selectedTag == nil {
                selectedTag = appState.allConnectionTags.first
            }
        }
        .alert(
            selectedTab == .groups ? appState.t("重命名分组", "Rename Group") : appState.t("重命名标签", "Rename Tag"),
            isPresented: Binding(
                get: { renamingTarget != nil },
                set: { if !$0 { renamingTarget = nil } }
            )
        ) {
            TextField(appState.t("新名称", "New name"), text: $renameDraft)
            Button(appState.t("取消", "Cancel"), role: .cancel) { renamingTarget = nil }
            Button(appState.t("确定", "Save")) {
                guard let old = renamingTarget else { return }
                let draft = renameDraft
                renamingTarget = nil
                Task {
                    if selectedTab == .groups {
                        await appState.renameGroup(from: old, to: draft)
                        selectedGroup = ConnectionProfile.normalizeGroupName(draft)
                    } else {
                        await appState.renameTag(from: old, to: draft)
                        selectedTag = ConnectionProfile.normalizeTags([draft]).first
                    }
                }
            }
        }
    }

    // MARK: - Groups Pane

    private var groupsPane: some View {
        HSplitView {
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    TextField(appState.t("新建分组名称...", "New group name..."), text: $newGroupInput)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { addNewGroup() }
                    Button(appState.t("新建", "Add")) {
                        addNewGroup()
                    }
                    .disabled(newGroupInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(10)

                Divider()

                if appState.allConnectionGroups.isEmpty {
                    ContentUnavailableView(
                        appState.t("暂无分组", "No Groups"),
                        systemImage: "folder",
                        description: Text(appState.t("在上方输入名称创建第一个连接分组。", "Create your first connection group above."))
                    )
                } else {
                    List(selection: $selectedGroup) {
                        ForEach(appState.allConnectionGroups, id: \.self) { group in
                            let count = appState.profiles.filter {
                                $0.groupName?.caseInsensitiveCompare(group) == .orderedSame
                            }.count

                            HStack(spacing: 8) {
                                Image(systemName: "folder.fill")
                                    .foregroundStyle(.secondary)
                                    .font(.caption)
                                Text(group)
                                    .lineLimit(1)
                                Spacer()
                                Text("\(count)")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .background(Color.secondary.opacity(0.12))
                                    .clipShape(Capsule())
                            }
                            .tag(group)
                            .contextMenu {
                                Button(appState.t("在该分组新建连接...", "New Connection in Group...")) {
                                    dismiss()
                                    appState.openNewConnection(inGroup: group)
                                }
                                Button(appState.t("重命名...", "Rename...")) {
                                    renameDraft = group
                                    renamingTarget = group
                                }
                                Divider()
                                Button(appState.t("解散分组（保留连接）", "Delete Group (Keep Connections)"), role: .destructive) {
                                    Task {
                                        await appState.deleteGroup(group)
                                        if selectedGroup == group {
                                            selectedGroup = appState.allConnectionGroups.first
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .listStyle(.sidebar)
                }
            }
            .frame(minWidth: 230, maxWidth: 260)

            VStack(alignment: .leading, spacing: 0) {
                if let group = selectedGroup {
                    HStack(spacing: 10) {
                        Image(systemName: "folder.fill")
                            .foregroundStyle(Color.accentColor)
                        Text(group)
                            .font(.headline)
                        Spacer()
                        Button(appState.t("重命名", "Rename")) {
                            renameDraft = group
                            renamingTarget = group
                        }
                        .controlSize(.small)
                        Button(appState.t("解散分组", "Ungroup"), role: .destructive) {
                            Task {
                                await appState.deleteGroup(group)
                                selectedGroup = appState.allConnectionGroups.first
                            }
                        }
                        .controlSize(.small)
                    }
                    .padding(12)

                    Divider()

                    if appState.profiles.isEmpty {
                        ContentUnavailableView(appState.t("暂无连接", "No Connections"), systemImage: "externaldrive")
                    } else {
                        List(appState.profiles) { profile in
                            let inGroup = profile.groupName?.caseInsensitiveCompare(group) == .orderedSame
                            HStack(spacing: 10) {
                                Toggle(isOn: Binding(
                                    get: { inGroup },
                                    set: { checked in
                                        Task {
                                            await appState.assignGroup(checked ? group : nil, to: profile.id)
                                        }
                                    }
                                )) {
                                    EmptyView()
                                }
                                .toggleStyle(.checkbox)

                                EnvironmentBadge(environment: profile.environment, language: appState.language)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(profile.name)
                                        .font(.callout.weight(.medium))
                                    Text(profile.subtitle)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }

                                Spacer()

                                if let currentGroup = profile.groupName, !inGroup {
                                    Text(currentGroup)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.secondary.opacity(0.1))
                                        .clipShape(Capsule())
                                }
                            }
                            .padding(.vertical, 2)
                        }
                        .listStyle(.inset)
                    }
                } else {
                    ContentUnavailableView(
                        appState.t("选择或新建分组", "Select or Create a Group"),
                        systemImage: "folder.badge.plus",
                        description: Text(appState.t("可在左侧创建分组，并勾选右侧连接进行归类。", "Create a group on the left and check connections to assign them."))
                    )
                }
            }
        }
    }

    // MARK: - Tags Pane

    private var tagsPane: some View {
        HSplitView {
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    TextField(appState.t("新建标签...", "New tag..."), text: $newTagInput)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { addNewTag() }
                    Button(appState.t("新建", "Add")) {
                        addNewTag()
                    }
                    .disabled(newTagInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(10)

                Divider()

                if appState.allConnectionTags.isEmpty {
                    ContentUnavailableView(
                        appState.t("暂无标签", "No Tags"),
                        systemImage: "tag",
                        description: Text(appState.t("在上方输入标签名创建第一个标签。", "Create your first connection tag above."))
                    )
                } else {
                    List(selection: $selectedTag) {
                        ForEach(appState.allConnectionTags, id: \.self) { tag in
                            let count = appState.profiles.filter { prof in
                                prof.tags.contains { $0.caseInsensitiveCompare(tag) == .orderedSame }
                            }.count

                            HStack(spacing: 8) {
                                ConnectionTagBadge(tag: tag)
                                Spacer()
                                Text("\(count)")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .background(Color.secondary.opacity(0.12))
                                    .clipShape(Capsule())
                            }
                            .tag(tag)
                            .contextMenu {
                                Button(appState.t("重命名...", "Rename...")) {
                                    renameDraft = tag
                                    renamingTarget = tag
                                }
                                Divider()
                                Button(appState.t("从所有连接中删除", "Delete Tag Everywhere"), role: .destructive) {
                                    Task {
                                        await appState.deleteTagEverywhere(tag)
                                        if selectedTag == tag {
                                            selectedTag = appState.allConnectionTags.first
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .listStyle(.sidebar)
                }
            }
            .frame(minWidth: 230, maxWidth: 260)

            VStack(alignment: .leading, spacing: 0) {
                if let tag = selectedTag {
                    HStack(spacing: 10) {
                        ConnectionTagBadge(tag: tag)
                        Spacer()
                        Button(appState.t("重命名", "Rename")) {
                            renameDraft = tag
                            renamingTarget = tag
                        }
                        .controlSize(.small)
                        Button(appState.t("删除标签", "Delete Tag"), role: .destructive) {
                            Task {
                                await appState.deleteTagEverywhere(tag)
                                selectedTag = appState.allConnectionTags.first
                            }
                        }
                        .controlSize(.small)
                    }
                    .padding(12)

                    Divider()

                    if appState.profiles.isEmpty {
                        ContentUnavailableView(appState.t("暂无连接", "No Connections"), systemImage: "externaldrive")
                    } else {
                        List(appState.profiles) { profile in
                            let hasTag = profile.tags.contains { $0.caseInsensitiveCompare(tag) == .orderedSame }
                            HStack(spacing: 10) {
                                Toggle(isOn: Binding(
                                    get: { hasTag },
                                    set: { _ in
                                        Task { await appState.toggleTag(tag, on: profile.id) }
                                    }
                                )) {
                                    EmptyView()
                                }
                                .toggleStyle(.checkbox)

                                EnvironmentBadge(environment: profile.environment, language: appState.language)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(profile.name)
                                        .font(.callout.weight(.medium))
                                    Text(profile.subtitle)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }

                                Spacer()

                                if let grp = profile.groupName {
                                    Label(grp, systemImage: "folder")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                        .listStyle(.inset)
                    }
                } else {
                    ContentUnavailableView(
                        appState.t("选择或新建标签", "Select or Create a Tag"),
                        systemImage: "tag",
                        description: Text(appState.t("可在左侧创建标签，并勾选右侧连接批量打标。", "Create a tag on the left and check connections to tag them."))
                    )
                }
            }
        }
    }

    private func addNewGroup() {
        let trimmed = newGroupInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        appState.createGroup(trimmed)
        selectedGroup = trimmed
        newGroupInput = ""
    }

    private func addNewTag() {
        let trimmed = newTagInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        appState.createTag(trimmed)
        selectedTag = trimmed
        newTagInput = ""
    }
}
