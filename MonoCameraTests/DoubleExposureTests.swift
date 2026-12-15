import XCTest
import CoreImage
import ImageIO
import Metal
import UniformTypeIdentifiers
#if canImport(MonoCamera)
@testable import MonoCamera
#else
@testable import MonoCameraCore
#endif

final class DoubleExposureTests: XCTestCase, @unchecked Sendable {
    func testBlendEndpointsAndNeutralColors() throws {
        let engine = try engine()
        let a = image(0.2), b = image(0.8)
        let aPixels = pixels(a, engine), bPixels = pixels(b, engine)
        for mode in ExposureBlendMode.allCases {
            var settings = DoubleExposureSettings(mode: mode, strength: 0)
            XCTAssertEqual(pixels(DoubleExposureCompositor.compose(first: a, second: b, settings: settings), engine), aPixels)
            settings.strength = 100
            let result = DoubleExposureCompositor.compose(first: a, second: b, settings: settings)
            if mode == .normal { XCTAssertEqual(pixels(result, engine), bPixels) }
            if mode == .screen {
                XCTAssertEqual(pixels(DoubleExposureCompositor.compose(first: image(0), second: b, settings: settings), engine), bPixels)
                XCTAssertEqual(pixels(DoubleExposureCompositor.compose(first: image(1), second: b, settings: settings), engine), pixels(image(1), engine))
            }
            if mode == .multiply {
                XCTAssertEqual(pixels(DoubleExposureCompositor.compose(first: image(1), second: b, settings: settings), engine), bPixels)
                XCTAssertEqual(pixels(DoubleExposureCompositor.compose(first: image(0), second: b, settings: settings), engine), pixels(image(0), engine))
            }
        }
        let equal = DoubleExposureCompositor.compose(first: a, second: b,
                                                     settings: DoubleExposureSettings(mode: .normal, strength: 50))
        let expected = (Double(aPixels[0]) + Double(bPixels[0])) / 2
        XCTAssertEqual(Double(pixels(equal, engine)[0]), expected, accuracy: 1)
    }

    func testFirstLayerFillsEntireSecondFrameAcrossAllModes() throws {
        let engine = try engine()
        let first = image(0.4, rect: CGRect(x: 17, y: 21, width: 80, height: 80))
        let second = image(0.8, rect: CGRect(x: 5, y: 7, width: 40, height: 80))
        let expected = image(0.4, rect: second.extent)
        for mode in ExposureBlendMode.allCases {
            var settings = DoubleExposureSettings(mode: mode, strength: 0)
            let zero = DoubleExposureCompositor.compose(first: first, second: second, settings: settings)
            XCTAssertEqual(zero.extent, second.extent)
            XCTAssertEqual(pixels(zero, engine), pixels(expected, engine))
            for strength: Float in [50, 100] {
                settings.strength = strength
                let composite = DoubleExposureCompositor.compose(first: first, second: second, settings: settings)
                let filled = DoubleExposureCompositor.compose(first: expected, second: second, settings: settings)
                XCTAssertEqual(pixels(composite, engine), pixels(filled, engine))
            }
        }
    }

    func testSquareImportIsCroppedAroundItsCenterAndRestoredWithoutStretching() async throws {
        let engine = try engine()
        let extent = CGRect(x: 17, y: 21, width: 80, height: 80)
        let base = image(0.15, rect: extent)
        // Two interior markers survive the crop. Bright strips at both edges must be removed.
        let first = image(1, rect: CGRect(x: 17, y: 21, width: 10, height: 80))
            .composited(over: image(1, rect: CGRect(x: 87, y: 21, width: 10, height: 80)))
            .composited(over: image(0.5, rect: CGRect(x: 38, y: 37, width: 8, height: 8)))
            .composited(over: image(0.75, rect: CGRect(x: 68, y: 77, width: 8, height: 8)))
            .composited(over: base)
        let canvas = CGRect(x: 5, y: 7, width: 60, height: 80)
        let second = image(0, rect: canvas)
        let settings = DoubleExposureSettings(strength: 0)
        let result = DoubleExposureCompositor.compose(first: first, second: second, settings: settings)
        let expected = image(0.5, rect: CGRect(x: 16, y: 23, width: 8, height: 8))
            .composited(over: image(0.75, rect: CGRect(x: 46, y: 63, width: 8, height: 8)))
            .composited(over: image(0.15, rect: canvas))
        XCTAssertEqual(result.extent, canvas)
        XCTAssertEqual(pixels(result, engine), pixels(expected, engine))

        let directory = tempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let imported = try photo(XCTUnwrap(engine.context.createCGImage(first, from: extent)))
        let store = DoubleExposureStore(directory: directory)
        let record = try await store.begin(first: imported, imported: true)
        let restored = DoubleExposureStore(directory: directory)
        let url = await restored.sourceURL(record.id)
        let restoredFirst = try DoubleExposureCompositor.previewImage(at: url)
        let preview = DoubleExposureCompositor.compose(first: restoredFirst, second: second, settings: settings)
        let saved = try await restored.source(record.id)
        let jpeg = try engine.jpeg(from: photo(0, width: 60, height: 80), parameters: .initialAA,
                                   firstExposure: saved, exposureSettings: settings)
        let decoded = try XCTUnwrap(CIImage(data: jpeg))
        checkQuadrants(preview, against: expected, engine: engine)
        checkQuadrants(decoded, against: expected, engine: engine)
    }

