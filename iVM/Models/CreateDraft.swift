import Foundation

/// One page of the create wizard. Every mode has the same five pages; what
/// changes is the question each one asks, not how many there are. Keeping the
/// count fixed is what makes the flow feel like a flow instead of a form.
enum CreateSlide: Int, CaseIterable, Identifiable {
    case mode
    case second
    case third
    case fourth
    case review

    var id: Int { rawValue }
    var number: Int { rawValue + 1 }
    static let count = CreateSlide.allCases.count

    var next: CreateSlide? { CreateSlide(rawValue: rawValue + 1) }
    var previous: CreateSlide? { CreateSlide(rawValue: rawValue - 1) }
}

/// What the user is building. The distinction matters because it decides what
/// the media page offers and what the review promises.
enum CreatePath: String, CaseIterable, Identifiable {
    /// Install media: an ISO or disk image with a boot catalog.
    case existingOS
    /// A program the user wrote: flat RISC-V code, or the bundled firmware.
    case customProgram

    var id: String { rawValue }

    var title: String {
        switch self {
        case .existingOS: return "An existing OS"
        case .customProgram: return "A custom OS or program"
        }
    }

    var detail: String {
        switch self {
        case .existingOS:
            return "An ISO or disk image you already have. iVM reads its boot catalog before anything runs."
        case .customProgram:
            return "Your own RV32IMA code — a flat .bin, an ELF32 RISC-V executable, or an ISO that carries a boot image for it."
        }
    }

    var symbol: String {
        switch self {
        case .existingOS: return "opticaldisc"
        case .customProgram: return "chevron.left.forwardslash.chevron.right"
        }
    }
}

/// Everything the wizard collects, as one value. The view draws it; the rules
/// live here so they can be tested without a simulator.
struct CreateDraft {
    var mode: MachineMode = .emulate
    var path: CreatePath = .existingOS
    var slide: CreateSlide = .mode

    var name = ""
    var memoryMB = 64
    var speed: CPUSpeed = .balanced
    var wantsJIT = true

    var bootSource: BootSource = .disc
    var importedURL: URL?
    var discURL: URL?
    var discInfo: DiscInfo?

    var remote = RemoteConfiguration()
    /// Never written into `MachineSpec`; the create flow puts it in the
    /// Keychain once the machine exists.
    var remotePassword = ""

    // MARK: - Copy

    func title(for slide: CreateSlide) -> String {
        if mode == .teleoperate {
            switch slide {
            case .mode: return "Mode"
            case .second: return "Host"
            case .third: return "Access"
            case .fourth: return "Display"
            case .review: return "Review"
            }
        }
        switch slide {
        case .mode: return "Mode"
        case .second: return "System"
        case .third: return "Media"
        case .fourth: return "Hardware"
        case .review: return "Review"
        }
    }

    func caption(for slide: CreateSlide) -> String {
        if mode == .teleoperate {
            switch slide {
            case .mode: return "Pick how this machine runs."
            case .second: return "Where the other computer is."
            case .third: return "How iVM signs in."
            case .fourth: return "How the picture behaves."
            case .review: return "Name it, then create it."
            }
        }
        switch slide {
        case .mode: return "Pick how this machine runs."
        case .second: return "What will it boot?"
        case .third: return "The medium decides what powers on."
        case .fourth: return "How much machine it gets."
        case .review: return "Name it, then create it."
        }
    }

    // MARK: - Choices

    mutating func chooseMode(_ mode: MachineMode) {
        guard mode.isSupported else { return }
        self.mode = mode
        switch mode {
        case .simulate:
            // Simulate has no machine to install an OS into, and no firmware:
            // it runs one program. A disc attached earlier would be copied
            // into a machine that has no disc device, so let it go here.
            path = .customProgram
            bootSource = .image
            discURL = nil
            discInfo = nil
        case .teleoperate:
            // Teleoperate has no local medium at all. Carrying a disc into it
            // copied gigabytes for a machine that could never read them — and
            // a disc over the import cap failed the whole create.
            bootSource = .demo
            discURL = nil
            discInfo = nil
            importedURL = nil
        case .emulate:
            selectDefaultBootSource()
        case .virtualise:
            break
        }
    }

    mutating func choosePath(_ path: CreatePath) {
        guard mode != .simulate else { return }
        self.path = path
        selectDefaultBootSource()
    }

    /// The boot medium a path starts with: the attached disc when this engine
    /// can load it, else the imported program, else the bundled firmware.
    /// One rule for `chooseMode(.emulate)` and `choosePath`, so re-tapping a
    /// card can never park a loadable disc behind the demo firmware.
    private mutating func selectDefaultBootSource() {
        switch path {
        case .existingOS:
            bootSource = (discInfo?.canBootEngine == true) ? .disc : .demo
        case .customProgram:
            if importedURL != nil {
                bootSource = .image
            } else if discInfo?.canBootEngine == true {
                bootSource = .disc
            } else {
                bootSource = .demo
            }
        }
    }

