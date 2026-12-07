import XCTest
import CoreImage
import CoreGraphics
import CoreVideo
import ImageIO
import Metal
import UniformTypeIdentifiers
#if canImport(MonoCamera)
@testable import MonoCamera
#else
@testable import MonoCameraCore
#endif

final class MonoCameraTests: XCTestCase, @unchecked Sendable {
    func testLUTSelectionPersistsIndependentToneEditsAndRestoresManualTone() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let repositoryURL = directory.appendingPathComponent("presets.json")
        let store = CubeLUTStore(directory: directory.appendingPathComponent("luts"))
        let first = try store.store(testCube(swapsRedAndBlue: false), name: "First")
        let same = try store.store(Data("# New title\n".utf8) + testCube(swapsRedAndBlue: false), name: "Renamed")
        let second = try store.store(testCube(swapsRedAndBlue: true), name: "Second")
        XCTAssertEqual(first.id, same.id)
        XCTAssertNotEqual(first.id, second.id)

        let repository = PresetRepository(url: repositoryURL)
        var draft = repository.selected.toneDraft
        draft.active.contrast = 42
        draft.active.redLevels.set(1, to: 0.3)
        draft.active.grain.strength = 27
        let manual = draft.active
        draft.select(first)
        var neutral = FilterParameters.initialAA
        neutral.grain = manual.grain
        neutral.lut = LUTAdjustment(reference: first)
        XCTAssertEqual(draft.active, neutral)
        draft.active.lut?.strength = 70
        draft.active.contrast = -30
        draft.active.masterLevels.set(1, to: 0.4)
        let firstEdited = draft.active
        XCTAssertTrue(repository.save(draft.active, for: 0, alternateTones: draft.alternatives))