    func testPreviewAndExportAlignWithJPEGCameraSources() throws {
        try checkCaptureOrientations(sourceType: .jpeg)
    }

    func testPreviewAndExportAlignWithHEICCameraSources() throws {
        let formats = CGImageDestinationCopyTypeIdentifiers() as NSArray
        guard formats.contains(UTType.heic.identifier) else { throw XCTSkip("HEIC encoding unavailable") }
        try checkCaptureOrientations(sourceType: .heic)
    }

    private func checkCaptureOrientations(sourceType: UTType) throws {
        let engine = try engine()
        let directory = tempDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let extent = CGRect(x: 0, y: 0, width: 96, height: 72)
        let scene = image(0.82, rect: CGRect(x: 0, y: 0, width: 48, height: 36))
            .composited(over: image(0.45, rect: CGRect(x: 48, y: 36, width: 48, height: 36)))
            .composited(over: image(0.12, rect: extent))
        let sensor = try XCTUnwrap(engine.context.createCGImage(scene, from: extent))
        let settings = DoubleExposureSettings(mode: .normal, strength: 50)
        let expectedPreview = scene.oriented(.right)
        let video = CIImage(cgImage: sensor).oriented(.right)
        let firstURL = directory.appendingPathComponent("first.image")

        let pairs: [(CGImagePropertyOrientation, CGImagePropertyOrientation)] = [
            (.up, .right), (.down, .right), (.right, .up), (.right, .down), (.left, .right)
        ]
        for (firstOrientation, secondOrientation) in pairs {
            let first = try photo(sensor, type: sourceType, orientation: firstOrientation)
            try first.write(to: firstURL)
            let previewFirst = try DoubleExposureCompositor.previewImage(at: firstURL)
            let preview = DoubleExposureCompositor.compose(first: previewFirst, second: video, settings: settings)
            XCTAssertEqual(preview.extent, expectedPreview.extent)
            checkQuadrants(preview, against: expectedPreview, engine: engine)

            let second = try photo(sensor, type: sourceType, orientation: secondOrientation)
            let jpeg = try engine.jpeg(from: second, parameters: .initialAA, firstExposure: first,
                                       exposureSettings: settings)
            let result = try XCTUnwrap(CIImage(data: jpeg, options: [.applyOrientationProperty: true]))
            let expectedJPEG = scene.oriented(secondOrientation)
            XCTAssertEqual(result.extent, expectedJPEG.extent)
            checkQuadrants(result, against: expectedJPEG, engine: engine)
        }
    }

    func testSettingsAndWaitingFirstRestoreAndCancelWithoutChangingPreferences() async throws {
        let directory = tempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = DoubleExposureStore(directory: directory)
        try await store.setEnabled(true)
        let settings = DoubleExposureSettings(mode: .multiply, strength: 72, firstBrightness: -1.3, secondBrightness: 0.7)
        try await store.setSettings(settings)
        let first = try photo(0.3)
        let record = try await store.begin(first: first, imported: false)
        try await store.markSaved(record.id, component: 0)
        let restored = DoubleExposureStore(directory: directory)
        let state = await restored.snapshot()
        XCTAssertTrue(state.enabled)
        XCTAssertEqual(state.settings, settings)
        XCTAssertEqual(state.activeID, record.id)
        let source = try await restored.source(record.id)
        XCTAssertEqual(source, first)
        try await restored.cancelActive()
        let cancelled = await restored.snapshot()
        XCTAssertNil(cancelled.activeID)
        XCTAssertTrue(cancelled.records.isEmpty)
        XCTAssertEqual(cancelled.settings, settings)
    }