    /// A disc is attached. In Emulate, a disc whose El Torito image this
    /// engine can load becomes the boot medium — including on the "A custom
    /// OS or program" path, where it used to sit read-only next to the
    /// bundled firmware and boot the demo banner instead of the user's OS.
    /// A program the user already imported keeps its place; the disc is one
    /// tap away on the media page. A disc that cannot be loaded leaves the
    /// current boot source alone, or returns a disc boot to the program or
    /// the firmware.
    mutating func attachDisc(url: URL, info: DiscInfo?) {
        discURL = url
        discInfo = info
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let label = info?.volumeLabel, label != "Untitled disc" {
            name = label
        }
        guard mode == .emulate else { return }
        switch path {
        case .existingOS:
            bootSource = (info?.canBootEngine == true) ? .disc : .demo
        case .customProgram:
            reconcileDiscBootSource()
        }
    }

    mutating func detachDisc() {
        discURL = nil
        discInfo = nil
        guard mode == .emulate else { return }
        if bootSource == .disc {
            bootSource = (path == .customProgram && importedURL != nil) ? .image : .demo
        } else if path == .existingOS {
            bootSource = .demo
        }
    }

    /// Keeps the boot medium honest after the disc changes on the "A custom
    /// OS or program" page: a loadable disc wins over the bundled firmware,
    /// but never over a program the user imported.
    private mutating func reconcileDiscBootSource() {
        if let info = discInfo, info.canBootEngine {
            if bootSource != .image { bootSource = .disc }
        } else if bootSource == .disc {
            bootSource = (importedURL != nil) ? .image : .demo
        }
    }

