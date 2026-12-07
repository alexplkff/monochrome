import AVFoundation
import Foundation
import UIKit
import CoreImage

@MainActor
final class CameraViewModel: ObservableObject {
    private static let rawPreferenceKey = "camera.rawEnabled"
    private static let autoMacroPreferenceKey = "camera.autoMacroEnabled"

    @Published private(set) var presets: [FilterPreset]
    @Published private(set) var availableLUTs: [CubeLUTReference]
    @Published private(set) var selectedNumber: Int
    @Published private var toneDraft: ProfileToneDraft
    @Published var shootingSettings: ProfileShootingSettings {
        didSet {
            if shootingSettings.clippingPreviewEnabled != oldValue.clippingPreviewEnabled { publishPreview() }
        }
    }
    @Published var editorVisible = false {
        didSet {
            if editorVisible != oldValue { controller?.setHistogramEnabled(editorVisible) }
        }
    }
    @Published var errorMessage = ""
    @Published var showsError = false
    @Published private(set) var isCapturing = false
    @Published private(set) var pendingPhotoCount = 0
    @Published private(set) var isSaveQueueFull = false
    @Published private(set) var cameraReady = false
    @Published private(set) var flashSupported = false
    @Published private(set) var rawEnabled: Bool
    @Published private var rawSupported = false
    @Published private(set) var autoMacroEnabled: Bool
    @Published private(set) var autoMacroSupported = false
    @Published private var autoMacroActive = false
    @Published private var autoExposureBias: Float = 0
    @Published private var autoExposureRange = CameraController.preferredExposureRange
    @Published private(set) var availableLenses: [CameraLensOption] = [.wide]
    @Published private(set) var selectedLens: CameraLensSelection = .wide
    @Published private(set) var isSwitchingLens = false
    let histogram = CameraHistogram()
    @Published private var uncroppedFocusPoint: CGPoint?
    private var focusFrameSize: CGSize?
    @Published private(set) var focusLocked = false
    @Published private(set) var exposureEnabled = false
    @Published private(set) var exposureSettings = DoubleExposureSettings()
    @Published private(set) var hasExposureFirst = false
    @Published private(set) var exposureFailures: [ExposureRecord] = []
    @Published private(set) var exposureStoredCount = 0
    @Published private(set) var isPreparingExposure = true
    @Published var exposureControlsVisible = false
    @Published private(set) var drawEnabled: Bool
    @Published private(set) var isApplyingDraw = false
    @Published private var drawRound: CameraDrawRound?
    @Published private var unfinishedDraw: CameraDrawRound? {
        didSet {
            let data = unfinishedDraw.flatMap { try? JSONEncoder().encode($0) }
            UserDefaults.standard.set(data, forKey: "camera.unfinishedDraw")
        }
    }
    @Published private var needsDrawExposureRestore = false
    @Published private var drawExposureLimits: DrawExposureLimits?
    @Published private var pendingDrawExposureBias: Float?
    private var drawRequest = 0

    private(set) var draft: FilterParameters {
        get { toneDraft.active }
        set { toneDraft.active = newValue }
    }

    var drawSummary: String? { drawRound?.adjustedDraw(using: drawExposureLimits).summary }
    var canResumeDraw: Bool {
        guard drawRound == nil, let unfinishedDraw else { return false }
        return availableLenses.contains { $0.id == unfinishedDraw.lensSelection }
    }
    var canRollDraw: Bool {
        drawEnabled && cameraReady && !isApplyingDraw && !isCapturing && !isSwitchingLens
            && !isPreparingExposure
    }
    var isDrawExposureManual: Bool { drawRound?.draw.exposure != nil }
    var exposureBias: Float {
        guard isDrawExposureManual else { return autoExposureBias }
        return pendingDrawExposureBias ?? drawRound?.exposureBias ?? 0
    }
    var exposureRange: ClosedRange<Float> {
        guard let exposure = drawRound?.draw.exposure else { return autoExposureRange }
        return drawExposureLimits?.biasRange(for: exposure, within: CameraController.preferredExposureRange) ?? 0...0
    }
    var canAdjustExposure: Bool {
        cameraReady && !isSwitchingLens && !isApplyingDraw && !needsDrawExposureRestore
            && (drawRound == nil || !isCapturing) && exposureRange.lowerBound < exposureRange.upperBound
    }
    private var usesDoubleExposure: Bool { exposureEnabled && drawRound == nil }
    private var captureParameters: FilterParameters { drawRound?.draw.parameters ?? draft }
    private var usesRAW: Bool { rawEnabled && !usesDoubleExposure && !captureParameters.usesColorLUT }

