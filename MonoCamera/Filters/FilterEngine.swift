import CoreImage
import CoreImage.CIFilterBuiltins
import CoreGraphics
import Foundation
import Metal
import ImageIO
import UniformTypeIdentifiers
#if os(iOS)
import os
#endif

final class FilterEngine: @unchecked Sendable {
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    let context: CIContext
    private let device: MTLDevice
    var supportsGrain: Bool { (try? FilmGrainFilter.prepare(device: device)) != nil }
    private let cubeLock = NSLock()
    private var cachedParameters: FilterParameters?
    private var cachedCube: Data?
    private let lutStore: CubeLUTStore
    private let lutLock = NSLock()
    private var cachedLUT: (id: String, data: Data)?

    init(metalDevice: MTLDevice, lutStore: CubeLUTStore = CubeLUTStore()) {
        self.device = metalDevice
        self.lutStore = lutStore
        context = CIContext(mtlDevice: metalDevice, options: [
            .workingColorSpace: colorSpace,
            .outputColorSpace: colorSpace,
            .cacheIntermediates: false
        ])
    }

    // The renderer retains a snapshot, so an export using a different profile cannot
    // evict the data that the next viewfinder frame needs.
    struct PreviewTone: Sendable {
        let parameters: FilterParameters
        fileprivate let lut: Data?
        fileprivate let cube: Data?
    }

    func preparePreview(_ parameters: FilterParameters) -> PreviewTone {
        let lut = parameters.lut.flatMap { $0.amount > 0 ? try? lookupData(for: $0.reference) : nil }
        let cube = parameters.hasLevels && !parameters.usesColorLUT ? cubeData(for: parameters) : nil
        return PreviewTone(parameters: parameters, lut: lut, cube: cube)
    }

    func previewTone(to image: CIImage, prepared: PreviewTone) -> CIImage {
        let parameters = prepared.parameters
        let source = prepared.lut.flatMap {
            try? applyExternalLUT(to: image, adjustment: parameters.lut, data: $0)
        } ?? image
        return parameters.usesColorLUT ? source :
            applyMonochrome(to: source, parameters: parameters, cube: prepared.cube)
    }

    func apply(_ image: CIImage, parameters: FilterParameters, compare: Bool = false,
               includesGrain: Bool = true, grainSeed: UInt32 = 713_021) -> CIImage {
        if compare { return image }
        let toned = previewTone(to: image, parameters: parameters)
        guard includesGrain else { return toned }
        return previewGrain(to: toned, parameters: parameters, seed: grainSeed)
    }

    func previewTone(to image: CIImage, parameters: FilterParameters) -> CIImage {
        previewTone(to: image, prepared: preparePreview(parameters))
    }

    func previewGrain(to image: CIImage, parameters: FilterParameters, seed: UInt32 = 713_021) -> CIImage {
        guard !parameters.usesColorLUT, parameters.grain.safeStrength > 0, supportsGrain else { return image }
        return (try? FilmGrainFilter.apply(to: image, settings: parameters.grain, seed: seed)) ?? image
    }

    private func applyProfileTone(to image: CIImage, parameters: FilterParameters) -> CIImage {
        // The existing film grain and profile tone stages are designed for monochrome pixels.
        parameters.usesColorLUT ? image : applyMonochrome(to: image, parameters: parameters)
    }

    private func applyExternalLUT(to image: CIImage, adjustment: LUTAdjustment?, data: Data? = nil) throws -> CIImage {
        guard let adjustment, adjustment.amount > 0 else { return image }
        let reference = adjustment.reference
        let filter = CIFilter.colorCube() // Both the working space and the imported LUT use sRGB.
        filter.inputImage = image
        filter.cubeDimension = Float(reference.dimension)
        filter.cubeData = try data ?? lookupData(for: reference)
        guard let transformed = filter.outputImage else { throw CubeLUTError.unavailable }
        if adjustment.amount == 1 { return transformed }
        let mix = CIFilter.mix()
        mix.inputImage = transformed
        mix.backgroundImage = image
        mix.amount = adjustment.amount
        guard let result = mix.outputImage else { throw CubeLUTError.unavailable }
        return result
    }

