import AVFoundation
import Foundation
import UIKit
import CoreImage
import Observation

@MainActor
@Observable
final class CameraViewModel {
    private static let rawPreferenceKey = "camera.rawEnabled"
    private static let autoMacroPreferenceKey = "camera.autoMacroEnabled"
    private static let captureModeKey = "camera.captureMode"
    private static let slitFrameRateKey = "camera.slitFrameRate"
    private static let rollingShutterDurationKey = "camera.rollingShutterDuration"

    private(set) var presets: [FilterPreset]
    private(set) var availableLUTs: [CubeLUTReference]
    private(set) var selectedNumber: Int
    private var toneDraft: ProfileToneDraft
    var shootingSettings: ProfileShootingSettings {
        didSet {
            if shootingSettings.clippingPreviewEnabled != oldValue.clippingPreviewEnabled { publishPreview() }
        }
    }
    var editorVisible = false

    var errorMessage = ""
    var showsError = false
    private var photoOutputReady = false
    private var queueState: PhotoProcessingQueue.State
    var pendingPhotoCount: Int { queueState.savingCount }
    var isSaveQueueFull: Bool { !queueState.hasCapacity }
    private(set) var cameraReady = false
    private(set) var flashSupported = false
    private(set) var rawEnabled: Bool
    private var rawSupported = false
    private(set) var autoMacroEnabled: Bool
    private(set) var autoMacroSupported = false
    private var autoMacroActive = false
    private var autoExposureBias: Float = 0
    private var autoExposureRange = CameraController.preferredExposureRange
    private(set) var availableLenses: [CameraLensOption] = [.wide]
    private(set) var selectedLens: CameraLensSelection = .wide
    private(set) var isSwitchingLens = false
    let histogram = CameraHistogram()
    private var uncroppedFocusPoint: CGPoint?
    private var focusFrameSize: CGSize?
    private(set) var focusLocked = false
    private(set) var captureMode: CameraCaptureMode
    private(set) var exposureSettings = DoubleExposureSettings()
    private(set) var hasExposureFirst = false
    private(set) var exposureFailures: [ExposureRecord] = []
    private(set) var exposureStoredCount = 0
    private(set) var isPreparingExposure = true
    var exposureControlsVisible = false
    private(set) var drawEnabled: Bool
    private(set) var isApplyingDraw = false
    private var drawRound: CameraDrawRound?
    private var unfinishedDraw: CameraDrawRound? {
        didSet {
            let data = unfinishedDraw.flatMap { try? JSONEncoder().encode($0) }
            UserDefaults.standard.set(data, forKey: "camera.unfinishedDraw")
        }
    }
    private var needsDrawExposureRestore = false
    private var drawExposureLimits: DrawExposureLimits?
    private var pendingDrawExposureBias: Float?
    @ObservationIgnored private var drawRequest = 0
    private(set) var slitPhase: SlitScanPhase = .idle {
        didSet { updateSaveBackgroundTask(hasPendingPhotos: queueState.pendingCount > 0) }
    }
    let scanDisplay = SlitScanDisplay()
    var slitPreview: CGImage? {
        slitPhase == .idle ? slitReviews.first?.preview : scanDisplay.preview
    }
    private(set) var slitFrameSize: CGSize?
    private(set) var rollingShutterDuration: TimeInterval
    private(set) var rollingShutterSpeed: Double
    private(set) var slitScanSpeed: SlitScanSpeed
    private(set) var supportedSlitFrameRates: [SlitScanFrameRate] = [.automatic]
    private var selectedSlitFrameRate: SlitScanFrameRate
    private(set) var slitTorchSupported = false
    private(set) var slitTorchAvailable = false
    private(set) var slitTorchActive = false
    private struct SlitReview {
        let job: SlitScanJob
        var state: SlitScanStore.SaveState
        var preview: CGImage?
    }
    private var slitReviews: [SlitReview] = []
    private var isRestoringSlitDraft = true
    @ObservationIgnored private var slitRunID: UUID?
    private let slitStore = SlitScanStore()
    private var activeDrawRound: CameraDrawRound? { captureMode.usesSlitCapture ? nil : drawRound }

