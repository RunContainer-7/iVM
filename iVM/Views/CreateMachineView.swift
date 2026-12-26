import SwiftUI
import UniformTypeIdentifiers

/// Build a machine, five pages at a time.
///
/// The first page is always the mode, so Virtualise / Emulate / Simulate /
/// Teleoperate is a real choice rather than a hidden default. The pages after
/// it change with the mode: a local machine asks about its system, medium and
/// hardware; a remote desktop asks where the other computer is, how to sign
/// in, and how the picture behaves. Every page has the same height in the
/// flow — five — because a wizard that grows and shrinks is a form.
///
/// An ISO opened from Files lands here with the medium already attached and
/// the flow advanced to the page that shows it.
struct CreateMachineView: View {
    @EnvironmentObject private var library: VMLibrary
    @Environment(\.dismiss) private var dismiss

    private enum ImportKind: String, Identifiable {
        case boot
        case disc

        var id: String { rawValue }
    }

    private let initialFile: URL?

    @State private var draft = CreateDraft()
    @State private var pendingImport: ImportKind?
    @State private var errorMessage: String?
    @State private var isReadingDisc = false
    @State private var isSaving = false
    @State private var didReadInitialFile = false
    @StateObject private var probe = RemoteProbe()

    init(initialFile: URL? = nil) {
        self.initialFile = initialFile
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                progress
                slideScroll
                footer
            }
            .background(Theme.canvas.ignoresSafeArea())
            .navigationTitle("New Machine")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        probe.cancel()
                        dismiss()
                    }
                }
            }
            // Copy mode, not `.fileImporter`: this build is installed outside
            // the App Store, where the picker's in-place mode lists files but
            // refuses every tap. See `DocumentPicker`.
            .sheet(item: $pendingImport) { kind in
                DocumentPicker(
                    contentTypes: [.data],
                    onPick: { url in
                        pendingImport = nil
                        if kind == .boot {
                            draft.attachProgram(url: url)
                        } else {
                            attachDisc(url)
                        }
                    },
                    onCancel: { pendingImport = nil }
                )
                .ignoresSafeArea()
            }
            .overlay {
                if isSaving {
                    ZStack {
                        Color.black.opacity(0.18).ignoresSafeArea()
                        VStack(spacing: 12) {
                            ProgressView()
                            Text("Copying the medium…")
                                .font(.footnote.weight(.medium))
                        }
                        .padding(20)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                }
            }
            .task {
                readInitialFileIfNeeded()
            }
        }
    }

    // MARK: - Chrome

    private var progress: some View {
        VStack(spacing: 9) {
            HStack(spacing: 5) {
                ForEach(CreateSlide.allCases) { slide in
                    Capsule()
                        .fill(slide.rawValue <= draft.slide.rawValue ? Theme.mintDeep : Color.secondary.opacity(0.16))
                        .frame(height: 3)
                }
            }
            .animation(.easeInOut(duration: 0.2), value: draft.slide)

            HStack {
                Text("Step \(draft.slide.number) of \(CreateSlide.count)")
                Spacer(minLength: 8)
                Text(draft.mode.title)
                    .foregroundStyle(Theme.mintDeep)
            }
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, Theme.inset)
        .padding(.top, 10)
        .padding(.bottom, 12)
    }

    private var slideScroll: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Color.clear.frame(height: 1).id("wizard-top")

                    VStack(alignment: .leading, spacing: 4) {
                        Text(draft.title(for: draft.slide))
                            .font(.system(size: 25, weight: .bold, design: .rounded))
                        Text(draft.caption(for: draft.slide))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    if let errorMessage = errorMessage {
                        InlineNote(text: errorMessage, tint: .red)
                    }

                    slides
                        .transition(.opacity)
                }
                .padding(.horizontal, Theme.inset)
                .padding(.bottom, 26)
            }
            .onChange(of: draft.slide) { _ in
                withAnimation(.easeOut(duration: 0.2)) {
                    proxy.scrollTo("wizard-top", anchor: .top)
                }
            }
        }
    }

    @ViewBuilder
    private var slides: some View {
        switch (draft.mode, draft.slide) {
        case (.teleoperate, .second):
            RemoteHostSlide(draft: $draft)
        case (.teleoperate, .third):
            RemoteAccessSlide(draft: $draft, probe: probe)
        case (.teleoperate, .fourth):
            RemoteDisplaySlide(draft: $draft)
        case (_, .mode):
            ModeSlide(draft: $draft)
        case (_, .second):
            SystemSlide(draft: $draft)
        case (_, .third):
            MediaSlide(
                draft: $draft,
                isReadingDisc: isReadingDisc,
                onPickDisc: { pendingImport = .disc },
                onPickProgram: { pendingImport = .boot }
            )
        case (_, .fourth):
            HardwareSlide(draft: $draft)
        case (_, .review):
            ReviewSlide(draft: $draft)
        }
    }

    private var footer: some View {
        VStack(spacing: 9) {
            if let hint = draft.blockingHint(for: draft.slide) {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 11, weight: .semibold))
                    Text(hint)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
            }

            HStack(spacing: 10) {
                if draft.slide != .mode {
                    Button {
                        goBack()
                    } label: {
                        Text("Back")
                            .font(.system(size: 15, weight: .semibold, design: .rounded))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(Theme.field, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                            .foregroundStyle(.primary)
                    }
                    .buttonStyle(.plain)
                    .frame(width: 96)
                }

                Button {
                    goForward()
                } label: {
                    HStack(spacing: 7) {
                        Text(primaryLabel)
                            .font(.system(size: 15.5, weight: .semibold, design: .rounded))
                        if draft.slide == .review {
                            Image(systemName: "checkmark")
                                .font(.system(size: 12, weight: .bold))
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(
                        canPrimary
                            ? AnyShapeStyle(Theme.mint)
                            : AnyShapeStyle(Color.secondary.opacity(0.18)),
                        in: RoundedRectangle(cornerRadius: 15, style: .continuous)
                    )
                    .foregroundStyle(canPrimary ? Color.black.opacity(0.85) : Color.secondary)
                }
                .buttonStyle(.plain)
                .disabled(!canPrimary)
                .accessibilityLabel(primaryLabel)
            }
        }
        .padding(.horizontal, Theme.inset)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .background(Theme.canvas)
        .overlay(alignment: .top) {
            Divider().opacity(0.5)
        }
    }

    private var primaryLabel: String {
        draft.slide == .review ? "Create" : "Continue"
    }

    private var canPrimary: Bool {
        draft.canContinue(from: draft.slide) && !isSaving && !isReadingDisc
    }

    // MARK: - Navigation

    private func goBack() {
        probe.cancel()
        errorMessage = nil
        guard let previous = draft.slide.previous else { return }
        withAnimation(.easeInOut(duration: 0.18)) {
            draft.slide = previous
        }
    }

    private func goForward() {
        if draft.slide == .review {
            create()
            return
        }
        if draft.mode == .teleoperate, draft.slide == .second {
            draft.normalizeRemote()
        }
        guard let next = draft.slide.next else { return }
        withAnimation(.easeInOut(duration: 0.18)) {
            draft.slide = next
        }
    }

    // MARK: - Files

    private func readInitialFileIfNeeded() {
        guard !didReadInitialFile, let url = initialFile else { return }
        didReadInitialFile = true
        draft.chooseMode(.emulate)
        if ["iso", "img"].contains(url.pathExtension.lowercased()) {
            draft.choosePath(.existingOS)
            attachDisc(url)
        } else {
            draft.choosePath(.customProgram)
            draft.attachProgram(url: url)
        }
        draft.slide = .third
    }

    private func attachDisc(_ url: URL) {
        draft.discURL = url
        draft.discInfo = nil
        isReadingDisc = true
        errorMessage = nil

        Task {
            let info = await Task.detached(priority: .userInitiated) {
                DiscImage.probe(url: url)
            }.value
            await MainActor.run {
                isReadingDisc = false
                // The user may have switched to a mode with no disc while the
                // file was being read; do not put it back into a draft that
                // can no longer use it.
                guard draft.discURL == url, draft.mode == .emulate else { return }
                draft.attachDisc(url: url, info: info)
                // A PC installer cannot run on the RV32 CPU. Its verdict is
                // right, but it would stop the create flow on the Media page;
                // the draft rule moves it to the x86-64 QEMU machine instead.
                if let info = info {
                    draft.adoptDiscIfPCInstaller(info)
                }
                if info == nil {
                    errorMessage = "That file could not be read as a disc image."
                }
            }
        }
    }

    // MARK: - Create

    private func create() {
        guard draft.canCreate else { return }
        isSaving = true
        errorMessage = nil

        let spec = draft.makeSpec()
        let machine = library.create(name: draft.effectiveName, spec: spec)
        let bootURL = spec.bootSource == .image ? draft.importedURL : nil
        // Only an Emulate machine has a disc device. The draft drops a disc
        // when the mode changes, but the copy is gated here too so a future
        // path cannot quietly copy gigabytes into a remote desktop.
        let discURL = draft.attachesDisc ? draft.discURL : nil
        let diskBytes: Int64? = spec.architecture == .x86_64 ? draft.diskSize.rawValue : nil
        let password = draft.remotePassword

        Task {
            do {
                try await Task.detached(priority: .userInitiated) {
                    if let bootURL = bootURL {
                        try library.installBootImage(from: bootURL, for: machine)
                    }
                    if let discURL = discURL {
                        try library.installDisc(from: discURL, for: machine)
                    }
                    if let diskBytes = diskBytes {
                        try library.installDisk(for: machine, bytes: diskBytes)
                    }
                }.value

                if spec.mode == .teleoperate, !password.isEmpty {
                    RemoteCredentialStore.setPassword(password, for: machine.id)
                }
                await MainActor.run {
                    isSaving = false
                    dismiss()
                }
            } catch {
                await MainActor.run {
                    RemoteCredentialStore.removePassword(for: machine.id)
                    library.delete(machine)
                    errorMessage = error.localizedDescription
                    isSaving = false
                }
            }
        }
    }
}
