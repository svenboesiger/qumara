import SwiftUI
import UjelangCore
import UjelangDesign

/// The server's site groups: add, rename, delete, choose their sites. Every change is stored at once.
struct SiteGroupsSheet: View {
    let viewModel: OverviewViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var path: [UUID]
    @State private var newName = ""
    @State private var nameError: SiteGroupNameError?
    @State private var isNotStored = false
    @State private var groupToDelete: SiteGroup?

    init(viewModel: OverviewViewModel, path: [UUID] = []) {
        self.viewModel = viewModel
        _path = State(initialValue: path)
    }

    var body: some View {
        NavigationStack(path: $path) {
            Form {
                groupsSection
                addSection
            }
            .navigationTitle("Groups")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .navigationDestination(for: UUID.self) { id in
                SiteGroupEditor(viewModel: viewModel, groupID: id) {
                    path = []
                    viewModel.deleteGroup(id)
                }
            }
            .confirmationDialog(
                "Delete Group?",
                isPresented: Binding(get: { groupToDelete != nil }, set: { if !$0 { groupToDelete = nil } }),
                titleVisibility: .visible,
                presenting: groupToDelete
            ) { group in
                Button("Delete \"\(group.name)\"", role: .destructive) { viewModel.deleteGroup(group.id) }
            } message: { _ in
                Text("Its sites stay in the overview.")
            }
        }
    }

    private var groupsSection: some View {
        Section {
            if viewModel.preferences.groups.isEmpty {
                Text("No groups yet.")
                    .foregroundStyle(SwissTheme.inkSecondary)
            }
            ForEach(viewModel.preferences.groups) { group in
                NavigationLink(value: group.id) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(group.name)
                        Text("\(viewModel.siteCount(of: group)) sites")
                            .font(.subheadline)
                            .foregroundStyle(SwissTheme.inkSecondary)
                    }
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    // Not the destructive role: it would take the row away before the question is answered.
                    Button("Delete") { groupToDelete = group }
                        .tint(.red)
                }
                // A mouse can't swipe.
                .contextMenu {
                    Button("Delete", systemImage: "trash", role: .destructive) { groupToDelete = group }
                }
            }
        } footer: {
            Text("The overview can show the sites of one group, with their totals.")
        }
    }

    private var addSection: some View {
        Section("New Group") {
            TextField("Name", text: $newName)
                .onSubmit(add)
                .onChange(of: newName) {
                    nameError = nil
                    isNotStored = false
                }
            if let nameError {
                SiteGroupNameErrorText(error: nameError)
            }
            if isNotStored {
                Text("The saved favourites and groups can't be read right now.")
                    .font(.footnote)
                    .foregroundStyle(SwissTheme.warning)
            }
            Button(action: add) {
                Label("Add Group", systemImage: "plus.circle.fill")
            }
        }
    }

    /// Opens the new group, so that its sites can be chosen.
    private func add() {
        nameError = nil
        isNotStored = false
        do {
            let id = try viewModel.addGroup(named: newName)
            newName = ""
            path = [id]
        } catch let error as SiteGroupNameError {
            nameError = error
        } catch {
            // The name stays, for another try.
            isNotStored = true
        }
    }
}

private struct SiteGroupEditor: View {
    let viewModel: OverviewViewModel
    let groupID: UUID
    let onDelete: () -> Void
    @State private var name: String
    @State private var isConfirmingDelete = false

    init(viewModel: OverviewViewModel, groupID: UUID, onDelete: @escaping () -> Void) {
        self.viewModel = viewModel
        self.groupID = groupID
        self.onDelete = onDelete
        _name = State(initialValue: viewModel.preferences.groups.first { $0.id == groupID }?.name ?? "")
    }

    /// Looked up each time: the sheet keeps this view while the group changes. `nil` once it is deleted.
    private var group: SiteGroup? {
        viewModel.preferences.groups.first { $0.id == groupID }
    }

    var body: some View {
        Form {
            Section("Name") {
                TextField("Name", text: $name)
                    .onSubmit(rename)
                if let group, let error = viewModel.preferences.nameError(name, for: groupID) {
                    VStack(alignment: .leading, spacing: 2) {
                        SiteGroupNameErrorText(error: error)
                        Text("Until then it is still called “\(group.name)”.")
                            .font(.footnote)
                            .foregroundStyle(SwissTheme.inkSecondary)
                    }
                }
            }
            Section("Sites") {
                ForEach(viewModel.sitesByName) { site in
                    siteRow(site)
                }
            }
            Section {
                Button("Delete Group", role: .destructive) { isConfirmingDelete = true }
                    .confirmationDialog("Delete Group?", isPresented: $isConfirmingDelete, titleVisibility: .visible) {
                        Button("Delete Group", role: .destructive, action: onDelete)
                    } message: {
                        Text("Its sites stay in the overview.")
                    }
            }
        }
        .navigationTitle(group?.name ?? "")
        .navigationBarTitleDisplayMode(.inline)
        // Leaving with the back button keeps a good name, too. A refused one was named above the sites.
        .onDisappear(perform: rename)
    }

    private func siteRow(_ site: SiteOverviewItem) -> some View {
        let isIncluded = group?.siteIDs.contains(site.id) == true
        return Button {
            viewModel.setSite(site.id, inGroup: groupID, isIncluded: !isIncluded)
        } label: {
            HStack {
                Text(site.label)
                    .foregroundStyle(SwissTheme.inkPrimary)
                Spacer(minLength: 8)
                Image(systemName: isIncluded ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isIncluded ? SwissTheme.cobalt : SwissTheme.inkMuted)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityAddTraits(isIncluded ? .isSelected : [])
    }

    private func rename() {
        // A refused name is explained under the field.
        try? viewModel.renameGroup(groupID, to: name)
    }
}

private struct SiteGroupNameErrorText: View {
    let error: SiteGroupNameError

    var body: some View {
        Text(message)
            .font(.footnote)
            .foregroundStyle(SwissTheme.warning)
    }

    private var message: LocalizedStringKey {
        switch error {
        case .empty: "Enter a name."
        case .taken: "There is already a group with this name."
        }
    }
}
