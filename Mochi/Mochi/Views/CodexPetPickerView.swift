import SwiftUI
import AppKit

struct CodexPetPickerView: View {
    let provider: AgentProvider
    @AppStorage private var selection: String
    @AppStorage(CodexMascot.preferenceKey) private var legacy = CodexMascot.defaultChoice
    private let library = CodexPetLibrary.shared
    @State private var message: String?
    @State private var showingCodexPets = false
    @State private var removal: ImportedCodexPet?
    @State private var previousPin: Bool?
    private var selectedID: String { library.selectedID(selection, legacy: legacy, provider: provider) }

    init(provider: AgentProvider = .codex) {
        self.provider = provider
        _selection = AppStorage(wrappedValue: "", CodexPetLibrary.selectionKey(for: provider))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                ForEach(BuiltInCodexPet.choices(for: provider)) { pet in
                    petCard(name: pet.name, id: pet.selectionID, family: pet.family)
                }
                ForEach(library.pets) { pet in
                    petCard(name: pet.name, id: pet.selectionID, family: .terminal)
                        .contextMenu {
                            Button("Remove from Mochi…", role: .destructive) { removal = pet }
                        }
                }
            }
            if let pet = library.pets.first(where: { $0.selectionID == selectedID }) {
                if !pet.description.isEmpty {
                    Text(pet.description).panelFont(.caption).foregroundStyle(TerminalColors.secondaryText)
                }
                Button("Remove \(pet.name)…") { removal = pet }
                    .buttonStyle(.bordered).controlSize(.small)
            }
            HStack {
                Button("Import from Codex…") { showingCodexPets = true }
                Button("Choose Folder…", action: chooseFolder)
            }.buttonStyle(.bordered).controlSize(.small)
            Text("Import a Codex pet folder containing pet.json and its sprite sheet. Mochi keeps its own copy.")
                .panelFont(.caption).foregroundStyle(TerminalColors.secondaryText)
            if let message = message ?? library.loadWarning {
                Text(message).panelFont(.caption).foregroundStyle(MochiAccent.peach).textSelection(.enabled)
            }
        }
        .onAppear { library.reload() }
        .sheet(isPresented: $showingCodexPets) {
            CodexPetImportView { folder in importPet(folder) }
        }
        .onChange(of: showingCodexPets) { _, presented in holdPanel(presented || removal != nil) }
        .onChange(of: removal?.id) { _, _ in holdPanel(showingCodexPets || removal != nil) }
        .alert("Remove this pet from Mochi?", isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } })) {
            Button("Cancel", role: .cancel) { removal = nil }
            Button("Remove", role: .destructive) {
                guard let pet = removal else { return }
                do { try library.remove(pet); message = "Pet moved to Trash. The Codex original is unchanged." }
                catch { message = error.localizedDescription }
                removal = nil
            }
        } message: { Text("The Mochi copy will be moved to Trash. The original Codex pet will not be removed.") }
    }

    private func petCard(name: String, id: String, family: MochiSpriteFamily) -> some View {
        Button {
            selection = id
            // Keep older settings readers consistent for the original two choices.
            if id == BuiltInCodexPet.terminal.selectionID { legacy = .terminal }
            if id == BuiltInCodexPet.rocky.selectionID { legacy = .rocky }
            message = nil
        } label: {
            VStack(spacing: 6) {
                let state = MochiState(task: .idle, emotion: .happy, spriteFamily: family)
                SpriteSheetView(spriteSheet: state.spriteSheetName, frameCount: state.frameCount,
                    columns: state.columns, fps: state.animationFPS,
                    customAnimation: library.animation(selection: id, task: .idle),
                    providerEmblem: library.emblem(selection: id, provider: provider))
                    .frame(width: 56, height: 56).accessibilityHidden(true)
                HStack(spacing: 4) {
                    Text(name).lineLimit(2)
                    if selectedID == id { Image(systemName: "checkmark.circle.fill").foregroundStyle(MochiAccent.lavender) }
                }.panelFont(.footnote, weight: .medium)
            }
            .foregroundStyle(TerminalColors.primaryText)
            .frame(maxWidth: .infinity, minHeight: 88)
            .padding(8)
            .background(selectedID == id ? MochiFill.primary : MochiFill.tertiary, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(selectedID == id ? MochiAccent.lavender : .clear, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }.buttonStyle(.plain)
        .accessibilityLabel(name)
        .accessibilityAddTraits(selectedID == id ? .isSelected : [])
        .help("Use \(name) for \(provider.displayName) sessions")
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.title = "Import a Codex Pet"
        panel.message = "Choose the folder containing pet.json and its PNG or WebP sprite sheet."
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Import & Use"
        if FileManager.default.fileExists(atPath: CodexPetLibrary.codexDirectory.path) { panel.directoryURL = CodexPetLibrary.codexDirectory }
        // Hold the notch open while the native file picker owns focus.
        let manager = NotchPanelManager.shared
        let wasPinned = manager.isPinned
        if !wasPinned { manager.togglePin() }
        panel.begin { response in
            if response == .OK, let folder = panel.url { importPet(folder) }
            if manager.isPinned != wasPinned { manager.togglePin() }
        }
    }

    private func holdPanel(_ hold: Bool) {
        let manager = NotchPanelManager.shared
        if hold, previousPin == nil {
            previousPin = manager.isPinned
            if !manager.isPinned { manager.togglePin() }
        } else if !hold, let previousPin {
            if manager.isPinned != previousPin { manager.togglePin() }
            self.previousPin = nil
        }
    }

    private func importPet(_ folder: URL) {
        do {
            let pet = try library.importPet(from: folder)
            selection = pet.selectionID
            message = "\(pet.name) is ready to use."
        } catch { message = "Could not import pet. " + error.localizedDescription }
    }
}

private struct CodexPetImportView: View {
    let importPet: (URL) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var candidates: [ImportedCodexPet] = []
    @State private var skipped = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Your Codex Pets").font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text("Choose a pet to import and use in Mochi. Your Codex library stays unchanged.")
                .foregroundStyle(.secondary)
            if candidates.isEmpty {
                ContentUnavailableView("No Compatible Pets Found", systemImage: "pawprint",
                    description: Text("Create a pet in Codex, or use Choose Folder to import one from another location."))
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(candidates) { pet in
                            HStack(spacing: 16) {
                                CodexSourcePetPreview(pet: pet).frame(width: 64, height: 64)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(pet.name).font(.headline)
                                    Text(pet.description).font(.callout).foregroundStyle(.secondary).lineLimit(3)
                                }
                                Spacer()
                                Button("Import & Use") { importPet(pet.folder); dismiss() }.buttonStyle(.bordered)
                                    .accessibilityLabel("Import and use \(pet.name)")
                            }.padding(12).background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
                        }
                    }
                }
            }
            if skipped > 0 { Text("\(skipped) incompatible pet(s) could not be listed. Choose Folder shows the specific import error.").font(.caption).foregroundStyle(.secondary) }
        }.padding(24).frame(width: 540, height: 400)
        .task {
            let folders = (try? FileManager.default.contentsOfDirectory(at: CodexPetLibrary.codexDirectory, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
            for folder in folders.prefix(100) {
                if let (manifest, _) = try? CodexPetLibrary.package(at: folder) {
                    candidates.append(ImportedCodexPet(id: folder.path, name: manifest.displayName, description: manifest.description ?? "", folder: folder, manifest: manifest))
                } else { skipped += 1 }
            }
            candidates.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }
}

private struct CodexSourcePetPreview: View {
    let pet: ImportedCodexPet
    @State private var animation: CodexPetAnimation?
    var body: some View {
        SpriteSheetView(spriteSheet: "terminal_idle_neutral", customAnimation: animation)
            .task {
                if let (_, data) = try? CodexPetLibrary.package(at: pet.folder), let image = NSImage(data: data) {
                    let layout = CodexPetAnimation.layout(task: .idle)
                    animation = CodexPetAnimation(image: image, rows: pet.manifest.rows, row: layout.row, durations: layout.durations)
                }
            }
    }
}
