import SwiftUI

/// Header button: the current project's name (or UNTITLED); opens the projects sheet.
struct ProjectButton: View {
    @Environment(AppModel.self) private var model
    @State private var showing = false

    var body: some View {
        Button {
            model.refreshProjects()
            showing = true
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "folder")
                    .font(.system(size: 12, weight: .semibold))
                Text((model.projectName ?? "Untitled").uppercased())
                    .font(Theme.mono(11, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .foregroundStyle(Theme.ui)
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Projects")
        .sheet(isPresented: $showing) {
            ProjectsSheet()
                .presentationDetents([.medium, .large])
                .presentationBackground(Theme.background)
        }
    }
}

/// Save as a new project, and a card per saved project with its own Save (over it), Load and Delete.
struct ProjectsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var confirmingNew = false
    @State private var naming = false
    @State private var newName = ""
    @State private var saveTarget: ProjectInfo?
    @State private var loadTarget: ProjectInfo?
    @State private var deleteTarget: ProjectInfo?
    @State private var errorText: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    HStack(spacing: 12) {
                        topButton("New Project", "doc") { confirmingNew = true }
                        topButton("Save As New…", "plus") {
                            newName = model.currentProject.map { "\($0.name) copy" } ?? ""
                            naming = true
                        }
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text("PROJECTS")
                            .font(Theme.mono(10, weight: .semibold))
                        if !model.projects.isEmpty {
                            Text("\(model.projectsTotalSize.formatted(.byteCount(style: .file))) used")
                                .font(Theme.mono(10))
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
                            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 14))
                    }
                    ForEach(model.projects) { p in
                        ProjectCard(project: p, isCurrent: p.id == model.currentProject?.id,
                                    save: { saveTapped(p) },
                                    load: { loadTarget = p },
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
            .navigationBarTitleDisplayMode(.inline)
        }
        .alert("Start a New Project?", isPresented: $confirmingNew) {
            Button("New Project", role: .destructive) {
                model.newProject()
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("All four tracks will be cleared and every setting reset. Unsaved changes will be lost.")
        }
        .alert("Save Project", isPresented: $naming) {
            TextField("Name", text: $newName)
            Button("Save") {
                let name = newName
                run(dismissAfter: true) { try await model.saveProject(name: name, asNew: true) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Saves all four tracks' samples and every setting.")
        }
        .alert("Save Over “\(saveTarget?.name ?? "")”?", isPresented: present($saveTarget), presenting: saveTarget) { p in
            Button("Save Over", role: .destructive) {
                run(dismissAfter: true) { try await model.saveProject(over: p) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("This project will be replaced by the current tracks and settings.")
        }
        .alert("Load “\(loadTarget?.name ?? "")”?", isPresented: present($loadTarget), presenting: loadTarget) { p in
            Button("Load") {
                run(dismissAfter: true) { try await model.loadProject(p) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("The current tracks and settings will be replaced. Unsaved changes will be lost.")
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

    private func topButton(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(Theme.mono(13, weight: .semibold))
                .foregroundStyle(Theme.text)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, minHeight: 56)
                .background(Theme.panel, in: RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
    }

    /// Saving over the open project needs no confirmation; over any other project it does.
    private func saveTapped(_ p: ProjectInfo) {
        if p.id == model.currentProject?.id {
            run(dismissAfter: true) { try await model.saveProject(over: p) }
        } else {
            saveTarget = p
        }
    }

    private func run(dismissAfter: Bool, _ work: @escaping @MainActor () async throws -> Void) {
        Task {
            do {
                try await work()
                if dismissAfter { dismiss() }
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

/// A saved project: its name, date and size over a row of Save, Load and Delete buttons. The open
/// project's card is filled in sand.
struct ProjectCard: View {
    let project: ProjectInfo
    let isCurrent: Bool
    let save: () -> Void
    let load: () -> Void
    let delete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(project.name)
                .font(Theme.mono(16, weight: .semibold))
                .foregroundStyle(Theme.text)
                .lineLimit(1)
            Text("\(project.modified.formatted(date: .abbreviated, time: .shortened))  ·  \(project.size.formatted(.byteCount(style: .file)))")
                .font(Theme.mono(11))
                .lineLimit(1)
                .foregroundStyle(Theme.dim)
                .padding(.top, -10)
            HStack(spacing: 8) {
                button("SAVE", "square.and.arrow.down", tint: Theme.ui, action: save)
                button("LOAD", "tray.and.arrow.up", tint: Theme.ui, action: load)
                button("DELETE", "trash", tint: Theme.record, action: delete)
            }
        }
        .padding(16)
        .background(isCurrent ? Theme.selectedControl : Theme.panel, in: RoundedRectangle(cornerRadius: 14))
    }

    private func button(_ title: String, _ icon: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 15, weight: .semibold))
                Text(title).font(Theme.mono(10, weight: .semibold))
            }
            .foregroundStyle(tint)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(isCurrent ? Theme.panel : Theme.panelHi, in: RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title.capitalized) \(project.name)")
    }
}
