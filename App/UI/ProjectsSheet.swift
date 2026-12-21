import PlatformUI
import SwiftUI

/// Header button: the current project's name (or UNTITLED); opens the projects sheet.
/// How the header's project button opens projects where the platform has its own way (the Mac's Open dialog,
/// App/Mac/ProjectFiles); nil: the projects sheet.
extension EnvironmentValues {
    @Entry var openProjectFile: (@MainActor () -> Void)? = nil
}

struct ProjectButton: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openProjectFile) private var openProjectFile

    var body: some View {
        @Bindable var nav = model.nav
        Button {
            if let openProjectFile { return openProjectFile() }
            model.refreshProjects()
            model.nav.projects = .browse
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "folder")
                    .font(.system(size: 12, weight: .semibold))
                Text(model.displayName.uppercased())
                    .font(Theme.mono(11, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .foregroundStyle(Theme.ui)
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.Radius.block))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Projects")
        .sheet(isPresented: Binding(get: { nav.projects != nil }, set: { if !$0 { nav.projects = nil } })) {
            ProjectsSheet(opening: nav.projects ?? .browse)
                .presentationDetents([.large])
                .presentationBackground(Theme.background)
        }
    }
}

/// Save as a new project, and a card per saved project with Load and Delete; the open project's card
/// also has Save (over it). Other projects can't be saved over.
struct ProjectsSheet: View {
    /// What it was opened for: a menu command goes straight to its prompt.
    var opening: ProjectsRequest = .browse

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var confirmingNew = false
    @State private var naming = false
    @State private var newName = ""
    @State private var loadTarget: ProjectInfo?
    @State private var deleteTarget: ProjectInfo?
    @State private var errorText: String?
    /// Whether the open work differs from what was last saved or loaded (checked when the sheet opens and after a save).
    @State private var unsaved = false
    /// Shows SAVED on the open project's card for a moment after a save.
    @State private var justSaved = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    HStack(spacing: 12) {
                        topButton("New Project", "doc") {
                            if model.hasUnsavedChanges { confirmingNew = true } else { startNew() }
                        }
                        topButton("Save As New…", "plus") { askName() }
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.projectsInICloud ? "PROJECTS IN ICLOUD" : "PROJECTS")
                            .font(Theme.Fonts.button)
                        if !model.projects.isEmpty {
                            Text("\(model.projectsTotalSize.formatted(.byteCount(style: .file))) used")
                                .font(Theme.Fonts.value)
                        }
                    }
                    .foregroundStyle(Theme.dim)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 8)
                    .padding(.leading, 4)

                    if model.projects.isEmpty {
                        Text("No saved projects yet.")
                            .font(Theme.mono(12))
                            .foregroundStyle(Theme.dim)
                            .frame(maxWidth: .infinity, minHeight: 56)
                            .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.Radius.card))
                    }
                    ForEach(model.projects) { p in
                        ProjectCard(project: p, isCurrent: p.id == model.currentProject?.id,
                                    saveState: saveState(for: p),
                                    canLoad: p.id != model.currentProject?.id || unsaved,
                                    save: { run(then: saved) { try await model.saveProject() } },
                                    load: { if model.hasUnsavedChanges { loadTarget = p } else { load(p) } },
                                    delete: { deleteTarget = p })
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .background(Theme.background)
            .disabled(model.projectBusy)
            .overlay { if model.projectBusy { ProgressView().tint(Theme.ui) } }
            .navigationTitle("Projects")
            .inlineNavigationTitle()
        }
        // Grab handle, like the page trays': the sheet swipes down to close.
        .safeAreaInset(edge: .top, spacing: 0) {
            Capsule()
                .fill(Theme.line)
                .frame(width: 40, height: 5)
                .padding(.top, 12)
                .frame(maxWidth: .infinity, alignment: .top)
                .background(Theme.background)
                .accessibilityHidden(true)
        }
        .onAppear {
            unsaved = model.hasUnsavedChanges
            switch opening {
            case .browse: break
            case .newProject: if unsaved { confirmingNew = true } else { startNew() }
            case .saveAsNew: askName()
            case .open(let p): if unsaved { loadTarget = p } else { load(p) }
            case .failed(let message): errorText = message
            }
        }
        .sheetCloseButton()
        .desktopWindowMinSize(width: 420, height: 560)
        .alert("Start a New Project?", isPresented: $confirmingNew) {
            Button("New Project", role: .destructive) { startNew() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Unsaved changes will be lost.")
        }
        .alert("Save Project", isPresented: $naming) {
            TextField("Name", text: $newName)
            Button("Save") {
                let name = newName
                run(then: saved) { try await model.saveProject(name: name, asNew: true) }
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Load “\(loadTarget?.name ?? "")”?", isPresented: present($loadTarget), presenting: loadTarget) { p in
            Button("Load") { load(p) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Unsaved changes will be lost.")
        }
        .alert("Delete “\(deleteTarget?.name ?? "")”?", isPresented: present($deleteTarget), presenting: deleteTarget) { p in
            Button("Delete", role: .destructive) {
                do { try model.deleteProject(p) } catch { errorText = error.localizedDescription }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("The saved project and its samples will be erased. This can't be undone.")
        }
        .alert("Something Went Wrong", isPresented: present($errorText)) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorText ?? "")
        }
    }

    private func askName() {
        newName = model.currentProject.map { "\($0.name) copy" } ?? ""
        naming = true
    }

    private func startNew() {
        model.newProject()
        dismiss()
    }

    private func load(_ p: ProjectInfo) {
        run(then: { dismiss() }) { try await model.loadProject(p) }
    }

    private func topButton(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(Theme.mono(13, weight: .semibold))
                .foregroundStyle(Theme.text)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, minHeight: 56)
                .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.Radius.card))
        }
        .buttonStyle(.plain)
    }

    private func saveState(for p: ProjectInfo) -> ProjectCard.SaveState {
        guard p.id == model.currentProject?.id else { return .none }
        if justSaved { return .saved }
        return unsaved ? .save : .none
    }

    /// After a save: the sheet stays open and the open project's card shows SAVED for a moment.
    private func saved() {
        unsaved = false
        withAnimation(.easeOut(duration: 0.15)) { justSaved = true }
        Task {
            try? await Task.sleep(for: .seconds(1.6))
            withAnimation(.easeIn(duration: 0.3)) { justSaved = false }
        }
    }

    private func run(then done: @escaping @MainActor () -> Void,
                     _ work: @escaping @MainActor () async throws -> Void) {
        Task {
            do {
                try await work()
                done()
            } catch {
                errorText = error.localizedDescription
            }
        }
    }

    /// An alert binding that is on while `value` is set, and clears it when dismissed.
    private func present<T>(_ value: Binding<T?>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
    }
}

