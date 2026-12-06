import SwiftUI
import UIKit

/// A Teleoperate machine: the other computer's screen, drawn on the phone,
/// with the phone's touch and keyboard sent back to it.
struct RemoteDesktopScreen: View {
    @EnvironmentObject private var library: VMLibrary
    @ObservedObject var machine: VirtualMachine
    @ObservedObject private var session: MachineSession
    @ObservedObject private var remote: RemoteSession

    @State private var keyboardTrigger = 0
    @State private var keyboardUp = false
    @State private var modifiers: Set<RemoteModifier> = []
    @State private var showKeys = true
    @State private var showingSettings = false
    @State private var scaleToFit: Bool

    init(machine: VirtualMachine) {
        self.machine = machine
        _session = ObservedObject(wrappedValue: machine.session)
        _remote = ObservedObject(wrappedValue: machine.session.remote)
        _scaleToFit = State(initialValue: machine.spec.remote?.scaling != .actual)
    }

    var body: some View {
        ZStack {
            Theme.consoleBackground.ignoresSafeArea()

            VStack(spacing: 0) {
                statusStrip

                // A connection lost after the first frame used to leave a
                // frozen picture and a tiny label. The reason stays visible
                // until the user reconnects or leaves.
                if let failure = remote.state.failureMessage {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color.orange)
                            .padding(.top, 1)
                        Text(failure)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(Theme.consoleText.opacity(0.9))
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Button("Retry") {
                            session.restart()
                        }
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundStyle(Theme.mint)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(Color.orange.opacity(0.12))
                }

                ZStack {
                    RemoteCanvas(
                        image: remote.frame,
                        scaleToFit: scaleToFit,
                        allowsInput: !remote.viewOnly,
                        onPointer: { point, mask in
                            remote.sendPointer(x: Int(point.x), y: Int(point.y), buttons: mask)
                        },
                        onClick: { point, button in
                            remote.click(at: point, button: button, modifiers: modifiers)
                        },
                        onScroll: { point, button in
                            remote.click(at: point, button: button, modifiers: modifiers)
                        }
                    )
                    .opacity(remote.frame == nil ? 0 : 1)

                    if remote.frame == nil {
                        stateOverlay
                    }
                }

                if showKeys, !remote.viewOnly {
                    keyBar
                }
            }

            if !remote.viewOnly {
                KeyCapture(
                    activation: keyboardTrigger,
                    onText: { remote.sendText($0, modifiers: modifiers) },
                    onDelete: { remote.sendKey(keysym: RemoteKeysym.backspace, modifiers: modifiers) },
                    onReturn: { remote.sendKey(keysym: RemoteKeysym.return, modifiers: modifiers) }
                )
                .frame(width: 1, height: 1)
                .opacity(0.02)
                .allowsHitTesting(false)
            }
        }
        .navigationTitle(machine.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                Button {
                    if session.state.isRunning {
                        session.stop()
                    } else {
                        session.start()
                    }
                } label: {
                    Image(systemName: session.state.isRunning ? "stop.fill" : "play.fill")
                        .foregroundStyle(session.state.isRunning ? Theme.mint : .white)
                }
                .accessibilityLabel(session.state.isRunning ? "Disconnect" : "Connect")
            }