    var showsAutoMacro: Bool {
        cameraReady && autoMacroEnabled && autoMacroActive && selectedLens == .wide
            && drawRound == nil && !isApplyingDraw
    }

    var rawStatusMessage: String? {
        guard rawEnabled else { return nil }
        if !usesRAW { return "RAW приостановлен" }
        if cameraReady && !isSwitchingLens && !rawSupported { return "RAW недоступен" }
        return nil
    }

    let renderer: MetalPreviewRenderer?
    private let controller: CameraController?
    private let repository: PresetRepository
    private let photoQueue: PhotoProcessingQueue
    private let exposureStore: DoubleExposureStore
    private var exposureFirst: CIImage?
    private var activeExposureID: UUID?
    private var previewExposureID: UUID?
    private var exposureRefreshGeneration = 0
    private var settingsWriteTask: Task<Void, Never>?
    private var saveBackgroundTask: UIBackgroundTaskIdentifier = .invalid
    private var starting = false
    private var focusRequest = 0
    private var cameraControlAvailable = false
    private var photoRotationAngle: CGFloat = 90
    @Published private var delayedShutterTask: Task<Void, Never>?

    var isWaitingForShutter: Bool { delayedShutterTask != nil }

    var canShutter: Bool {
        cameraReady && !isCapturing && !isSwitchingLens && !isSaveQueueFull && !isPreparingExposure
        && !isApplyingDraw && !needsDrawExposureRestore
        && (!usesRAW || rawSupported)
        && (!usesDoubleExposure || (hasExposureFirst ? exposureFirst != nil : exposureStoredCount < 3))
    }

    private var exposurePreview: DoubleExposurePreview? {
        guard usesDoubleExposure, let exposureFirst else { return nil }
        return DoubleExposurePreview(first: exposureFirst, settings: exposureSettings)
    }

