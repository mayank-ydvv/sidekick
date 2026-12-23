import AppKit
import CoreVideo
import IOSurface
import MetalKit
import DropyCore

/// Presents the most recent ScreenCaptureKit pixel buffer without a CPU image conversion.
/// The IOSurface-to-Metal texture path still needs end-to-end profiling before any
/// zero-copy or latency claim can be made.
final class MetalFrameView: MTKView, MTKViewDelegate {
    private let commandQueue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private var currentPixelBuffer: CVPixelBuffer?
    private let concealmentView = NSView()
    private var visibilityGeneration = UUID()
    /// Timestamps for the frame not yet drawn; attached to exactly one drawable.
    private var pendingStamp: FrameStamp?
    private var pendingGeometry: CaptureGeometry?
    /// Increments per presented frame so a late callback can tell whether it is stale.
    private var frameSequence = 0
    private var presentRetries = 0
    private static let fastPresentRetries = 3
    private var drawableRetryTask: Task<Void, Never>?
    private var drawableRetryDelayMilliseconds = 16
    /// One-shot callback on the main thread with the Core Animation media time at
    /// which the next captured frame reached the screen.
    var onNextPresented: (@MainActor (CFTimeInterval) -> Void)?
    var contentMode: DropyCore.ContentMode = .fit {
        didSet {
            guard contentMode != oldValue else { return }
            invalidatePresentedMapping()
            setNeedsDisplay(bounds)
        }
    }

    /// Pixel size of the frame on screen, or nil before the first frame.
    var presentedPixelSize: CGSize? {
        currentPixelBuffer.map { CGSize(width: CVPixelBufferGetWidth($0), height: CVPixelBufferGetHeight($0)) }
    }
    /// Stream geometry of the frame on screen; cleared with the frame.
    private(set) var presentedGeometry: CaptureGeometry?
    private var drawnPixelSize: CGSize?
    private var lastPresentedSequence = -1

    /// The frame on screen and the geometry it was captured with.
    var presentedFrame: PresentedFrame? {
        drawnPixelSize.map { PresentedFrame(pixelSize: $0, geometry: presentedGeometry) }
    }

    /// A transparent view shows only what the frames draw: Live mode's mirror, whose
    /// frames are the app's windows on a clear background.
    private let transparent: Bool

    static func make(frame: CGRect, transparent: Bool = false) throws -> MetalFrameView {
        let drawing = try FrameDrawing.shared.get()
        return MetalFrameView(frame: frame, metalDevice: drawing.device,
                              commandQueue: drawing.queue, pipeline: drawing.pipeline, transparent: transparent)
    }

    private init(frame: CGRect, metalDevice: MTLDevice,
                 commandQueue: MTLCommandQueue, pipeline: MTLRenderPipelineState, transparent: Bool) {
        self.pipeline = pipeline
        self.commandQueue = commandQueue
        self.transparent = transparent
        super.init(frame: frame, device: metalDevice)
        colorPixelFormat = .bgra8Unorm
        clearColor = transparent ? MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            : MTLClearColor(red: 0.045, green: 0.05, blue: 0.07, alpha: 1)
        layer?.isOpaque = !transparent
        framebufferOnly = true
        // Two drawables keep presentation from queueing an extra refresh behind.
        (layer as? CAMetalLayer)?.maximumDrawableCount = 2
        enableSetNeedsDisplay = true
        isPaused = true
        delegate = self
        concealmentView.frame = bounds
        concealmentView.autoresizingMask = [.width, .height]
        concealmentView.wantsLayer = true
        concealmentView.layer?.backgroundColor = transparent ? NSColor.clear.cgColor
            : NSColor(calibratedWhite: 0.025, alpha: 1).cgColor
        addSubview(concealmentView)
    }

    required init(coder: NSCoder) { fatalError("Use init(frame:)") }

