import CoreImage
import Metal
import QuartzCore

final class MetalPreviewRenderer: @unchecked Sendable {
    // The camera only replaces the buffer. Both views resolve the image on the
    // same serial render queue, and only after a drawable has been acquired.
    private final class Frame: @unchecked Sendable {
        let buffer: CVPixelBuffer
        lazy var image = DoubleExposureCompositor.portraitFrame(CIImage(cvPixelBuffer: buffer))

        init(buffer: CVPixelBuffer) { self.buffer = buffer }

        var portraitSize: CGSize {
            let width = CVPixelBufferGetWidth(buffer)
            let height = CVPixelBufferGetHeight(buffer)
            return CGSize(width: min(width, height), height: max(width, height))
        }
    }

    // Resolve the target on the main actor. Only Metal resources cross to the render queue.
    struct Target: @unchecked Sendable {
        let texture: MTLTexture
        let scale: CGFloat
        let present: (MTLCommandBuffer) -> Void

        init(drawable: CAMetalDrawable, scale: CGFloat) {
            self.texture = drawable.texture
            self.scale = scale
            self.present = { $0.present(drawable) }
        }

        init(texture: MTLTexture, scale: CGFloat, present: @escaping @Sendable (MTLCommandBuffer) -> Void) {
            self.texture = texture
            self.scale = scale
            self.present = present
        }
    }

    let device: MTLDevice
    let engine: FilterEngine
    private let commandQueue: MTLCommandQueue
    private let renderQueue = DispatchQueue(label: "monocamera.preview-render", qos: .userInteractive)
    private let availableDraws = DispatchSemaphore(value: 2)
    private let lock = NSLock()
    private var latestFrame: Frame?
    private let preparationQueue = DispatchQueue(label: "monocamera.preview-tone", qos: .userInitiated)
    private var revision: UInt64 = 0
    private var tone: FilterEngine.PreviewTone?
    private var showsGrain = false
    private var showsClipping = false
    private var exposure: DoubleExposurePreview?
    private var generation: UInt64 = 0

    init?(metalDevice: MTLDevice? = MTLCreateSystemDefaultDevice()) {
        guard let device = metalDevice, let queue = device.makeCommandQueue() else { return nil }
        self.device = device
        self.commandQueue = queue
        self.engine = FilterEngine(metalDevice: device)
        DispatchQueue.global(qos: .utility).async { [engine] in _ = engine.supportsGrain }
    }

    func submit(_ buffer: CVPixelBuffer) {
        let frame = Frame(buffer: buffer)
        lock.lock()
        latestFrame = frame // Replace any unrendered frame; never accumulate a queue.
        generation &+= 1
        lock.unlock()
    }

    func clear() {
        lock.lock()
        latestFrame = nil
        generation &+= 1
        lock.unlock()
    }

    var frameSize: CGSize? {
        lock.lock()
        defer { lock.unlock() }
        return latestFrame?.portraitSize
    }

    func update(parameters: FilterParameters, showsGrain: Bool = false, showsClipping: Bool = false,
                exposure: DoubleExposurePreview? = nil) {
        lock.lock()
        revision &+= 1
        let request = revision
        lock.unlock()
        preparationQueue.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let current = self.revision == request
            self.lock.unlock()
            guard current else { return }
            if showsGrain && parameters.grain.safeStrength > 0 { _ = self.engine.supportsGrain }
            let prepared = self.engine.preparePreview(parameters)
            self.lock.lock()
            defer { self.lock.unlock() }
            guard self.revision == request else { return }
            self.tone = prepared
            self.showsGrain = showsGrain
            self.showsClipping = showsClipping
            self.exposure = exposure
            self.generation &+= 1
        }
    }

    @MainActor
    func draw(after drawnGeneration: UInt64?, target: () -> Target?) -> UInt64? {
        lock.lock()
        let frame = latestFrame
        let prepared = tone
        let includesGrain = showsGrain
        let includesClipping = showsClipping
        let exposure = self.exposure
        let currentGeneration = generation
        lock.unlock()
        guard currentGeneration != drawnGeneration, let frame, let prepared,
              availableDraws.wait(timeout: .now()) == .success else { return nil }
        guard let target = target() else {
            availableDraws.signal()
            return nil
        }
        renderQueue.async { [self] in
            autoreleasepool {
                render(frame, prepared: prepared, includesGrain: includesGrain, includesClipping: includesClipping,
                       exposure: exposure, into: target)
            }
        }
        return currentGeneration
    }

    private func render(_ frame: Frame, prepared: FilterEngine.PreviewTone,
                        includesGrain: Bool, includesClipping: Bool,
                        exposure: DoubleExposurePreview?, into destination: Target) {
        guard let commandBuffer = commandQueue.makeCommandBuffer() else {
            availableDraws.signal()
            return
        }
        let size = CGSize(width: destination.texture.width, height: destination.texture.height)
        let video = frame.image
        let source = exposure.map {
            DoubleExposureCompositor.compose(first: $0.first, second: video, settings: $0.settings)
        } ?? video
        let tone = engine.previewTone(to: source, prepared: prepared)
        let filtered = includesGrain ? engine.previewGrain(to: tone, parameters: prepared.parameters) : tone
        let target = CGRect(origin: .zero, size: size)
        // Show the entire camera frame. Any unused area stays black instead of cropping the photo.
        let scale = min(target.width / filtered.extent.width, target.height / filtered.extent.height)
        let scaling = CGAffineTransform(scaleX: scale, y: scale)
        let scaled = filtered.transformed(by: scaling)
        let x = (target.width - scaled.extent.width) / 2 - scaled.extent.minX
        let y = (target.height - scaled.extent.height) / 2 - scaled.extent.minY
        let position = CGAffineTransform(translationX: x, y: y)
        let positioned = scaled.transformed(by: position)
        // Grain can introduce isolated dark or bright pixels. Diagnose the processed tone underneath it.
        let preview = includesClipping ? ViewfinderClipping.overlay(
            on: positioned, using: tone.transformed(by: scaling).transformed(by: position),
            stripeWidth: Float(2 * destination.scale)
        ) : positioned
        let background = CIImage(color: .black).cropped(to: target)
        let output = preview.composited(over: background)
        engine.context.render(output, to: destination.texture, commandBuffer: commandBuffer,
                              bounds: target, colorSpace: engine.colorSpace)
        commandBuffer.addCompletedHandler { [availableDraws] _ in
            withExtendedLifetime(frame) { _ = availableDraws.signal() }
        }
        destination.present(commandBuffer)
        commandBuffer.commit()
    }
}