    init() {
        let defaults = UserDefaults.standard
        self.rawEnabled = defaults.bool(forKey: Self.rawPreferenceKey)
        self.autoMacroEnabled = defaults.bool(forKey: Self.autoMacroPreferenceKey)
        self.drawEnabled = defaults.bool(forKey: "camera.drawEnabled")
        self.unfinishedDraw = defaults.data(forKey: "camera.unfinishedDraw").flatMap {
            try? JSONDecoder().decode(CameraDrawRound.self, from: $0)
        }
        var legacySettings = ProfileShootingSettings(
            capturePriority: defaults.string(forKey: "camera.capturePriority")
                .flatMap(CapturePriority.init(rawValue:)) ?? .quality,
            shutterDelayEnabled: defaults.bool(forKey: "camera.shutterDelayEnabled"),
            shutterDelayMilliseconds: defaults.integer(forKey: "camera.shutterDelayMilliseconds")
        )
        legacySettings.shutterDelayMilliseconds = legacySettings.safeShutterDelayMilliseconds
        let repository = PresetRepository(legacyShootingSettings: legacySettings)
        self.repository = repository
        self.presets = repository.state.presets.sorted(by: { $0.number < $1.number })
        self.availableLUTs = repository.state.lutLibrary
        self.selectedNumber = repository.state.selectedNumber
        self.toneDraft = repository.selected.toneDraft
        self.shootingSettings = repository.selected.shootingSettings
        let renderer = MetalPreviewRenderer()
        self.renderer = renderer
        self.controller = renderer.map(CameraController.init(renderer:))
        let exposureStore = DoubleExposureStore()
        self.exposureStore = exposureStore
        self.photoQueue = PhotoProcessingQueue { [engine = renderer?.engine, exposureStore] job in
            guard let engine else { return .failed(.unavailable) }
            return await PhotoLibraryService.process(job, engine: engine, exposureStore: exposureStore)
        }
        self.photoQueue.onStateChange = { [weak self] state in
            guard let self else { return }
            self.isCapturing = state.isCapturing
            self.pendingPhotoCount = state.pendingCount
            self.isSaveQueueFull = !state.hasCapacity
            self.updateSaveBackgroundTask(hasPendingPhotos: state.pendingCount > 0)
        }
        self.photoQueue.onFailure = { [weak self] error in self?.show(error) }
        self.photoQueue.onCompletion = { [weak self] job, outcome in
            guard let self, job.exposure != nil else { return }
            if case .failed(let error) = outcome { self.show(error) }
            Task { await self.reloadExposureState() }
        }
        publishPreview()
        self.controller?.onStateChange = { [weak self] ready in
            Task { @MainActor in
                self?.setCameraReady(ready)
            }
        }
        self.controller?.onFlashSupportChange = { [weak self] supported in
            self?.flashSupported = supported
        }
        self.controller?.onRawSupportChange = { [weak self] supported in
            self?.rawSupported = supported
        }
        self.controller?.onMacroAvailabilityChange = { [weak self] supported in
            self?.autoMacroSupported = supported
        }
        self.controller?.onMacroActiveChange = { [weak self] active in
            self?.autoMacroActive = active
        }
        self.controller?.onDrawExposureLimits = { [weak self] limits in
            self?.drawExposureLimits = limits
        }
        self.controller?.onExposureRange = { [weak self] range in
            guard let self else { return }
            self.autoExposureRange = range
            self.autoExposureBias = min(range.upperBound, max(range.lowerBound, self.autoExposureBias))
        }
        self.controller?.onCameraControlExposureChange = { [weak self] value in
            guard let self, self.cameraControlAvailable, self.cameraReady, !self.isSwitchingLens,
                  !self.editorVisible, !self.exposureControlsVisible, !self.showsError,
                  self.drawRound == nil, !self.isApplyingDraw,
                  value != self.autoExposureBias else { return }
            self.applyAutoExposure(value, synchronizesCameraControl: false)
        }
        self.controller?.onLensesAvailable = { [weak self] lenses, selected in
            self?.availableLenses = lenses
            self?.selectedLens = selected
        }
        self.controller?.onHistogram = { [weak self] bins in
            guard let self, self.editorVisible else { return }
            self.histogram.bins = bins
        }
        Task { await restoreExposure() }
    }

    private func restoreExposure() async {
        let state = await exposureStore.snapshot()
        exposureEnabled = state.enabled
        syncAutoMacroPolicy()
        exposureSettings = state.settings
        await reloadExposureState()
        // Resume a first-original write interrupted before the second capture.
        for record in state.records where !record.imported && !record.firstSaved && record.secondBytes == 0 {
            guard let reservation = photoQueue.beginCapture() else { break }
            let job = ExposureJob(id: record.id, originalOnly: true, bufferedBytes: record.firstBytes)
            photoQueue.finishCapture(reservation, job: PhotoProcessingJob(original: Data(), parameters: .initialAA,
                                                                          exposure: job))
        }
        isPreparingExposure = false
    }

    private func reloadExposureState() async {
        exposureRefreshGeneration += 1
        let generation = exposureRefreshGeneration
        let state = await exposureStore.snapshot()
        guard generation == exposureRefreshGeneration else { return }
        exposureFailures = state.records.filter { $0.stage == .failed || $0.lastError != nil }
        exposureStoredCount = state.records.count
        activeExposureID = state.activeID
        hasExposureFirst = state.activeID != nil
        if state.activeID != previewExposureID {
            exposureFirst = nil
            previewExposureID = nil
            if let id = state.activeID {
                let url = await exposureStore.sourceURL(id)
                do {
                    let image = try await Task.detached(priority: .userInitiated) {
                        try DoubleExposureCompositor.previewImage(at: url)
                    }.value
                    guard generation == exposureRefreshGeneration else { return }
                    exposureFirst = image
                    previewExposureID = id
                } catch {
                    guard generation == exposureRefreshGeneration else { return }
                    show(error)
                }
            }
        }
        publishPreview()
    }

