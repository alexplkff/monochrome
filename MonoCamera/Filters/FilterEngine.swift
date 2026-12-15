import CoreImage
import CoreImage.CIFilterBuiltins
import CoreGraphics
import Foundation
import Metal
import ImageIO
import UniformTypeIdentifiers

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
        if !parameters.usesColorLUT && parameters.grain.safeStrength > 0 && !supportsGrain {
            throw CameraError.photoProcessingFailed
        }
        let filtered = try applyExternalLUT(to: source, adjustment: parameters.lut)
        let toned = applyProfileTone(to: filtered, parameters: parameters)
        let result = parameters.usesColorLUT ? toned :
            try FilmGrainFilter.apply(to: toned, settings: parameters.grain, seed: grainSeed)
        var properties = properties
        // Pixel orientation has already been applied, so the output metadata must say upright.
        properties[kCGImagePropertyOrientation as String] = 1
        let cgImage: CGImage?
        // Grain needs statistics from the entire frame. Avoid repeating that pass for each strip.
        if result.extent.width > 16_384, result.extent.origin == .zero,
           parameters.usesColorLUT || parameters.grain.safeStrength == 0 {
            cgImage = JPEGStripSource(context: context, image: result, colorSpace: colorSpace).makeImage()
        } else {
            cgImage = context.createCGImage(result, from: result.extent, format: .RGBA8, colorSpace: colorSpace)
        }
        guard let cgImage else { throw CameraError.photoProcessingFailed }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output as CFMutableData,
                                                                 UTType.jpeg.identifier as CFString, 1, nil) else {
            throw CameraError.photoProcessingFailed
        }
        properties[kCGImageDestinationLossyCompressionQuality as String] = 0.94
        CGImageDestinationAddImage(destination, cgImage, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw CameraError.photoProcessingFailed }
        return output as Data
    }
}

// ImageIO can request arbitrary byte ranges. Render only the corresponding rows,
// in bounded strips, keeping Core Image's lower-left origin out of the JPEG.
private final class JPEGStripSource {
    let context: CIContext
    let image: CIImage
    let colorSpace: CGColorSpace
    let width: Int
    let height: Int
    var stride: Int { width * 4 }

    init(context: CIContext, image: CIImage, colorSpace: CGColorSpace) {
        self.context = context
        self.image = image
        self.colorSpace = colorSpace
        width = Int(image.extent.width)
        height = Int(image.extent.height)
    }

    func makeImage() -> CGImage? {
        var callbacks = CGDataProviderDirectCallbacks(version: 0, getBytePointer: nil, releaseBytePointer: nil,
            getBytesAtPosition: { info, output, position, count in
                guard let info else { return 0 }
                let source = Unmanaged<JPEGStripSource>.fromOpaque(info).takeUnretainedValue()
                return source.read(into: output, position: Int(position), count: count)
            }, releaseInfo: { info in
                if let info { Unmanaged<JPEGStripSource>.fromOpaque(info).release() }
            })
        let retained = Unmanaged.passRetained(self)
        guard let provider = CGDataProvider(directInfo: retained.toOpaque(), size: off_t(stride * height),
                                            callbacks: &callbacks) else {
            retained.release()
            return nil
        }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: stride, space: colorSpace,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    private func read(into output: UnsafeMutableRawPointer, position: Int, count: Int) -> Int {
        guard position >= 0, position < height * stride else { return 0 }
        let length = min(count, height * stride - position)
        var offset = 0
        while offset < length {
            let row = (position + offset) / stride
            let skip = (position + offset) % stride
            let rows = min(32, max(1, (length - offset + skip) / stride))
            let bounds = CGRect(x: 0, y: height - row - rows, width: width, height: rows)
            let bytes = min(length - offset, rows * stride - skip)
            autoreleasepool {
                let dst = output.advanced(by: offset)
                if skip == 0 && bytes == rows * stride {
                    context.render(image, toBitmap: dst, rowBytes: stride, bounds: bounds,
                                   format: .RGBA8, colorSpace: colorSpace)
                } else {
                    var buffer = Data(count: rows * stride)
                    buffer.withUnsafeMutableBytes { raw in
                        context.render(image, toBitmap: raw.baseAddress!, rowBytes: stride, bounds: bounds,
                                       format: .RGBA8, colorSpace: colorSpace)
                        dst.copyMemory(from: raw.baseAddress!.advanced(by: skip), byteCount: bytes)
                    }
                }
            }
            offset += bytes
        }
        return length
    }
}