            ToolbarItem(placement: .principal) {
                VStack(spacing: 2) {
                    Text(machine.name)
                        .font(.system(size: 15, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    HStack(spacing: 5) {
                        Circle()
                            .fill(remote.state.isConnected ? Theme.mint : (remote.state.isBusy ? .orange : .red.opacity(0.8)))
                            .frame(width: 6, height: 6)
                        Text(remote.state.isConnected ? remote.sizeText : remote.state.label)
                            .font(.system(size: 10, weight: .medium, design: .rounded))
                            .foregroundStyle(Theme.consoleDim)
                    }
                }
            }

            ToolbarItem(placement: .navigationBarTrailing) {
                Button(action: toggleKeyboard) {
                    Image(systemName: keyboardUp ? "keyboard.chevron.compact.down" : "keyboard")
                        .foregroundStyle(.white)
                }
                .disabled(remote.viewOnly)
                .accessibilityLabel(keyboardUp ? "Hide keyboard" : "Show keyboard")
            }

            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button {
                        session.restart()
                    } label: {
                        Label("Reconnect", systemImage: "arrow.clockwise")
                    }

                    Toggle(isOn: $scaleToFit) {
                        Label("Fit to screen", systemImage: "rectangle.arrowtriangle.2.inward")
                    }

                    Toggle(isOn: $showKeys) {
                        Label("Special keys", systemImage: "command")
                    }

                    Button {
                        if let text = UIPasteboard.general.string, !text.isEmpty {
                            remote.sendClipboard(text)
                        }
                    } label: {
                        Label("Send this iPhone's clipboard", systemImage: "doc.on.clipboard")
                    }
                    .disabled(remote.viewOnly)

                    if let text = remote.remoteClipboard, !text.isEmpty {
                        Button {
                            UIPasteboard.general.string = text
                        } label: {
                            Label("Copy the remote clipboard", systemImage: "doc.on.doc")
                        }
                    }

                    Button {
                        showingSettings = true
                    } label: {
                        Label("Settings", systemImage: "slider.horizontal.3")
                    }

                    Divider()

                    Button(role: .destructive) {
                        session.stop()
                    } label: {
                        Label("Disconnect", systemImage: "xmark.circle")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .foregroundStyle(.white)
                }
            }
        }
        .toolbarBackground(Theme.consoleChrome, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .onAppear {
            if case .stopped = session.state {
                session.start()
            }
        }
        .onDisappear {
            // Do not keep a socket open after the user leaves the screen.
            session.stop()
        }
        .onChange(of: scaleToFit) { fit in
            if machine.spec.remote != nil {
                machine.spec.remote?.scaling = fit ? .fit : .actual
                library.save()
            }
        }
        .sheet(isPresented: $showingSettings) {
            MachineSettingsView(machine: machine)
                .environmentObject(library)
        }
    }

    // MARK: - Chrome