    func setExposureEnabled(_ enabled: Bool) {
        guard drawRound == nil, !isApplyingDraw, !isCapturing, !isPreparingExposure else { return }
        exposureEnabled = enabled
        publishPreview()
        Task {
            do { try await exposureStore.setEnabled(enabled) } catch { show(error) }
        }
    }

    func updateExposureSettings(_ update: (inout DoubleExposureSettings) -> Void) {
        update(&exposureSettings)
        publishPreview()
        let snapshot = exposureSettings
        let previous = settingsWriteTask
        settingsWriteTask = Task {
            await previous?.value
            do { try await exposureStore.setSettings(snapshot) } catch { show(error) }
        }
    }

    func importExposureFirst(_ data: Data) async {
        guard exposureEnabled, !isPreparingExposure, !isCapturing, !hasExposureFirst else { return }
        isPreparingExposure = true
        await settingsWriteTask?.value
        do {
            _ = try await exposureStore.begin(first: data, imported: true)
            await reloadExposureState()
        } catch { show(error) }
        isPreparingExposure = false
    }

    func reportImportError(_ error: Error) { show(error) }

    func cancelExposurePair() {
        guard !isCapturing, !isPreparingExposure else { return }
        isPreparingExposure = true
        Task {
            do { try await exposureStore.cancelActive() } catch { show(error) }
            await reloadExposureState()
            isPreparingExposure = false
        }
    }

    func retryExposure(_ id: UUID) {
        guard !isPreparingExposure, let reservation = photoQueue.beginCapture() else { return }
        isPreparingExposure = true
        Task {
            do {
                let job = try await exposureStore.retry(id)
                photoQueue.finishCapture(reservation, job: PhotoProcessingJob(original: Data(), parameters: .initialAA,
                                                                              exposure: job))
            } catch { photoQueue.cancelCapture(reservation); show(error) }
            await reloadExposureState()
            isPreparingExposure = false
        }
    }

    func discardExposureFailure(_ id: UUID) {
        guard !isPreparingExposure else { return }
        isPreparingExposure = true
        Task {
            do { try await exposureStore.discardFailed(id) } catch { show(error) }
            await reloadExposureState()
            isPreparingExposure = false
        }
    }

    func start() {
        guard !starting, !cameraReady else { return }
        guard let controller else { show(CameraError.unavailable); return }
        starting = true
        Task {
            let permission: Bool
            switch AVCaptureDevice.authorizationStatus(for: .video) {
            case .authorized: permission = true
            case .notDetermined: permission = await AVCaptureDevice.requestAccess(for: .video)
            default: permission = false
            }
            guard permission else {
                starting = false
                show(CameraError.permissionDenied)
                return
            }
            controller.start { [weak self] error in
                guard let self else { return }
                self.starting = false
                if let error { self.show(error) } else {
                    self.setCameraReady(true)
                }
            }
            // Request add-only access before the first capture, while camera startup is in progress.
            _ = await PhotoLibraryService.requestAddPermission()
        }
    }

    func stop() {
        setCameraReady(false)
        controller?.stop()
        starting = false
        focusRequest += 1
        uncroppedFocusPoint = nil
        focusFrameSize = nil
        focusLocked = false
    }

    private func setCameraReady(_ ready: Bool) {
        cameraReady = ready
        if !ready {
            delayedShutterTask?.cancel()
            needsDrawExposureRestore = needsDrawExposureRestore || isApplyingDraw || drawRound?.draw.exposure != nil
            drawRequest += 1
            pendingDrawExposureBias = nil
            isApplyingDraw = false
        } else if needsDrawExposureRestore || isApplyingDraw || drawRound?.draw.exposure != nil {
            // A session interruption can land between the hardware change and its callback.
            applyDrawExposure(drawRound?.adjustedDraw(using: drawExposureLimits).exposure) {}
        } else {
            controller?.setExposureBias(autoExposureBias)
        }
    }