    func testFailedCompositionRetainsSourcesAndRetryDoesNotDuplicateOriginals() async throws {
        let directory = tempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = DoubleExposureStore(directory: directory)
        let first = try photo(0.2), second = try photo(0.8)
        let result = Data([91, 92, 93])
        let saver = ExposureSaveProbe(result: result)
        let record = try await store.begin(first: first, imported: false)
        let originalJob = ExposureJob(id: record.id, originalOnly: true, bufferedBytes: first.count)
        _ = await ExposureProcessor.process(originalJob, store: store,
                                            render: { _, _, _, _, _ in result }, save: { await saver.save($0) })
        var params = FilterParameters.initialAA
        params.grain = GrainSettings(brand: .ilford, iso: 800, strength: 30)
        let capturedParameters = params
        let settings = DoubleExposureSettings(mode: .screen, strength: 66)
        let job = try await store.finish(second: second, parameters: params, settings: settings)
        let outcome = await ExposureProcessor.process(job, store: store,
                                                       render: { _, _, _, _, _ in result }, save: { await saver.save($0) })
        guard case .failed = outcome else { return XCTFail("Composition failure must be reported") }
        let failed = try await store.record(record.id)
        XCTAssertEqual(failed.stage, .failed)
        XCTAssertTrue(failed.firstSaved)
        XCTAssertTrue(failed.secondSaved)
        XCTAssertFalse(failed.resultSaved)
        XCTAssertEqual(failed.parameters, params)
        let restored = DoubleExposureStore(directory: directory)
        let retry = try await restored.retry(record.id)
        let outcome2 = await ExposureProcessor.process(retry, store: restored, render: { a, b, parameters, blend, seed in
            XCTAssertEqual(a, first); XCTAssertEqual(b, second)
            XCTAssertEqual(parameters, capturedParameters); XCTAssertEqual(blend, settings)
            XCTAssertEqual(seed, failed.grainSeed)
            return result
        }, save: { await saver.save($0) })
        guard case .saved = outcome2 else { return XCTFail("Retry must complete") }
        let calls = await saver.calls
        XCTAssertEqual(calls.filter { $0 == first }.count, 1)
        XCTAssertEqual(calls.filter { $0 == second }.count, 1)
        XCTAssertEqual(calls.filter { $0 == result }.count, 2)
        let final = await restored.snapshot()
        XCTAssertTrue(final.records.isEmpty)
        XCTAssertNil(final.activeID)
    }

    func testImportedFirstIsNotSavedAndPendingCompositionRecoversAsFailed() async throws {
        let directory = tempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = DoubleExposureStore(directory: directory)
        let first = try photo(0.3), second = try photo(0.6)
        let record = try await store.begin(first: first, imported: true)
        _ = try await store.finish(second: second, parameters: .initialAA, settings: DoubleExposureSettings())
        let restored = DoubleExposureStore(directory: directory)
        let loaded = try await restored.record(record.id)
        XCTAssertTrue(loaded.firstSaved)
        XCTAssertEqual(loaded.stage, .failed)
        let saver = ExposureSaveProbe(result: Data([99]), failResult: false)
        let retry = try await restored.retry(record.id)
        _ = await ExposureProcessor.process(retry, store: restored, render: { _, _, _, _, _ in Data([99]) },
                                            save: { await saver.save($0) })
        let calls = await saver.calls
        XCTAssertFalse(calls.contains(first))
        XCTAssertEqual(calls.count, 2)
    }

    func testColorLUTCompositionRetryOnlySavesFinalPhoto() async throws {
        let directory = tempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = try photo(0.3), second = try photo(0.6)
        var parameters = FilterParameters.initialAA
        let reference = CubeLUTReference(id: "sample", name: "Sample", dimension: 2)
        parameters.lut = LUTAdjustment(reference: reference, preservesColor: true)
        let store = DoubleExposureStore(directory: directory)
        let record = try await store.begin(first: first, imported: false, saveOriginal: !parameters.usesColorLUT)
        XCTAssertTrue(record.firstSaved)
        _ = try await store.finish(second: second, parameters: parameters, settings: DoubleExposureSettings())

        let reopened = DoubleExposureStore(directory: directory)
        let job = try await reopened.retry(record.id)
        let jpeg = Data([123])
        let saver = ExposureSaveProbe(result: jpeg, failResult: false)
        let result = await ExposureProcessor.process(job, store: reopened, render: { a, b, settings, _, _ in
            XCTAssertTrue(settings.usesColorLUT)
            XCTAssertEqual(a, first)
            XCTAssertEqual(b, second)
            return jpeg
        }, save: { await saver.save($0) })
        guard case .saved = result else { return XCTFail("Expected only the color composition to be saved") }
        let calls = await saver.calls
        XCTAssertEqual(calls, [jpeg])
    }

