import CoreImage
import Foundation
import Metal

// Stateless GPU grain, tonal statistics, and compensation passes. Size is measured
// relative to the whole frame. The same pipeline serves preview and export.
enum FilmGrainFilter {
    static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    static func releaseBuffers() {
        FilmGrainKernel.releaseBuffers()
    }

    static func prepare(device: MTLDevice) throws {
        _ = try FilmGrainKernel.pipeline(for: device)
    }

    static func apply(to image: CIImage, settings: GrainSettings, seed: UInt32,
                      scan: (context: CIContext, device: MTLDevice)? = nil,
                      checkMemory: () throws -> Void = {}) throws -> CIImage {
        guard settings.safeStrength > 0 else { return image }
        guard let encoded = image.matchedFromWorkingSpace(to: colorSpace) else {
            throw CameraError.photoProcessingFailed
        }
        var arguments: [String: Any] = [
            "frame": CIVector(cgRect: image.extent),
            "iso": NSNumber(value: settings.safeISO),
            "strength": NSNumber(value: settings.safeStrength / 100),
            "brand": NSNumber(value: settings.brand.index),
            "seed": NSNumber(value: seed & 0x00FF_FFFF)
        ]
        if let scan {
            arguments["means"] = try FilmGrainKernel.scanMeans(image: encoded, context: scan.context, device: scan.device,
                                                               arguments: arguments, checkMemory: checkMemory)
        }
        let result = try FilmGrainKernel.apply(withExtent: image.extent, inputs: [encoded], arguments: arguments)
        guard let matched = result.matchedToWorkingSpace(from: colorSpace) else {
            throw CameraError.photoProcessingFailed
        }
        return matched
    }
}

private final class FilmGrainKernel: CIImageProcessorKernel {
    struct Pipelines {
        let grain: MTLComputePipelineState
        let reduce: MTLComputePipelineState
        let correct: MTLComputePipelineState
    }
    private static let pipelineLock = NSLock()
    nonisolated(unsafe) private static var pipelines: [UInt64: Pipelines] = [:]

    static func pipeline(for device: MTLDevice) throws -> Pipelines {
        pipelineLock.lock()
        defer { pipelineLock.unlock() }
        if let pipeline = pipelines[device.registryID] { return pipeline }
        #if SWIFT_PACKAGE
        // Command-line SwiftPM tests use the very same Metal source as the app.
        guard let url = Bundle.module.url(forResource: "FilmGrain", withExtension: "metal") else {
            throw CameraError.photoProcessingFailed
        }
        let library = try device.makeLibrary(source: String(contentsOf: url, encoding: .utf8), options: nil)
        #else
        guard let library = device.makeDefaultLibrary() else { throw CameraError.photoProcessingFailed }
        #endif
        func make(_ name: String) throws -> MTLComputePipelineState {
            guard let function = library.makeFunction(name: name) else { throw CameraError.photoProcessingFailed }
            return try device.makeComputePipelineState(function: function)
        }
        let pipeline = try Pipelines(grain: make("filmGrain"), reduce: make("grainMeans"), correct: make("correctGrain"))
        pipelines[device.registryID] = pipeline
        return pipeline
    }

    private struct Scratch: @unchecked Sendable {
        let texture: MTLTexture
        let statistics: MTLBuffer
        let means: MTLBuffer
    }
    private static let scratchLock = NSLock()
    nonisolated(unsafe) private static var spare: Scratch?

    static func releaseBuffers() {
        scratchLock.lock()
        spare = nil
        scratchLock.unlock()
    }