    var exposureEnabled: Bool { captureMode == .doubleExposure }
    var slitFrameRate: SlitScanFrameRate {
        supportedSlitFrameRates.contains(selectedSlitFrameRate) ? selectedSlitFrameRate : .automatic
    }
    var isCapturing: Bool { queueState.isCapturing || slitPhase.locksCamera }
    var canChangeCaptureMode: Bool { !isCapturing && !isSwitchingLens && !isPreparingExposure && !isApplyingDraw }
    var slitReviewMessage: String? {
        guard let review = slitReviews.first, slitPhase == .idle else { return nil }
        switch review.state {
        case .saving: return "Запись была прервана. Проверьте наличие снимка в «Фото» перед повтором."
        case .failed: return "Снимок ожидает повторного сохранения"
        case .pending, .saved: return "Сохранить накопленный снимок?"
        }
    }
    var slitReviewButtonTitle: String {
        slitReviews.first?.state == .pending ? "Сохранить" : "Повторить сохранение"
    }

    private(set) var draft: FilterParameters {
        get { toneDraft.active }
        set { toneDraft.active = newValue }
    }

    var drawSummary: String? { activeDrawRound?.adjustedDraw(using: drawExposureLimits).summary }
    var canResumeDraw: Bool {
        guard !captureMode.usesSlitCapture, drawRound == nil, let unfinishedDraw else { return false }
        return availableLenses.contains { $0.id == unfinishedDraw.lensSelection }
    }
    var canRollDraw: Bool {
        !captureMode.usesSlitCapture && drawEnabled && cameraReady && !isApplyingDraw && !isCapturing && !isSwitchingLens
            && !isPreparingExposure
    }
    var isDrawExposureManual: Bool { activeDrawRound?.draw.exposure != nil }
    var exposureBias: Float {
        guard isDrawExposureManual else { return autoExposureBias }
        return pendingDrawExposureBias ?? drawRound?.exposureBias ?? 0
    }
    var exposureRange: ClosedRange<Float> {
        guard let exposure = activeDrawRound?.draw.exposure else { return autoExposureRange }
        return drawExposureLimits?.biasRange(for: exposure, within: CameraController.preferredExposureRange) ?? 0...0
    }
    var canAdjustExposure: Bool {
        cameraReady && !slitPhase.locksCamera && !isSwitchingLens && !isApplyingDraw && !needsDrawExposureRestore
            && (activeDrawRound == nil || !isCapturing) && exposureRange.lowerBound < exposureRange.upperBound
    }
    private var usesDoubleExposure: Bool { exposureEnabled && drawRound == nil }
    private var captureParameters: FilterParameters {
        var parameters = activeDrawRound?.draw.parameters ?? draft
        if captureMode.usesSlitCapture { parameters.lut?.preservesColor = false }
        return parameters
    }
    private var usesRAW: Bool {
        rawEnabled && !captureMode.usesSlitCapture && !usesDoubleExposure && !captureParameters.usesColorLUT
    }