    func setRawEnabled(_ enabled: Bool) {
        guard enabled != rawEnabled, !isCapturing else { return }
        rawEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.rawPreferenceKey)
        syncAutoMacroPolicy()
    }

    func setAutoMacroEnabled(_ enabled: Bool) {
        guard !enabled || autoMacroSupported else { return }
        guard enabled != autoMacroEnabled, !isCapturing, !isSwitchingLens else { return }
        autoMacroEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.autoMacroPreferenceKey)
        syncAutoMacroPolicy()
    }

    func skipMacroForNextPhoto() {
        guard showsAutoMacro, !isCapturing, !isSwitchingLens, let controller else { return }
        isSwitchingLens = true
        controller.skipMacroForNextPhoto { [weak self] error in
            guard let self else { return }
            self.isSwitchingLens = false
            if let error { self.show(error) }
        }
    }

    func setDrawEnabled(_ enabled: Bool) {
        guard enabled != drawEnabled, !isApplyingDraw, !isCapturing else { return }
        if !enabled, drawRound?.draw.exposure != nil || needsDrawExposureRestore {
            applyDrawExposure(nil) { self.updateDrawPreference(false) }
        } else {
            updateDrawPreference(enabled)
        }
    }

    private func updateDrawPreference(_ enabled: Bool) {
        drawEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "camera.drawEnabled")
        if !enabled {
            drawRound = nil
            publishPreview()
        }
    }

    func rollDraw() {
        guard canRollDraw else { return }
        var round: CameraDrawRound
        if let unfinishedDraw, drawRound == nil,
           let option = availableLenses.first(where: { $0.id == unfinishedDraw.lensSelection }) {
            guard selectedLens == option.id else {
                errorMessage = "Чтобы продолжить жребий, выберите «\(option.menuLabel)»."
                showsError = true
                return
            }
            round = unfinishedDraw
        } else {
            let draw = CameraDraw.random(base: draft, limits: drawExposureLimits,
                                         supportsGrain: renderer?.engine.supportsGrain == true)
            round = CameraDrawRound(draw: draw, lens: selectedLens.lens,
                                    deviceZoomFactor: selectedLens.deviceZoomFactor)
        }
        if let exposure = round.draw.exposure, let limits = drawExposureLimits {
            let range = limits.biasRange(for: exposure, within: CameraController.preferredExposureRange)
            round.setExposureBias(round.exposureBias ?? drawRound?.exposureBias ?? 0, within: range)
        }
        let exposure = round.adjustedDraw(using: drawExposureLimits).exposure
        let beginRound = {
            self.storeDrawRound(round)
            self.publishPreview()
        }
        if exposure != nil || isDrawExposureManual || needsDrawExposureRestore {
            applyDrawExposure(exposure, onSuccess: beginRound)
        } else {
            beginRound()
        }
    }

    private func storeDrawRound(_ round: CameraDrawRound) {
        drawRound = round
        unfinishedDraw = round.hasCaptured ? nil : round
    }

    private func applyDrawExposure(_ exposure: DrawExposure?, onSuccess: @escaping () -> Void) {
        guard let controller else { return }
        drawRequest += 1
        let request = drawRequest
        isApplyingDraw = true
        syncAutoMacroPolicy()
        controller.applyDrawExposure(exposure) { [weak self] result in
            guard let self, self.drawRequest == request else { return }
            self.pendingDrawExposureBias = nil
            self.isApplyingDraw = false
            switch result {
            case .success:
                self.needsDrawExposureRestore = false
                onSuccess()
                if exposure == nil { controller.setExposureBias(self.autoExposureBias) }
            case .failure(let error):
                self.needsDrawExposureRestore = true
                self.show(error)
            }
            self.syncAutoMacroPolicy()
        }
    }

    func updatePhotoOrientation() {
        // Нижняя грань iPhone справа соответствует исходной ориентации заднего сенсора.
        switch UIDevice.current.orientation {
        case .landscapeLeft: photoRotationAngle = 0
        case .landscapeRight: photoRotationAngle = 180
        case .portrait: photoRotationAngle = 90
        case .portraitUpsideDown: photoRotationAngle = 270
        default: return
        }
    }

    func focus(at viewPoint: CGPoint, previewSize: CGSize, lock: Bool) {
        guard cameraReady, !isSwitchingLens, !isCapturing,
              let frameSize = renderer?.frameSize, let controller,
              let devicePoint = FocusPointMapper.devicePoint(for: viewPoint,
                                                              previewSize: previewSize,
                                                              frameSize: frameSize) else { return }
        let zoomFactor = selectedLens.deviceZoomFactor
        focusRequest += 1
        let request = focusRequest
        controller.focusAndExpose(at: devicePoint, lock: lock) { [weak self] error in
            guard let self, self.focusRequest == request else { return }
            if let error { self.show(error); return }
            self.focusFrameSize = frameSize
            self.uncroppedFocusPoint = FocusPointMapper.uncroppedPoint(for: devicePoint, zoomFactor: zoomFactor)
            self.focusLocked = lock
            if !lock {
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(2))
                    guard let self, self.focusRequest == request, !self.focusLocked else { return }
                    self.uncroppedFocusPoint = nil
                }
            }
        }
    }

    func focusIndicatorPoint(in previewSize: CGSize) -> CGPoint? {
        guard let uncroppedFocusPoint,
              let frameSize = renderer?.frameSize ?? focusFrameSize else { return nil }
        return FocusPointMapper.viewPoint(for: uncroppedFocusPoint, zoomFactor: selectedLens.deviceZoomFactor,
                                          previewSize: previewSize, frameSize: frameSize)
    }

    func select(_ number: Int) {
        guard repository.select(number) else { return }
        editorVisible = false
        refresh()
    }

    func createPreset() {
        guard repository.create() != nil else { return }
        editorVisible = false
        refresh()
    }

    func rename(_ old: Int, to new: Int) {
        guard repository.rename(old, to: new) else { return }
        editorVisible = false
        refresh()
    }

    func setProfileName(_ name: String, for number: Int) {
        guard repository.setName(name, for: number) else { return }
        presets = repository.state.presets.sorted(by: { $0.number < $1.number })
    }

    func delete(_ number: Int) {
        guard repository.delete(number) else { return }
        editorVisible = false
        refresh()
    }

    func toggleEditor() {
        if editorVisible {
            cancel() // Leaving without Save discards the draft.
        } else {
            reset()
            editorVisible = true
        }
    }

    func updateWeight(_ channel: Int, value: Float) {
        draft.setWeight(channel, to: value)
        publishPreview()
    }

    func updateContrast(_ value: Float) {
        draft.contrast = value
        publishPreview()
    }

    func selectLUT(_ reference: CubeLUTReference?) {
        toneDraft.select(reference)
        publishPreview()
    }

    func removeLUT(_ reference: CubeLUTReference) throws {
        try repository.removeLUT(reference)
        toneDraft.removeLUT(reference)
        availableLUTs = repository.state.lutLibrary
        presets = repository.state.presets.sorted(by: { $0.number < $1.number })
        publishPreview()
    }

    func updateLUTStrength(_ value: Float) {
        draft.lut?.strength = min(100, max(0, value))
        publishPreview()
    }

    func setLUTColorEnabled(_ enabled: Bool) throws {
        guard draft.lut != nil else { return }
        var parameters = draft
        parameters.lut?.preservesColor = enabled
        if !editorVisible {
            guard repository.save(parameters, for: selectedNumber) else { throw CameraError.profileSaveFailed }
            presets = repository.state.presets.sorted(by: { $0.number < $1.number })
        }
        draft = parameters
        publishPreview()
    }

    func importLUT(_ url: URL, selectForProfile: Bool) async throws {
        let number = selectedNumber
        let reference = try await Task.detached(priority: .userInitiated) {
            try CubeLUTStore().importFile(url)
        }.value
        try Task.checkCancellation()
        let registered = try repository.registerLUT(reference)
        availableLUTs = repository.state.lutLibrary
        if selectForProfile, editorVisible, selectedNumber == number { selectLUT(registered) }
    }

    func exportLUT() async throws -> Data {
        guard let engine = renderer?.engine else { throw CubeLUTError.exportFailed }
        let parameters = draft
        return try await Task.detached(priority: .userInitiated) {
            try engine.exportTone(parameters: parameters)
        }.value
    }

    func updateGrainBrand(_ brand: GrainBrand) {
        draft.grain.brand = brand
        publishPreview()
    }

    func updateGrainISO(_ value: Float) {
        draft.grain.iso = value.isFinite ? min(3200, max(50, value)) : 400
        publishPreview()
    }

    func updateGrainStrength(_ value: Float) {
        if value > 0 && renderer?.engine.supportsGrain != true {
            show(CameraError.photoProcessingFailed)
            return
        }
        draft.grain.strength = value.isFinite ? min(100, max(0, value)) : 0
        publishPreview()
    }

    func setGrainPreview(_ enabled: Bool) {
        shootingSettings.grainPreviewEnabled = enabled
        publishPreview()
    }

    func updateLevels(_ channel: LevelChannel, handle: Int, value: Float) {
        var levels = draft.levels(for: channel)
        levels.set(handle, to: value)
        draft.setLevels(levels, for: channel)
        publishPreview()
    }

    func updateExposure(_ value: Float) {
        guard canAdjustExposure, value.isFinite else { return }
        guard var round = drawRound, round.draw.exposure != nil else {
            applyAutoExposure(value, synchronizesCameraControl: true)
            return
        }
        round.setExposureBias(value, within: exposureRange)
        guard round.exposureBias != exposureBias else { return }
        pendingDrawExposureBias = round.exposureBias
        applyDrawExposure(round.adjustedDraw(using: drawExposureLimits).exposure) {
            self.storeDrawRound(round)
        }
    }

    private func applyAutoExposure(_ value: Float, synchronizesCameraControl: Bool) {
        autoExposureBias = min(autoExposureRange.upperBound, max(autoExposureRange.lowerBound, value))
        controller?.setExposureBias(autoExposureBias, synchronizesCameraControl: synchronizesCameraControl)
    }

    func setCameraControlAvailability(_ available: Bool) {
        guard cameraControlAvailable != available else { return }
        cameraControlAvailable = available
        controller?.setCameraControlAvailability(available, exposureBias: autoExposureBias)
    }

    func selectLens(_ lens: CameraLensSelection) {
        guard drawRound == nil, !isApplyingDraw, cameraReady, !isCapturing, !isSwitchingLens,
              lens != selectedLens, availableLenses.contains(where: { $0.id == lens }),
              let controller else { return }
        isSwitchingLens = true
        controller.switchLens(to: lens, exposureBias: autoExposureBias) { [weak self] error in
            guard let self else { return }
            self.isSwitchingLens = false
            if let error { self.show(error) }
        }
    }

    func reset() {
        let preset = repository.selected
        toneDraft = preset.toneDraft
        shootingSettings = preset.shootingSettings
        publishPreview()
    }

    func save() {
        guard repository.save(draft, for: selectedNumber, shootingSettings: shootingSettings,
                              alternateTones: toneDraft.alternatives) else {
            show(CameraError.profileSaveFailed)
            return
        }
        editorVisible = false
        refresh()
    }

    func cancel() {
        editorVisible = false
        reset()
    }

    func toggleFlash() {
        guard drawRound == nil, !isApplyingDraw, !editorVisible, flashSupported,
              cameraReady, !isCapturing, !isSwitchingLens else { return }
        shootingSettings.flashEnabled.toggle()
        save()
    }

    func shutter() {
        guard canShutter, let controller, let reservation = photoQueue.beginCapture() else { return }
        let snapshot = captureParameters
        let shooting = shootingSettings
        let usesFlash = drawRound == nil && flashSupported && shooting.flashEnabled
        let usingExposure = usesDoubleExposure
        let includeRAW = usesRAW
        let firstCapture = !hasExposureFirst
        let settings = exposureSettings
        let finishCapture: (Result<CameraController.CapturedPhoto, Error>) -> Void = { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error):
                self.photoQueue.cancelCapture(reservation)
                self.show(error)
            case .success(let photo):
                let original = photo.processed
                if self.drawRound?.hasCaptured == false {
                    self.drawRound?.recordCapture()
                    self.unfinishedDraw = nil
                }
                guard usingExposure else {
                    self.photoQueue.finishCapture(reservation, original: original, parameters: snapshot,
                                                  rawDNG: photo.rawDNG)
                    return
                }
                self.isPreparingExposure = true
                Task {
                    await self.settingsWriteTask?.value
                    do {
                        let job: ExposureJob?
                        if firstCapture {
                            let record = try await self.exposureStore.begin(first: original, imported: false,
                                                                           saveOriginal: !snapshot.usesColorLUT)
                            job = record.firstSaved ? nil : ExposureJob(id: record.id, originalOnly: true,
                                                                        bufferedBytes: original.count)
                        } else {
                            job = try await self.exposureStore.finish(second: original, parameters: snapshot,
                                                                      settings: settings)
                        }
                        if let job {
                            self.photoQueue.finishCapture(reservation, job: PhotoProcessingJob(original: Data(),
                                                                                               parameters: snapshot,
                                                                                               exposure: job))
                        } else {
                            self.photoQueue.cancelCapture(reservation)
                        }
                    } catch { self.photoQueue.cancelCapture(reservation); self.show(error) }
                    await self.reloadExposureState()
                    self.isPreparingExposure = false
                }
            }
        }
        let takePhoto = { [weak self] in
            guard let self else { return }
            self.updatePhotoOrientation()
            controller.capture(priority: shooting.capturePriority, flashEnabled: usesFlash, includeRAW: includeRAW,
                               rotationAngle: self.photoRotationAngle, completion: finishCapture)
        }
        guard shooting.shutterDelayEnabled else {
            takePhoto()
            return
        }
        let clock = ContinuousClock()
        let deadline = clock.now + .milliseconds(shooting.safeShutterDelayMilliseconds)
        delayedShutterTask = Task { [weak self] in
            try? await clock.sleep(until: deadline)
            guard let self else { return }
            self.delayedShutterTask = nil
            guard !Task.isCancelled, self.cameraReady else {
                self.photoQueue.cancelCapture(reservation)
                return
            }
            takePhoto()
        }
    }

    func handleMemoryWarning() {
        photoQueue.handleMemoryWarning()
        renderer?.engine.context.clearCaches()
    }

    private func updateSaveBackgroundTask(hasPendingPhotos: Bool) {
        if hasPendingPhotos && saveBackgroundTask == .invalid {
            saveBackgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Save photos") { [weak self] in
                self?.endSaveBackgroundTask()
            }
        } else if !hasPendingPhotos {
            endSaveBackgroundTask()
        }
    }

    private func endSaveBackgroundTask() {
        guard saveBackgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(saveBackgroundTask)
        saveBackgroundTask = .invalid
    }

    private func refresh() {
        presets = repository.state.presets.sorted(by: { $0.number < $1.number })
        selectedNumber = repository.state.selectedNumber
        reset()
    }

    private func publishPreview() {
        syncAutoMacroPolicy()
        renderer?.update(parameters: drawRound?.draw.parameters ?? draft,
                         showsGrain: drawRound != nil || shootingSettings.grainPreviewEnabled,
                         showsClipping: shootingSettings.clippingPreviewEnabled, exposure: exposurePreview)
    }

    private func syncAutoMacroPolicy() {
        controller?.setAutoMacroPolicy(enabled: autoMacroEnabled,
                                       allowed: drawRound == nil && !isApplyingDraw && !needsDrawExposureRestore,
                                       requiresRAW: usesRAW)
    }

    private func show(_ error: Error) {
        errorMessage = error.localizedDescription
        showsError = true
    }
}