    private static func takeBuffers(device: MTLDevice, width: Int, height: Int, groupCount: Int,
                                    readback: Bool) throws -> Scratch {
        scratchLock.lock()
        if !readback, let available = spare, available.texture.device === device,
           available.texture.width == width, available.texture.height == height {
            spare = nil
            scratchLock.unlock()
            return available
        }
        scratchLock.unlock()
        // The intermediate only needs luminance; avoid three unused 16-bit channels
        // (about 147 MB at 24 MP). Original alpha is read again in the final pass.
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r16Float,
                                                                  width: width, height: height,
                                                                  mipmapped: false)
        descriptor.storageMode = .private
        descriptor.usage = [.shaderRead, .shaderWrite]
        guard let intermediate = device.makeTexture(descriptor: descriptor),
              let statistics = device.makeBuffer(length: groupCount * 16 * MemoryLayout<SIMD2<Int32>>.stride,
                                                        options: readback ? .storageModeShared : .storageModePrivate),
              let means = device.makeBuffer(length: 16 * MemoryLayout<Float>.stride,
                                                   options: .storageModePrivate) else {
            throw CameraError.photoProcessingFailed
        }
        return Scratch(texture: intermediate, statistics: statistics, means: means)
    }

    override class var outputFormat: CIFormat { .RGBAh }
    override class var synchronizeInputs: Bool { false }
    override class func formatForInput(at inputIndex: Int32) -> CIFormat { .RGBAh }
    override class func roi(forInput inputIndex: Int32, arguments: [String: Any]?, outputRect: CGRect) -> CGRect {
        // A scan has already measured its full frame. Only the requested pixels are needed now.
        if arguments?["means"] != nil { return outputRect }
        return (arguments?["frame"] as? CIVector)?.cgRectValue ?? outputRect
    }

    override class func process(with inputs: [CIImageProcessorInput]?, arguments: [String: Any]?,
                                output: CIImageProcessorOutput) throws {
        guard let input = inputs?.first, let source = input.metalTexture,
              let destination = output.metalTexture, let buffer = output.metalCommandBuffer else {
            throw CameraError.photoProcessingFailed
        }
        _ = try encode(source: source, region: input.region, destination: destination, output: output.region,
                       buffer: buffer, arguments: arguments)
    }

    // Measure disjoint tiles using the same encoded pixels, absolute coordinates and seed as
    // the final pass. Add integer sums and counts, never average per-tile means.
    static func scanMeans(image: CIImage, context: CIContext, device: MTLDevice, arguments: [String: Any],
                          checkMemory: () throws -> Void) throws -> Data {
        guard let queue = device.makeCommandQueue() else {
            throw CameraError.photoProcessingFailed
        }
        var sums = [Int64](repeating: 0, count: 16)
        var counts = [Int64](repeating: 0, count: 16)
        let frame = image.extent
        for y in stride(from: Int(frame.minY), to: Int(frame.maxY), by: 512) {
            for x in stride(from: Int(frame.minX), to: Int(frame.maxX), by: 2048) {
                try autoreleasepool {
                    try checkMemory()
                    let rect = CGRect(x: x, y: y, width: 2048, height: 512).intersection(frame)
                    let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float,
                        width: Int(rect.width), height: Int(rect.height), mipmapped: false)
                    descriptor.storageMode = .private
                    descriptor.usage = [.shaderRead, .shaderWrite, .renderTarget]
                    guard let source = device.makeTexture(descriptor: descriptor),
                          let buffer = queue.makeCommandBuffer() else { throw CameraError.photoProcessingFailed }
                    let target = CIRenderDestination(mtlTexture: source, commandBuffer: buffer)
                    target.isFlipped = true
                    target.colorSpace = nil // Already matched to sRGB by the grain filter.
                    let task = try context.startTask(toRender: image, from: rect, to: target, at: .zero)
                    let stats = try encode(source: source, region: rect, destination: nil, output: rect,
                                           buffer: buffer, arguments: arguments)
                    buffer.commit()
                    buffer.waitUntilCompleted()
                    guard buffer.status == .completed else { throw CameraError.photoProcessingFailed }
                    _ = try task.waitUntilCompleted()
                    let count = stats.length / MemoryLayout<SIMD2<Int32>>.stride
                    let entries = stats.contents().bindMemory(to: SIMD2<Int32>.self, capacity: count)
                    for i in 0..<count {
                        sums[i % 16] += Int64(entries[i].x)
                        counts[i % 16] += Int64(entries[i].y)
                    }
                }
            }
        }
        let means = sums.indices.map { Float(sums[$0]) / Float(max(1, counts[$0])) / 65536 }
        return means.withUnsafeBytes { Data($0) }
    }

    private static func encode(source: MTLTexture, region: CGRect, destination: MTLTexture?, output: CGRect,
                                buffer: MTLCommandBuffer, arguments: [String: Any]?) throws -> MTLBuffer {
        guard let frame = arguments?["frame"] as? CIVector,
              let iso = arguments?["iso"] as? NSNumber,
              let strength = arguments?["strength"] as? NSNumber,
              let brand = arguments?["brand"] as? NSNumber,
              let seed = arguments?["seed"] as? NSNumber else {
            throw CameraError.photoProcessingFailed
        }
        let pipeline = try pipeline(for: buffer.device)
        let width = pipeline.grain.threadExecutionWidth
        let height = max(1, min(8, pipeline.grain.maxTotalThreadsPerThreadgroup / width))
        let columns = (source.width + width - 1) / width
        let rows = (source.height + height - 1) / height
        let groupCount = columns * rows
        let scratch = try takeBuffers(device: buffer.device, width: source.width, height: source.height,
                                      groupCount: groupCount, readback: destination == nil)
        let intermediate = scratch.texture
        let statistics = scratch.statistics
        let means = scratch.means
        // Never share writable buffers between in-flight command buffers or retain full photo sizes.
        if destination != nil, source.width * source.height <= 4_194_304 {
            buffer.addCompletedHandler { _ in
                scratchLock.lock()
                spare = scratch
                scratchLock.unlock()
            }
        }
        // Core Image regions start at the bottom left, Metal texture rows at the top.
        var uniforms = [
            SIMD4<Float>(Float(output.minX - region.minX),
                         Float(region.maxY - output.maxY),
                         Float(region.minX - frame.x), Float(frame.y + frame.w - region.maxY)),
            SIMD4<Float>(Float(min(frame.z, frame.w)), iso.floatValue, strength.floatValue, brand.floatValue),
            SIMD4<Float>(seed.floatValue, Float(columns), Float(groupCount), 0)
        ]
        guard let encoder = buffer.makeComputeCommandEncoder() else { throw CameraError.photoProcessingFailed }
        encoder.setComputePipelineState(pipeline.grain)
        encoder.setTexture(source, index: 0)
        encoder.setTexture(intermediate, index: 1)
        encoder.setBuffer(statistics, offset: 0, index: 1)
        uniforms.withUnsafeMutableBytes { bytes in
            encoder.setBytes(bytes.baseAddress!, length: bytes.count, index: 0)
        }
        // Full groups are required for the threadgroup statistics barriers at the image edges.
        encoder.dispatchThreadgroups(MTLSize(width: columns, height: rows, depth: 1),
                                      threadsPerThreadgroup: MTLSize(width: width, height: height, depth: 1))
        encoder.endEncoding()
        guard let destination else { return statistics }
        let globalMeans = arguments?["means"] as? Data
        if globalMeans == nil {
            guard let reduction = buffer.makeComputeCommandEncoder() else { throw CameraError.photoProcessingFailed }
            reduction.setComputePipelineState(pipeline.reduce)
            reduction.setBuffer(statistics, offset: 0, index: 0)
            reduction.setBuffer(means, offset: 0, index: 1)
            var count = UInt32(groupCount)
            reduction.setBytes(&count, length: MemoryLayout<UInt32>.stride, index: 2)
            reduction.dispatchThreadgroups(MTLSize(width: 16, height: 1, depth: 1),
                                            threadsPerThreadgroup: MTLSize(width: 256, height: 1, depth: 1))
            reduction.endEncoding()
        }
        guard let correction = buffer.makeComputeCommandEncoder() else { throw CameraError.photoProcessingFailed }
        correction.setComputePipelineState(pipeline.correct)
        correction.setTexture(source, index: 0)
        correction.setTexture(intermediate, index: 1)
        correction.setTexture(destination, index: 2)
        if let globalMeans {
            globalMeans.withUnsafeBytes { correction.setBytes($0.baseAddress!, length: $0.count, index: 1) }
        } else {
            correction.setBuffer(means, offset: 0, index: 1)
        }
        uniforms.withUnsafeMutableBytes { bytes in
            correction.setBytes(bytes.baseAddress!, length: bytes.count, index: 0)
        }
        correction.dispatchThreads(MTLSize(width: destination.width, height: destination.height, depth: 1),
                                     threadsPerThreadgroup: MTLSize(width: width, height: height, depth: 1))
        correction.endEncoding()
        return statistics
    }
}