    private func lookupData(for reference: CubeLUTReference) throws -> Data {
        lutLock.lock()
        defer { lutLock.unlock() }
        if let cachedLUT, cachedLUT.id == reference.id { return cachedLUT.data }
        let data = try lutStore.load(reference)
        cachedLUT = (reference.id, data)
        return data
    }

    private func applyMonochrome(to image: CIImage, parameters: FilterParameters, cube: Data? = nil) -> CIImage {
        let monochrome: CIImage
        if parameters.hasLevels {
            monochrome = image.applyingFilter("CIColorCube", parameters: [
                "inputCubeDimension": 32,
                "inputCubeData": cube ?? cubeData(for: parameters)
            ])
        } else {
            let weights = parameters.normalizedWeights
            monochrome = image.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: CGFloat(weights.x), y: CGFloat(weights.y), z: CGFloat(weights.z), w: 0),
                "inputGVector": CIVector(x: CGFloat(weights.x), y: CGFloat(weights.y), z: CGFloat(weights.z), w: 0),
                "inputBVector": CIVector(x: CGFloat(weights.x), y: CGFloat(weights.y), z: CGFloat(weights.z), w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1)
            ])
        }
        // UI contrast -100...100 maps linearly to Core Image contrast 0...2.
        return monochrome.applyingFilter("CIColorControls", parameters: [
            kCIInputContrastKey: 1 + parameters.safeContrast / 100
        ])
    }

    private func cubeData(for parameters: FilterParameters) -> Data {
        var parameters = parameters
        parameters.grain = .initial
        parameters.lut = nil
        parameters.contrast = 0
        cubeLock.lock()
        if cachedParameters == parameters, let cachedCube {
            cubeLock.unlock()
            return cachedCube
        }
        cubeLock.unlock()
        let dimension = 32
        let weights = parameters.normalizedWeights
        let redCurve = parameters.redLevels.transfer
        let greenCurve = parameters.greenLevels.transfer
        let blueCurve = parameters.blueLevels.transfer
        let masterCurve = parameters.masterLevels.transfer
        let denominator = Float(dimension - 1)
        let reds = (0..<dimension).map { redCurve.map(Float($0) / denominator) }
        let greens = (0..<dimension).map { greenCurve.map(Float($0) / denominator) }
        let blues = (0..<dimension).map { blueCurve.map(Float($0) / denominator) }
        var data = Data(count: dimension * dimension * dimension * MemoryLayout<SIMD4<Float>>.stride)
        data.withUnsafeMutableBytes { bytes in
            let values = bytes.bindMemory(to: SIMD4<Float>.self)
            var index = 0
            for blue in blues {
                for green in greens {
                    for red in reds {
                        let luminance = red * weights.x + green * weights.y + blue * weights.z
                        let output = masterCurve.map(luminance)
                        values[index] = SIMD4(output, output, output, 1)
                        index += 1
                    }
                }
            }
        }
        cubeLock.lock()
        defer { cubeLock.unlock() }
        cachedParameters = parameters
        cachedCube = data
        return data
    }

    func exportTone(parameters: FilterParameters, dimension: Int = 33) throws -> Data {
        guard CubeLUT.dimensions.contains(dimension) else { throw CubeLUTError.exportFailed }
        // One row per blue slice, with red varying fastest within each green row.
        let width = dimension * dimension
        let rowBytes = width * 4 * MemoryLayout<Float>.size
        let scale = Float(dimension - 1)
        var samples: [Float] = []
        samples.reserveCapacity(width * dimension * 4)
        for blue in 0..<dimension {
            for green in 0..<dimension {
                for red in 0..<dimension {
                    samples.append(contentsOf: [Float(red) / scale, Float(green) / scale, Float(blue) / scale, 1])
                }
            }
        }
        let image = CIImage(bitmapData: samples.withUnsafeBufferPointer { Data(buffer: $0) },
                            bytesPerRow: rowBytes, size: CGSize(width: width, height: dimension),
                            format: .RGBAf, colorSpace: colorSpace)
        let source = try applyExternalLUT(to: image, adjustment: parameters.lut)
        let toned = applyProfileTone(to: source, parameters: parameters)
        var rgba = [Float](repeating: .nan, count: samples.count)
        rgba.withUnsafeMutableBytes { buffer in
            context.render(toned, toBitmap: buffer.baseAddress!, rowBytes: rowBytes,
                           bounds: image.extent, format: .RGBAf, colorSpace: colorSpace)
        }
        return try CubeLUT.encode(dimension: dimension, rgba: rgba)
    }

    func jpeg(from data: Data, parameters: FilterParameters, grainSeed: UInt32 = 713_021,
              firstExposure: Data? = nil, exposureSettings: DoubleExposureSettings? = nil) throws -> Data {
        let mixesExposures = firstExposure != nil && exposureSettings != nil
        guard let image = CIImage(data: data, options: [.applyOrientationProperty: !mixesExposures]) else {
            throw CameraError.invalidPhoto
        }
        // An enabled effect must never silently disappear from a saved photograph.
        let source: CIImage
        if let firstExposure, let exposureSettings {
            source = try DoubleExposureCompositor.composeForExport(first: firstExposure, second: image,
                                                                   settings: exposureSettings)
        } else { source = image }
        return try jpeg(from: source, parameters: parameters, grainSeed: grainSeed,
                        properties: image.properties)
    }

    func jpeg(from source: CIImage, parameters: FilterParameters, grainSeed: UInt32,
              properties: [String: Any] = [:]) throws -> Data {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output as CFMutableData,
                                                                 UTType.jpeg.identifier as CFString, 1, nil) else {
            throw CameraError.photoProcessingFailed
        }
        let wide = max(source.extent.width, source.extent.height) > 16_384
        try encodeJPEG(source, parameters: parameters, grainSeed: grainSeed, properties: properties,
                       destination: destination, budget: wide ? ScanExportBudget() : nil)
        return output as Data
    }

    // The caller owns the temporary file, including cleanup after PhotoKit finishes.
    func writeScanJPEG(_ image: SlitScanImage, parameters: FilterParameters, grainSeed: UInt32,
                       to url: URL, budget: ScanExportBudget = ScanExportBudget()) throws {
        try budget.check()
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString,
                                                               1, nil) else { throw CameraError.saveFailed }
        try encodeJPEG(image.image(), parameters: parameters, grainSeed: grainSeed, properties: [:],
                       destination: destination, budget: budget)
    }

    private func encodeJPEG(_ source: CIImage, parameters: FilterParameters, grainSeed: UInt32,
                            properties: [String: Any], destination: CGImageDestination,
                            budget: ScanExportBudget?) throws {
        if !parameters.usesColorLUT && parameters.grain.safeStrength > 0 && !supportsGrain {
            throw CameraError.photoProcessingFailed
        }
        let filtered = try applyExternalLUT(to: source, adjustment: parameters.lut)
        let toned = applyProfileTone(to: filtered, parameters: parameters)
        let renderContext: CIContext
        if budget != nil {
            // Keep the export's cache and its memory limit independent of the live viewfinder.
            var options: [CIContextOption: Any] = [
                .cacheIntermediates: false, .workingColorSpace: colorSpace, .outputColorSpace: colorSpace
            ]
            if #available(iOS 17, macOS 14, *) { options[.memoryTarget] = 32 }
            renderContext = CIContext(mtlDevice: device, options: options)
        } else {
            renderContext = context
        }
        let result = parameters.usesColorLUT ? toned :
            try FilmGrainFilter.apply(to: toned, settings: parameters.grain, seed: grainSeed,
                                      scan: budget.map { _ in (renderContext, device) },
                                      checkMemory: { try budget?.check() })
        let cgImage: CGImage?
        if let budget {
            cgImage = try JPEGStripSource(context: renderContext, image: result, colorSpace: colorSpace,
                                          budget: budget).makeImage()
        } else {
            cgImage = context.createCGImage(result, from: result.extent, format: .RGBA8, colorSpace: colorSpace)
        }
        guard let cgImage else { throw CameraError.photoProcessingFailed }
        var properties = properties
        properties[kCGImagePropertyOrientation as String] = 1
        properties[kCGImageDestinationLossyCompressionQuality as String] = 0.94
        try budget?.check()
        CGImageDestinationAddImage(destination, cgImage, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw CameraError.photoProcessingFailed }
    }
}