    deinit { NotificationCenter.default.removeObserver(self) }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        (layer as? CAMetalLayer)?.maximumDrawableCount = 2
        if transparent { layer?.isOpaque = false }
        NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification,
                                                  object: nil)
        if let window {
            NotificationCenter.default.addObserver(self, selector: #selector(occlusionChanged),
                                                   name: NSWindow.didChangeOcclusionStateNotification,
                                                   object: window)
        }
        if currentPixelBuffer != nil {
            setNeedsDisplay(bounds)
            scheduleDrawableRetry()
        }
    }

    @objc private func occlusionChanged() {
        if currentPixelBuffer != nil {
            setNeedsDisplay(bounds)
            scheduleDrawableRetry()
        }
    }

    func present(_ pixelBuffer: CVPixelBuffer, stamp: FrameStamp? = nil, geometry: CaptureGeometry? = nil) {
        precondition(Thread.isMainThread)
        // A frame replaced before any draw never reaches the screen.
        if let pendingStamp { pendingStamp.recorder.recordNotPresented(pendingStamp) }
        pendingStamp = stamp
        frameSequence += 1
        presentRetries = 0
        drawableRetryTask?.cancel()
        drawableRetryTask = nil
        drawableRetryDelayMilliseconds = 16
        currentPixelBuffer = pixelBuffer
        // A pending frame does not replace the frame actually on screen. Keep its
        // mapping until a newer presentation succeeds; clear/viewport changes revoke it.
        pendingGeometry = geometry
        // Draw now instead of waiting for the next display cycle; the deferred
        // path showed about two refreshes of avoidable frame age.
        draw()
        // If no drawable was available, keep the frame pending for AppKit's next
        // display pass. Identical capture frames may all be skipped from here on.
        if pendingStamp != nil {
            setNeedsDisplay(bounds)
            scheduleDrawableRetry()
        }
    }

    /// Cover the old drawable even when no new drawable is available. Keeping the
    /// Metal layer visible lets it obtain drawables while the cover conceals it.
    func clear() {
        precondition(Thread.isMainThread)
        currentPixelBuffer = nil
        presentedGeometry = nil
        drawnPixelSize = nil
        lastPresentedSequence = -1
        pendingGeometry = nil
        if let pendingStamp { pendingStamp.recorder.recordNotPresented(pendingStamp) }
        pendingStamp = nil
        frameSequence += 1
        drawableRetryTask?.cancel()
        drawableRetryTask = nil
        visibilityGeneration = UUID()
        concealmentView.isHidden = false
        setNeedsDisplay(bounds)
    }

    private func retryPresent(_ stamp: FrameStamp, sequence: Int) {
        guard sequence == frameSequence, pendingStamp == nil,
              currentPixelBuffer != nil else {
            stamp.recorder.recordNotPresented(stamp)
            return
        }
        presentRetries += 1
        pendingStamp = stamp
        if presentRetries <= Self.fastPresentRetries { setNeedsDisplay(bounds) }
        scheduleDrawableRetry()
    }

    /// A drawable can be unavailable while the panel is covered or still opening.
    /// Identical capture frames are skipped, so this frame must retry on its own.
    private func scheduleDrawableRetry() {
        guard pendingStamp != nil, drawableRetryTask == nil else { return }
        let sequence = frameSequence
        let delay = drawableRetryDelayMilliseconds
        drawableRetryDelayMilliseconds = min(delay * 2, 1_000)
        drawableRetryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(delay))
            guard let self else { return }
            self.drawableRetryTask = nil
            guard self.frameSequence == sequence, self.pendingStamp != nil else { return }
            self.draw()
            self.scheduleDrawableRetry()
        }
    }

    /// A changed viewport must reach the screen before input uses its mapping.
    func prepareForLayoutChange() { invalidatePresentedMapping() }

    private func invalidatePresentedMapping() {
        visibilityGeneration = UUID()
        presentedGeometry = nil
        drawnPixelSize = nil
        lastPresentedSequence = -1
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        invalidatePresentedMapping()
        setNeedsDisplay(bounds)
    }

    func draw(in view: MTKView) {
        guard window?.occlusionState.contains(.visible) == true else { return }
        guard let drawable = currentDrawable,
              let pass = currentRenderPassDescriptor,
              let buffer = commandQueue.makeCommandBuffer(),
              let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        // Without a usable frame, still present the cleared pass. Returning early
        // would leave the previous source's last image on screen.
        guard let pixelBuffer = currentPixelBuffer,
              CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_32BGRA,
              let unmanagedSurface = CVPixelBufferGetIOSurface(pixelBuffer) else {
            encoder.endEncoding()
            buffer.present(drawable)
            buffer.commit()
            return
        }

        let sourceWidth = CVPixelBufferGetWidth(pixelBuffer)
        let sourceHeight = CVPixelBufferGetHeight(pixelBuffer)
        let textureDescriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: sourceWidth, height: sourceHeight,
            mipmapped: false)
        textureDescriptor.usage = [.shaderRead]
        guard let texture = device?.makeTexture(
            descriptor: textureDescriptor,
            iosurface: unmanagedSurface.takeUnretainedValue(), plane: 0) else {
            encoder.endEncoding()
            buffer.present(drawable)
            buffer.commit()
            return
        }

        let dw = Double(drawableSize.width)
        let dh = Double(drawableSize.height)
        let sw = Double(sourceWidth)
        let sh = Double(sourceHeight)
        let scale: Double
        switch contentMode {
        case .fit: scale = min(dw / sw, dh / sh)
        case .fill: scale = max(dw / sw, dh / sh)
        case .nativeScale, .selectedRegion: scale = 1
        }
        let viewport = MTLViewport(originX: (dw - sw * scale) / 2,
                                   originY: (dh - sh * scale) / 2,
                                   width: sw * scale, height: sh * scale,
                                   znear: 0, zfar: 1)
        encoder.setViewport(viewport)
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(texture, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
        let geometry = pendingGeometry
        let pixels = CGSize(width: sourceWidth, height: sourceHeight)
        let stamp = pendingStamp
        pendingStamp = nil
        let generation = visibilityGeneration
        let armed = onNextPresented != nil
        let sequence = frameSequence
        let drawIndex = stamp?.beginDraw()
        drawable.addPresentedHandler { [weak self] drawable in
            let presentedTime = drawable.presentedTime
            if let stamp { stamp.recorder.recordPresented(stamp, presentedTime: presentedTime, draw: drawIndex) }
            if presentedTime == 0 {
                if let stamp {
                    Task { @MainActor [weak self] in self?.retryPresent(stamp, sequence: sequence) }
                }
                return
            }
            guard presentedTime > 0 else { return }
            Task { @MainActor [weak self] in
                guard let self, self.visibilityGeneration == generation,
                      self.currentPixelBuffer != nil, sequence >= self.lastPresentedSequence else { return }
                self.lastPresentedSequence = sequence
                self.presentedGeometry = geometry
                self.drawnPixelSize = pixels
                self.concealmentView.isHidden = true
                if armed, let reveal = self.onNextPresented {
                    self.onNextPresented = nil
                    reveal(presentedTime)
                }
            }
        }
        buffer.present(drawable)
        buffer.commit()
    }

    enum RendererError: Error {
        case metalUnavailable
        case shaderUnavailable
    }

    fileprivate static let shader = """
    #include <metal_stdlib>
    using namespace metal;
    struct DropyVertex { float4 position [[position]]; float2 uv; };
    vertex DropyVertex dropyVertex(uint i [[vertex_id]]) {
        const float2 positions[4] = { {-1, 1}, {1, 1}, {-1, -1}, {1, -1} };
        const float2 uvs[4] = { {0, 0}, {1, 0}, {0, 1}, {1, 1} };
        return {float4(positions[i], 0, 1), uvs[i]};
    }
    fragment float4 dropyFragment(DropyVertex in [[stage_in]],
                                  texture2d<float> image [[texture(0)]]) {
        constexpr sampler sampleFilter(coord::normalized, address::clamp_to_edge,
                                       filter::linear);
        return image.sample(sampleFilter, in.uv);
    }
    """
}

/// What every frame view draws with. Compiling the shader takes tens of milliseconds, so it happens once, not on
/// every opening. All three are safe to share between threads.
struct FrameDrawing: @unchecked Sendable {
    let device: MTLDevice
    let queue: MTLCommandQueue
    let pipeline: MTLRenderPipelineState

    static let shared = Result { try FrameDrawing() }

    private init() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw MetalFrameView.RendererError.metalUnavailable
        }
        let library = try device.makeLibrary(source: MetalFrameView.shader, options: nil)
        guard let vertex = library.makeFunction(name: "dropyVertex"),
              let fragment = library.makeFunction(name: "dropyFragment") else {
            throw MetalFrameView.RendererError.shaderUnavailable
        }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        self.device = device
        self.queue = queue
        pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
    }
}