        draft = PresetRepository(url: repositoryURL).selected.toneDraft
        XCTAssertEqual(draft.active, firstEdited)
        draft.select(second)
        neutral.lut = LUTAdjustment(reference: second)
        XCTAssertEqual(draft.active, neutral)
        draft.active.contrast = 20
        draft.select(same)
        XCTAssertEqual(draft.active, firstEdited)
        draft.select(nil)
        XCTAssertEqual(draft.active, manual)
        XCTAssertEqual(Set(draft.luts.map(\.id)), [first.id, second.id])
        XCTAssertEqual(PresetRepository(url: repositoryURL).selected.toneDraft.active, firstEdited,
                       "Changes to the draft are only persisted on Save")
    }

    func testLUTLibrarySharesOneTableAcrossProfiles() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let repositoryURL = directory.appendingPathComponent("presets.json")
        let store = CubeLUTStore(directory: directory.appendingPathComponent("luts"))
        let cube = testCube(swapsRedAndBlue: true)
        let first = try store.store(cube, name: "Shared")
        let repository = PresetRepository(url: repositoryURL)
        XCTAssertEqual(try repository.registerLUT(first), first)
        XCTAssertNil(repository.selected.parameters.lut)

        var draft = repository.selected.toneDraft
        draft.select(first)
        draft.active.contrast = 21
        draft.active.lut?.strength = 70
        XCTAssertTrue(repository.save(draft.active, for: 0, alternateTones: draft.alternatives))

        let secondProfile = try XCTUnwrap(repository.create())
        XCTAssertEqual(repository.state.lutLibrary, [first])
        let reimported = try store.store(Data("# Same table\n".utf8) + cube, name: "Renamed")
        XCTAssertEqual(try repository.registerLUT(reimported), first)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: store.directory.path), ["\(first.id).rgba"])

        draft = repository.selected.toneDraft
        draft.select(first)
        XCTAssertEqual(draft.active.contrast, 0)
        XCTAssertEqual(draft.active.lut?.strength, 100)
        draft.active.contrast = -19
        XCTAssertTrue(repository.save(draft.active, for: secondProfile.number, alternateTones: draft.alternatives))

        let reloaded = PresetRepository(url: repositoryURL)
        XCTAssertEqual(reloaded.state.lutLibrary, [first])
        XCTAssertEqual(reloaded.selected.parameters.contrast, -19)
        XCTAssertTrue(reloaded.select(0))
        XCTAssertEqual(reloaded.selected.parameters.contrast, 21)
        XCTAssertEqual(reloaded.selected.parameters.lut?.strength, 70)
    }

    func testVersionTwoProfilesMigrateActiveAndPreviouslyUsedLUTs() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("presets.json")
        let first = CubeLUTReference(id: "first", name: "First", dimension: 2)
        let second = CubeLUTReference(id: "second", name: "Second", dimension: 2)
        var draft = ProfileToneDraft(active: .initialAA)
        draft.select(first)
        draft.active.contrast = 38
        draft.select(second)
        draft.active.lut?.strength = 54
        var legacy = PresetState()
        legacy.version = 2
        legacy.presets[0].parameters = draft.active
        legacy.presets[0].alternateTones = draft.alternatives
        legacy.presets.append(FilterPreset(number: 1, parameters: draft.active))
        let encoded = try JSONEncoder().encode(legacy)
        var legacyFile = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        legacyFile.removeValue(forKey: "lutLibrary")
        try JSONSerialization.data(withJSONObject: legacyFile).write(to: url)

        let repository = PresetRepository(url: url)
        XCTAssertEqual(repository.state.version, PresetState.currentVersion)
        XCTAssertEqual(Set(repository.state.lutLibrary.map(\.id)), [first.id, second.id])
        XCTAssertEqual(repository.state.lutLibrary.count, 2)
        XCTAssertEqual(repository.state.presets, legacy.presets)
        XCTAssertEqual(PresetRepository(url: url).state.lutLibrary, repository.state.lutLibrary)
    }

    func testRemovingSharedLUTRestoresManualProfilesAndKeepsCapturedTablesAvailable() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let repositoryURL = directory.appendingPathComponent("presets.json")
        let store = CubeLUTStore(directory: directory.appendingPathComponent("luts"))
        let first = try store.store(testCube(swapsRedAndBlue: false), name: "First")
        let second = try store.store(testCube(swapsRedAndBlue: true), name: "Second")
        let repository = PresetRepository(url: repositoryURL)
        _ = try repository.registerLUT(first)
        _ = try repository.registerLUT(second)
        var draft = repository.selected.toneDraft
        draft.active.contrast = 32
        draft.select(first)
        draft.active.contrast = 75
        draft.select(second)
        draft.active.grain.strength = 29
        XCTAssertTrue(repository.save(draft.active, for: 0, alternateTones: draft.alternatives))
        let otherProfile = try XCTUnwrap(repository.create())
        draft = repository.selected.toneDraft
        draft.active.contrast = -18
        draft.select(first)
        draft.active.lut?.strength = 37
        let captured = draft.active
        XCTAssertTrue(repository.save(captured, for: otherProfile.number, alternateTones: draft.alternatives))
        XCTAssertTrue(repository.select(0))

        try repository.removeLUT(first)
        XCTAssertEqual(repository.state.lutLibrary, [second])
        XCTAssertEqual(repository.selected.parameters.lut?.reference, second)
        XCTAssertEqual(repository.selected.toneDraft.luts, [second])
        let otherAfterRemoval = try XCTUnwrap(repository.state.presets.first { $0.number == otherProfile.number })
        XCTAssertNil(otherAfterRemoval.parameters.lut)
        XCTAssertEqual(otherAfterRemoval.parameters.contrast, -18)
        XCTAssertTrue(otherAfterRemoval.toneDraft.luts.isEmpty)

        try repository.removeLUT(second)
        let reloaded = PresetRepository(url: repositoryURL)
        XCTAssertTrue(reloaded.state.lutLibrary.isEmpty)
        XCTAssertTrue(reloaded.selected.toneDraft.luts.isEmpty)
        XCTAssertEqual(reloaded.selected.parameters.contrast, 32)
        XCTAssertEqual(reloaded.selected.parameters.grain.strength, 29)
        XCTAssertNoThrow(try store.load(XCTUnwrap(captured.lut).reference))
        XCTAssertNoThrow(try store.load(second))
        draft = reloaded.selected.toneDraft
        draft.select(first)
        XCTAssertEqual(draft.active.contrast, 0)
    }

    func testCubeValidationAndPackedChannelOrder() throws {
        let input = Data("DOMAIN_MIN 0 0 0\nDOMAIN_MAX 1 1 1\n".utf8) + testCube(swapsRedAndBlue: true)
        let parsed = try CubeLUT.parse(input)
        XCTAssertEqual(parsed.dimension, 2)
        let floats = parsed.rgba.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        XCTAssertEqual(Array(floats[4..<8]), [0, 0, 1, 1])
        XCTAssertEqual(Array(floats[16..<20]), [1, 0, 0, 1])
        XCTAssertEqual(try CubeLUT.parse(CubeLUT.encode(dimension: 2, rgba: floats)).rgba, parsed.rgba)
        XCTAssertThrowsError(try CubeLUT.parse(Data("LUT_3D_SIZE 65\n0 0 0".utf8)))
        XCTAssertThrowsError(try CubeLUT.parse(Data("LUT_1D_SIZE 2\n".utf8) + input))
        XCTAssertThrowsError(try CubeLUT.parse(Data("LUT_3D_INPUT_RANGE -1 1\n".utf8) + input))
        XCTAssertThrowsError(try CubeLUT.parse(input + Data("\nnan 0 0".utf8)))
    }

    func testLUTAppliesBeforeMonochromeAndBakesToneIntoExport() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal unavailable") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = CubeLUTStore(directory: directory)
        let reference = try store.store(testCube(swapsRedAndBlue: true), name: "Swap")
        let engine = FilterEngine(metalDevice: device, lutStore: store)
        let pixel = CIImage(color: CIColor(red: 1, green: 0, blue: 0))
            .cropped(to: CGRect(x: 0, y: 0, width: 1, height: 1))
        var settings = FilterParameters(redWeight: 0, greenWeight: 0, blueWeight: 1, contrast: 0)
        settings.lut = LUTAdjustment(reference: reference)
        XCTAssertGreaterThan(pixels(engine.apply(pixel, parameters: settings), engine: engine)[0], 245)
        settings.lut?.strength = 50
        let mid = pixels(engine.apply(pixel, parameters: settings), engine: engine)[0]
        XCTAssertEqual(Int(mid), 128, accuracy: 2)
        settings.contrast = -40
        let export = try CubeLUT.parse(engine.exportTone(parameters: settings))
        XCTAssertEqual(export.dimension, 33)
        let values = export.rgba.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        XCTAssertEqual(values[0], 0.2, accuracy: 0.01)
        XCTAssertEqual(values[32 * 4], 0.5, accuracy: 0.01)
        XCTAssertEqual(values[32 * 33 * 4], 0.2, accuracy: 0.01)
        XCTAssertEqual(values[32 * 33 * 33 * 4], 0.5, accuracy: 0.01)
        XCTAssertEqual(values[values.count - 4], 0.8, accuracy: 0.01)
    }

    func testLegacyLUTDefaultsToMonochromeAndColorModeRoundTrips() throws {
        let json = #"{"reference":{"id":"sample","name":"Sample","dimension":2},"strength":54}"#
        let legacy = try JSONDecoder().decode(LUTAdjustment.self, from: Data(json.utf8))
        var parameters = FilterParameters.initialAA
        parameters.lut = legacy
        XCTAssertFalse(parameters.usesColorLUT)
        parameters.lut?.preservesColor = true
        let restored = try JSONDecoder().decode(FilterParameters.self, from: JSONEncoder().encode(parameters))
        XCTAssertTrue(restored.usesColorLUT)
        XCTAssertEqual(restored.lut?.strength, 54)
        XCTAssertFalse(FilterParameters.initialAA.usesColorLUT)
    }

    func testColorLUTKeepsColorInPreviewAndSavesOnlyProcessedJPEG() async throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal unavailable") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = CubeLUTStore(directory: directory)
        let reference = try store.store(testCube(swapsRedAndBlue: true), name: "Swap")
        let engine = FilterEngine(metalDevice: device, lutStore: store)
        let source = CIImage(color: CIColor(red: 0.9, green: 0.25, blue: 0.1))
            .cropped(to: CGRect(x: 0, y: 0, width: 32, height: 32))
        let original = try XCTUnwrap(engine.context.jpegRepresentation(of: source, colorSpace: engine.colorSpace))
        var settings = FilterParameters.initialAA
        settings.lut = LUTAdjustment(reference: reference, preservesColor: true)
        settings.grain.strength = 75
        let preview = pixels(engine.apply(source, parameters: settings), engine: engine)
        XCTAssertGreaterThan(Int(preview[2]) - Int(preview[0]), 140)
        let saver = PhotoSaveProbe()
        let job = PhotoProcessingJob(original: original, parameters: settings)
        let result = await PhotoLibraryService.saveSingle(job, engine: engine, save: { await saver.save($0, type: $1) })
        guard case .saved = result else { return XCTFail("Expected the color JPEG to be saved") }
        let writes = await saver.writes
        XCTAssertEqual(writes.count, 1)
        let write = try XCTUnwrap(writes.first)
        XCTAssertEqual(write.type, .jpeg)
        XCTAssertNotEqual(write.data, original)
        let saved = try XCTUnwrap(CIImage(data: write.data))
        let savedPixels = pixels(saved, engine: engine)
        XCTAssertGreaterThan(Int(savedPixels[2]) - Int(savedPixels[0]), 140)
        let exported = try CubeLUT.parse(engine.exportTone(parameters: settings, dimension: 2))
        let samples = exported.rgba.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        XCTAssertEqual(samples[4], 0, accuracy: 0.001)
        XCTAssertEqual(samples[5], 0, accuracy: 0.001)
        XCTAssertEqual(samples[6], 1, accuracy: 0.001)
        XCTAssertEqual(samples[7], 1, accuracy: 0.001)
    }

    func testRAWPairSavesOriginalDNGAndRenderedJPEGSeparately() async throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal unavailable") }
        let engine = FilterEngine(metalDevice: device)
        let source = CIImage(color: CIColor(red: 0.9, green: 0.25, blue: 0.1))
            .cropped(to: CGRect(x: 0, y: 0, width: 32, height: 32))
        let processed = try XCTUnwrap(engine.context.jpegRepresentation(of: source, colorSpace: engine.colorSpace))
        // PhotoKit is stubbed. The save path should pass the RAW bytes through without decoding them.
        let rawDNG = Data([0x49, 0x49, 0x2A, 0, 1, 2, 3])
        let job = PhotoProcessingJob(original: processed, parameters: .initialAA, rawDNG: rawDNG)
        let dngIdentifier = "com.adobe.raw-image"
        let rejectedTypes: [String?] = [nil, dngIdentifier, UTType.jpeg.identifier]
        for rejectedType in rejectedTypes {
            let saver = PhotoSaveProbe()
            let result = await PhotoLibraryService.saveSingle(job, engine: engine, save: { data, type in
                _ = await saver.save(data, type: type)
                return type.identifier != rejectedType
            })
            guard case .saved = result else { return XCTFail("Expected at least one photo to be saved") }
            let writes = await saver.writes
            XCTAssertEqual(writes.map(\.type.identifier), [dngIdentifier, UTType.jpeg.identifier])
            XCTAssertEqual(writes.first?.data, rawDNG)
            let jpeg = try XCTUnwrap(writes.last?.data)
            XCTAssertNotEqual(jpeg, processed)
            let rendered = try XCTUnwrap(CIImage(data: jpeg))
            let pixel = pixels(rendered, engine: engine)
            XCTAssertLessThanOrEqual(abs(Int(pixel[0]) - Int(pixel[1])), 2)
            XCTAssertLessThanOrEqual(abs(Int(pixel[1]) - Int(pixel[2])), 2)
        }
    }

    private func testCube(swapsRedAndBlue: Bool) -> Data {
        var lines = ["LUT_3D_SIZE 2"]
        for blue in 0...1 {
            for green in 0...1 {
                for red in 0...1 {
                    lines.append(swapsRedAndBlue ? "\(blue) \(green) \(red)" : "\(red) \(green) \(blue)")
                }
            }
        }
        return Data(lines.joined(separator: "\n").utf8)
    }

    func testCameraDrawUsesHardwareStopsAndKeepsProfileChannelMixAndLevels() throws {
        var base = FilterParameters(redWeight: 0.8, greenWeight: 0.1, blueWeight: 0.1, contrast: -10)
        base.redLevels.set(1, to: 0.34)
        let limits = DrawExposureLimits(minSeconds: 0.12, maxSeconds: 0.13, minISO: 190, maxISO: 470)
        for _ in 0..<32 {
            let draw = CameraDraw.random(base: base, limits: limits, supportsGrain: true)
            let exposure = try XCTUnwrap(draw.exposure)
            XCTAssertEqual(exposure.seconds, 1/8)
            XCTAssertTrue([200, 400].contains(exposure.iso))
            XCTAssertEqual(draw.parameters.normalizedWeights, base.normalizedWeights)
            XCTAssertEqual(draw.parameters.redLevels, base.redLevels)
            XCTAssertTrue((-99...100).contains(draw.parameters.contrast))
            XCTAssertEqual(draw.parameters.grain.safeStrength, draw.parameters.grain.strength)
            XCTAssertEqual(draw.parameters.grain.safeISO, draw.parameters.grain.iso)
            XCTAssertTrue(draw.summary.contains("1/8 с · ISO \(Int(exposure.iso))"))
        }
    }

    func testCameraDrawHandlesMissingOrInvalidCapabilities() {
        var base = FilterParameters.initialAA
        base.grain.strength = 85
        let invalidLimits: [DrawExposureLimits?] = [
            nil,
            .init(minSeconds: .nan, maxSeconds: 1, minISO: 50, maxISO: 400),
            .init(minSeconds: 0.1, maxSeconds: 0.01, minISO: 50, maxISO: 400),
            .init(minSeconds: 0.1, maxSeconds: 1, minISO: -1, maxISO: 400)
        ]
        for limits in invalidLimits {
            let draw = CameraDraw.random(base: base, limits: limits, supportsGrain: false)
            XCTAssertNil(draw.exposure)
            XCTAssertEqual(draw.parameters.grain.strength, 0)
            XCTAssertFalse(draw.summary.contains("ISO"))
        }
        let fixed = DrawExposureLimits(minSeconds: 0.07, maxSeconds: 0.07, minISO: 129, maxISO: 129)
        let draw = CameraDraw.random(base: base, limits: fixed, supportsGrain: false)
        XCTAssertEqual(draw.exposure, DrawExposure(seconds: 0.07, iso: 129))
    }

    func testCameraDrawRoundKeepsItsSettingsWhenCompleted() throws {
        var params = FilterParameters.initialAA
        params.contrast = 23
        params.grain = GrainSettings(brand: .ilford, iso: 1600, strength: 40)
        let draw = CameraDraw(parameters: params, exposure: DrawExposure(seconds: 1/8, iso: 200))
        let pending = CameraDrawRound(draw: draw, lens: .telephoto)
        var round = try JSONDecoder().decode(CameraDrawRound.self, from: JSONEncoder().encode(pending))
        XCTAssertEqual(round, pending)
        XCTAssertEqual(round.lensSelection, CameraLensSelection(lens: .telephoto))
        XCTAssertNil(round.exposureBias)
        XCTAssertEqual(draw.summary, "1/8 с · ISO 200 · Контраст +23 · Зерно LFRD ISO 1600 · 40%")
        XCTAssertFalse(round.hasCaptured)
        round.recordCapture()
        XCTAssertTrue(round.hasCaptured)
        XCTAssertEqual(round.draw, draw)
        XCTAssertFalse(CameraDrawRound(draw: draw).hasCaptured)

        let zoomed = CameraDrawRound(draw: draw, lens: .telephoto, deviceZoomFactor: 2)
        let restored = try JSONDecoder().decode(CameraDrawRound.self, from: JSONEncoder().encode(zoomed))
        XCTAssertEqual(restored.lensSelection, CameraLensSelection(lens: .telephoto, deviceZoomFactor: 2))
    }

    func testCameraDrawExposureBiasUsesISOFirstAndThenShutterWithinHardwareLimits() throws {
        let limits = DrawExposureLimits(minSeconds: 1/100, maxSeconds: 1/10, minISO: 100, maxISO: 400)
        let exposure = DrawExposure(seconds: 1/50, iso: 200)
        let draw = CameraDraw(parameters: .initialAA, exposure: exposure)
        let range = limits.biasRange(for: exposure, within: -3...3)
        XCTAssertEqual(range, -2...3)
        XCTAssertEqual(limits.adjusting(exposure, by: 0), exposure)
        XCTAssertEqual(limits.adjusting(exposure, by: 1), DrawExposure(seconds: 1/50, iso: 400))
        XCTAssertEqual(limits.adjusting(exposure, by: 2), DrawExposure(seconds: 1/25, iso: 400))

        var round = CameraDrawRound(draw: draw)
        round.setExposureBias(-3, within: range)
        let restored = try JSONDecoder().decode(CameraDrawRound.self, from: JSONEncoder().encode(round))
        XCTAssertEqual(restored.exposureBias, -2)
        XCTAssertEqual(restored.adjustedDraw(using: limits).exposure, DrawExposure(seconds: 1/100, iso: 100))
        XCTAssertEqual(restored.draw, draw)
    }

    func testLensZoomFactorsUseTheMainCameraAsOneTimes() {
        for telephoto in [3.0, 4.0, 5.0] {
            let factors = CameraLens.zoomFactors(
                for: [.ultraWide, .wide, .telephoto], switchOverFactors: [2, telephoto * 2]
            )
            XCTAssertEqual(factors, [.ultraWide: 0.5, .wide: 1, .telephoto: telephoto])
        }
        XCTAssertEqual(CameraLens.zoomFactors(for: [.ultraWide, .wide], switchOverFactors: [2]),
                       [.ultraWide: 0.5, .wide: 1])
        XCTAssertEqual(CameraLens.zoomFactors(for: [.wide, .telephoto], switchOverFactors: [2]),
                       [.wide: 1, .telephoto: 2])
        XCTAssertEqual(CameraLens.zoomFactors(for: [.wide], switchOverFactors: []), [.wide: 1])
    }

    func testLensZoomFactorsKeepPositionsOfUnlistedConstituents() {
        XCTAssertEqual(CameraLens.zoomFactors(for: [.wide, nil, .telephoto], switchOverFactors: [2, 4]),
                       [.wide: 1, .telephoto: 4])
    }

    func testLensLabelsFallBackToNamesWithoutUsableZoomMetadata() {
        XCTAssertTrue(CameraLens.zoomFactors(for: [.wide, .telephoto], switchOverFactors: []).isEmpty)
        XCTAssertTrue(CameraLens.zoomFactors(for: [.wide, .telephoto], switchOverFactors: [.infinity]).isEmpty)
        XCTAssertTrue(CameraLens.zoomFactors(for: [.wide, .telephoto], switchOverFactors: [0.5]).isEmpty)
        XCTAssertTrue(CameraLens.zoomFactors(for: [.ultraWide, .telephoto], switchOverFactors: [6]).isEmpty)
        let option = CameraLensOption(lens: .telephoto, zoomFactor: nil)
        XCTAssertNil(option.zoomLabel)
        XCTAssertEqual(option.buttonLabel, "Теле")
        XCTAssertEqual(option.menuLabel, "Телефото")
    }

    func testAutoMacroOnlyUsesTheMainStepAndRespectsRAWAndShootingMode() {
        var macro = AutoMacroState()
        XCTAssertFalse(macro.canUseMacro(at: .wide, supportsRAW: true))

        macro.update(enabled: true, allowed: true, requiresRAW: true)
        XCTAssertFalse(macro.canUseMacro(at: .wide, supportsRAW: false))
        XCTAssertTrue(macro.canUseMacro(at: .wide, supportsRAW: nil))
        XCTAssertFalse(macro.hasRequiredFormat(supportsRAW: nil))
        XCTAssertTrue(macro.canUseMacro(at: .wide, supportsRAW: true))
        XCTAssertFalse(macro.canUseMacro(at: CameraLensSelection(lens: .ultraWide), supportsRAW: true))
        XCTAssertFalse(macro.canUseMacro(at: CameraLensSelection(lens: .wide, deviceZoomFactor: 2), supportsRAW: true))

        macro.update(enabled: true, allowed: false, requiresRAW: false)
        XCTAssertFalse(macro.canUseMacro(at: .wide, supportsRAW: true))

        macro.update(enabled: true, allowed: true, requiresRAW: false)
        XCTAssertTrue(macro.canUseMacro(at: .wide, supportsRAW: false))
    }

    func testAutoMacroResumesOnlyAfterTheNextSuccessfulCapture() {
        var macro = AutoMacroState()
        macro.update(enabled: true, allowed: true, requiresRAW: false)
        macro.skipNextPhoto()
        XCTAssertFalse(macro.canUseMacro(at: .wide, supportsRAW: nil))

        macro.didFinishPhoto(captured: false)
        XCTAssertFalse(macro.canUseMacro(at: .wide, supportsRAW: nil))

        macro.didFinishPhoto(captured: true)
        XCTAssertTrue(macro.canUseMacro(at: .wide, supportsRAW: nil))
    }

    func testAutoMacroCanChangeSwitchingPolicyOnTheSameOneTimesInput() {
        var macro = AutoMacroState()
        XCTAssertEqual(macro.inputMode(at: .wide, supportsRAW: nil), .mainOnly)

        macro.update(enabled: true, allowed: true, requiresRAW: false)
        XCTAssertEqual(macro.inputMode(at: .wide, supportsRAW: nil), .automatic)
        macro.update(enabled: false, allowed: true, requiresRAW: false)
        XCTAssertEqual(macro.inputMode(at: .wide, supportsRAW: nil), .mainOnly)

        macro.update(enabled: false, allowed: true, requiresRAW: true)
        XCTAssertEqual(macro.inputMode(at: .wide, supportsRAW: true), .physical)
        macro.update(enabled: false, allowed: false, requiresRAW: false)
        XCTAssertEqual(macro.inputMode(at: .wide, supportsRAW: nil), .physical)
    }

    func testNativeLensOptionsUseTheReportedFactorOnEachPhysicalCamera() {
        let physical: [CameraLensOption] = [
            CameraLensOption(lens: .ultraWide, zoomFactor: 0.5),
            .wide,
            CameraLensOption(lens: .telephoto, zoomFactor: 100.0 / 24)
        ]
        let options = CameraLensOption.available(physical: physical, nativeZoomFactors: [.wide: [2], .telephoto: [2]])
        XCTAssertEqual(options.map(\.zoomFactor), [0.5, 1, 2, 100.0 / 24, 8])
        XCTAssertEqual(options[2].id, CameraLensSelection(lens: .wide, deviceZoomFactor: 2))
        XCTAssertEqual(options[4].id, CameraLensSelection(lens: .telephoto, deviceZoomFactor: 2))
        XCTAssertEqual(Set(options.map(\.id)).count, options.count)

        let mainOnly = CameraLensOption.available(physical: physical, nativeZoomFactors: [.wide: [2]])
        XCTAssertEqual(mainOnly.map(\.zoomFactor), [0.5, 1, 2, 100.0 / 24])
        let fiveTimes = CameraLensOption.available(
            physical: [.wide, CameraLensOption(lens: .telephoto, zoomFactor: 5)],
            nativeZoomFactors: [.telephoto: [2]]
        )
        XCTAssertEqual(fiveTimes.map(\.zoomFactor), [1, 5])
    }

    func testPhysicalLensTakesPrecedenceOverANativeCropWithTheSameLabel() {
        let options = CameraLensOption.available(
            physical: [.wide, CameraLensOption(lens: .telephoto, zoomFactor: 2)],
            nativeZoomFactors: [.wide: [2]]
        )
        XCTAssertEqual(options.map(\.zoomFactor), [1, 2])
        XCTAssertEqual(options[1].id, CameraLensSelection(lens: .telephoto))
    }

    func testWeightsNormalizeAndPreserveLastValidCombination() {
        var parameters = FilterParameters(redWeight: 1, greenWeight: 0, blueWeight: 0, contrast: 0)
        parameters.setWeight(0, to: 0)
        XCTAssertEqual(parameters.redWeight, 1)
        parameters.setWeight(1, to: 1)
        parameters.setWeight(0, to: 0)
        XCTAssertEqual(parameters.normalizedWeights.y, 1, accuracy: 0.0001)
        XCTAssertEqual(parameters.normalizedWeights.x, 0, accuracy: 0.0001)
    }

    func testNonFiniteInputsCannotReachFilter() {
        let parameters = FilterParameters(redWeight: .nan, greenWeight: .infinity,
                                          blueWeight: -1, contrast: .infinity)
        XCTAssertEqual(parameters.normalizedWeights.x, 0.2126, accuracy: 0.0001)
        XCTAssertEqual(parameters.safeContrast, 0)
    }

    func testRepositoryPersistsIdentityAndDiscardRules() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let repository = PresetRepository(url: url)
        XCTAssertEqual(repository.selected.label, "AA")
        let created = try XCTUnwrap(repository.create())
        XCTAssertEqual(created.number, 1)
        XCTAssertEqual(created.parameters, .initialAA)
        XCTAssertTrue(repository.rename(1, to: 5))
        var changed = FilterParameters.initialAA
        changed.contrast = 40
        repository.save(changed, for: 5)
        let reopened = PresetRepository(url: url)
        XCTAssertEqual(reopened.selected.number, 5)
        XCTAssertEqual(reopened.selected.parameters.contrast, 40)
        XCTAssertTrue(reopened.delete(5))
        XCTAssertEqual(reopened.selected.number, 0)
        XCTAssertEqual(reopened.create()?.number, 1)
    }

    func testCustomProfileNamePersistsWithoutChangingProfileSettingsOrSelection() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let repository = PresetRepository(url: url)
        var parameters = try XCTUnwrap(repository.create()).parameters
        parameters.contrast = 24
        let settings = ProfileShootingSettings(capturePriority: .balanced, flashEnabled: true)
        repository.save(parameters, for: 1, shootingSettings: settings)
        XCTAssertTrue(repository.select(0))
        XCTAssertTrue(repository.setName(" nght ", for: 1))
        XCTAssertEqual(repository.selected.label, "AA")

        let reopened = PresetRepository(url: url)
        XCTAssertTrue(reopened.select(1))
        XCTAssertEqual(reopened.selected.label, "NGHT")
        XCTAssertEqual(reopened.selected.parameters, parameters)
        XCTAssertEqual(reopened.selected.shootingSettings, settings)
        XCTAssertTrue(reopened.rename(1, to: 5))
        XCTAssertEqual(reopened.selected.label, "NGHT")
        XCTAssertTrue(reopened.setName("", for: 5))
        XCTAssertEqual(PresetRepository(url: url).selected.label, "5")
    }

    func testProfileNamesAllowFourLettersAndKeepAAPermanent() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let repository = PresetRepository(url: url)
        XCTAssertFalse(repository.setName("DAY", for: 0))
        XCTAssertFalse(repository.setName("DAY", for: 8))
        XCTAssertEqual(try XCTUnwrap(repository.create()).label, "1")
        XCTAssertTrue(repository.setName("Горы", for: 1))
        XCTAssertFalse(repository.setName("NIGHT", for: 1))
        XCTAssertFalse(repository.setName("DA7", for: 1))
        XCTAssertFalse(repository.setName("D AY", for: 1))
        XCTAssertEqual(repository.selected.label, "ГОРЫ")
    }

    func testMixerChangesRedSubjectBrightness() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal unavailable") }
        let engine = FilterEngine(metalDevice: device)
        let red = CIImage(color: CIColor(red: 1, green: 0, blue: 0))
            .cropped(to: CGRect(x: 0, y: 0, width: 1, height: 1))

        func brightness(_ parameters: FilterParameters) -> UInt8 {
            var pixel = [UInt8](repeating: 0, count: 4)
            let result = engine.apply(red, parameters: parameters)
            engine.context.render(result, toBitmap: &pixel, rowBytes: 4,
                                  bounds: red.extent, format: .RGBA8, colorSpace: engine.colorSpace)
            XCTAssertEqual(pixel[0], pixel[1])
            XCTAssertEqual(pixel[1], pixel[2])
            return pixel[0]
        }

        let onlyRed = FilterParameters(redWeight: 1, greenWeight: 0, blueWeight: 0, contrast: 0)
        let onlyBlue = FilterParameters(redWeight: 0, greenWeight: 0, blueWeight: 1, contrast: 0)
        XCTAssertGreaterThan(brightness(onlyRed), 245)
        XCTAssertLessThan(brightness(onlyBlue), 10)
    }

    func testLevelsPreserveOldProfilesAndMoveMiddleGray() throws {
        let oldJSON = #"{"redWeight":0.2126,"greenWeight":0.7152,"blueWeight":0.0722,"contrast":0}"#
        var parameters = try JSONDecoder().decode(FilterParameters.self, from: Data(oldJSON.utf8))
        XCTAssertFalse(parameters.hasLevels)
        XCTAssertEqual(parameters.grain, .initial)
        var levels = parameters.masterLevels
        levels.set(1, to: 0.25)
        parameters.masterLevels = levels
        XCTAssertEqual(levels.map(0.25), 0.5, accuracy: 0.001)
        XCTAssertGreaterThan(levels.map(0.5), 0.5)
        let reopened = try JSONDecoder().decode(FilterParameters.self, from: JSONEncoder().encode(parameters))
        XCTAssertEqual(reopened, parameters)
    }

    func testLevelsAffectPreviewPixels() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal unavailable") }
        let engine = FilterEngine(metalDevice: device)
        let gray = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5))
            .cropped(to: CGRect(x: 0, y: 0, width: 1, height: 1))
        func value(_ parameters: FilterParameters) -> UInt8 {
            var pixel = [UInt8](repeating: 0, count: 4)
            engine.context.render(engine.apply(gray, parameters: parameters), toBitmap: &pixel,
                                  rowBytes: 4, bounds: gray.extent, format: .RGBA8,
                                  colorSpace: engine.colorSpace)
            return pixel[0]
        }
        var changed = FilterParameters.initialAA
        changed.masterLevels.set(1, to: 0.25)
        XCTAssertGreaterThan(value(changed), value(.initialAA))
    }

    func testTapFocusMapsPortraitImageAndIgnoresBlackBars() throws {
        let preview = CGSize(width: 300, height: 500)
        let frame = CGSize(width: 300, height: 400)
        XCTAssertNil(FocusPointMapper.devicePoint(for: CGPoint(x: 150, y: 20),
                                                   previewSize: preview, frameSize: frame))
        let center = try XCTUnwrap(FocusPointMapper.devicePoint(for: CGPoint(x: 150, y: 250),
                                                                 previewSize: preview, frameSize: frame))
        XCTAssertEqual(center.x, 0.5, accuracy: 0.001)
        XCTAssertEqual(center.y, 0.5, accuracy: 0.001)
        let upperLeft = try XCTUnwrap(FocusPointMapper.devicePoint(for: CGPoint(x: 0, y: 50),
                                                                    previewSize: preview, frameSize: frame))
        XCTAssertEqual(upperLeft.x, 0, accuracy: 0.001)
        XCTAssertEqual(upperLeft.y, 1, accuracy: 0.001)
    }

    func testFocusPointLeavesTheFrameAndReturnsWhenZoomIsReset() throws {
        let preview = CGSize(width: 300, height: 500)
        let frame = CGSize(width: 300, height: 400)
        let tap = CGPoint(x: 30, y: 250)
        let devicePoint = try XCTUnwrap(FocusPointMapper.devicePoint(for: tap, previewSize: preview, frameSize: frame))
        let uncropped = FocusPointMapper.uncroppedPoint(for: devicePoint, zoomFactor: 1)
        XCTAssertNil(FocusPointMapper.viewPoint(for: uncropped, zoomFactor: 2, previewSize: preview, frameSize: frame))
        let restored = try XCTUnwrap(FocusPointMapper.viewPoint(for: uncropped, zoomFactor: 1,
                                                               previewSize: preview, frameSize: frame))
        XCTAssertEqual(restored.x, tap.x, accuracy: 0.001)
        XCTAssertEqual(restored.y, tap.y, accuracy: 0.001)

        let zoomed = FocusPointMapper.uncroppedPoint(for: devicePoint, zoomFactor: 2)
        let zoomedTap = try XCTUnwrap(FocusPointMapper.viewPoint(for: zoomed, zoomFactor: 2,
                                                                previewSize: preview, frameSize: frame))
        XCTAssertEqual(zoomedTap.x, tap.x, accuracy: 0.001)
        XCTAssertEqual(zoomedTap.y, tap.y, accuracy: 0.001)
    }

    #if canImport(MonoCamera)
    func testPreviewKeepsPortraitSizeAcrossCameraFormatChanges() throws {
        guard let renderer = MetalPreviewRenderer() else { throw XCTSkip("Metal unavailable") }
        let portrait = CGSize(width: 480, height: 640)
        for (width, height) in [(480, 640), (640, 480), (480, 640)] {
            var buffer: CVPixelBuffer?
            let status = CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &buffer)
            XCTAssertEqual(status, kCVReturnSuccess)
            renderer.submit(try XCTUnwrap(buffer))
            XCTAssertEqual(renderer.frameSize, portrait, "Preview of \(width)×\(height) buffer")
        }
    }
    #endif

    func testLandscapeJPEGExportAppliesOrientationExactlyOnce() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal unavailable") }
        let engine = FilterEngine(metalDevice: device)
        let bounds = CGRect(x: 0, y: 0, width: 120, height: 80)
        let left = CGRect(x: 0, y: 0, width: 60, height: 80)
        let input = CIImage(color: .white).cropped(to: left)
            .composited(over: CIImage(color: .black).cropped(to: bounds))
        let pixelsImage = try XCTUnwrap(engine.context.createCGImage(input, from: bounds))
        for orientation: CGImagePropertyOrientation in [.up, .down] {
            let encoded = NSMutableData()
            let destination = try XCTUnwrap(CGImageDestinationCreateWithData(
                encoded, UTType.jpeg.identifier as CFString, 1, nil
            ))
            CGImageDestinationAddImage(destination, pixelsImage, [
                kCGImagePropertyOrientation: orientation.rawValue
            ] as CFDictionary)
            XCTAssertTrue(CGImageDestinationFinalize(destination))

            let jpeg = try engine.jpeg(from: encoded as Data, parameters: .initialAA)
            let actual = try XCTUnwrap(CIImage(data: jpeg))
            XCTAssertEqual(actual.extent, bounds)
            XCTAssertEqual((actual.properties[kCGImagePropertyOrientation as String] as? Int) ?? 1, 1)
            let bytes = pixels(actual, engine: engine)
            if orientation == .up {
                XCTAssertGreaterThan(bytes[20 * 4], bytes[100 * 4])
            } else {
                XCTAssertLessThan(bytes[20 * 4], bytes[100 * 4])
            }
        }
    }

    @MainActor
    func testSlowSaveAllowsNextCaptureAndProcessesBurstInOrder() async throws {
        let processor = ControlledPhotoProcessor()
        let queue = PhotoProcessingQueue { job in await processor.process(job) }
        let drained = expectation(description: "All three photos saved")
        queue.onStateChange = { state in
            if state.pendingCount == 0 { drained.fulfill() }
        }
        var parameters = FilterParameters.initialAA
        for index in 1...3 {
            let reservation = try XCTUnwrap(queue.beginCapture())
            XCTAssertTrue(queue.state.isCapturing)
            XCTAssertNil(queue.beginCapture(), "Only one AVFoundation capture may be in flight")
            parameters.contrast = Float(index * 10)
            parameters.grain = GrainSettings(brand: GrainBrand.allCases[index - 1],
                                              iso: Float(index * 400), strength: Float(index * 20))
            queue.finishCapture(reservation, original: Data([UInt8(index)]), parameters: parameters)
            XCTAssertFalse(queue.state.isCapturing, "PhotoKit must not keep the camera busy")
            if index < 3 { XCTAssertTrue(queue.state.canCapture, "Save is still suspended") }
        }
        XCTAssertFalse(queue.state.canCapture)
        XCTAssertEqual(queue.state.pendingCount, 3)
        XCTAssertNil(queue.beginCapture(), "Bound the burst instead of accumulating unbounded data")
        for index in 1...3 {
            await processor.waitUntilStarted(index)
            let jobs = await processor.startedJobs
            XCTAssertEqual(jobs.count, index, "Never process the next photo before the current save finishes")
            await processor.completeFirst(.saved)
        }
        await fulfillment(of: [drained], timeout: 3)
        let jobs = await processor.startedJobs
        XCTAssertEqual(jobs.map(\.parameters.contrast), [10, 20, 30])
        XCTAssertEqual(jobs.map(\.parameters.grain.strength), [20, 40, 60])
        XCTAssertEqual(jobs.map(\.parameters.grain.brand), [.kodak, .ilford, .fujifilm])
        XCTAssertEqual(jobs.map { Array($0.original) }, [[1], [2], [3]])
        let peak = await processor.peakConcurrentJobs
        XCTAssertEqual(peak, 1)
        XCTAssertTrue(queue.state.canCapture)
        XCTAssertEqual(queue.state.bufferedBytes, 0)
    }

    @MainActor
    func testPhotoQueueRecoversAfterFailureAndMemoryWarning() async throws {
        let processor = ControlledPhotoProcessor()
        let queue = PhotoProcessingQueue { job in await processor.process(job) }
        let failed = expectation(description: "Save failure reported")
        let drained = expectation(description: "Queue continues after failed photo")
        queue.onFailure = { _ in failed.fulfill() }
        queue.onStateChange = { state in
            if state.pendingCount == 0 { drained.fulfill() }
        }
        for index in 1...2 {
            let reservation = try XCTUnwrap(queue.beginCapture())
            queue.finishCapture(reservation, original: Data([UInt8(index)]), parameters: .initialAA)
        }
        queue.handleMemoryWarning()
        XCTAssertFalse(queue.state.canCapture)
        await processor.waitUntilStarted(1)
        await processor.completeFirst(.failed(.saveFailed))
        await processor.waitUntilStarted(2)
        XCTAssertFalse(queue.state.canCapture, "Pressure blocks admission until accepted work drains")
        await processor.completeFirst(.saved)
        await fulfillment(of: [failed, drained], timeout: 3)
        XCTAssertTrue(queue.state.canCapture)
    }

    @MainActor
    func testPhotoQueueReleasesCaptureFailureAndStopsAdmissionAtByteLimit() async throws {
        let processor = ControlledPhotoProcessor()
        let queue = PhotoProcessingQueue(byteAdmissionLimit: 4) { job in await processor.process(job) }
        let cancelled = try XCTUnwrap(queue.beginCapture())
        queue.cancelCapture(cancelled)
        XCTAssertTrue(queue.state.canCapture)
        let reservation = try XCTUnwrap(queue.beginCapture())
        let drained = expectation(description: "Large photo saved without dropping it")
        queue.onStateChange = { state in if state.pendingCount == 0 { drained.fulfill() } }
        queue.finishCapture(reservation, original: Data(repeating: 1, count: 3), parameters: .initialAA,
                            rawDNG: Data(repeating: 2, count: 2))
        XCTAssertFalse(queue.state.canCapture)
        XCTAssertEqual(queue.state.bufferedBytes, 5)
        await processor.waitUntilStarted(1)
        await processor.completeFirst(.saved)
        await fulfillment(of: [drained], timeout: 3)
        XCTAssertTrue(queue.state.canCapture)
    }

    func testGrainSettingsPersistPerProfileAndNewProfilesKeepFactoryDefaults() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let repository = PresetRepository(url: url)
        var aa = repository.selected.parameters
        aa.grain = GrainSettings(brand: .fujifilm, iso: 1600, strength: 70)
        repository.save(aa, for: 0)
        let created = try XCTUnwrap(repository.create())
        XCTAssertEqual(created.parameters.grain, .initial)
        var first = created.parameters
        first.grain = GrainSettings(brand: .ilford, iso: 800, strength: 35)
        repository.save(first, for: 1)
        let reopened = PresetRepository(url: url)
        XCTAssertEqual(reopened.selected.parameters.grain, first.grain)
        XCTAssertTrue(reopened.select(0))
        XCTAssertEqual(reopened.selected.parameters.grain, aa.grain)
        XCTAssertEqual(reopened.create()?.parameters.grain, .initial)
        var invalid = GrainSettings(iso: .infinity, strength: .nan)
        XCTAssertEqual(invalid.safeISO, 400)
        XCTAssertEqual(invalid.safeStrength, 0)
        invalid.iso = 9999; invalid.strength = -50
        XCTAssertEqual(invalid.safeISO, 3200)
        XCTAssertEqual(invalid.safeStrength, 0)
    }

    func testGrainLabelsPreserveStoredIdentifiers() throws {
        let stored = Data(#"["kodak","ilford","fujifilm"]"#.utf8)
        let brands = try JSONDecoder().decode([GrainBrand].self, from: stored)
        XCTAssertEqual(brands.map(\.label), ["KDK", "LFRD", "FFLM"])
        XCTAssertEqual(try JSONEncoder().encode(brands), stored)
    }

    func testLegacyPresetFileRetainsExistingToneValues() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let legacy = #"{"version":1,"selectedNumber":3,"presets":[{"number":0,"parameters":{"redWeight":0.2,"greenWeight":0.7,"blueWeight":0.1,"contrast":12}},{"number":3,"parameters":{"redWeight":0.5,"greenWeight":0.3,"blueWeight":0.2,"contrast":40}}]}"#
        try Data(legacy.utf8).write(to: url)
        let legacySettings = ProfileShootingSettings(capturePriority: .balanced, shutterDelayEnabled: true,
                                                     shutterDelayMilliseconds: 250)
        let repository = PresetRepository(url: url, legacyShootingSettings: legacySettings)
        XCTAssertEqual(repository.selected.number, 3)
        XCTAssertEqual(repository.selected.parameters.contrast, 40)
        XCTAssertEqual(repository.selected.parameters.redWeight, 0.5)
        XCTAssertEqual(repository.selected.parameters.grain, .initial)
        XCTAssertEqual(repository.state.version, PresetState.currentVersion)
        XCTAssertEqual(repository.state.presets.map(\.shootingSettings), [legacySettings, legacySettings])
        let reopened = PresetRepository(url: url)
        XCTAssertEqual(reopened.selected.number, 3)
        XCTAssertEqual(reopened.selected.shootingSettings, legacySettings)
    }

    func testShootingSettingsPersistSeparatelyForEachProfile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let repository = PresetRepository(url: url)
        let aa = ProfileShootingSettings(capturePriority: .balanced, grainPreviewEnabled: true,
                                         shutterDelayEnabled: true, shutterDelayMilliseconds: 210,
                                         flashEnabled: true, clippingPreviewEnabled: true)
        repository.save(.initialAA, for: 0, shootingSettings: aa)

        let created = try XCTUnwrap(repository.create())
        XCTAssertEqual(created.shootingSettings, .initial)
        let other = ProfileShootingSettings(shutterDelayEnabled: true, shutterDelayMilliseconds: 1_000)
        repository.save(created.parameters, for: created.number, shootingSettings: other)
        XCTAssertTrue(repository.rename(created.number, to: 5))

        let reopened = PresetRepository(url: url)
        XCTAssertEqual(reopened.selected.number, 5)
        XCTAssertEqual(reopened.selected.shootingSettings, other)
        XCTAssertTrue(reopened.select(0))
        XCTAssertEqual(reopened.selected.shootingSettings, aa)
        reopened.save(.initialAA, for: 0)
        XCTAssertEqual(reopened.selected.shootingSettings, aa)
        XCTAssertEqual(reopened.create()?.shootingSettings, .initial)
    }

    func testShootingSettingsWithoutClippingKeyRetainSavedValues() throws {
        let old = #"{"capturePriority":"balanced","grainPreviewEnabled":true,"shutterDelayEnabled":true,"shutterDelayMilliseconds":210,"flashEnabled":true}"#
        let settings = try JSONDecoder().decode(ProfileShootingSettings.self, from: Data(old.utf8))
        XCTAssertEqual(settings, ProfileShootingSettings(capturePriority: .balanced, grainPreviewEnabled: true,
                                                         shutterDelayEnabled: true, shutterDelayMilliseconds: 210,
                                                         flashEnabled: true, clippingPreviewEnabled: false))
    }

    func testClippingOverlayUsesToneAndLeavesMidtonesUntinted() {
        let width = 96
        let height = 24
        let extent = CGRect(x: 0, y: 0, width: width, height: height)
        let neutral = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5)).cropped(to: extent)
        let dark = CIImage(color: CIColor(red: 0, green: 0, blue: 0))
            .cropped(to: CGRect(x: 0, y: 0, width: 32, height: height))
        let bright = CIImage(color: CIColor(red: 1, green: 1, blue: 1))
            .cropped(to: CGRect(x: 64, y: 0, width: 32, height: height))
        let tone = bright.composited(over: dark.composited(over: neutral))
        let overlay = ViewfinderClipping.overlay(on: neutral, using: tone, stripeWidth: 4)
        XCTAssertEqual(overlay.extent, extent)

        let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CIContext(options: [.workingColorSpace: sRGB, .outputColorSpace: sRGB])
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        rgba.withUnsafeMutableBytes { buffer in
            context.render(overlay, toBitmap: buffer.baseAddress!, rowBytes: width * 4,
                           bounds: extent, format: .RGBA8, colorSpace: sRGB)
        }
        func redAndBlue(at x: Int) -> [(red: Int, blue: Int)] {
            let y = height / 2
            return (x..<(x + 24)).map { column in
                let i = (y * width + column) * 4
                return (Int(rgba[i]), Int(rgba[i + 2]))
            }
        }
        let shadows = redAndBlue(at: 4).map { $0.blue - $0.red }
        let highlights = redAndBlue(at: 68).map { $0.red - $0.blue }
        XCTAssertGreaterThan(shadows.max() ?? 0, 50)
        XCTAssertGreaterThan(highlights.max() ?? 0, 70)
        XCTAssertLessThan(shadows.min() ?? .max, 30)
        XCTAssertLessThan(highlights.min() ?? .max, 30)
        XCTAssertTrue(redAndBlue(at: 36).allSatisfy { $0.red == $0.blue && abs($0.red - 128) <= 1 })
    }

    func testLegacyGlobalSettingsTransferToAAWhenThereIsNoPresetFile() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let legacySettings = ProfileShootingSettings(capturePriority: .balanced, shutterDelayEnabled: true,
                                                     shutterDelayMilliseconds: 600)
        let repository = PresetRepository(url: url, legacyShootingSettings: legacySettings)
        XCTAssertEqual(repository.selected.shootingSettings, legacySettings)
        XCTAssertEqual(repository.create()?.shootingSettings, .initial)
        let reopened = PresetRepository(url: url)
        XCTAssertTrue(reopened.select(0))
        XCTAssertEqual(reopened.selected.shootingSettings, legacySettings)
    }

    func testGrainBypassPreviewSwitchCompareAndSeed() throws {
        let engine = try grainEngine()
        let image = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5))
            .cropped(to: CGRect(x: 0, y: 0, width: 384, height: 384))
        var parameters = FilterParameters.initialAA
        let baseline = pixels(engine.apply(image, parameters: parameters), engine: engine)
        parameters.grain.strength = 0
        XCTAssertEqual(baseline, pixels(engine.apply(image, parameters: parameters), engine: engine))
        parameters.grain.strength = 50
        let disabled = pixels(engine.apply(image, parameters: parameters, includesGrain: false), engine: engine)
        XCTAssertEqual(baseline, disabled)
        let first = pixels(engine.apply(image, parameters: parameters, grainSeed: 123), engine: engine)
        XCTAssertNotEqual(baseline, first)
        XCTAssertEqual(first, pixels(engine.apply(image, parameters: parameters, grainSeed: 123), engine: engine))
        XCTAssertNotEqual(first, pixels(engine.apply(image, parameters: parameters, grainSeed: 456), engine: engine))
        let color = CIImage(color: CIColor(red: 0.8, green: 0.2, blue: 0.1)).cropped(to: image.extent)
        XCTAssertEqual(pixels(color, engine: engine),
                       pixels(engine.apply(color, parameters: parameters, compare: true), engine: engine))
    }

    func testGrainKeepsTonalMeansAndBlackWhiteAcrossBrandsAndISO() throws {
        let engine = try grainEngine()
        let levels: [CGFloat] = [0, 0.02, 0.1, 0.25, 0.5, 0.75, 0.98, 1]
        let tile = 192
        var image = CIImage.empty()
        for (index, value) in levels.enumerated() {
            let patch = CIImage(color: CIColor(red: value, green: value, blue: value))
                .cropped(to: CGRect(x: index * tile, y: 0, width: tile, height: 384))
            image = patch.composited(over: image)
        }
        let baseline = pixels(engine.apply(image, parameters: .initialAA), engine: engine)
        for brand in GrainBrand.allCases {
            for iso: Float in [50, 400, 3200] {
                var parameters = FilterParameters.initialAA
                parameters.grain = GrainSettings(brand: brand, iso: iso, strength: 100)
                let result = pixels(engine.apply(image, parameters: parameters), engine: engine)
                for patch in levels.indices {
                    var sum = 0.0
                    for y in 0..<384 {
                        for x in (patch * tile)..<((patch + 1) * tile) {
                            let offset = (y * tile * levels.count + x) * 4
                            sum += Double(Int(result[offset]) - Int(baseline[offset]))
                            XCTAssertEqual(result[offset], result[offset + 1])
                            XCTAssertEqual(result[offset], result[offset + 2])
                        }
                    }
                    XCTAssertLessThanOrEqual(abs(sum / Double(tile * 384)), 1.0,
                                             "Tonal shift: \(brand) ISO \(iso), patch \(patch)")
                }
                XCTAssertEqual(Array(result.prefix(4)), Array(baseline.prefix(4)))
                XCTAssertEqual(Array(result.suffix(4)), Array(baseline.suffix(4)))
            }
        }
    }

    func testGrainRenderingCropUsesWholeFrameCoordinates() throws {
        let engine = try grainEngine()
        let image = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5))
            .cropped(to: CGRect(x: 17, y: 23, width: 384, height: 512))
        var parameters = FilterParameters.initialAA
        parameters.grain = GrainSettings(brand: .kodak, iso: 1600, strength: 60)
        let result = engine.apply(image, parameters: parameters)
        let full = pixels(result, engine: engine)
        let crop = CGRect(x: 101, y: 117, width: 192, height: 192)
        let cropped = pixels(result.cropped(to: crop), engine: engine)
        for y in 0..<192 {
            let offset = ((y + 94) * 384 + 84) * 4
            XCTAssertEqual(Array(cropped[(y * 192 * 4)..<((y + 1) * 192 * 4)]),
                           Array(full[offset..<(offset + 192 * 4)]))
        }
    }

    func testIlfordAndFujifilmKeepDifferentGrainSizesAfterJPEG() throws {
        let engine = try grainEngine()
        let input = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5))
            .cropped(to: CGRect(x: 0, y: 0, width: 768, height: 1024))
        let original = try XCTUnwrap(engine.context.jpegRepresentation(of: input, colorSpace: engine.colorSpace))
        for seed: UInt32 in [713021, 829311] {
            for iso: Float in [400, 3200] {
                var results = [CIImage]()
                for brand: GrainBrand in [.ilford, .fujifilm] {
                    var params = FilterParameters.initialAA
                    params.grain = GrainSettings(brand: brand, iso: iso, strength: 50)
                    let jpeg = try engine.jpeg(from: original, parameters: params, grainSeed: seed)
                    results.append(try XCTUnwrap(CIImage(data: jpeg)))
                }
                for scale: CGFloat in [1, 0.5] {
                    let statistics = results.map { image -> (rms: Double, neighbor: Double) in
                        let scaled = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                        let bytes = pixels(scaled, engine: engine)
                        let width = Int(scaled.extent.width)
                        let values = stride(from: 0, to: bytes.count, by: 4).map { Double(bytes[$0]) }
                        let mean = values.reduce(0, +) / Double(values.count)
                        var variance = 0.0, xy = 0.0, xx = 0.0, yy = 0.0
                        for i in values.indices {
                            let x = values[i] - mean
                            variance += x * x
                            if (i + 1) % width != 0 {
                                let y = values[i + 1] - mean
                                xy += x * y; xx += x * x; yy += y * y
                            }
                        }
                        return (sqrt(variance / Double(values.count)), xy / sqrt(xx * yy))
                    }
                    // A different seed alone cannot satisfy this: check spatial scale,
                    // not merely different pixels. Inspect actual saved JPEGs at two zooms.
                    XCTAssertGreaterThan(statistics[0].neighbor - statistics[1].neighbor, 0.12,
                                         "Ilford must be coarser: ISO \(iso), seed \(seed), scale \(scale)")
                    if scale == 1 {
                        XCTAssertGreaterThan(statistics[1].rms / statistics[0].rms, 0.75)
                        XCTAssertLessThan(statistics[1].rms / statistics[0].rms, 1.25)
                    }
                }
            }
        }
    }

    private func grainEngine() throws -> FilterEngine {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal unavailable") }
        let engine = FilterEngine(metalDevice: device)
        XCTAssertTrue(engine.supportsGrain, "Metal grain shader must compile")
        return engine
    }

    private func pixels(_ image: CIImage, engine: FilterEngine) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: Int(image.extent.width * image.extent.height) * 4)
        engine.context.render(image, toBitmap: &bytes, rowBytes: Int(image.extent.width) * 4,
                              bounds: image.extent, format: .RGBA8, colorSpace: engine.colorSpace)
        return bytes
    }
}