    mutating func attachProgram(url: URL) {
        importedURL = url
        bootSource = .image
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            name = url.deletingPathExtension().lastPathComponent
        }
    }

    mutating func clearProgram() {
        importedURL = nil
        if bootSource == .image {
            bootSource = (path == .customProgram && discInfo?.canBootEngine == true) ? .disc : .demo
        }
    }

    /// Splits a pasted `host:port` and trims a scheme off the host.
    mutating func normalizeRemote() {
        remote.normalize()
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !remote.host.isEmpty {
            name = "Remote · \(remote.host)"
        }
    }

    // MARK: - Rules

    /// Whether the Continue button is enabled on this page.
    func canContinue(from slide: CreateSlide) -> Bool {
        switch (mode, slide) {
        case (.teleoperate, .mode), (.teleoperate, .third), (.teleoperate, .fourth):
            return true
        case (.teleoperate, .second), (.teleoperate, .review):
            return remote.isValid
        case (_, .mode):
            return mode.isSupported
        case (_, .second):
            // Both paths are always a real choice; the media page decides
            // whether the machine can actually be created.
            return true
        case (_, .third):
            return hasBootMedium
        case (_, .fourth):
            return true
        case (_, .review):
            return canCreate
        }
    }

    /// Why the page's Continue button is disabled, in the words the page uses.
    func blockingHint(for slide: CreateSlide) -> String? {
        guard !canContinue(from: slide) else { return nil }
        switch slide {
        case .mode:
            return "Pick a mode iVM can run."
        case .second:
            return mode == .teleoperate
                ? (remote.validationMessage ?? "Enter the host.")
                : nil
        case .third:
            switch mediaKind {
            case .disc:
                return discURL == nil
                    ? "Attach an ISO or .img with a bootable El Torito entry to continue."
                    : "This disc's boot entry cannot be loaded, so there is nothing to start."
            case .program:
                if bootSource == .disc {
                    return "This disc's boot entry cannot be loaded, so there is nothing to start."
                }
                return "Import a RISC-V program, or choose the bundled firmware."
            case .none:
                return "Attach a medium to continue."
            }
        case .fourth:
            return nil
        case .review:
            return nil
        }
    }

    enum MediaKind: Equatable {
        case disc
        case program
        case none
    }

    var mediaKind: MediaKind {
        if mode == .teleoperate { return .none }
        if mode == .simulate { return .program }
        return path == .existingOS ? .disc : .program
    }

    private var hasBootMedium: Bool {
        switch mediaKind {
        case .disc:
            return discURL != nil && discInfo?.canBootEngine == true
        case .program:
            if mode == .simulate { return importedURL != nil }
            if bootSource == .disc {
                return discURL != nil && discInfo?.canBootEngine == true
            }
            return bootSource == .demo || importedURL != nil
        case .none:
            return true
        }
    }

    /// Whether the finished machine keeps the attached disc. Emulate is the
    /// only mode with a disc device; Teleoperate is another computer and
    /// Simulate runs one program with no machine around it.
    var attachesDisc: Bool {
        discURL != nil && mode == .emulate
    }

    /// Every page must pass before a machine is created.
    var canCreate: Bool {
        guard mode.isSupported else { return false }
        if mode == .teleoperate {
            return remote.isValid
        }
        return hasBootMedium
    }

    // MARK: - Summary

    /// The medium, in one line, for the review page and the card.
    var bootDetail: String {
        switch mode {
        case .teleoperate:
            return remote.displayName
        case .simulate:
            return importedURL?.lastPathComponent ?? "no program"
        case .emulate, .virtualise:
            if path == .customProgram {
                switch bootSource {
                case .demo: return "bundled RV32IMA firmware"
                case .image: return importedURL?.lastPathComponent ?? "no image"
                case .disc:
                    if let info = discInfo, let entry = info.preferredBootEntry {
                        return "\(info.volumeLabel) · \(entry.platform) El Torito · \(entry.mediaName)"
                    }
                    return discInfo?.volumeLabel ?? "disc"
                }
            }
            guard let info = discInfo else { return "no medium attached" }
            if let entry = info.preferredBootEntry {
                return "\(info.volumeLabel) · \(entry.platform) El Torito · \(entry.mediaName)"
            }
            return info.volumeLabel
        }
    }

    var summaryRows: [(label: String, value: String)] {
        if mode == .teleoperate {
            return [
                ("Mode", mode.title),
                ("Remote", remote.displayName),
                ("Access", remote.viewOnly ? "view only" : "keyboard and pointer"),
                ("Display", remote.scaling.title),
                ("Protocol", "RFB (VNC)"),
            ]
        }
        var rows: [(label: String, value: String)] = [
            ("Mode", mode.title),
            ("CPU", mode == .simulate ? "RV32IMA · no machine" : "RV32IMA · 1 vCPU"),
            ("Memory", "\(memoryMB) MB"),
            ("Speed", speed.title),
            ("JIT", wantsJIT ? "on when the kernel allows" : "off · interpreter only"),
            ("Boots", bootDetail),
        ]
        // When the disc is not the medium that boots, a custom-program
        // machine still keeps it for the guest to read. Say so explicitly.
        if path == .customProgram, attachesDisc, bootSource != .disc {
            rows.append(("Disc", "\(discInfo?.volumeLabel ?? "attached") · read-only"))
        }
        return rows
    }

    /// Things the review page must say out loud, in the app's own words.
    var warnings: [String] {
        if mode == .teleoperate {
            var warnings = [
                "The remote computer must have a VNC server running. macOS calls it Screen Sharing; Windows and Linux need TightVNC, RealVNC, TigerVNC or x11vnc."
            ]
            if remote.host == "127.0.0.1" || remote.host.lowercased() == "localhost" {
                warnings.append("“\(remote.host)” is this phone, not another computer. Use the other machine's name or address.")
            }
            return warnings
        }
        guard let info = discInfo, mode == .emulate else { return [] }
        // Say it whenever the disc is the medium that boots, on either path,
        // and also on the existing-OS page where the disc is what the user
        // came to boot.
        guard bootSource == .disc || path == .existingOS else { return [] }
        if !info.canBootEngine {
            return [info.compatibilityNote]
        }
        if info.isForeignToThisEngine {
            return [info.compatibilityNote]
        }
        return []
    }

    // MARK: - Result

    func makeSpec() -> MachineSpec {
        var spec = MachineSpec()
        spec.mode = mode
        spec.architecture = .riscv32
        spec.memoryMB = memoryMB
        spec.speed = speed
        spec.wantsJIT = wantsJIT && mode.runsLocally
        switch mode {
        case .teleoperate:
            spec.bootSource = .demo
            spec.usesDemoFirmware = true
            spec.remote = remote.normalized.isValid ? remote.normalized : nil
        case .simulate:
            spec.bootSource = .image
            spec.usesDemoFirmware = false
            spec.remote = nil
        case .emulate, .virtualise:
            spec.bootSource = bootSource
            spec.usesDemoFirmware = bootSource == .demo
            spec.remote = nil
        }
        return spec
    }

    /// The name a machine gets when the field is left empty.
    var effectiveName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        switch mode {
        case .teleoperate:
            return remote.host.isEmpty ? "Remote desktop" : "Remote · \(remote.host)"
        case .simulate:
            return importedURL?.deletingPathExtension().lastPathComponent ?? "Simulated program"
        case .emulate, .virtualise:
            if let info = discInfo, info.volumeLabel != "Untitled disc" { return info.volumeLabel }
            return importedURL?.deletingPathExtension().lastPathComponent ?? "Untitled Machine"
        }
    }
}