/// A saved project: its name, date and size over a row of Load and Delete buttons. The open
/// project's card is filled in sand and has Save and Load only while there are changes to save.
struct ProjectCard: View {
    /// What the first slot of the open project's card shows.
    enum SaveState { case none, save, saved }

    let project: ProjectInfo
    let isCurrent: Bool
    let saveState: SaveState
    /// Off for the open project while it has nothing unsaved (loading it would change nothing).
    let canLoad: Bool
    let save: () -> Void
    let load: () -> Void
    let delete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(project.name)
                .font(Theme.mono(16, weight: .semibold))
                .foregroundStyle(Theme.text)
                .lineLimit(1)
            Text("\(project.modified.formatted(date: .abbreviated, time: .shortened))  ·  \(project.isDownloaded ? project.size.formatted(.byteCount(style: .file)) : "downloading")")
                .font(Theme.mono(11))
                .lineLimit(1)
                .foregroundStyle(Theme.dim)
                .padding(.top, -10)
            HStack(spacing: 8) {
                switch saveState {
                case .save:
                    button("SAVE", "square.and.arrow.down", tint: Theme.ui, action: save)
                case .saved:
                    VStack(spacing: 4) {
                        Image(systemName: "checkmark").font(.system(size: 15, weight: .semibold))
                        Text("SAVED").font(Theme.Fonts.button)
                    }
                    .foregroundStyle(Theme.ui)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .transition(.opacity)
                    .accessibilityLabel("Saved")
                case .none:
                    placeholder
                }
                if canLoad {
                    button("LOAD", "tray.and.arrow.up", tint: Theme.ui, action: load)
                } else {
                    placeholder
                }
                ShareLink(item: SharedProject(url: project.id), preview: SharedProject.preview(project.name)) {
                    label("SHARE", "square.and.arrow.up", tint: Theme.ui)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Share \(project.name)")
                button("DELETE", "trash", tint: Theme.record, action: delete)
            }
        }
        .padding(16)
        .background(isCurrent ? Theme.selectedControl : Theme.panel, in: RoundedRectangle(cornerRadius: Theme.Radius.card))
    }

    /// Keeps Load and Delete the same size and place on every card.
    private var placeholder: some View {
        Color.clear.frame(maxWidth: .infinity, minHeight: 52).accessibilityHidden(true)
    }

    private func button(_ title: String, _ icon: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) { label(title, icon, tint: tint) }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title.capitalized) \(project.name)")
    }

    private func label(_ title: String, _ icon: String, tint: Color) -> some View {
        VStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 15, weight: .semibold))
            Text(title).font(Theme.Fonts.button)
        }
        .foregroundStyle(tint)
        .frame(maxWidth: .infinity, minHeight: 52)
        .background(isCurrent ? Theme.panel : Theme.panelHi, in: RoundedRectangle(cornerRadius: Theme.Radius.panel))
    }
}