private actor PhotoSaveProbe {
    private(set) var writes: [(data: Data, type: UTType)] = []

    func save(_ data: Data, type: UTType) -> Bool {
        writes.append((data, type))
        return true
    }
}

private actor ControlledPhotoProcessor {
    private(set) var startedJobs: [PhotoProcessingJob] = []
    private(set) var peakConcurrentJobs = 0
    private var activeJobs = 0
    private var completions: [CheckedContinuation<PhotoProcessingOutcome, Never>] = []
    private var startWaiters: [(Int, CheckedContinuation<Void, Never>)] = []

    func process(_ job: PhotoProcessingJob) async -> PhotoProcessingOutcome {
        startedJobs.append(job)
        activeJobs += 1
        peakConcurrentJobs = max(peakConcurrentJobs, activeJobs)
        let outcome = await withCheckedContinuation { continuation in
            completions.append(continuation)
            let ready = startWaiters.filter { $0.0 <= startedJobs.count }
            startWaiters.removeAll { $0.0 <= startedJobs.count }
            ready.forEach { $0.1.resume() }
        }
        activeJobs -= 1
        return outcome
    }

    func waitUntilStarted(_ count: Int) async {
        if startedJobs.count >= count { return }
        await withCheckedContinuation { startWaiters.append((count, $0)) }
    }

    func completeFirst(_ outcome: PhotoProcessingOutcome) {
        completions.removeFirst().resume(returning: outcome)
    }
}