// Check remaining process headroom again between tiles. This is a conservative margin,
// not a guarantee: the camera and other renderers may allocate memory concurrently.
struct ScanExportBudget {
    var available: () -> Int? = {
        #if os(iOS) && !targetEnvironment(simulator)
        return os_proc_available_memory()
        #else
        return nil
        #endif
    }

    func check() throws {
        // Leave headroom for another tile, row staging, the encoder and camera.
        // This is the remaining margin, not a cap on the overall footprint.
        if let bytes = available(), bytes < 96 * 1024 * 1024 { throw CameraError.slitLowMemory }
    }
}

// ImageIO may request the entire raster at once from a callback provider.
// Give it a direct, read-only mapping of a completed file instead of a heap copy.
private final class JPEGStripSource {
    let context: CIContext
    let image: CIImage
    let colorSpace: CGColorSpace
    let width: Int
    let height: Int
    var stride: Int { width * 4 }

    private let budget: ScanExportBudget
    private var band = Data()

    init(context: CIContext, image: CIImage, colorSpace: CGColorSpace, budget: ScanExportBudget) {
        self.budget = budget
        self.context = context
        self.image = image
        self.colorSpace = colorSpace
        width = Int(image.extent.width)
        height = Int(image.extent.height)
    }

    func makeImage() throws -> CGImage? {
        let bandRows = min(256, max(1, 8 * 1024 * 1024 / stride))
        let pixels: NSData
        if height <= bandRows {
            try renderBand(start: 0, rows: height)
            pixels = band as NSData
        } else {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".rgba")
            defer { try? FileManager.default.removeItem(at: file) }
            try Data().write(to: file, options: .withoutOverwriting)
            let handle = try FileHandle(forWritingTo: file)
            do {
                for start in Swift.stride(from: 0, to: height, by: bandRows) {
                    try renderBand(start: start, rows: min(bandRows, height - start))
                    try handle.write(contentsOf: band)
                }
                try handle.close()
            } catch {
                try? handle.close()
                throw error
            }
            band = Data()
            pixels = try NSData(contentsOf: file, options: .alwaysMapped)
        }
        guard pixels.length == stride * height, let provider = CGDataProvider(data: pixels) else {
            throw CameraError.photoProcessingFailed
        }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: stride, space: colorSpace,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    private func renderBand(start: Int, rows: Int) throws {
        try budget.check()
        let rowBytes = stride
        if band.count != rows * rowBytes { band = Data(count: rows * rowBytes) }
        for x in Swift.stride(from: 0, to: width, by: 2048) {
            try autoreleasepool {
                try budget.check()
                let columns = min(2048, width - x)
                let bounds = CGRect(x: x, y: height - start - rows, width: columns, height: rows)
                    .offsetBy(dx: image.extent.minX, dy: image.extent.minY)
                var tile = Data(count: columns * 4 * rows)
                try tile.withUnsafeMutableBytes { raw in
                    let target = CIRenderDestination(bitmapData: raw.baseAddress!, width: columns, height: rows,
                                                     bytesPerRow: columns * 4, format: .RGBA8)
                    target.colorSpace = colorSpace
                    target.isFlipped = true
                    let task = try context.startTask(toRender: image, from: bounds, to: target, at: .zero)
                    _ = try task.waitUntilCompleted()
                    band.withUnsafeMutableBytes { output in
                        for row in 0..<rows {
                            output.baseAddress!.advanced(by: row * rowBytes + x * 4)
                                .copyMemory(from: raw.baseAddress!.advanced(by: row * columns * 4), byteCount: columns * 4)
                        }
                    }
                }
            }
        }
    }
}