    var showsAutoMacro: Bool {
        cameraReady && autoMacroEnabled && autoMacroActive && selectedLens == .wide
            && activeDrawRound == nil && !isApplyingDraw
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
    @ObservationIgnored private var activeExposureID: UUID?
    @ObservationIgnored private var previewExposureID: UUID?
    @ObservationIgnored private var exposureRefreshGeneration = 0
    @ObservationIgnored private var settingsWriteTask: Task<Void, Never>?
    @ObservationIgnored private var saveBackgroundTask: UIBackgroundTaskIdentifier = .invalid
    @ObservationIgnored private var run = CameraRun()
    @ObservationIgnored private var permissionTask: Task<Void, Never>?
    @ObservationIgnored private var focusRequest = 0
    @ObservationIgnored private var cameraControlAvailable = false
    @ObservationIgnored private var photoRotationAngle: CGFloat = 90
    private var delayedShutterTask: Task<Void, Never>?

    var isWaitingForShutter: Bool { delayedShutterTask != nil || slitPhase == .waiting }

    var canShutter: Bool {
        if captureMode.usesSlitCapture, slitPhase.acceptsShutter { return cameraReady }
        guard cameraReady, !isSwitchingLens, !isPreparingExposure, !isApplyingDraw, !needsDrawExposureRestore,
              !slitPhase.locksCamera, queueState.canCapture else { return false }
        if captureMode.usesSlitCapture {
            return !editorVisible && !isRestoringSlitDraft && slitReviews.isEmpty && !isCapturing
        }
        return photoOutputReady && (!usesRAW || rawSupported)
            && (!usesDoubleExposure || (hasExposureFirst ? exposureFirst != nil : exposureStoredCount < 3))
    }

    private var exposurePreview: DoubleExposurePreview? {
        guard usesDoubleExposure, let exposureFirst else { return nil }
        return DoubleExposurePreview(first: exposureFirst, settings: exposureSettings)
    }

    init() {
        let defaults = UserDefaults.standard
        let savedMode = defaults.string(forKey: Self.captureModeKey)
        self.captureMode = savedMode.flatMap(CameraCaptureMode.init(persistedValue:)) ?? .photo
        self.selectedSlitFrameRate = SlitScanFrameRate(rawValue: defaults.integer(forKey: Self.slitFrameRateKey))
            ?? .automatic
        let savedDuration = defaults.object(forKey: Self.rollingShutterDurationKey) as? NSNumber
        self.rollingShutterDuration = RollingShutterTiming.duration(savedDuration?.doubleValue ?? RollingShutterTiming.initial)
        self.rollingShutterSpeed = RollingShutterSpeed.remembered(in: defaults)
        self.slitScanSpeed = SlitScanSpeed.remembered(in: defaults)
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
        self.queueState = photoQueue.state
        repository.onSaveFailure = { [weak self] in self?.show(CameraError.profileSaveFailed) }
        self.photoQueue.onStateChange = { [weak self] state in
            guard let self else { return }
            self.queueState = state
            self.updateSaveBackgroundTask(hasPendingPhotos: state.pendingCount > 0)
        }
        self.photoQueue.onFailure = { [weak self] error in self?.show(error) }
        self.photoQueue.onCompletion = { [weak self] job, outcome in
            guard let self else { return }
            if let scan = job.scan, case .failed(let error) = outcome {
                self.addSlitReview(scan, state: error == .slitSaveUnconfirmed ? .saving : .failed)
                if self.slitPhase == .idle { self.show(error) }
                return
            }
            guard job.exposure != nil else { return }
            if case .failed(let error) = outcome { self.show(error) }
            Task { await self.reloadExposureState() }
        }
        publishPreview()
        self.controller?.onPhotoReadinessChange = { [weak self] ready in self?.photoOutputReady = ready }
        self.controller?.observePhotoReadiness()
        self.controller?.onFlashSupportChange = { [weak self] supported in
            self?.flashSupported = supported
        }
        self.controller?.onTorchChange = { [weak self] supported, available, active in
            self?.slitTorchSupported = supported
            self?.slitTorchAvailable = available
            self?.slitTorchActive = active
        }
        self.controller?.onVideoFrameSize = { [weak self] size in self?.slitFrameSize = size }
        self.controller?.onVideoFrameRates = { [weak self] rates in self?.supportedSlitFrameRates = rates }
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
                  self.activeDrawRound == nil, !self.isApplyingDraw, !self.slitPhase.locksCamera,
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
        Task { await restoreSlitDraft() }
    }

    private func restoreExposure() async {
        let state = await exposureStore.snapshot()
        if UserDefaults.standard.string(forKey: Self.captureModeKey) == nil {
            captureMode = state.enabled ? .doubleExposure : .photo
        }
        syncAutoMacroPolicy()
        exposureSettings = state.settings
        // Resume a first-original write interrupted before the second capture.
        for record in state.records where !record.imported && !record.firstSaved && record.secondBytes == 0 {
            guard let reservation = photoQueue.beginCapture() else { break }
            do {
                let job = try await exposureStore.retry(record.id)
                photoQueue.finishCapture(reservation, job: PhotoProcessingJob(original: Data(), parameters: .initialAA,
                                                                              exposure: job))
            } catch {
                photoQueue.cancelCapture(reservation)
                show(error)
            }
        }
        await reloadExposureState()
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

    func setCaptureMode(_ mode: CameraCaptureMode) {
        guard mode != captureMode, canChangeCaptureMode else { return }
        guard activeDrawRound == nil || mode.usesSlitCapture else { return }
        if mode.usesSlitCapture, isDrawExposureManual || needsDrawExposureRestore {
            applyDrawExposure(nil) { self.commitCaptureMode(mode) }
        } else {
            commitCaptureMode(mode)
        }
    }

    func setSlitScanSpeed(_ speed: SlitScanSpeed) {
        guard captureMode == .slitScan, slitPhase.allowsSpeedAdjustment, speed != slitScanSpeed else { return }
        slitScanSpeed = speed
        speed.remember(in: .standard)
        if slitPhase == .recording { controller?.setSlitScanSpeed(speed) }
    }

    func setSlitFrameRate(_ rate: SlitScanFrameRate) {
        guard captureMode == .slitScan, !slitPhase.locksCamera, supportedSlitFrameRates.contains(rate) else { return }
        selectedSlitFrameRate = rate
        UserDefaults.standard.set(rate.rawValue, forKey: Self.slitFrameRateKey)
    }

    func setRollingShutterDuration(_ duration: TimeInterval) {
        guard captureMode == .rollingShutter, !slitPhase.locksCamera else { return }
        rollingShutterDuration = RollingShutterTiming.duration(duration)
        UserDefaults.standard.set(rollingShutterDuration, forKey: Self.rollingShutterDurationKey)
    }

    func setRollingShutterSpeed(_ value: Double) {
        guard captureMode == .rollingShutter, slitPhase.allowsSpeedAdjustment else { return }
        let speed = RollingShutterSpeed.clamped(value)
        guard rollingShutterSpeed != speed else { return }
        rollingShutterSpeed = speed
        RollingShutterSpeed.remember(speed, in: .standard)
        if slitPhase == .recording { controller?.setRollingShutterSpeed(speed) }
    }

    private func commitCaptureMode(_ mode: CameraCaptureMode) {
        let leavingSlitCapture = captureMode.usesSlitCapture && !mode.usesSlitCapture
        if leavingSlitCapture, let round = drawRound, round.lensSelection != selectedLens {
            // An unfinished draw remains resumable on its original lens.
            drawRound = nil
        }
        captureMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: Self.captureModeKey)
        publishPreview()
        if leavingSlitCapture {
            controller?.setSlitTorch(false)
            if cameraReady, let exposure = activeDrawRound?.adjustedDraw(using: drawExposureLimits).exposure {
                applyDrawExposure(exposure) {}
            }
        }
        guard !mode.usesSlitCapture else { return }
        Task {
            do { try await exposureStore.setEnabled(mode == .doubleExposure) } catch { show(error) }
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
        guard !cameraReady else { return }
        guard let controller else { show(CameraError.unavailable); return }
        guard let request = run.begin() else { return }
        permissionTask = Task { [weak self] in
            let permission: Bool
            switch AVCaptureDevice.authorizationStatus(for: .video) {
            case .authorized: permission = true
            case .notDetermined: permission = await AVCaptureDevice.requestAccess(for: .video)
            default: permission = false
            }
            guard let self, !Task.isCancelled, self.run.id == request else { return }
            guard permission else {
                self.run.stop()
                show(CameraError.permissionDenied)
                return
            }
            controller.start(onStateChange: { [weak self] ready in
                guard let self, self.run.id == request else { return }
                self.setCameraReady(ready)
            }) { [weak self] error in
                guard let self, self.run.finishStart(request) else { return }
                if let error { self.show(error) } else {
                    self.setCameraReady(true)
                }
            }
            // Request add-only access before the first capture, while camera startup is in progress.
            _ = await PhotoLibraryService.requestAddPermission()
        }
    }

    func stop() {
        run.stop()
        permissionTask?.cancel()
        permissionTask = nil
        setCameraReady(false)
        controller?.stop()
        focusRequest += 1
        uncroppedFocusPoint = nil
        focusFrameSize = nil
        focusLocked = false
    }

    private func setCameraReady(_ ready: Bool) {
        cameraReady = ready
        if !ready {
            delayedShutterTask?.cancel()
            if slitPhase == .waiting {
                delayedShutterTask = nil
                slitPhase = .idle
            }
            if slitPhase == .recording {
                slitPhase = .finishing
                controller?.endSlitScan(.interrupted)
            }
            needsDrawExposureRestore = needsDrawExposureRestore || isApplyingDraw || activeDrawRound?.draw.exposure != nil
            drawRequest += 1
            pendingDrawExposureBias = nil
            isApplyingDraw = false
        } else if needsDrawExposureRestore || isApplyingDraw || activeDrawRound?.draw.exposure != nil {
            // A session interruption can land between the hardware change and its callback.
            applyDrawExposure(activeDrawRound?.adjustedDraw(using: drawExposureLimits).exposure) {}
        } else {
            controller?.setExposureBias(autoExposureBias)
        }
    }

    func setRawEnabled(_ enabled: Bool) {
        guard !captureMode.usesSlitCapture, enabled != rawEnabled, !isCapturing else { return }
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
        guard !captureMode.usesSlitCapture, enabled != drawEnabled, !isApplyingDraw, !isCapturing else { return }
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

    func setHistogramVisible(_ visible: Bool) {
        controller?.setHistogramEnabled(visible)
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
        guard !captureMode.usesSlitCapture, draft.lut != nil else { return }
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
        guard var round = activeDrawRound, round.draw.exposure != nil else {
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
        guard activeDrawRound == nil, !isApplyingDraw, cameraReady, !isCapturing, !isSwitchingLens,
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
        if captureMode.usesSlitCapture {
            guard slitTorchAvailable, cameraReady, !editorVisible, !isSwitchingLens,
                  slitPhase == .idle || slitPhase.acceptsShutter else { return }
            controller?.toggleSlitTorch()
            return
        }
        guard drawRound == nil, !isApplyingDraw, !editorVisible, flashSupported,
              cameraReady, !isCapturing, !isSwitchingLens else { return }
        shootingSettings.flashEnabled.toggle()
        save()
    }

    func shutter() {
        if captureMode.usesSlitCapture {
            slitShutter()
            return
        }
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
        // Multi-stage captures need their terminal result before the next shutter.
        let release: (@MainActor @Sendable () -> Void)?
        if !usingExposure && !includeRAW && !usesFlash && drawRound == nil && !shooting.shutterDelayEnabled {
            release = { [weak self] in self?.photoQueue.releaseShutter(reservation) }
        } else {
            release = nil
        }
        let takePhoto = { [weak self] in
            guard let self else { return }
            self.updatePhotoOrientation()
            controller.capture(priority: shooting.capturePriority, flashEnabled: usesFlash, includeRAW: includeRAW,
                               rotationAngle: self.photoRotationAngle, onExposureEnd: release, completion: finishCapture)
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

    private func slitShutter() {
        guard canShutter, let controller else { return }
        switch slitPhase {
        case .waiting:
            delayedShutterTask?.cancel()
            delayedShutterTask = nil
            slitPhase = .idle
        case .recording:
            slitPhase = .finishing
            controller.endSlitScan(.stopped)
        case .idle:
            if shootingSettings.shutterDelayEnabled {
                slitPhase = .waiting
                let delay = shootingSettings.safeShutterDelayMilliseconds
                delayedShutterTask = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(delay))
                    guard !Task.isCancelled, let self, self.slitPhase == .waiting else { return }
                    self.delayedShutterTask = nil
                    self.beginSlitScan(with: controller)
                }
            } else {
                beginSlitScan(with: controller)
            }
        case .finishing, .saving:
            break
        }
    }

    private func beginSlitScan(with controller: CameraController) {
        guard let id = photoQueue.beginCapture() else {
            slitPhase = .idle
            return
        }
        let parameters = captureParameters
        let capture: CameraController.SlitCapture
        if captureMode == .rollingShutter {
            updatePhotoOrientation()
            let orientation = RollingShutterOrientation(rawValue: Int(photoRotationAngle)) ?? .portrait
            capture = .rolling(duration: rollingShutterDuration, orientation: orientation, speed: rollingShutterSpeed)
        } else {
            capture = .fixed(slitFrameRate, speed: slitScanSpeed)
        }
        slitRunID = id
        scanDisplay.reset()
        slitPhase = .recording
        controller.beginSlitScan(parameters: parameters, capture: capture) { [weak self] progress, elapsed in
            guard let self, self.slitRunID == id, self.slitPhase == .recording else { return }
            self.scanDisplay.updateProgress(progress, elapsed: elapsed)
        } preview: { [weak self] image, elapsed in
            guard let self, self.slitRunID == id, self.slitPhase == .recording else { return }
            self.scanDisplay.updatePreview(image, elapsed: self.captureMode == .slitScan ? elapsed : nil)
        } finish: { [weak self] image, reason, error in
            guard let self, self.slitRunID == id else { return }
            self.slitRunID = nil
            if let image {
                self.slitPhase = .finishing
                let draft = SlitScanDraft(id: id, image: image, parameters: parameters,
                                          grainSeed: UInt32.random(in: 0...0x00FF_FFFF),
                                          wasInterrupted: reason == .interrupted)
                if let error { self.show(error) }
                Task { await self.finishSlitScan(draft) }
            } else {
                self.photoQueue.cancelCapture(id)
                self.slitPhase = .idle
                self.scanDisplay.updatePreview(nil)
                if let error { self.show(error) }
            }
        }
    }

    private func finishSlitScan(_ draft: SlitScanDraft) async {
        defer {
            scanDisplay.updatePreview(nil)
            slitPhase = .idle
        }
        let store = slitStore.store(for: draft.id)
        do {
            let scan = try await store.stage(draft)
            if draft.wasInterrupted {
                addSlitReview(scan, state: .pending)
                photoQueue.cancelCapture(draft.id)
            } else {
                photoQueue.finishCapture(draft.id, job: PhotoProcessingJob(scan: scan))
            }
        } catch {
            addSlitReview(SlitScanJob(draft: draft, store: store), state: .failed)
            photoQueue.cancelCapture(draft.id)
            show(CameraError.slitDraftSaveFailed)
        }
    }

    private func restoreSlitDraft() async {
        defer { isRestoringSlitDraft = false }
        do {
            for store in try await slitStore.recoveryStores() {
                do {
                    if let (draft, state) = try await store.load() {
                        addSlitReview(SlitScanJob(draft: draft, store: store), state: state)
                    }
                } catch { show(error) }
            }
        } catch { show(error) }
    }

    private func addSlitReview(_ job: SlitScanJob, state: SlitScanStore.SaveState) {
        slitReviews.append(SlitReview(job: job, state: state))
        guard let engine = renderer?.engine else { return }
        Task {
            let preview = await Task.detached(priority: .userInitiated) { job.draft.preview(using: engine) }.value
            if let index = slitReviews.firstIndex(where: { $0.job.draft.id == job.draft.id }) {
                slitReviews[index].preview = preview
            }
        }
    }

    func retrySlitSave() {
        guard !isCapturing, pendingPhotoCount == 0, let review = slitReviews.first,
              let engine = renderer?.engine else { return }
        slitPhase = .saving
        Task {
            let job = review.job
            do {
                if review.state == .failed { try await job.store.persist(job.draft) }
                try await job.store.save(job.draft, using: engine)
                slitReviews.removeFirst()
            } catch {
                slitReviews[0].state = (try? await job.store.load()?.1) == .saving ? .saving : .failed
                show(error)
            }
            slitPhase = .idle
        }
    }

    func discardSlitDraft() {
        guard !isCapturing, let review = slitReviews.first else { return }
        slitPhase = .finishing
        Task {
            do {
                try await review.job.store.discard()
                slitReviews.removeFirst()
            } catch { show(error) }
            slitPhase = .idle
        }
    }

    func handleMemoryWarning() {
        photoQueue.handleMemoryWarning()
        FilmGrainFilter.releaseBuffers()
        renderer?.engine.context.clearCaches()
        if slitPhase == .recording {
            slitPhase = .finishing
            controller?.endSlitScan(.interrupted)
        }
    }

    private func updateSaveBackgroundTask(hasPendingPhotos: Bool) {
        let needsBackgroundTime = hasPendingPhotos || slitPhase == .recording ||
            slitPhase == .finishing || slitPhase == .saving
        if needsBackgroundTime && saveBackgroundTask == .invalid {
            saveBackgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Save photos") { [weak self] in
                self?.endSaveBackgroundTask()
            }
        } else if !needsBackgroundTime {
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
        renderer?.update(parameters: captureParameters,
                         showsGrain: activeDrawRound != nil || shootingSettings.grainPreviewEnabled,
                         showsClipping: shootingSettings.clippingPreviewEnabled, exposure: exposurePreview)
    }

    private func syncAutoMacroPolicy() {
        controller?.setAutoMacroPolicy(enabled: autoMacroEnabled,
                                       allowed: activeDrawRound == nil && !isApplyingDraw && !needsDrawExposureRestore,
                                       requiresRAW: usesRAW)
    }

    private func show(_ error: Error) {
        errorMessage = error.localizedDescription
        showsError = true
    }
}
