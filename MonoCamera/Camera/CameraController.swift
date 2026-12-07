import AVFoundation
import Foundation

private extension CapturePriority {
    var photoQualityPrioritization: AVCapturePhotoOutput.QualityPrioritization {
        switch self {
        case .quality: .quality
        case .balanced: .balanced
        }
    }
}

private extension CameraLens {
    var deviceType: AVCaptureDevice.DeviceType {
        switch self {
        case .ultraWide: .builtInUltraWideCamera
        case .wide: .builtInWideAngleCamera
        case .telephoto: .builtInTelephotoCamera
        }
    }
}

final class CameraController: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    static let preferredExposureRange: ClosedRange<Float> = -3...3
    private static let rawFormatsKeyPath = "availableRawPhotoPixelFormatTypes"

    struct CapturedPhoto: Sendable {
        let processed: Data
        let rawDNG: Data?
    }

    private struct MacroCamera {
        let device: AVCaptureDevice
        let ultraWide: AVCaptureDevice
        let zoomFactor: Double
    }

    let session = AVCaptureSession()
    private let photoOutput = AVCapturePhotoOutput()
    private let sessionQueue = DispatchQueue(label: "monocamera.session", qos: .userInitiated)
    private let videoQueue = DispatchQueue(label: "monocamera.video", qos: .userInteractive)
    private let renderer: MetalPreviewRenderer
    private var captureDevice: AVCaptureDevice?
    private var captureInput: AVCaptureDeviceInput?
    private var devicesByLens: [CameraLens: AVCaptureDevice] = [:]
    private var physicalLensOptions: [CameraLensOption] = []
    private var nativeZoomFactorsByLens: [CameraLens: [Double]] = [:]
    private var selectedLens: CameraLensSelection = .wide
    private var macroCamera: MacroCamera?
    private var macroCameraObservation: NSKeyValueObservation?
    private var autoMacro = AutoMacroState()
    private var macroSupportsRAW: Bool?
    private var lastPublishedMacroActive = false
    private var configured = false
    private var wantsRunning = false
    private var captures: [Int64: PhotoDelegate] = [:]
    // Accessed on videoQueue. Nil means the profile editor is closed.
    private var histogramFrameIndex: Int?
    private var exposureLocked = false
    private var usesDrawExposure = false
    private var pendingDraw: (id: UUID, completion: (Result<Void, Error>) -> Void)?
    private var lastFocusPoint: CGPoint?
    private var pendingExposureRelock: DispatchWorkItem?
    private var observers: [NSObjectProtocol] = []
    private var lastPublishedRawSupport: Bool?
    var onStateChange: ((Bool) -> Void)?
    var onExposureRange: (@MainActor (ClosedRange<Float>) -> Void)?
    var onCameraControlExposureChange: (@MainActor (Float) -> Void)?
    var onDrawExposureLimits: (@MainActor (DrawExposureLimits?) -> Void)?
    var onLensesAvailable: (@MainActor ([CameraLensOption], CameraLensSelection) -> Void)?
    var onFlashSupportChange: (@MainActor (Bool) -> Void)?
    var onRawSupportChange: (@MainActor (Bool) -> Void)?
    var onMacroAvailabilityChange: (@MainActor (Bool) -> Void)?
    var onMacroActiveChange: (@MainActor (Bool) -> Void)?
    var onHistogram: (([[Float]]) -> Void)?
    @MainActor private var pendingExposureUpdate: DispatchWorkItem?

    init(renderer: MetalPreviewRenderer) {
        self.renderer = renderer
        super.init()
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVCaptureSession.wasInterruptedNotification,
                                            object: session, queue: nil) { [weak self] _ in
            DispatchQueue.main.async { self?.onStateChange?(false) }
            self?.sessionQueue.async { [weak self] in self?.cancelPendingDraw() }
        })
        for name in [AVCaptureSession.interruptionEndedNotification, AVCaptureSession.runtimeErrorNotification] {
            observers.append(center.addObserver(forName: name, object: session, queue: nil) { [weak self] _ in
                self?.resumeAfterInterruption()
            })
        }
        // The Swift array overlay isn't observable by key path. Observe the AVFoundation property directly.
        photoOutput.addObserver(self, forKeyPath: Self.rawFormatsKeyPath, options: [], context: nil)
    }

    deinit {
        photoOutput.removeObserver(self, forKeyPath: Self.rawFormatsKeyPath)
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    override func observeValue(forKeyPath keyPath: String?, of object: Any?,
                               change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        guard keyPath == Self.rawFormatsKeyPath, (object as? AVCapturePhotoOutput) === photoOutput else {
            super.observeValue(forKeyPath: keyPath, of: object, change: change, context: context)
            return
        }
        sessionQueue.async { [weak self] in
            self?.updateMacroCamera()
            self?.publishRawSupport()
        }
    }

    func start(completion: @escaping (Error?) -> Void) {
        sessionQueue.async {
            self.wantsRunning = true
            if !self.configured {
                do {
                    try self.configure()
                    self.configured = true
                } catch {
                    DispatchQueue.main.async { completion(error) }
                    return
                }
            }
            if !self.session.isRunning {
                self.configureAppleProRAW()
                self.session.startRunning()
            }
            do {
                try self.refreshActiveLens()
            } catch {
                DispatchQueue.main.async { completion(error) }
                return
            }
            self.updateMacroCamera(prepareMainOnly: true)
            self.publishFlashSupport()
            self.publishRawSupport()
            self.publishDrawExposureLimits()
            DispatchQueue.main.async { completion(self.session.isRunning ? nil : CameraError.unavailable) }
        }
    }

    func stop() {
        sessionQueue.async {
            self.wantsRunning = false
            self.exposureLocked = false
            self.lastFocusPoint = nil
            self.pendingExposureRelock?.cancel()
            self.pendingExposureRelock = nil
            self.cancelPendingDraw()
            if self.session.isRunning { self.session.stopRunning() }
            self.restoreAutomaticFocusAndExposure()
            self.publishMacroActive()
        }
    }

    func focusAndExpose(at point: CGPoint, lock: Bool, completion: @escaping (Error?) -> Void) {
        sessionQueue.async {
            guard self.session.isRunning, let device = self.captureDevice else {
                DispatchQueue.main.async { completion(CameraError.unavailable) }
                return
            }
            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }
                guard device.isFocusPointOfInterestSupported,
                      device.isFocusModeSupported(.autoFocus),
                      self.usesDrawExposure || (device.isExposurePointOfInterestSupported &&
                          device.isExposureModeSupported(lock ? .autoExpose : .continuousAutoExposure)) else {
                    DispatchQueue.main.async { completion(CameraError.configurationFailed) }
                    return
                }
                self.exposureLocked = lock
                if lock, self.isUsingMacroCamera { self.applyMacroSwitching(toLockedDevice: device) }
                device.focusPointOfInterest = point
                device.focusMode = .autoFocus
                if !self.usesDrawExposure {
                    device.exposurePointOfInterest = point
                    device.exposureMode = lock ? .autoExpose : .continuousAutoExposure
                }
                self.pendingExposureRelock?.cancel()
                self.pendingExposureRelock = nil
                self.lastFocusPoint = point
                if !lock, self.isUsingMacroCamera { self.applyMacroSwitching(toLockedDevice: device) }
                self.sessionQueue.async { [weak self] in self?.updateMacroCamera() }
                DispatchQueue.main.async { completion(nil) }
            } catch {
                DispatchQueue.main.async { completion(error) }
            }
        }
    }

    private func restoreAutomaticFocusAndExposure() {
        guard let device = captureDevice else { return }
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            if device.isFocusModeSupported(.continuousAutoFocus) {
                device.focusMode = .continuousAutoFocus
            }
            if device.isExposureModeSupported(.continuousAutoExposure) {
                device.exposureMode = .continuousAutoExposure
            }
            if usesDrawExposure {
                resetDrawFrameDurations(on: device)
                usesDrawExposure = false
            }
        } catch {
            NSLog("Could not restore automatic focus and exposure: %@", String(describing: error))
        }
    }

    @MainActor
    func setExposureBias(_ bias: Float, synchronizesCameraControl: Bool = true) {
        pendingExposureUpdate?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.usesDrawExposure, let device = self.captureDevice else { return }
            let range = self.exposureRange(for: device)
            let value = min(range.upperBound, max(range.lowerBound, bias))
            if #available(iOS 18.0, *), synchronizesCameraControl,
               let slider = self.cameraControlSlider, slider.value != value {
                slider.value = value
            }
            do {
                try device.lockForConfiguration()
                device.setExposureTargetBias(value, completionHandler: nil)
                if self.exposureLocked,
                   device.isExposureModeSupported(.continuousAutoExposure),
                   device.isExposureModeSupported(.autoExpose) {
                    // Meter with the new EV while dragging, then return to one-shot exposure.
                    device.exposureMode = .continuousAutoExposure
                    self.pendingExposureRelock?.cancel()
                    let relock = DispatchWorkItem { [weak self, weak device] in
                        guard let self, let device, self.exposureLocked, !self.usesDrawExposure,
                              self.captureDevice === device else { return }
                        do {
                            try device.lockForConfiguration()
                            device.exposureMode = .autoExpose
                            device.unlockForConfiguration()
                        } catch {
                            NSLog("Exposure relock failed: %@", String(describing: error))
                        }
                    }
                    self.pendingExposureRelock = relock
                    self.sessionQueue.asyncAfter(deadline: .now() + .milliseconds(180), execute: relock)
                }
                device.unlockForConfiguration()
            } catch {
                NSLog("Exposure adjustment failed: %@", String(describing: error))
            }
        }
        pendingExposureUpdate = work
        if synchronizesCameraControl {
            // Coalesce changes from the screen slider. Camera Control already delivers changes at its own rate.
            sessionQueue.asyncAfter(deadline: .now() + .milliseconds(24), execute: work)
        } else {
            sessionQueue.async(execute: work)
        }
    }

    func setCameraControlAvailability(_ available: Bool, exposureBias: Float) {
        guard #available(iOS 18.0, *) else { return }
        sessionQueue.async {
            if available, self.session.supportsControls, let device = self.captureDevice {
                self.installCameraControlSlider(in: self.exposureRange(for: device), bias: exposureBias)
            } else if let slider = self.cameraControlSlider {
                self.session.removeControl(slider)
            }
        }
    }

    @available(iOS 18.0, *)
    private var cameraControlSlider: AVCaptureSlider? {
        session.controls.first as? AVCaptureSlider
    }

    @available(iOS 18.0, *)
    private func installCameraControlSlider(in range: ClosedRange<Float>, bias: Float) {
        if let slider = cameraControlSlider { session.removeControl(slider) }
        guard range.lowerBound < range.upperBound else { return }

        let slider = AVCaptureSlider("EV", symbolName: "plusminus.circle", in: range)
        slider.localizedValueFormat = "%@ EV"
        if range.contains(0) { slider.prominentValues = [0] }
        slider.setActionQueue(sessionQueue) { [weak self, weak slider] value in
            guard let self, let slider, self.cameraControlSlider === slider, slider.value == value else { return }
            DispatchQueue.main.async { self.onCameraControlExposureChange?(value) }
        }
        slider.value = min(range.upperBound, max(range.lowerBound, bias))
        guard session.canAddControl(slider) else { return }
        if session.controlsDelegate == nil { session.setControlsDelegate(self, queue: sessionQueue) }
        session.addControl(slider)
    }

    private func resumeAfterInterruption() {
        sessionQueue.async {
            guard self.wantsRunning, self.configured else { return }
            self.cancelPendingDraw()
            if !self.session.isRunning {
                self.configureAppleProRAW()
                self.session.startRunning()
            }
            do {
                try self.refreshActiveLens()
            } catch {
                DispatchQueue.main.async { self.onStateChange?(false) }
                return
            }
            self.updateMacroCamera(prepareMainOnly: true)
            let ready = self.session.isRunning
            self.publishFlashSupport()
            self.publishRawSupport()
            self.publishDrawExposureLimits()
            DispatchQueue.main.async { self.onStateChange?(ready) }
        }
    }

    private var supportsFlash: Bool {
        photoOutput.supportedFlashModes.contains(.on)
    }

    private func publishFlashSupport() {
        let supported = supportsFlash
        DispatchQueue.main.async { self.onFlashSupportChange?(supported) }
    }

    private func configureAppleProRAW() {
        let supported = photoOutput.isAppleProRAWSupported
        if photoOutput.isAppleProRAWEnabled != supported {
            photoOutput.isAppleProRAWEnabled = supported
        }
    }

    func setAutoMacroPolicy(enabled: Bool, allowed: Bool, requiresRAW: Bool) {
        sessionQueue.async {
            guard self.autoMacro.update(enabled: enabled, allowed: allowed, requiresRAW: requiresRAW) else { return }
            self.updateMacroCamera(prepareMainOnly: true)
        }
    }

    func skipMacroForNextPhoto(completion: @escaping (Error?) -> Void) {
        sessionQueue.async {
            guard self.session.isRunning, self.captures.isEmpty,
                  self.autoMacro.canUseMacro(at: self.selectedLens, supportsRAW: self.macroSupportsRAW),
                  let wide = self.devicesByLens[.wide] else {
                DispatchQueue.main.async { completion(nil) }
                return
            }
            do {
                if self.isUsingMacroCamera {
                    let bias = self.captureDevice?.exposureTargetBias ?? 0
                    try self.changeInput(to: wide, zoomFactor: 1, exposureBias: bias)
                    self.publishInputChange()
                }
                self.autoMacro.skipNextPhoto()
                DispatchQueue.main.async { completion(nil) }
            } catch {
                DispatchQueue.main.async { completion(error) }
            }
        }
    }

    private var isUsingMacroCamera: Bool {
        guard let macroCamera else { return false }
        return captureDevice === macroCamera.device
    }

    private var isMacroActive: Bool {
        guard isUsingMacroCamera, let macroCamera else { return false }
        return macroInputMode == .automatic
            && macroCamera.device.activePrimaryConstituent?.uniqueID == macroCamera.ultraWide.uniqueID
    }

    private var macroInputMode: AutoMacroState.InputMode {
        autoMacro.inputMode(at: selectedLens, supportsRAW: macroSupportsRAW)
    }

    private var captureZoomFactor: Double {
        isUsingMacroCamera ? (macroCamera?.zoomFactor ?? 1) : selectedLens.deviceZoomFactor
    }

    private func publishMacroActive() {
        let active = session.isRunning && isMacroActive
        guard active != lastPublishedMacroActive else { return }
        lastPublishedMacroActive = active
        DispatchQueue.main.async { self.onMacroActiveChange?(active) }
    }

    private func applyMacroSwitching(toLockedDevice device: AVCaptureDevice, preparing: Bool = false) {
        guard let macroCamera else { return }
        let behavior: AVCaptureDevice.PrimaryConstituentDeviceSwitchingBehavior
        if exposureLocked || !captures.isEmpty {
            behavior = .locked
        } else if macroInputMode == .automatic {
            behavior = .auto
        } else if preparing || device.activePrimaryConstituent == nil {
            // Let AVFoundation select the 1× constituent as the new input comes online.
            behavior = .restricted
        } else {
            behavior = .locked
        }
        if behavior != .locked {
            let fallbacks = behavior == .auto ? [macroCamera.ultraWide] : []
            if device.fallbackPrimaryConstituentDevices != fallbacks {
                device.fallbackPrimaryConstituentDevices = fallbacks
            }
        }
        guard device.primaryConstituentDeviceSwitchingBehavior != behavior else { return }
        device.setPrimaryConstituentDeviceSwitchingBehavior(behavior, restrictedSwitchingBehaviorConditions: [])
    }

    private func updateMacroCamera(prepareMainOnly: Bool = false, requireKnownPrimary: Bool = false) {
        guard wantsRunning, session.isRunning, captures.isEmpty, !usesDrawExposure,
              let macroCamera, let wide = devicesByLens[.wide] else { return }
        let inputMode = macroInputMode
        let prepareVirtual = inputMode == .automatic || (inputMode == .mainOnly && prepareMainOnly)
        let bias = captureDevice?.exposureTargetBias ?? 0
        do {
            var changedInput = false
            if prepareVirtual && !isUsingMacroCamera && !exposureLocked {
                try changeInput(to: macroCamera.device, zoomFactor: macroCamera.zoomFactor, exposureBias: bias)
                changedInput = true
            }
            if isUsingMacroCamera {
                if let connection = photoOutput.connection(with: .video) {
                    macroSupportsRAW = preferredRawFormat(for: macroCamera.device, connection: connection) != nil
                }
                let primary = macroCamera.device.activePrimaryConstituent
                let canKeepMain = primary?.uniqueID == wide.uniqueID || (primary == nil && !requireKnownPrimary)
                if inputMode == .physical || !autoMacro.hasRequiredFormat(supportsRAW: macroSupportsRAW)
                    || (inputMode == .mainOnly && !canKeepMain) {
                    try changeInput(to: wide, zoomFactor: 1, exposureBias: bias)
                    changedInput = true
                } else {
                    try macroCamera.device.lockForConfiguration()
                    applyMacroSwitching(toLockedDevice: macroCamera.device)
                    macroCamera.device.unlockForConfiguration()
                }
            }
            if changedInput { publishInputChange() } else { publishMacroActive() }
        } catch {
            NSLog("Could not configure Auto Macro: %@", String(describing: error))
            // Keep ordinary capture available if AVFoundation rejects the optional virtual input.
            guard !isUsingMacroCamera else {
                resetCaptureConfiguration()
                DispatchQueue.main.async { self.onStateChange?(false) }
                return
            }
            self.macroCamera = nil
            macroCameraObservation = nil
            DispatchQueue.main.async { self.onMacroAvailabilityChange?(false) }
            publishInputChange()
        }
    }

    private func preferredRawFormat(for device: AVCaptureDevice, connection: AVCaptureConnection) -> OSType? {
        let formats = photoOutput.availableRawPhotoPixelFormatTypes
        if let proRAW = formats.first(where: AVCapturePhotoOutput.isAppleProRAWPixelFormat) {
            return proRAW
        }
        // AVFoundation rejects Bayer RAW requests if the sensor or output is zoomed.
        guard device.videoZoomFactor == 1, connection.videoScaleAndCropFactor == 1 else { return nil }
        return formats.first(where: AVCapturePhotoOutput.isBayerRAWPixelFormat)
    }

    private func publishRawSupport() {
        let supported: Bool
        if let device = captureDevice, let connection = photoOutput.connection(with: .video) {
            supported = preferredRawFormat(for: device, connection: connection) != nil
        } else {
            supported = false
        }
        guard lastPublishedRawSupport != supported else { return }
        lastPublishedRawSupport = supported
        DispatchQueue.main.async { self.onRawSupportChange?(supported) }
    }

    private func publishDrawExposureLimits() {
        let device = isUsingMacroCamera ? devicesByLens[.wide] : captureDevice
        let limits = device.flatMap(Self.drawExposureLimits)
        DispatchQueue.main.async { self.onDrawExposureLimits?(limits) }
    }

    private static func drawExposureLimits(for device: AVCaptureDevice) -> DrawExposureLimits? {
        let format = device.activeFormat
        let minSeconds = format.minExposureDuration.seconds
        let maxSeconds = format.maxExposureDuration.seconds
        guard device.isExposureModeSupported(.custom), minSeconds.isFinite, minSeconds > 0,
              maxSeconds.isFinite, minSeconds <= maxSeconds,
              format.minISO.isFinite, format.maxISO.isFinite,
              format.minISO > 0, format.minISO <= format.maxISO else { return nil }
        return DrawExposureLimits(minSeconds: minSeconds, maxSeconds: maxSeconds,
                                  minISO: format.minISO, maxISO: format.maxISO)
    }

    func applyDrawExposure(_ exposure: DrawExposure?, completion: @escaping (Result<Void, Error>) -> Void) {
        sessionQueue.async {
            self.cancelPendingDraw()
            if exposure == nil && !self.usesDrawExposure {
                DispatchQueue.main.async { completion(.success(())) }
                return
            }
            guard let device = self.captureDevice else {
                DispatchQueue.main.async { completion(.failure(CameraError.unavailable)) }
                return
            }
            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }
                guard let exposure else {
                    if let point = self.lastFocusPoint, device.isExposurePointOfInterestSupported {
                        device.exposurePointOfInterest = point
                    }
                    let mode: AVCaptureDevice.ExposureMode = self.exposureLocked && device.isExposureModeSupported(.autoExpose)
                        ? .autoExpose : .continuousAutoExposure
                    guard device.isExposureModeSupported(mode) else { throw CameraError.configurationFailed }
                    device.exposureMode = mode
                    self.resetDrawFrameDurations(on: device)
                    self.usesDrawExposure = false
                    DispatchQueue.main.async { completion(.success(())) }
                    return
                }
                guard self.session.isRunning, !self.session.isInterrupted else { throw CameraError.unavailable }
                guard let limits = Self.drawExposureLimits(for: device),
                      (limits.minSeconds...limits.maxSeconds).contains(exposure.seconds),
                      (limits.minISO...limits.maxISO).contains(exposure.iso) else {
                    throw CameraError.configurationFailed
                }
                let format = device.activeFormat
                // Round to CMTime inside the inclusive native range even at a format boundary.
                let rounded = CMTime(seconds: exposure.seconds, preferredTimescale: 1_000_000_000)
                let duration = max(format.minExposureDuration, min(format.maxExposureDuration, rounded))
                self.pendingExposureRelock?.cancel()
                self.pendingExposureRelock = nil
                self.usesDrawExposure = true
                let id = UUID()
                self.pendingDraw = (id, completion)
                device.setExposureModeCustom(duration: duration, iso: exposure.iso) { _ in
                    self.sessionQueue.async {
                        guard self.pendingDraw?.id == id else { return }
                        self.pendingDraw = nil
                        let applied = self.session.isRunning && !self.session.isInterrupted && device.exposureMode == .custom
                        DispatchQueue.main.async { completion(applied ? .success(()) : .failure(CameraError.unavailable)) }
                    }
                }
            } catch {
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }
    }

    private func cancelPendingDraw() {
        guard let pending = pendingDraw else { return }
        pendingDraw = nil
        DispatchQueue.main.async { pending.completion(.failure(CameraError.unavailable)) }
    }

    private func resetDrawFrameDurations(on device: AVCaptureDevice) {
        // Long custom exposures can extend frame durations. Normal shooting uses the format defaults.
        if #available(iOS 18, *), device.isAutoVideoFrameRateEnabled { return }
        device.activeVideoMinFrameDuration = .invalid
        device.activeVideoMaxFrameDuration = .invalid
    }

    func capture(priority: CapturePriority, flashEnabled: Bool, includeRAW: Bool, rotationAngle: CGFloat,
                 completion: @escaping (Result<CapturedPhoto, Error>) -> Void) {
        sessionQueue.async {
            if self.isUsingMacroCamera && (includeRAW || self.macroInputMode == .mainOnly) {
                self.updateMacroCamera(requireKnownPrimary: true)
            }
            guard self.session.isRunning, let device = self.captureDevice,
                  let connection = self.photoOutput.connection(with: .video) else {
                DispatchQueue.main.async { completion(.failure(CameraError.unavailable)) }
                return
            }
            guard self.pendingDraw == nil,
                  device.videoZoomFactor == CGFloat(self.captureZoomFactor),
                  self.supportsCaptureZoom(self.captureZoomFactor, on: device),
                  !self.usesDrawExposure || device.exposureMode == .custom else {
                DispatchQueue.main.async { completion(.failure(CameraError.configurationFailed)) }
                return
            }
            if flashEnabled, !self.supportsFlash || !device.isFlashAvailable {
                DispatchQueue.main.async { completion(.failure(CameraError.flashUnavailable)) }
                return
            }
            let format: [String: Any]
            if self.photoOutput.availablePhotoCodecTypes.contains(.hevc) {
                format = [AVVideoCodecKey: AVVideoCodecType.hevc]
            } else {
                format = [AVVideoCodecKey: AVVideoCodecType.jpeg]
            }
            let settings: AVCapturePhotoSettings
            let usesBayerRAW: Bool
            if includeRAW {
                guard let rawFormat = self.preferredRawFormat(for: device, connection: connection) else {
                    self.publishRawSupport()
                    DispatchQueue.main.async { completion(.failure(CameraError.rawUnavailable)) }
                    return
                }
                settings = AVCapturePhotoSettings(rawPixelFormatType: rawFormat, processedFormat: format)
                usesBayerRAW = AVCapturePhotoOutput.isBayerRAWPixelFormat(rawFormat)
            } else {
                settings = AVCapturePhotoSettings(format: format)
                usesBayerRAW = false
            }
            // AVFoundation may override manual ISO and duration for multi-frame fusion at higher priorities.
            let requestedPriority = self.usesDrawExposure || usesBayerRAW ? .speed : priority.photoQualityPrioritization
            let maximumPriority = self.photoOutput.maxPhotoQualityPrioritization
            settings.photoQualityPrioritization = requestedPriority.rawValue <= maximumPriority.rawValue
                ? requestedPriority : maximumPriority
            settings.flashMode = flashEnabled ? .on : .off
            if self.isUsingMacroCamera {
                settings.isAutoVirtualDeviceFusionEnabled = false
            }

            // The photo output records the orientation in the original's metadata.
            guard connection.isVideoRotationAngleSupported(rotationAngle) else {
                DispatchQueue.main.async { completion(.failure(CameraError.configurationFailed)) }
                return
            }
            if connection.videoRotationAngle != rotationAngle {
                connection.videoRotationAngle = rotationAngle
            }

            let identifier = settings.uniqueID
            let delegate = PhotoDelegate(requiresFlash: flashEnabled, requiresRAW: includeRAW) { [weak self] result in
                guard let self else { return }
                self.sessionQueue.async {
                    self.captures.removeValue(forKey: identifier)
                    self.autoMacro.didFinishPhoto(captured: (try? result.get()) != nil)
                    self.updateMacroCamera()
                    DispatchQueue.main.async { completion(result) }
                }
            }
            self.captures[identifier] = delegate
            if self.isUsingMacroCamera {
                do {
                    try device.lockForConfiguration()
                    self.applyMacroSwitching(toLockedDevice: device)
                    device.unlockForConfiguration()
                } catch {
                    self.captures.removeValue(forKey: identifier)
                    DispatchQueue.main.async { completion(.failure(error)) }
                    return
                }
            }
            self.photoOutput.capturePhoto(with: settings, delegate: delegate)
        }
    }

    func switchLens(to lens: CameraLensSelection, exposureBias: Float,
                    completion: @escaping (Error?) -> Void) {
        sessionQueue.async {
            guard self.session.isRunning, self.captures.isEmpty, !self.usesDrawExposure,
                  let device = self.devicesByLens[lens.lens] else {
                DispatchQueue.main.async { completion(CameraError.unavailable) }
                return
            }
            do {
                try self.changeInput(to: device, zoomFactor: lens.deviceZoomFactor, exposureBias: exposureBias)
                self.selectedLens = lens
                self.nativeZoomFactorsByLens[lens.lens] = Self.nativeZoomFactors(for: device)
                self.updateMacroCamera(prepareMainOnly: true)
                self.publishInputChange()
                self.publishLenses()
                DispatchQueue.main.async { completion(nil) }
            } catch {
                if self.captureDevice === device {
                    do {
                        try self.refreshActiveLens()
                    } catch {
                        self.resetCaptureConfiguration()
                        DispatchQueue.main.async { self.onStateChange?(false) }
                    }
                }
                if self.configured { self.configureAppleProRAW() }
                self.publishRawSupport()
                DispatchQueue.main.async { completion(error) }
            }
        }
    }

    private func changeInput(to device: AVCaptureDevice, zoomFactor: Double, exposureBias: Float) throws {
        guard let previousInput = captureInput else { throw CameraError.unavailable }
        if previousInput.device === device {
            // A crop on the same sensor preserves the current focus and exposure lock.
            try setZoom(zoomFactor, on: device)
            return
        }

        let newInput = try AVCaptureDeviceInput(device: device)
        _ = try configureCameraControls(for: device, exposureBias: exposureBias,
                                        point: lastFocusPoint, lock: exposureLocked)
        guard replaceInput(previousInput, with: newInput) else { throw CameraError.configurationFailed }
        do {
            // The photo preset can choose a different format after attaching the input.
            let range = try configureCameraControls(for: device, exposureBias: exposureBias,
                                                    point: lastFocusPoint, lock: exposureLocked,
                                                    zoomFactor: zoomFactor)
            captureInput = newInput
            captureDevice = device
            pendingExposureRelock?.cancel()
            pendingExposureRelock = nil
            configureAppleProRAW()
            if #available(iOS 18.0, *), cameraControlSlider != nil {
                installCameraControlSlider(in: range, bias: exposureBias)
            }
            DispatchQueue.main.async { self.onExposureRange?(range) }
        } catch {
            do {
                guard replaceInput(newInput, with: previousInput) else { throw CameraError.configurationFailed }
                try refreshActiveLens()
                publishInputChange()
            } catch {
                resetCaptureConfiguration()
                DispatchQueue.main.async { self.onStateChange?(false) }
            }
            throw error
        }
    }

    private func publishInputChange() {
        configureAppleProRAW()
        applyPortraitPreviewRotation()
        renderer.clear()
        publishFlashSupport()
        publishRawSupport()
        publishDrawExposureLimits()
        publishMacroActive()
    }

    private func configure() throws {
        let virtualTypes: [AVCaptureDevice.DeviceType] = [
            .builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera
        ]
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: CameraLens.allCases.map(\.deviceType) + virtualTypes,
            mediaType: .video, position: .back
        )
        devicesByLens = Dictionary(uniqueKeysWithValues: CameraLens.allCases.compactMap { lens in
            discovery.devices.first(where: { $0.deviceType == lens.deviceType }).map { (lens, $0) }
        })
        guard let device = devicesByLens[.wide] else {
            throw CameraError.unavailable
        }
        var zoomFactors: [CameraLens: Double] = [.wide: 1]
        for type in virtualTypes {
            guard let virtualCamera = discovery.devices.first(where: { $0.deviceType == type }) else { continue }
            let lenses = virtualCamera.constituentDevices.map { constituent in
                devicesByLens.first { $0.value.uniqueID == constituent.uniqueID }?.key
            }
            let factors = CameraLens.zoomFactors(
                for: lenses, switchOverFactors: virtualCamera.virtualDeviceSwitchOverVideoZoomFactors.map(\.doubleValue)
            )
            zoomFactors.merge(factors) { existing, _ in existing }
        }
        physicalLensOptions = CameraLens.allCases.compactMap { lens in
            devicesByLens[lens].map { _ in CameraLensOption(lens: lens, zoomFactor: zoomFactors[lens]) }
        }
        let input = try AVCaptureDeviceInput(device: device)
        do {
            try configureSession(with: input)
            nativeZoomFactorsByLens = [:]
            // Inspect the actual .photo format with both outputs installed before offering a second lens's crop.
            for option in physicalLensOptions where option.id.lens != .wide && option.zoomFactor != nil {
                guard let otherDevice = devicesByLens[option.id.lens],
                      otherDevice.formats.contains(where: { !$0.secondaryNativeResolutionZoomFactors.isEmpty }),
                      let otherInput = try? AVCaptureDeviceInput(device: otherDevice),
                      replaceInput(input, with: otherInput) else { continue }
                nativeZoomFactorsByLens[option.id.lens] = Self.nativeZoomFactors(for: otherDevice)
                guard replaceInput(otherInput, with: input) else { throw CameraError.configurationFailed }
            }
            let range = try configureCameraControls(for: device, exposureBias: 0,
                                                    point: nil, lock: false, zoomFactor: 1)
            captureDevice = device
            captureInput = input
            selectedLens = .wide
            let virtualCameras = virtualTypes.compactMap { type in
                discovery.devices.first { $0.deviceType == type }
            }
            configureMacroCamera(in: virtualCameras)
            applyPortraitPreviewRotation()
            DispatchQueue.main.async { self.onExposureRange?(range) }
        } catch {
            resetCaptureConfiguration()
            throw error
        }
    }

    private func configureMacroCamera(in devices: [AVCaptureDevice]) {
        macroCamera = nil
        macroCameraObservation = nil
        macroSupportsRAW = nil
        if let wide = devicesByLens[.wide], let ultraWide = devicesByLens[.ultraWide],
           ultraWide.isFocusModeSupported(.continuousAutoFocus),
           ultraWide.minimumFocusDistance > 0, wide.minimumFocusDistance > ultraWide.minimumFocusDistance {
            for device in devices where device.isVirtualDevice {
                let constituents = device.constituentDevices
                let factors = device.virtualDeviceSwitchOverVideoZoomFactors
                guard device.primaryConstituentDeviceSwitchingBehavior != .unsupported,
                      device.supportedFallbackPrimaryConstituentDevices.contains(ultraWide),
                      let wideIndex = constituents.firstIndex(of: wide), wideIndex > 0,
                      factors.indices.contains(wideIndex - 1) else { continue }
                macroCamera = MacroCamera(device: device, ultraWide: ultraWide,
                                          zoomFactor: factors[wideIndex - 1].doubleValue)
                macroCameraObservation = device.observe(\.activePrimaryConstituent, options: [.new]) { [weak self] _, _ in
                    self?.sessionQueue.async { [weak self] in
                        self?.updateMacroCamera()
                        self?.publishMacroActive()
                        self?.publishRawSupport()
                    }
                }
                break
            }
        }
        let supported = macroCamera != nil
        DispatchQueue.main.async { self.onMacroAvailabilityChange?(supported) }
    }

    private func configureSession(with input: AVCaptureDeviceInput) throws {
        let video = AVCaptureVideoDataOutput()
        video.alwaysDiscardsLateVideoFrames = true
        video.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        video.setSampleBufferDelegate(self, queue: videoQueue)

        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.sessionPreset = .photo
        guard session.canAddInput(input) else { throw CameraError.configurationFailed }
        session.addInput(input)
        guard session.canAddOutput(video), session.canAddOutput(photoOutput) else {
            throw CameraError.configurationFailed
        }
        session.addOutput(video)
        session.addOutput(photoOutput)
        photoOutput.maxPhotoQualityPrioritization = .quality
    }

    private func replaceInput(_ current: AVCaptureDeviceInput, with replacement: AVCaptureDeviceInput) -> Bool {
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.removeInput(current)
        let canReplace = session.canAddInput(replacement)
        session.addInput(canReplace ? replacement : current)
        return canReplace
    }

    private func resetCaptureConfiguration() {
        if session.isRunning { session.stopRunning() }
        session.beginConfiguration()
        for input in session.inputs { session.removeInput(input) }
        for output in session.outputs { session.removeOutput(output) }
        session.commitConfiguration()
        captureInput = nil
        captureDevice = nil
        configured = false
        renderer.clear()
        publishMacroActive()
    }

    private static func nativeZoomFactors(for device: AVCaptureDevice) -> [Double] {
        device.activeFormat.secondaryNativeResolutionZoomFactors.map(Double.init).filter {
            $0 > 1 && CGFloat($0) <= device.maxAvailableVideoZoomFactor
                && CGFloat($0) >= device.minAvailableVideoZoomFactor
        }
    }

    private static func supportsZoom(_ factor: Double, on device: AVCaptureDevice) -> Bool {
        factor == 1 || nativeZoomFactors(for: device).contains(factor)
    }

    private func supportsCaptureZoom(_ factor: Double, on device: AVCaptureDevice) -> Bool {
        if let macroCamera, device === macroCamera.device {
            return factor == macroCamera.zoomFactor && CGFloat(factor) >= device.minAvailableVideoZoomFactor
                && CGFloat(factor) <= device.maxAvailableVideoZoomFactor
        }
        return Self.supportsZoom(factor, on: device)
    }

    private func setZoom(_ factor: Double, on device: AVCaptureDevice) throws {
        try device.lockForConfiguration()
        defer { device.unlockForConfiguration() }
        try applyZoom(factor, toLockedDevice: device)
    }

    private func applyZoom(_ factor: Double, toLockedDevice device: AVCaptureDevice) throws {
        guard supportsCaptureZoom(factor, on: device) else { throw CameraError.configurationFailed }
        let requested = CGFloat(factor)
        if device.videoZoomFactor != requested {
            device.videoZoomFactor = requested
            guard device.videoZoomFactor == requested else { throw CameraError.configurationFailed }
        }
    }

    private func refreshActiveLens() throws {
        guard let device = captureDevice else { throw CameraError.unavailable }
        if isUsingMacroCamera {
            try setZoom(captureZoomFactor, on: device)
            publishLenses()
            return
        }
        nativeZoomFactorsByLens[selectedLens.lens] = Self.nativeZoomFactors(for: device)
        if !Self.supportsZoom(selectedLens.deviceZoomFactor, on: device) {
            try setZoom(1, on: device)
            selectedLens = CameraLensSelection(lens: selectedLens.lens)
        } else if device.videoZoomFactor != CGFloat(selectedLens.deviceZoomFactor) {
            try setZoom(selectedLens.deviceZoomFactor, on: device)
        }
        publishLenses()
    }

    private func publishLenses() {
        let options = CameraLensOption.available(physical: physicalLensOptions,
                                                 nativeZoomFactors: nativeZoomFactorsByLens)
        let selected = selectedLens
        DispatchQueue.main.async { self.onLensesAvailable?(options, selected) }
    }

    private func exposureRange(for device: AVCaptureDevice) -> ClosedRange<Float> {
        let lower = max(Self.preferredExposureRange.lowerBound, device.minExposureTargetBias)
        let upper = min(Self.preferredExposureRange.upperBound, device.maxExposureTargetBias)
        return lower <= upper ? lower...upper : 0...0
    }

    private func configureCameraControls(for device: AVCaptureDevice, exposureBias: Float,
                                         point: CGPoint?, lock: Bool,
                                         zoomFactor: Double? = nil) throws -> ClosedRange<Float> {
        let range = exposureRange(for: device)
        guard !lock || (point != nil && device.isFocusPointOfInterestSupported &&
                        device.isExposurePointOfInterestSupported &&
                        device.isFocusModeSupported(.autoFocus) &&
                        device.isExposureModeSupported(.autoExpose)) else {
            throw CameraError.configurationFailed
        }
        try device.lockForConfiguration()
        defer { device.unlockForConfiguration() }
        if let macroCamera, device === macroCamera.device {
            applyMacroSwitching(toLockedDevice: device, preparing: true)
        }
        if let zoomFactor { try applyZoom(zoomFactor, toLockedDevice: device) }
        device.setExposureTargetBias(min(range.upperBound, max(range.lowerBound, exposureBias)),
                                     completionHandler: nil)
        if let point {
            if device.isFocusPointOfInterestSupported { device.focusPointOfInterest = point }
            if device.isExposurePointOfInterestSupported { device.exposurePointOfInterest = point }
        }
        if point != nil && device.isFocusModeSupported(.autoFocus) {
            device.focusMode = .autoFocus
        } else if device.isFocusModeSupported(.continuousAutoFocus) {
            device.focusMode = .continuousAutoFocus
        }
        if lock {
            device.exposureMode = .autoExpose
        } else if device.isExposureModeSupported(.continuousAutoExposure) {
            device.exposureMode = .continuousAutoExposure
        }
        return range
    }

    private func applyPortraitPreviewRotation() {
        if let connection = session.outputs.compactMap({ $0 as? AVCaptureVideoDataOutput }).first?.connection(with: .video),
           connection.isVideoRotationAngleSupported(90) {
            connection.videoRotationAngle = 90
        }
    }

    func setHistogramEnabled(_ enabled: Bool) {
        videoQueue.async { self.histogramFrameIndex = enabled ? 0 : nil }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        renderer.submit(pixelBuffer)
        guard let frameIndex = histogramFrameIndex else { return }
        histogramFrameIndex = (frameIndex + 1) % 15
        guard frameIndex == 0 else { return }
        let histogram = Self.histogram(of: pixelBuffer)
        DispatchQueue.main.async { self.onHistogram?(histogram) }
    }

    private static func histogram(of buffer: CVPixelBuffer) -> [[Float]] {
        let bins = 64
        var counts = Array(repeating: Array(repeating: Float(0), count: bins), count: 4)
        guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return counts }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return counts }
        let pixels = base.assumingMemoryBound(to: UInt8.self)
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        for y in stride(from: 0, to: height, by: max(1, height / 96)) {
            for x in stride(from: 0, to: width, by: max(1, width / 128)) {
                let offset = y * bytesPerRow + x * 4
                let b = Int(pixels[offset])
                let g = Int(pixels[offset + 1])
                let r = Int(pixels[offset + 2])
                let luma = (54 * r + 183 * g + 19 * b) / 256
                counts[0][min(bins - 1, luma * bins / 256)] += 1
                counts[1][min(bins - 1, r * bins / 256)] += 1
                counts[2][min(bins - 1, g * bins / 256)] += 1
                counts[3][min(bins - 1, b * bins / 256)] += 1
            }
        }
        return counts.map { channel in
            let peak = max(1, channel.max() ?? 1)
            return channel.map { sqrtf($0 / peak) }
        }
    }
}

