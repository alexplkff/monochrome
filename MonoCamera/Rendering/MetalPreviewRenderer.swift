import CoreImage
import MetalKit

final class MetalPreviewRenderer: @unchecked Sendable {
    private struct Frame: @unchecked Sendable {
        let buffer: CVPixelBuffer
        let image: CIImage

        init(buffer: CVPixelBuffer) {
            self.buffer = buffer
            // During camera reconfiguration, the video output can deliver a buffer before portrait rotation is applied.
            image = DoubleExposureCompositor.portraitFrame(CIImage(cvPixelBuffer: buffer))
        }
    }

    let device: MTLDevice
    let engine: FilterEngine
    private let commandQueue: MTLCommandQueue
    private let lock = NSLock()
    private var latestFrame: Frame?
    private var parameters: FilterParameters = .initialAA
    private var showsGrain = false
    private var showsClipping = false
    private var exposure: DoubleExposurePreview?
    private var generation: UInt64 = 0

    init?(metalDevice: MTLDevice? = MTLCreateSystemDefaultDevice()) {
        guard let device = metalDevice, let queue = device.makeCommandQueue() else { return nil }
        self.device = device
        self.commandQueue = queue
        self.engine = FilterEngine(metalDevice: device)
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
        return latestFrame?.image.extent.size
    }

    func update(parameters: FilterParameters, showsGrain: Bool = false, showsClipping: Bool = false,
                exposure: DoubleExposurePreview? = nil) {
        lock.lock()
        self.parameters = parameters
        self.showsGrain = showsGrain
        self.showsClipping = showsClipping
        self.exposure = exposure
        generation &+= 1
        lock.unlock()
    }

    @MainActor
    func draw(in view: MTKView, after drawnGeneration: UInt64?) -> UInt64? {
        lock.lock()
        let frame = latestFrame
        let settings = parameters
        let includesGrain = showsGrain
        let includesClipping = showsClipping
        let exposure = self.exposure
        let currentGeneration = generation
        lock.unlock()
        let size = view.drawableSize
        guard currentGeneration != drawnGeneration, size.width > 0, size.height > 0,
              let frame, let drawable = view.currentDrawable,
              let commandBuffer = commandQueue.makeCommandBuffer() else { return nil }

        let video = frame.image
        let source = exposure.map {
            DoubleExposureCompositor.compose(first: $0.first, second: video, settings: $0.settings)
        } ?? video
        let tone = engine.previewTone(to: source, parameters: settings)
        let filtered = includesGrain ? engine.previewGrain(to: tone, parameters: settings) : tone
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
            stripeWidth: Float(2 * view.contentScaleFactor)
        ) : positioned
        let background = CIImage(color: .black).cropped(to: target)
        let output = preview.composited(over: background)
        engine.context.render(output, to: drawable.texture, commandBuffer: commandBuffer,
                              bounds: target, colorSpace: engine.colorSpace)
        commandBuffer.addCompletedHandler { _ in _ = frame }
        commandBuffer.present(drawable)
        commandBuffer.commit()
        return currentGeneration
    }
}
