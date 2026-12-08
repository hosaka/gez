import OpenGLES
import OpenGLES.ES3
import UIKit

/// The one gez calls back, on the main thread it runs its frames on
@MainActor private weak var running: GezViewController?

/// Runs gez a frame at a time as the display refreshes, drawing into its view with OpenGL ES, and
/// hands it what UIKit has for it
final class GezViewController: UIViewController, UIDocumentPickerDelegate {
    private let context = EAGLContext(api: .openGLES3)!
    /// what's presented, with the layer's storage
    private var framebuffer: GLuint = 0
    private var colorbuffer: GLuint = 0
    /// what gez draws into, with four samples to a pixel as on Android
    private var multisampled: GLuint = 0
    private var multisampledColor: GLuint = 0
    private var width: GLint = 0
    private var height: GLint = 0
    private var displayLink: CADisplayLink?
    private var tried = false
    private var started = false
    private var fingers: [ObjectIdentifier: Int32] = [:]
    private var lastFinger: Int32 = 0
    private let gamepads = Gamepads()
    private lazy var click = UIImpactFeedbackGenerator(style: .rigid, view: view)

    static let roms = URL.documentsDirectory.appending(path: "roms", directoryHint: .isDirectory)

    override func loadView() {
        view = GezView()
        view.layer.isOpaque = true
        view.isMultipleTouchEnabled = true
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        EAGLContext.setCurrent(context)
        glGenFramebuffers(1, &framebuffer)
        glGenRenderbuffers(1, &colorbuffer)
        glGenFramebuffers(1, &multisampled)
        glGenRenderbuffers(1, &multisampledColor)
        passDark()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _: UITraitCollection) in
            self.passDark()
        }
        let displayLink = CADisplayLink(target: self, selector: #selector(frame))
        // the Game Boy's frame rate, which a 120 Hz display judders at
        displayLink.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 60, preferred: 60)
        displayLink.add(to: .main, forMode: .common)
        self.displayLink = displayLink
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        resize()
        if !tried && width > 0 && height > 0 { start() }
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        let insets = view.safeAreaInsets
        gez_insets(Float(insets.top), Float(insets.right), Float(insets.bottom), Float(insets.left))
    }

    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }
    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { .all }
    override var canBecomeFirstResponder: Bool { true }

    private func start() {
        tried = true
        let files = URL.applicationSupportDirectory
        try? FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        running = self
        EAGLContext.setCurrent(context)
        glBindFramebuffer(GLenum(GL_FRAMEBUFFER), multisampled)
        started = gez_start(files.path(percentEncoded: false), Self.roms.path(percentEncoded: false), GezCallbacks(
            pick_rom: { MainActor.assumeIsolated { running?.pickRom() } },
            haptic: { MainActor.assumeIsolated { running?.haptic() } },
        ))
    }

    /// The layer's storage, as big as the view in pixels
    private func resize() {
        guard let layer = view.layer as? CAEAGLLayer else { return }
        let scale = view.contentScaleFactor
        let size = (GLint(view.bounds.width * scale), GLint(view.bounds.height * scale))
        if size.0 == 0 || size.1 == 0 || size == (width, height) { return }
        EAGLContext.setCurrent(context)
        glBindRenderbuffer(GLenum(GL_RENDERBUFFER), colorbuffer)
        context.renderbufferStorage(Int(GL_RENDERBUFFER), from: layer)
        glGetRenderbufferParameteriv(GLenum(GL_RENDERBUFFER), GLenum(GL_RENDERBUFFER_WIDTH), &width)
        glGetRenderbufferParameteriv(GLenum(GL_RENDERBUFFER), GLenum(GL_RENDERBUFFER_HEIGHT), &height)
        glBindFramebuffer(GLenum(GL_FRAMEBUFFER), framebuffer)
        glFramebufferRenderbuffer(GLenum(GL_FRAMEBUFFER), GLenum(GL_COLOR_ATTACHMENT0), GLenum(GL_RENDERBUFFER), colorbuffer)
        glBindRenderbuffer(GLenum(GL_RENDERBUFFER), multisampledColor)
        glRenderbufferStorageMultisample(GLenum(GL_RENDERBUFFER), 4, GLenum(GL_RGBA8), width, height)
        glBindFramebuffer(GLenum(GL_FRAMEBUFFER), multisampled)
        glFramebufferRenderbuffer(GLenum(GL_FRAMEBUFFER), GLenum(GL_COLOR_ATTACHMENT0), GLenum(GL_RENDERBUFFER), multisampledColor)
        gez_resize(width, height, Float(scale))
    }

    @objc private func frame() {
        guard started else { return }
        EAGLContext.setCurrent(context)
        glBindFramebuffer(GLenum(GL_FRAMEBUFFER), multisampled)
        gamepads.pass()
        gez_frame()
        // the samples resolved into what's presented, which a scissor left on would cut short
        glDisable(GLenum(GL_SCISSOR_TEST))
        glBindFramebuffer(GLenum(GL_READ_FRAMEBUFFER), multisampled)
        glBindFramebuffer(GLenum(GL_DRAW_FRAMEBUFFER), framebuffer)
        glBlitFramebuffer(0, 0, width, height, 0, 0, width, height, GLbitfield(GL_COLOR_BUFFER_BIT), GLenum(GL_NEAREST))
        var samples = GLenum(GL_COLOR_ATTACHMENT0)
        glInvalidateFramebuffer(GLenum(GL_READ_FRAMEBUFFER), 1, &samples)
        glBindRenderbuffer(GLenum(GL_RENDERBUFFER), colorbuffer)
        context.presentRenderbuffer(Int(GL_RENDERBUFFER))
    }

    /// iOS ends an app that draws in the background
    func toBackground() {
        displayLink?.isPaused = true
        EAGLContext.setCurrent(context)
        glFinish()
        gez_background()
    }

    func toForeground() {
        gez_foreground()
        displayLink?.isPaused = false
    }

    private func passDark() {
        gez_dark(traitCollection.userInterfaceStyle == .dark)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        pass(touches, down: true)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        pass(touches, down: true)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        pass(touches, down: false)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        pass(touches, down: false)
    }

    /// In the drawable's pixels, each finger with an id of its own while it's down
    private func pass(_ touches: Set<UITouch>, down: Bool) {
        let scale = view.contentScaleFactor
        for touch in touches {
            let finger = ObjectIdentifier(touch)
            let id = fingers[finger] ?? {
                lastFinger &+= 1
                return lastFinger
            }()
            fingers[finger] = down ? id : nil
            let point = touch.location(in: view)
            gez_touch(id, Float(point.x * scale), Float(point.y * scale), down)
        }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let others = pass(presses, down: true)
        if !others.isEmpty { super.pressesBegan(others, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let others = pass(presses, down: false)
        if !others.isEmpty { super.pressesEnded(others, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let others = pass(presses, down: false)
        if !others.isEmpty { super.pressesCancelled(others, with: event) }
    }

    /// The keys that aren't gez's
    private func pass(_ presses: Set<UIPress>, down: Bool) -> Set<UIPress> {
        presses.filter { press in
            guard let key = press.key else { return true }
            return !gez_key(Int32(key.keyCode.rawValue), down)
        }
    }

    func pickRom() {
        // a Game Boy ROM has no type of its own that iOS knows
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.data], asCopy: true)
        picker.delegate = self
        present(picker, animated: true)
    }

    /// Into gez's ROMs, where its picker has it from then on. Anything else is only named, for gez to
    /// say why it can't load it.
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        let rom = Self.roms.appending(path: url.lastPathComponent)
        if ["gb", "gbc"].contains(url.pathExtension.lowercased()) {
            do {
                try? FileManager.default.removeItem(at: rom)
                try FileManager.default.moveItem(at: url, to: rom)
            } catch {
                print("gez can't copy \(url): \(error)")
                return
            }
        }
        gez_picked(rom.path(percentEncoded: false))
    }

    func haptic() {
        click.impactOccurred(intensity: hapticStrength)
    }

    /// as on Android
    private let hapticStrength = 0.8
}

/// What OpenGL ES draws into, at the display's pixels
final class GezView: UIView {
    override class var layerClass: AnyClass { CAEAGLLayer.self }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        contentScaleFactor = traitCollection.displayScale
    }
}