@available(iOS 18.0, *)
extension CameraController: AVCaptureSessionControlsDelegate {
    func sessionControlsDidBecomeActive(_ session: AVCaptureSession) {}
    func sessionControlsWillEnterFullscreenAppearance(_ session: AVCaptureSession) {}
    func sessionControlsWillExitFullscreenAppearance(_ session: AVCaptureSession) {}
    func sessionControlsDidBecomeInactive(_ session: AVCaptureSession) {}
}

private final class PhotoDelegate: NSObject, AVCapturePhotoCaptureDelegate {
    private let requiresFlash: Bool
    private let requiresRAW: Bool
    private let completion: (Result<CameraController.CapturedPhoto, Error>) -> Void
    private var processedPhoto: Data?
    private var rawDNG: Data?
    private var processingError: Error?

    init(requiresFlash: Bool, requiresRAW: Bool,
         completion: @escaping (Result<CameraController.CapturedPhoto, Error>) -> Void) {
        self.requiresFlash = requiresFlash
        self.requiresRAW = requiresRAW
        self.completion = completion
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto,
                     error: Error?) {
        if let error { processingError = error; return }
        guard let data = photo.fileDataRepresentation() else {
            processingError = CameraError.invalidPhoto
            return
        }
        if photo.isRawPhoto { rawDNG = data }
        else { processedPhoto = data }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings,
                     error: Error?) {
        // Release the camera only after its terminal callback, including late capture errors.
        // Rendering and PhotoKit writes run independently after this completion.
        if let error {
            completion(.failure(error))
        } else if requiresFlash && !resolvedSettings.isFlashEnabled {
            completion(.failure(CameraError.flashUnavailable))
        } else if let processingError {
            completion(.failure(processingError))
        } else if let processedPhoto, !requiresRAW || rawDNG != nil {
            completion(.success(.init(processed: processedPhoto, rawDNG: rawDNG)))
        } else {
            completion(.failure(CameraError.invalidPhoto))
        }
        processedPhoto = nil
        rawDNG = nil
        processingError = nil
    }
}
