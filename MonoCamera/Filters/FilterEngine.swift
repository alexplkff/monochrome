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
    let supportsGrain: Bool
    private let cubeLock = NSLock()
    private var cachedParameters: FilterParameters?
    private var cachedCube: Data?
    private let lutStore: CubeLUTStore
    private let lutLock = NSLock()
    private var cachedLUT: (id: String, data: Data)?

    init(metalDevice: MTLDevice, lutStore: CubeLUTStore = CubeLUTStore()) {
        self.lutStore = lutStore
        context = CIContext(mtlDevice: metalDevice, options: [
            .workingColorSpace: colorSpace,
            .outputColorSpace: colorSpace,
            .cacheIntermediates: false
        ])
        do {
            try FilmGrainFilter.prepare(device: metalDevice)
            supportsGrain = true
        } catch {
            supportsGrain = false
            NSLog("Film grain pipeline failed: %@", String(describing: error))
        }
    }

    func apply(_ image: CIImage, parameters: FilterParameters, compare: Bool = false,
               includesGrain: Bool = true, grainSeed: UInt32 = 713_021) -> CIImage {
        if compare { return image }
        let toned = previewTone(to: image, parameters: parameters)
        guard includesGrain else { return toned }
        return previewGrain(to: toned, parameters: parameters, seed: grainSeed)
    }

    func previewTone(to image: CIImage, parameters: FilterParameters) -> CIImage {
        let source = (try? applyExternalLUT(to: image, adjustment: parameters.lut)) ?? image
        return applyProfileTone(to: source, parameters: parameters)
    }

    func previewGrain(to image: CIImage, parameters: FilterParameters, seed: UInt32 = 713_021) -> CIImage {
        guard !parameters.usesColorLUT, parameters.grain.safeStrength > 0, supportsGrain else { return image }
        return (try? FilmGrainFilter.apply(to: image, settings: parameters.grain, seed: seed)) ?? image
    }

    private func applyProfileTone(to image: CIImage, parameters: FilterParameters) -> CIImage {
        // The existing film grain and profile tone stages are designed for monochrome pixels.
        parameters.usesColorLUT ? image : applyMonochrome(to: image, parameters: parameters)
    }

    private func applyExternalLUT(to image: CIImage, adjustment: LUTAdjustment?) throws -> CIImage {
        guard let adjustment, adjustment.amount > 0 else { return image }
        let reference = adjustment.reference
        let filter = CIFilter.colorCube() // Both the working space and the imported LUT use sRGB.
        filter.inputImage = image
        filter.cubeDimension = Float(reference.dimension)
        filter.cubeData = try lookupData(for: reference)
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

    private func applyMonochrome(to image: CIImage, parameters: FilterParameters) -> CIImage {
        let monochrome: CIImage
        if parameters.hasLevels {
            monochrome = image.applyingFilter("CIColorCube", parameters: [
                "inputCubeDimension": 32,
                "inputCubeData": cubeData(for: parameters)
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
        defer { cubeLock.unlock() }
        if cachedParameters == parameters, let cachedCube { return cachedCube }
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
        var values = [Float]()
        values.reserveCapacity(dimension * dimension * dimension * 4)
        for blue in 0..<dimension {
            for green in 0..<dimension {
                for red in 0..<dimension {
                    let r = reds[red]
                    let g = greens[green]
                    let b = blues[blue]
                    let luminance = r * weights.x + g * weights.y + b * weights.z
                    let output = masterCurve.map(luminance)
                    values.append(contentsOf: [output, output, output, 1])
                }
            }
        }
        let data = values.withUnsafeBufferPointer { Data(buffer: $0) }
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
        guard let cgImage = context.createCGImage(result, from: result.extent,
                                                  format: .RGBA8, colorSpace: colorSpace) else {
            throw CameraError.photoProcessingFailed
        }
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