    private var statusStrip: some View {
        HStack(spacing: 7) {
            Image(systemName: remote.viewOnly ? "eye" : "display")
                .font(.system(size: 9.5, weight: .semibold))
            Text("Teleoperate · RFB")
                .font(.system(size: 10, weight: .medium, design: .monospaced))

            if remote.state.isConnected {
                Text("· \(remote.serverName.isEmpty ? "VNC server" : remote.serverName)")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .lineLimit(1)
                Text("· \(remote.frames) frames")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(Theme.consoleDim.opacity(0.8))
            }

            if remote.viewOnly {
                Text("view only")
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.orange.opacity(0.18), in: Capsule())
                    .foregroundStyle(.orange)
            }

            Spacer(minLength: 0)

            if let configuration = machine.spec.remote {
                Text(configuration.displayName)
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .lineLimit(1)
                    .foregroundStyle(Theme.consoleDim)
            }
        }
        .foregroundStyle(Theme.consoleDim)
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(Theme.consoleChrome.opacity(0.55))
    }

    @ViewBuilder
    private var stateOverlay: some View {
        VStack(spacing: 14) {
            Image(systemName: remote.state.isConnected ? "display" : "network")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(Theme.consoleDim)

            switch remote.state {
            case .idle:
                Text("not connected")
                    .font(.system(size: 12.5, design: .monospaced))
                    .foregroundStyle(Theme.consoleDim)
                Button("Connect") { session.start() }
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .background(Theme.mint, in: Capsule())
                    .foregroundStyle(Color.black.opacity(0.85))

            case .connecting:
                ProgressView().tint(Theme.mint)
                Text("connecting to \(machine.spec.remote?.displayName ?? "the server")…")
                    .font(.system(size: 12.5, design: .monospaced))
                    .foregroundStyle(Theme.consoleDim)
                    .multilineTextAlignment(.center)

            case .authenticating:
                ProgressView().tint(Theme.mint)
                Text("signing in…")
                    .font(.system(size: 12.5, design: .monospaced))
                    .foregroundStyle(Theme.consoleDim)

            case .connected:
                EmptyView()

            case .failed(let message):
                Text(message)
                    .font(.system(size: 12.5, design: .monospaced))
                    .foregroundStyle(Theme.consoleDim)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Try again") { session.restart() }
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .background(Theme.mint, in: Capsule())
                    .foregroundStyle(Color.black.opacity(0.85))
                Text("Check the address, the password, and Settings ▸ Privacy & Security ▸ Local Network.")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(Theme.consoleDim.opacity(0.8))
                    .multilineTextAlignment(.center)
            }
        }
        .padding(26)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.consoleBackground)
    }

    private var keyBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(RemoteModifier.ordered) { modifier in
                    Button {
                        if modifiers.contains(modifier) {
                            modifiers.remove(modifier)
                        } else {
                            modifiers.insert(modifier)
                        }
                    } label: {
                        Text(modifier.label)
                            .font(.system(size: 13, weight: .semibold, design: .rounded))
                            .foregroundStyle(modifiers.contains(modifier) ? Color.black.opacity(0.85) : Theme.consoleText.opacity(0.9))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(
                                modifiers.contains(modifier) ? Theme.mint : Color.white.opacity(0.06),
                                in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(modifier.name)
                }

                Rectangle()
                    .fill(Color.white.opacity(0.10))
                    .frame(width: 1, height: 22)
                    .padding(.horizontal, 2)

                key("esc", RemoteKeysym.escape)
                key("tab", RemoteKeysym.tab)
                key("⌫", RemoteKeysym.backspace)
                key("⏎", RemoteKeysym.return)
                key("←", RemoteKeysym.left)
                key("↑", RemoteKeysym.up)
                key("↓", RemoteKeysym.down)
                key("→", RemoteKeysym.right)
                key("⇱", RemoteKeysym.home)
                key("⇲", RemoteKeysym.end)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
        }
        .background(Theme.consoleChrome)
    }

    private func key(_ label: String, _ keysym: UInt32) -> some View {
        Button {
            remote.sendKey(keysym: keysym, modifiers: modifiers)
        } label: {
            Text(label)
                .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                .foregroundStyle(Theme.consoleText.opacity(0.9))
                .padding(.horizontal, 13)
                .padding(.vertical, 8)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func toggleKeyboard() {
        guard !remote.viewOnly else { return }
        if keyboardUp {
            UIApplication.shared.sendAction(
                #selector(UIResponder.resignFirstResponder),
                to: nil,
                from: nil,
                for: nil
            )
            keyboardUp = false
        } else {
            keyboardTrigger += 1
            keyboardUp = true
        }
    }
}

/// The remote framebuffer as a view that reports pointer input in remote
/// coordinates.
struct RemoteCanvas: UIViewRepresentable {
    var image: CGImage?
    var scaleToFit: Bool
    var allowsInput: Bool
    var onPointer: (CGPoint, Int) -> Void
    var onClick: (CGPoint, Int) -> Void
    var onScroll: (CGPoint, Int) -> Void

    func makeUIView(context: Context) -> RemoteCanvasView {
        let view = RemoteCanvasView()
        view.backgroundColor = .black
        view.isAccessibilityElement = true
        view.accessibilityLabel = "Remote screen"
        return view
    }

    func updateUIView(_ view: RemoteCanvasView, context: Context) {
        view.onPointer = onPointer
        view.onClick = onClick
        view.onScroll = onScroll
        view.allowsInput = allowsInput
        view.scaleToFit = scaleToFit
        view.image = image
    }
}

final class RemoteCanvasView: UIView {
    var onPointer: ((CGPoint, Int) -> Void)?
    var onClick: ((CGPoint, Int) -> Void)?
    /// Carries the point over the remote screen: a wheel event lands where the
    /// fingers are, not at the centre of the desktop.
    var onScroll: ((CGPoint, Int) -> Void)?

    var image: CGImage? {
        didSet { setNeedsDisplay() }
    }

    var scaleToFit = true {
        didSet {
            if oldValue != scaleToFit {
                contentOffset = nil
                setNeedsDisplay()
            }
        }
    }

    var allowsInput = true {
        didSet { isUserInteractionEnabled = allowsInput }
    }

    private var contentOffset: CGPoint?
    private var panOrigin: CGPoint?
    private var dragging = false
    private var scrollAccumulator: CGFloat = 0
    private var lastPointer: CGPoint?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        contentMode = .redraw

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        addGestureRecognizer(tap)

        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        longPress.minimumPressDuration = 0.55
        addGestureRecognizer(longPress)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.minimumNumberOfTouches = 1
        pan.maximumNumberOfTouches = 1
        addGestureRecognizer(pan)

        let twoFinger = UIPanGestureRecognizer(target: self, action: #selector(handleTwoFinger(_:)))
        twoFinger.minimumNumberOfTouches = 2
        twoFinger.maximumNumberOfTouches = 2
        addGestureRecognizer(twoFinger)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        contentOffset = nil
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        UIColor.black.setFill()
        UIRectFill(bounds)
        guard let image = image else { return }
        let destination = imageRect()
        guard destination.width > 0, destination.height > 0 else { return }
        // Nearest-neighbour: a remote desktop is text, and blurry text is worse
        // than big pixels.
        UIGraphicsGetCurrentContext()?.interpolationQuality = .none
        UIImage(cgImage: image).draw(in: destination)
    }

    // MARK: - Geometry

    func imageRect() -> CGRect {
        guard let image = image, bounds.width > 0, bounds.height > 0 else { return .zero }
        let imageSize = CGSize(width: CGFloat(image.width), height: CGFloat(image.height))
        guard imageSize.width > 0, imageSize.height > 0 else { return .zero }
        if scaleToFit {
            let scale = min(bounds.width / imageSize.width, bounds.height / imageSize.height)
            let size = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
            return CGRect(
                x: (bounds.width - size.width) / 2,
                y: (bounds.height - size.height) / 2,
                width: size.width,
                height: size.height
            )
        }
        let origin = clampedOffset(imageSize)
        return CGRect(origin: origin, size: imageSize)
    }

    private func clampedOffset(_ imageSize: CGSize) -> CGPoint {
        let natural = CGPoint(
            x: (bounds.width - imageSize.width) / 2,
            y: (bounds.height - imageSize.height) / 2
        )
        guard let offset = contentOffset else { return natural }
        let x = imageSize.width <= bounds.width
            ? natural.x
            : min(max(offset.x, bounds.width - imageSize.width), 0)
        let y = imageSize.height <= bounds.height
            ? natural.y
            : min(max(offset.y, bounds.height - imageSize.height), 0)
        return CGPoint(x: x, y: y)
    }

    func framebufferPoint(_ point: CGPoint) -> CGPoint? {
        guard let image = image else { return nil }
        let destination = imageRect()
        guard destination.width > 0, destination.height > 0, destination.contains(point) else { return nil }
        let x = (point.x - destination.minX) / destination.width * CGFloat(image.width)
        let y = (point.y - destination.minY) / destination.height * CGFloat(image.height)
        return CGPoint(
            x: min(max(x, 0), CGFloat(image.width - 1)),
            y: min(max(y, 0), CGFloat(image.height - 1))
        )
    }

    // MARK: - Gestures

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        guard allowsInput, let point = framebufferPoint(gesture.location(in: self)) else { return }
        lastPointer = point
        onClick?(point, 1)
    }

    @objc private func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard allowsInput, gesture.state == .began,
              let point = framebufferPoint(gesture.location(in: self)) else { return }
        lastPointer = point
        onClick?(point, 4)
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        guard allowsInput, let point = framebufferPoint(gesture.location(in: self)) else { return }
        switch gesture.state {
        case .began:
            dragging = false
            lastPointer = point
            onPointer?(point, 0)
        case .changed:
            let translation = gesture.translation(in: self)
            if !dragging, abs(translation.x) + abs(translation.y) > 7 {
                dragging = true
            }
            lastPointer = point
            onPointer?(point, dragging ? 1 : 0)
        case .ended, .cancelled, .failed:
            if dragging {
                onPointer?(point, 0)
            }
            dragging = false
        default:
            break
        }
    }

    @objc private func handleTwoFinger(_ gesture: UIPanGestureRecognizer) {
        guard allowsInput else { return }
        let translation = gesture.translation(in: self)
        if scaleToFit {
            guard gesture.state == .changed else { return }
            let point = framebufferPoint(gesture.location(in: self))
                ?? CGPoint(
                    x: CGFloat(image?.width ?? 0) / 2,
                    y: CGFloat(image?.height ?? 0) / 2
                )
            scrollAccumulator += translation.y
            gesture.setTranslation(.zero, in: self)
            while abs(scrollAccumulator) >= 16 {
                let up = scrollAccumulator > 0
                onScroll?(point, up ? 4 : 5)
                scrollAccumulator += up ? -16 : 16
            }
        } else {
            switch gesture.state {
            case .began:
                let rect = imageRect()
                contentOffset = rect.origin
                panOrigin = rect.origin
            case .changed:
                guard let origin = panOrigin else { return }
                contentOffset = CGPoint(x: origin.x + translation.x, y: origin.y + translation.y)
                setNeedsDisplay()
            default:
                panOrigin = nil
            }
        }
    }

}