    func testAbandonedOriginalCanOnlyBeDiscardedAfterFailure() async throws {
        let directory = tempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = DoubleExposureStore(directory: directory)
        let first = try photo(0.3)
        for _ in 0..<3 {
            let record = try await store.begin(first: first, imported: false)
            try await store.cancelActive()
            try await store.discardFailed(record.id)
            try await store.markFailed(record.id, originalOnly: true, message: "Denied")
            _ = try await store.retry(record.id)
            try await store.discardFailed(record.id)
            try await store.markFailed(record.id, originalOnly: true, message: "Denied")
            try await store.discardFailed(record.id)
        }
        _ = try await store.begin(first: first, imported: true)
    }

    func testFailedMetadataWritePreservesRetryAndPhotoReceiptInMemory() async throws {
        let directory = tempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = DoubleExposureStore(directory: directory)
        let record = try await store.begin(first: photo(0.3), imported: true)
        let job = try await store.finish(second: photo(0.6), parameters: .initialAA, settings: .init())
        let url = directory.appendingPathComponent("state.json")
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        let result = await ExposureProcessor.process(job, store: store, render: { _, _, _, _, _ in Data() },
                                                     save: { _ in true })
        guard case .failed = result else { return XCTFail() }
        let failed = try await store.record(record.id)
        XCTAssertEqual(failed.stage, .failed)
        XCTAssertNotNil(failed.lastError)
        XCTAssertTrue(failed.secondSaved)
        try FileManager.default.removeItem(at: url)
        let retry = try await store.retry(record.id)
        let jpeg = Data([123])
        let outcome = await ExposureProcessor.process(retry, store: store, render: { _, _, _, _, _ in jpeg },
                                                      save: { $0 == jpeg })
        guard case .saved = outcome else { return XCTFail() }
    }

    func testCancelBeforeOriginalWriteStillPreservesThatWrite() async throws {
        let directory = tempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = DoubleExposureStore(directory: directory)
        let first = try photo(0.3)
        let record = try await store.begin(first: first, imported: false)
        try await store.cancelActive()
        let abandoned = try await store.record(record.id)
        XCTAssertEqual(abandoned.stage, .abandoned)
        let saver = ExposureSaveProbe(result: Data(), failResult: false)
        _ = await ExposureProcessor.process(ExposureJob(id: record.id, originalOnly: true, bufferedBytes: first.count),
                                            store: store, render: { _, _, _, _, _ in Data() },
                                            save: { await saver.save($0) })
        let calls = await saver.calls
        XCTAssertEqual(calls, [first])
        let state = await store.snapshot()
        XCTAssertTrue(state.records.isEmpty)
    }

    func testCompletedReceiptsRecoverWithoutWritingAnyAssetsAgain() async throws {
        let directory = tempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = DoubleExposureStore(directory: directory)
        let record = try await store.begin(first: photo(0.2), imported: false)
        _ = try await store.finish(second: photo(0.8), parameters: .initialAA, settings: DoubleExposureSettings())
        // Simulate termination after all write receipts, before local cleanup.
        for component in 0...2 { try await store.markSaved(record.id, component: component) }
        let restored = DoubleExposureStore(directory: directory)
        let saver = ExposureSaveProbe(result: Data(), failResult: false)
        let retry = try await restored.retry(record.id)
        let result = await ExposureProcessor.process(retry, store: restored,
                                                     render: { _, _, _, _, _ in XCTFail("Already rendered"); return Data() },
                                                     save: { await saver.save($0) })
        guard case .saved = result else { return XCTFail("Cleanup retry must succeed") }
        let calls = await saver.calls
        XCTAssertTrue(calls.isEmpty)
        let state = await restored.snapshot()
        XCTAssertTrue(state.records.isEmpty)
    }

    func testRetainedFailedRecordsAreBoundedAndParametersAreSnapshots() async throws {
        let directory = tempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = DoubleExposureStore(directory: directory)
        let first = try photo(0.2), second = try photo(0.7)
        var settings = DoubleExposureSettings(mode: .multiply, strength: 77)
        let initialSettings = settings
        for _ in 0..<3 {
            let record = try await store.begin(first: first, imported: true)
            _ = try await store.finish(second: second, parameters: .initialAA, settings: settings)
            try await store.markFailed(record.id, originalOnly: false, message: "Test failure")
        }
        settings.strength = 2
        try await store.setSettings(settings)
        let state = await store.snapshot()
        XCTAssertEqual(state.records.count, 3)
        XCTAssertTrue(state.records.allSatisfy { $0.settings == initialSettings })
        do { _ = try await store.begin(first: first, imported: true); XCTFail("Unbounded failed drafts") }
        catch { }
        try await store.discardFailed(state.records[0].id)
        let next = try await store.begin(first: first, imported: true)
        XCTAssertEqual(next.settings.strength, 2)
    }

    func testInvalidImportDoesNotCreateDraftAndSettingsClamp() async throws {
        let directory = tempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = DoubleExposureStore(directory: directory)
        do { _ = try await store.begin(first: Data([1, 2, 3]), imported: true); XCTFail("Invalid photo accepted") }
        catch { }
        let state = await store.snapshot()
        XCTAssertNil(state.activeID)
        XCTAssertTrue(state.records.isEmpty)
        var settings = DoubleExposureSettings(strength: .nan, firstBrightness: .infinity, secondBrightness: -10)
        XCTAssertEqual(settings.safeStrength, 50)
        XCTAssertEqual(settings.safeBrightness(settings.firstBrightness), 0)
        XCTAssertEqual(settings.safeBrightness(settings.secondBrightness), -3)
        settings.strength = 999
        XCTAssertEqual(settings.safeStrength, 100)
    }

    func testJPEGExportUsesSecondDimensionsAndWholeCompositeThenGrain() throws {
        let engine = try engine()
        let first = try photo(0.2, width: 120, height: 60)
        let second = try photo(0.8, width: 96, height: 128)
        var params = FilterParameters.initialAA
        params.grain.strength = 40
        let jpeg = try engine.jpeg(from: second, parameters: params, grainSeed: 17, firstExposure: first,
                                   exposureSettings: DoubleExposureSettings(mode: .multiply, strength: 100))
        let source = try XCTUnwrap(CGImageSourceCreateWithData(jpeg as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(image.width, 96)
        XCTAssertEqual(image.height, 128)
    }

    private func image(_ value: CGFloat, rect: CGRect = CGRect(x: 0, y: 0, width: 32, height: 32)) -> CIImage {
        CIImage(color: CIColor(red: value, green: value, blue: value)).cropped(to: rect)
    }
    private func engine() throws -> FilterEngine {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal unavailable") }
        return FilterEngine(metalDevice: device)
    }
    private func pixels(_ image: CIImage, _ engine: FilterEngine) -> [UInt8] {
        var result = [UInt8](repeating: 0, count: Int(image.extent.width * image.extent.height) * 4)
        result.withUnsafeMutableBytes {
            engine.context.render(image, toBitmap: $0.baseAddress!, rowBytes: Int(image.extent.width) * 4,
                                  bounds: image.extent, format: .RGBA8, colorSpace: engine.colorSpace)
        }
        return result
    }
    private func checkQuadrants(_ result: CIImage, against expected: CIImage, engine: FilterEngine,
                                file: StaticString = #filePath, line: UInt = #line) {
        let actualPixels = pixels(result, engine)
        let expectedPixels = pixels(expected, engine)
        let width = Int(expected.extent.width)
        let height = Int(expected.extent.height)
        for y in [height / 4, height * 3 / 4] {
            for x in [width / 4, width * 3 / 4] {
                let index = (y * width + x) * 4
                XCTAssertEqual(Double(actualPixels[index]), Double(expectedPixels[index]), accuracy: 4,
                               file: file, line: line)
            }
        }
    }
    private func photo(_ value: CGFloat, width: Int = 32, height: Int = 32) throws -> Data {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                             bytesPerRow: width * 4, space: colorSpace,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: value, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try photo(XCTUnwrap(context.makeImage()))
    }
    private func photo(_ image: CGImage, type: UTType = .jpeg,
                       orientation: CGImagePropertyOrientation = .up) throws -> Data {
        let data = NSMutableData()
        let output = try XCTUnwrap(CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(output, image, [kCGImagePropertyOrientation: orientation.rawValue] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(output))
        return data as Data
    }
    private func tempDirectory() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }
}

private actor ExposureSaveProbe {
    let result: Data
    var failResult: Bool
    var calls: [Data] = []
    init(result: Data, failResult: Bool = true) { self.result = result; self.failResult = failResult }
    func save(_ data: Data) -> Bool {
        calls.append(data)
        if data == result && failResult { failResult = false; return false }
        return true
    }
}
