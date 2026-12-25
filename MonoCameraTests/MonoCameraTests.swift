import XCTest
import Observation
#if os(iOS)
import UIKit
#endif
import CoreImage
import CoreGraphics
import CoreVideo
import CryptoTokenKit
import GameController
import ImageIO
import Metal
import UniformTypeIdentifiers
#if canImport(MonoCamera)
@testable import MonoCamera
#else
@testable import MonoCameraCore
#endif

final class MonoCameraTests: XCTestCase, @unchecked Sendable {
    func testProbeOnlySensorsThatCanSupplyAMissingNativeCrop() {
        let ultra = CameraLensOption(lens: .ultraWide, zoomFactor: 0.5)
        let tele = CameraLensOption(lens: .telephoto, zoomFactor: 4.15)
        let lenses: [CameraLensOption] = [ultra, .wide, tele]
        XCTAssertFalse(ultra.couldOfferCrop(factors: [2], among: lenses))
        XCTAssertTrue(tele.couldOfferCrop(factors: [2], among: lenses))
        XCTAssertFalse(tele.couldOfferCrop(factors: [1.5], among: lenses))
        let physicalTwo = CameraLensOption(lens: .telephoto, zoomFactor: 2)
        XCTAssertFalse(ultra.couldOfferCrop(factors: [4], among: [.wide, ultra, physicalTwo]))
    }

    func testStoppedCameraRunRejectsLatePermissionAndSessionCallbacks() throws {
        var run = CameraRun()
        let first = try XCTUnwrap(run.begin())
        XCTAssertNil(run.begin())
        run.stop()
        XCTAssertNotEqual(run.id, first)
        XCTAssertFalse(run.finishStart(first))
        let second = try XCTUnwrap(run.begin())
        XCTAssertFalse(run.finishStart(first))
        XCTAssertNil(run.begin())
        XCTAssertTrue(run.finishStart(second))
        XCTAssertEqual(run.id, second)
        run.stop()
        XCTAssertNil(run.id)
    }

    func testProvisioningProfileWarningUsesExactHourBoundaries() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let cases: [(TimeInterval, ProvisioningProfile.Warning?)] = [
            (48 * 3_600 + 1, nil), (48 * 3_600, .soon), (24 * 3_600, .soon),
            (24 * 3_600 - 1, .urgent), (3 * 3_600, .urgent), (0, .urgent)
        ]
        for (remaining, expected) in cases {
            let profile = ProvisioningProfile(expiration: now.addingTimeInterval(remaining))
            XCTAssertEqual(profile.warning(at: now), expected, "Remaining seconds: \(remaining)")
        }
    }

    func testProvisioningProfileCountdownShowsOnlyPositiveRemainingTime() {
        let expiration = Date(timeIntervalSince1970: 1_800_000_000)
        let profile = ProvisioningProfile(expiration: expiration)
        XCTAssertEqual(profile.countdown(at: expiration.addingTimeInterval(-53 * 3_600)), "Осталось 2 дня 5 часов")
        XCTAssertEqual(profile.countdown(at: expiration.addingTimeInterval(-25 * 3_600)), "Осталось 1 день 1 час")
        XCTAssertEqual(profile.countdown(at: expiration.addingTimeInterval(-24 * 3_600)), "Остался 1 день")
        XCTAssertEqual(profile.countdown(at: expiration.addingTimeInterval(-21 * 3_600)), "Остался 21 час")
        XCTAssertEqual(profile.countdown(at: expiration.addingTimeInterval(-11 * 3_600)), "Осталось 11 часов")
        XCTAssertEqual(profile.countdown(at: expiration.addingTimeInterval(-3_600)), "Остался 1 час")
        XCTAssertEqual(profile.countdown(at: expiration.addingTimeInterval(-1)), "Осталось меньше часа")
        XCTAssertNil(profile.countdown(at: expiration))
        XCTAssertNil(profile.countdown(at: expiration.addingTimeInterval(1)))
    }

    func testProvisioningProfileReadsDERExpirationAndSupportsLegacyProfiles() throws {
        let expected = try XCTUnwrap(ISO8601DateFormatter().date(from: "2027-01-23T14:30:34Z"))
        let legacyDate = expected.addingTimeInterval(86_400)
        let expirationEntry = TKBERTLVRecord(tag: 0x30, records: [
            TKBERTLVRecord(tag: 0x0C, value: Data("ExpirationDate".utf8)),
            TKBERTLVRecord(tag: 0x17, value: Data("270123143034Z".utf8))
        ])
        let der = TKBERTLVRecord(tag: 0x31, records: [expirationEntry]).data
        let payload = try PropertyListSerialization.data(fromPropertyList: [
            "ExpirationDate": legacyDate, "DER-Encoded-Profile": profileCMS(payload: der)
        ], format: .xml, options: 0)
        XCTAssertEqual(ProvisioningProfile.expirationDate(in: profileCMS(payload: payload)), expected)

        let legacyPayload = try PropertyListSerialization.data(fromPropertyList: ["ExpirationDate": legacyDate],
                                                               format: .xml, options: 0)
        XCTAssertEqual(ProvisioningProfile.expirationDate(in: profileCMS(payload: legacyPayload)), legacyDate)
        XCTAssertNil(ProvisioningProfile.expirationDate(in: legacyPayload))
        XCTAssertNil(ProvisioningProfile.expirationDate(in: Data(profileCMS(payload: payload).dropLast())))

        let unreadableDERPayload = try PropertyListSerialization.data(fromPropertyList: [
            "ExpirationDate": legacyDate, "DER-Encoded-Profile": Data()
        ], format: .xml, options: 0)
        XCTAssertNil(ProvisioningProfile.expirationDate(in: profileCMS(payload: unreadableDERPayload)))
    }

    private func profileCMS(payload: Data) -> Data {
        let cmsOID: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x07]
        let content = TKBERTLVRecord(tag: 0x30, records: [
            TKBERTLVRecord(tag: 0x06, value: Data(cmsOID + [0x01])),
            TKBERTLVRecord(tag: 0xA0, records: [TKBERTLVRecord(tag: 0x04, value: payload)])
        ])
        let signedData = TKBERTLVRecord(tag: 0x30, records: [
            TKBERTLVRecord(tag: 0x02, value: Data([1])), TKBERTLVRecord(tag: 0x31, records: []),
            content, TKBERTLVRecord(tag: 0x31, records: [])
        ])
        return TKBERTLVRecord(tag: 0x30, records: [
            TKBERTLVRecord(tag: 0x06, value: Data(cmsOID + [0x02])),
            TKBERTLVRecord(tag: 0xA0, records: [signedData])
        ]).data
    }

    #if os(iOS)
    func testMicroPhysicalKeyboardEventsUseCurrentBindings() {
        let keys: [UIKeyboardHIDUsage] = [
            .keyboardG, .keyboardC, .keyboardD, .keyboardE, .keyboardF, .keyboardK, .keyboardM
        ]
        XCTAssertEqual(keys.map { MicroKeyboardLayout.factory.button(for: $0) },
                       [.shutter, .exposureUp, .exposureDown, .zoomOut, .zoomIn, .slitSlower, .slitFaster])
        XCTAssertNil(MicroKeyboardLayout.factory.button(for: .keyboardA))
        XCTAssertEqual(MicroKeyboardLayout.custom.button(for: .keyboardA), .shutter)
        XCTAssertEqual(MicroKeyboardLayout.custom.button(for: .keyboardUpArrow), .exposureUp)
        XCTAssertNil(MicroKeyboardLayout.custom.button(for: .keyboardG))
    }

    func testMicroFactoryKeysTriggerCameraCommandsByPhysicalButton() {
        let expected: [(GCKeyCode, CameraButton)] = [
            (.keyG, .shutter), (.keyK, .slitSlower), (.keyM, .slitFaster),
            (.keyC, .exposureUp), (.keyD, .exposureDown), (.keyE, .zoomOut), (.keyF, .zoomIn)
        ]
        for (key, command) in expected {
            XCTAssertEqual(MicroKeyboardLayout.factory.bindings[key], command)
        }
        XCTAssertNil(MicroKeyboardLayout.factory.bindings[.keyL])
        XCTAssertNil(MicroKeyboardLayout.factory.bindings[.keyR])
    }

    func testMicroCustomLayoutPreservesOriginalKeyAssignments() {
        let expected: [GCKeyCode: CameraButton] = [
            .keyA: .shutter, .upArrow: .exposureUp, .downArrow: .exposureDown, .leftArrow: .zoomOut,
            .rightArrow: .zoomIn, .keyL: .slitSlower, .keyR: .slitFaster
        ]
        XCTAssertEqual(MicroKeyboardLayout.custom.bindings, expected)
    }
    #endif

    @MainActor
    func testPhoneShutterWaitsForBothKeyboardAndGamepadToDisconnect() {
        var inputs = CameraInputConnections()
        let lite = GCController.withExtendedGamepad()
        XCTAssertTrue(inputs.allowsPhoneShutter(keyboardPresent: false, controllers: []))
        // The first render can precede the connection notification.
        XCTAssertFalse(inputs.allowsPhoneShutter(keyboardPresent: false, controllers: [lite]))
        XCTAssertFalse(inputs.allowsPhoneShutter(keyboardPresent: true, controllers: []))
        inputs.gamepad = true
        XCTAssertFalse(inputs.allowsPhoneShutter(keyboardPresent: false, controllers: []))
        inputs.keyboard = true
        XCTAssertFalse(inputs.allowsPhoneShutter(keyboardPresent: true, controllers: [lite]))
        inputs.gamepad = false
        XCTAssertFalse(inputs.allowsPhoneShutter(keyboardPresent: false, controllers: []))
        inputs.keyboard = false
        XCTAssertTrue(inputs.allowsPhoneShutter(keyboardPresent: false, controllers: []))
    }

    @MainActor
    func testGamepadMapsLite2PhysicalButtons() async throws {
        let controller = GCController.withExtendedGamepad()
        let profile = try XCTUnwrap(controller.extendedGamepad)
        let gamepad = CameraGamepad(profile)
        let received = expectation(description: "The seven Lite 2 controls dispatch camera commands")
        var commands: [CameraButton] = []
        gamepad.observe { command in
            commands.append(command)
            if commands.count == 7 { received.fulfill() }
            return true
        }
        defer { gamepad.disconnect() }

        // On Lite 2 the lower face button is labelled B, and the right one is labelled A.
        profile.buttonA.setValue(1)
        profile.buttonA.setValue(0)
        profile.buttonB.setValue(1)
        profile.buttonB.setValue(0)
        for (x, y): (Float, Float) in [(0, 1), (0, -1), (-1, 0), (1, 0)] {
            profile.dpad.setValueForXAxis(x, yAxis: y)
            profile.dpad.setValueForXAxis(0, yAxis: 0)
        }
        profile.leftShoulder.setValue(1)
        profile.leftShoulder.setValue(0)
        profile.rightShoulder.setValue(1)
        profile.rightShoulder.setValue(0)

        await fulfillment(of: [received], timeout: 2)
        XCTAssertEqual(commands, [.shutter, .exposureUp, .exposureDown, .zoomOut, .zoomIn, .slitSlower, .slitFaster])
    }

    @MainActor
    func testGamepadDisconnectStopsHeldAdjustment() async throws {
        let controller = GCController.withExtendedGamepad()
        let profile = try XCTUnwrap(controller.extendedGamepad)
        let gamepad = CameraGamepad(profile)
        let received = expectation(description: "The adjustment starts when R is pressed")
        var commands: [CameraButton] = []
        gamepad.observe { command in
            commands.append(command)
            if commands.count == 1 { received.fulfill() }
            return true
        }

        profile.rightShoulder.setValue(1)
        await fulfillment(of: [received], timeout: 2)
        gamepad.disconnect()
        try await Task.sleep(nanoseconds: 450_000_000)

        XCTAssertEqual(commands, [.slitFaster])
        XCTAssertNil(profile.rightShoulder.pressedChangedHandler)
    }

    @MainActor
    func testGamepadThumbsticksIgnoreDriftAndUseOneDirectionAtATime() async throws {
        let controller = GCController.withExtendedGamepad()
        let profile = try XCTUnwrap(controller.extendedGamepad)
        let gamepad = CameraGamepad(profile)
        let received = expectation(description: "The sticks dispatch five camera commands")
        var commands: [CameraButton] = []
        gamepad.observe { command in
            commands.append(command)
            if commands.count == 5 { received.fulfill() }
            return true
        }
        defer { gamepad.disconnect() }

        for (x, y): (Float, Float) in [(0.2, 0.3), (0.6, 0.8), (0.8, 0.4), (0, 0), (0.8, 0),
                                      (0.45, 0), (0.8, 0), (0, 0), (0.8, 0)] {
            await moveGamepadStick(profile.leftThumbstick, x: x, y: y)
        }
        for (x, y): (Float, Float) in [(0, 0.9), (-0.8, 0), (0.8, 0)] {
            await moveGamepadStick(profile.rightThumbstick, x: x, y: y)
        }

        await fulfillment(of: [received], timeout: 2)
        XCTAssertEqual(commands, [.exposureUp, .zoomIn, .zoomIn, .slitSlower, .slitFaster])
    }

    @MainActor
    func testGamepadStickAndDPadShareOneHeldCommand() async throws {
        let controller = GCController.withExtendedGamepad()
        let profile = try XCTUnwrap(controller.extendedGamepad)
        let gamepad = CameraGamepad(profile)
        let repeated = expectation(description: "The stick keeps repeating after the D-pad is released")
        var commands: [CameraButton] = []
        gamepad.observe { command in
            commands.append(command)
            if commands.count == 2 { repeated.fulfill() }
            return true
        }
        defer { gamepad.disconnect() }

        await moveGamepadStick(profile.leftThumbstick, x: 0, y: 0.9)
        await moveGamepadStick(profile.dpad, x: 0, y: 1)
        await moveGamepadStick(profile.dpad, x: 0, y: 0)
        XCTAssertEqual(commands, [.exposureUp])
        await fulfillment(of: [repeated], timeout: 2)
        await moveGamepadStick(profile.leftThumbstick, x: 0, y: 0)
        try await Task.sleep(nanoseconds: 200_000_000)

        XCTAssertEqual(commands, [.exposureUp, .exposureUp])
    }

    @MainActor
    private func moveGamepadStick(_ stick: GCControllerDirectionPad, x: Float, y: Float) async {
        stick.setValueForXAxis(x, yAxis: y)
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    @MainActor
    func testCameraButtonInputRepeatsAdjustmentsWithoutRepeatingShutterOrZoom() async {
        let input = CameraButtonInput()
        let repeated = expectation(description: "Holding a slit speed button repeats the adjustment")
        var commands: [CameraButton] = []
        let perform: (CameraButton) -> Bool = { button in
            commands.append(button)
            if button == .slitFaster, commands.filter({ $0 == .slitFaster }).count == 2 { repeated.fulfill() }
            return true
        }

        input.update(.shutter, isPressed: true, perform: perform)
        input.update(.shutter, isPressed: true, perform: perform)
        input.update(.zoomIn, isPressed: true, perform: perform)
        input.update(.slitFaster, isPressed: true, perform: perform)

        XCTAssertEqual(commands, [.shutter, .zoomIn, .slitFaster])
        await fulfillment(of: [repeated], timeout: 2)
        input.update(.slitFaster, isPressed: false, perform: perform)
        input.update(.shutter, isPressed: false, perform: perform)
        input.update(.shutter, isPressed: true, perform: perform)

        XCTAssertEqual(commands, [.shutter, .zoomIn, .slitFaster, .slitFaster, .shutter])
    }

    @MainActor
    func testCameraButtonInputRequiresReleaseAfterCameraBecomesUnavailable() async throws {
        let input = CameraButtonInput()
        var commands: [CameraButton] = []
        let perform: (CameraButton) -> Bool = { button in
            commands.append(button)
            return true
        }

        input.update(.exposureUp, isPressed: true, perform: perform)
        input.stopRepeating()
        input.update(.exposureUp, isPressed: true, perform: perform)
        try await Task.sleep(nanoseconds: 450_000_000)

        XCTAssertEqual(commands, [.exposureUp])
        input.update(.exposureUp, isPressed: false, perform: perform)
        input.update(.exposureUp, isPressed: true, perform: perform)
        input.reset(holding: [.shutter])
        input.update(.shutter, isPressed: true, perform: perform)

        XCTAssertEqual(commands, [.exposureUp, .exposureUp])
    }

    func testRollingShutterAppliesSpeedChangesBetweenVideoFrames() throws {
        var scan = RollingShutterAccumulator(duration: 2, orientation: .portrait)
        let first = try rollingFrame(width: 1, height: 16, values: Array(1...16))
        let second = try rollingFrame(width: 1, height: 16, values: Array(33...48))
        let third = try rollingFrame(width: 1, height: 16, values: Array(65...80))
        let fourth = try rollingFrame(width: 1, height: 16, values: Array(97...112))

        XCTAssertEqual(scan.append(first, at: 0), .accepted)
        scan.setSpeed(4, at: 0.375)
        XCTAssertEqual(scan.append(second, at: 0.25), .accepted)
        XCTAssertEqual(scan.progress, 2.0 / 16)
        scan.setSpeed(0.5, at: 0.625)
        scan.setSpeed(2, at: 0.875)
        XCTAssertEqual(scan.append(third, at: 0.5), .accepted)
        XCTAssertEqual(scan.progress, 7.0 / 16)
        XCTAssertEqual(scan.append(fourth, at: 0.75), .accepted)
        XCTAssertEqual(scan.progress, 12.0 / 16)
        XCTAssertEqual(scan.append(first, at: 1.125), .limit)

        let image = try XCTUnwrap(scan.image)
        XCTAssertEqual(image.image().extent.size, CGSize(width: 1, height: 16))
        XCTAssertEqual(rollingValues(in: image), [1, 2, 35, 36, 37, 38, 39, 72, 73, 74, 75, 76, 109, 110, 111, 112])
    }

    func testRollingShutterChangesBeforeFirstFrameAndAfterAnOlderTimestamp() throws {
        var scan = RollingShutterAccumulator(duration: 1, orientation: .portrait)
        let buffer = try rollingFrame(width: 1, height: 16, values: Array(1...16))
        scan.setSpeed(0.5, at: 9)
        XCTAssertEqual(scan.append(buffer, at: 10), .accepted)
        XCTAssertEqual(scan.append(buffer, at: 10.25), .accepted)
        XCTAssertEqual(scan.progress, 2.0 / 16)

        scan.setSpeed(2, at: 10.125)
        XCTAssertEqual(scan.append(buffer, at: 10.5), .accepted)
        XCTAssertEqual(scan.progress, 10.0 / 16)
        XCTAssertEqual(scan.append(buffer, at: 10.6875), .limit)
    }

    func testRollingShutterFinishesAtOppositeEdgeAtBothSpeedLimits() throws {
        let buffer = try rollingFrame(width: 2, height: 4, values: [1, 2, 3, 4, 5, 6, 7, 8])
        var fast = RollingShutterAccumulator(duration: 0.5, orientation: .portrait, speed: 4)
        XCTAssertEqual(fast.append(buffer, at: 0), .accepted)
        XCTAssertEqual(fast.append(buffer, at: 0.0625), .accepted)
        XCTAssertEqual(fast.append(buffer, at: 0.125), .limit)

        var slow = RollingShutterAccumulator(duration: 120, orientation: .portrait, speed: 0.25)
        for frame in 0..<960 {
            XCTAssertEqual(slow.append(buffer, at: Double(frame) * 0.5), .accepted)
        }
        XCTAssertEqual(slow.append(buffer, at: 480), .limit)
        XCTAssertEqual(slow.image?.columns.count, fast.image?.columns.count)
    }

    func testRollingShutterStartsAtRememberedSpeed() throws {
        let name = "MonoCameraTests.RollingShutter.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        XCTAssertEqual(RollingShutterSpeed.remembered(in: defaults), 1)
        RollingShutterSpeed.remember(4, in: defaults)

        let reopened = try XCTUnwrap(UserDefaults(suiteName: name))
        let speed = RollingShutterSpeed.remembered(in: reopened)
        XCTAssertEqual(speed, 4)
        var next = RollingShutterAccumulator(duration: 1, orientation: .portrait, speed: speed)
        let buffer = try rollingFrame(width: 2, height: 4, values: [1, 2, 3, 4, 5, 6, 7, 8])
        XCTAssertEqual(next.append(buffer, at: 0), .accepted)
        XCTAssertEqual(next.append(buffer, at: 0.25), .limit)
    }

    func testRollingShutterRestoresLegacyWaveModeAndSpeed() throws {
        let name = "MonoCameraTests.RollingShutter.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(0.75, forKey: "camera.waveShutterSpeed")

        XCTAssertEqual(CameraCaptureMode(persistedValue: "waveShutter"), .rollingShutter)
        XCTAssertEqual(CameraCaptureMode(persistedValue: "rollingShutter"), .rollingShutter)
        XCTAssertEqual(CameraCaptureMode.allCases.map(\.rawValue), ["photo", "doubleExposure", "slitScan", "rollingShutter"])
        XCTAssertEqual(RollingShutterSpeed.remembered(in: defaults), 0.75)
    }

    @MainActor
    func testScanDisplayOnlyNotifiesSubscribersAtTheirOwnCadence() throws {
        guard #available(macOS 14, *) else { throw XCTSkip("Requires Observation") }
        @MainActor final class Observer {
            private var needsRead = true
            private(set) var changes = 0

            func readIfNeeded(_ read: () -> Void) {
                guard needsRead else { return }
                needsRead = false
                withObservationTracking(read, onChange: { [weak self] in
                    MainActor.assumeIsolated {
                        self?.changes += 1
                        self?.needsRead = true
                    }
                })
            }
        }

        let display = SlitScanDisplay()
        let line = Observer(), timer = Observer(), thumbnail = Observer()
        let context = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
                                             bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        // Ten seconds of 30 Hz progress, 5 Hz thumbnails and a whole-second clock.
        for tick in 1...300 {
            line.readIfNeeded { _ = display.progress }
            timer.readIfNeeded { _ = display.elapsedSeconds }
            thumbnail.readIfNeeded { _ = display.preview }
            display.updateProgress(Double(tick) / 300, elapsed: Double(tick) / 30)
            if tick.isMultiple(of: 6) {
                context.setFillColor(gray: CGFloat(tick) / 300, alpha: 1)
                context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
                display.updatePreview(try XCTUnwrap(context.makeImage()))
            }
        }
        XCTAssertEqual(line.changes, 300)
        XCTAssertEqual(timer.changes, 10)
        XCTAssertEqual(thumbnail.changes, 50)
        XCTAssertEqual(display.elapsedSeconds, 10)
        XCTAssertEqual(display.progress, 1)
        XCTAssertNotNil(display.preview)
        display.reset()
        XCTAssertNil(display.preview)
        XCTAssertEqual(display.progress, 0)
        XCTAssertEqual(display.elapsedSeconds, 0)
    }

    @MainActor
    func testFixedScanClockUsesPreviewTimeWithoutMovingLine() throws {
        guard #available(macOS 14, *) else { throw XCTSkip("Requires Observation") }
        let display = SlitScanDisplay()
        withObservationTracking {
            _ = display.progress
        } onChange: { XCTFail("A fixed scan should not move the guide") }
        display.updatePreview(nil, elapsed: 0.99)
        XCTAssertEqual(display.elapsedSeconds, 0)
        display.updatePreview(nil, elapsed: 1.05)
        display.updatePreview(nil, elapsed: 0.98)
        XCTAssertEqual(display.elapsedSeconds, 1)
        display.updatePreview(nil, elapsed: 62.2)
        XCTAssertEqual(display.elapsedSeconds, 62)
    }

    func testRollingShutterSpeedCanBeSetBeforeAndDuringCapture() {
        XCTAssertTrue(SlitScanPhase.idle.allowsSpeedAdjustment)
        XCTAssertTrue(SlitScanPhase.waiting.allowsSpeedAdjustment)
        XCTAssertTrue(SlitScanPhase.recording.allowsSpeedAdjustment)
        XCTAssertFalse(SlitScanPhase.finishing.allowsSpeedAdjustment)
        XCTAssertFalse(SlitScanPhase.saving.allowsSpeedAdjustment)
    }

    func testRollingShutterUsesSpatialBandsFromPreviousRealFrames() throws {
        var scan = RollingShutterAccumulator(duration: 1, orientation: .portrait)
        let first = try rollingFrame(width: 2, height: 4, values: [10, 11, 20, 21, 30, 31, 40, 41])
        let second = try rollingFrame(width: 2, height: 4, values: [50, 51, 60, 61, 70, 71, 80, 81])
        let third = try rollingFrame(width: 2, height: 4, values: [90, 91, 100, 101, 110, 111, 120, 121])

        XCTAssertEqual(scan.append(first, at: 10), .accepted)
        XCTAssertEqual(scan.append(second, at: 10.4), .accepted)
        let partial = try XCTUnwrap(scan.image)
        XCTAssertEqual(partial.image().extent.size, CGSize(width: 2, height: 2))
        XCTAssertEqual(scan.progress, 0.5)
        XCTAssertEqual(scan.append(third, at: 10.75), .accepted)
        XCTAssertEqual(scan.append(first, at: 11), .limit)

        let full = try XCTUnwrap(scan.image)
        XCTAssertEqual(full.image().extent.size, CGSize(width: 2, height: 4))
        XCTAssertEqual(scan.progress, 1)
        XCTAssertEqual(rollingValues(in: full), [10, 11, 20, 21, 70, 71, 120, 121])
    }

    func testRollingShutterStartsOppositeShutterInEachOrientation() throws {
        let buffer = try rollingFrame(width: 2, height: 4, values: [16, 32, 48, 64, 80, 96, 112, 128])
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = CIContext(options: [.useSoftwareRenderer: true, .workingColorSpace: space])
        let cases: [(RollingShutterOrientation, CGSize, [UInt8])] = [
            (.portrait, CGSize(width: 2, height: 4), [16, 32, 112, 128]),
            (.shutterRight, CGSize(width: 4, height: 2), [32, 128, 16, 112]),
            (.shutterLeft, CGSize(width: 4, height: 2), [112, 16, 128, 32]),
            (.portraitUpsideDown, CGSize(width: 2, height: 4), [128, 112, 32, 16])
        ]

        for (orientation, size, corners) in cases {
            var scan = RollingShutterAccumulator(duration: 0.5, orientation: orientation)
            XCTAssertEqual(scan.append(buffer, at: 0), .accepted)
            XCTAssertEqual(scan.append(buffer, at: 0.5), .limit)
            let image = try XCTUnwrap(scan.image).image()
            XCTAssertEqual(image.extent, CGRect(origin: .zero, size: size), "\(orientation)")
            let right = size.width - 1
            let top = size.height - 1
            let positions: [(CGFloat, CGFloat)] = [(0, top), (right, top), (0, 0), (right, 0)]
            let samples = positions.map { x, y -> UInt8 in
                var pixel = [UInt8](repeating: 0, count: 4)
                context.render(image, toBitmap: &pixel, rowBytes: 4,
                               bounds: CGRect(x: x, y: y, width: 1, height: 1), format: .RGBA8, colorSpace: space)
                return pixel[0]
            }
            XCTAssertEqual(samples, corners, "\(orientation)")
        }
    }

    func testRollingShutterUsesPortraitCoordinatesForUnrotatedVideo() throws {
        let buffer = try rollingFrame(width: 4, height: 2, values: [1, 2, 3, 4, 5, 6, 7, 8])
        var scan = RollingShutterAccumulator(duration: 0.5, orientation: .portrait)
        XCTAssertEqual(scan.append(buffer, at: 0), .accepted)
        XCTAssertEqual(scan.append(buffer, at: 0.5), .limit)
        let image = try XCTUnwrap(scan.image)
        XCTAssertEqual(rollingValues(in: image), [5, 1, 6, 2, 7, 3, 8, 4])
    }

    func testRollingShutterSurvivesMaximumDurationAndInterruptsOnLongGap() throws {
        let buffer = try rollingFrame(width: 2, height: 4, values: [1, 2, 3, 4, 5, 6, 7, 8])
        var full = RollingShutterAccumulator(duration: 120, orientation: .shutterRight)
        for frame in 0..<(120 * 30) {
            XCTAssertEqual(full.append(buffer, at: Double(frame) / 30), .accepted)
        }
        XCTAssertEqual(full.append(buffer, at: 120), .limit)
        XCTAssertEqual(full.image?.image().extent.size, CGSize(width: 4, height: 2))
        XCTAssertEqual(full.image?.columns.count, 2 * 4 * 4)

        var interrupted = RollingShutterAccumulator(duration: 1, orientation: .portrait)
        XCTAssertEqual(interrupted.append(buffer, at: 0), .accepted)
        XCTAssertEqual(interrupted.append(buffer, at: 0.3), .accepted)
        XCTAssertEqual(interrupted.append(buffer, at: 1), .interrupted)
        XCTAssertEqual(interrupted.image?.image().extent.size, CGSize(width: 2, height: 2))
    }

    func testRollingShutterDraftRetainsOrientationAfterRelaunch() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let buffer = try rollingFrame(width: 2, height: 4, values: [1, 2, 3, 4, 5, 6, 7, 8])
        var scan = RollingShutterAccumulator(duration: 1, orientation: .shutterLeft)
        XCTAssertEqual(scan.append(buffer, at: 0), .accepted)
        XCTAssertEqual(scan.append(buffer, at: 0.25), .accepted)
        let image = try XCTUnwrap(scan.image)
        let draft = SlitScanDraft(id: UUID(), image: image, parameters: .initialAA, grainSeed: 34, wasInterrupted: true)
        try await SlitScanStore(directory: directory).persist(draft)

        let loaded = try await SlitScanStore(directory: directory).load()
        let (restored, state) = try XCTUnwrap(loaded)
        XCTAssertEqual(state, .pending)
        XCTAssertEqual(restored.id, draft.id)
        XCTAssertEqual(restored.image.rollingOrientation, .shutterLeft)
        XCTAssertEqual(restored.image.image().extent.size, CGSize(width: 1, height: 2))
        XCTAssertEqual(rollingValues(in: restored.image), [1, 2])
    }

    private func rollingFrame(width: Int, height: Int, values: [UInt8]) throws -> CVPixelBuffer {
        var pixelBuffer: CVPixelBuffer?
        let result = CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &pixelBuffer)
        XCTAssertEqual(result, kCVReturnSuccess)
        let buffer = try XCTUnwrap(pixelBuffer)
        XCTAssertEqual(CVPixelBufferLockBaseAddress(buffer, []), kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer))
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        for y in 0..<height {
            for x in 0..<width {
                let value = UInt32(values[y * width + x])
                let pixel = 0xFF000000 | value * 0x010101
                base.storeBytes(of: pixel, toByteOffset: y * stride + x * 4, as: UInt32.self)
            }
        }
        return buffer
    }

    private func rollingValues(in image: SlitScanImage) -> [UInt8] {
        stride(from: 0, to: image.columns.count, by: 4).map { image.columns[$0] }
    }

    func testSlitScanUsesTimestampSpacingAndStopsAtLongGap() throws {
        var scan = SlitScanAccumulator(pixelsPerSecond: 4, maximumDuration: 10,
                                       interruptionThreshold: 1)
        let first = Data([10, 20, 30, 255])
        let second = Data([40, 50, 60, 255])
        XCTAssertEqual(scan.append(first, at: 100), .accepted)
        XCTAssertEqual(scan.append(second, at: 100.75), .accepted)
        XCTAssertEqual(scan.append(first, at: 101.75), .interrupted)
        let image = try XCTUnwrap(scan.finish())
        XCTAssertEqual(image.height, 1)
        XCTAssertEqual(image.width, 4)
        XCTAssertEqual(image.columns, first + first + first + second)
    }

    func testSlitScanPreservesOneColumnAndStopsAtConfiguredDuration() throws {
        var scan = SlitScanAccumulator(pixelsPerSecond: 4, maximumDuration: 0.75)
        let column = Data([10, 20, 30, 255])
        XCTAssertNil(scan.finish())
        XCTAssertEqual(scan.append(column, at: 5), .accepted)
        XCTAssertEqual(scan.finish()?.width, 1)
        XCTAssertEqual(scan.append(column, at: 5.5), .accepted)
        XCTAssertEqual(scan.append(column, at: 5.75), .limit)
        XCTAssertEqual(scan.finish()?.width, 3)
        XCTAssertEqual(scan.finish()?.columns.count, 12)
    }

    func testSlitScanLongDurationContinuesPastPreviousBufferLimit() {
        var scan = SlitScanAccumulator(maximumDuration: 600)
        let column = Data(repeating: 80, count: 1706 * 4)
        for frame in 0...(32 * 30) {
            let time = Double(frame) / 30
            guard scan.append(column, at: time) == .accepted else {
                return XCTFail("A 600-second scan stopped at \(time) seconds")
            }
        }
        XCTAssertEqual(scan.finish()?.width, 1921)
    }

    func testSlitScanFrameRateControlsWidthWithoutChangingDuration() {
        let column = Data([10, 20, 30, 255])
        let ratesAndWidths: [(SlitScanFrameRate, Int)] = [
            (.automatic, 120), (.fps15, 30), (.fps30, 60), (.fps120, 240)
        ]
        for (rate, expectedWidth) in ratesAndWidths {
            var scan = SlitScanAccumulator(pixelsPerSecond: rate.pixelsPerSecond, maximumDuration: 2)
            for frame in 0..<120 {
                XCTAssertEqual(scan.append(column, at: Double(frame) / 60), .accepted)
            }
            XCTAssertEqual(scan.append(column, at: 2), .limit)
            XCTAssertEqual(scan.finish()?.width, expectedWidth)
        }
    }

    func testShort120FPSPassUsesAllColumnsWithTenMinuteLimit() throws {
        var scan = SlitScanAccumulator(pixelsPerSecond: 120, maximumDuration: 600)
        for frame in 0..<120 {
            let pixel = Data([UInt8(frame), 0, 0, 255])
            XCTAssertEqual(scan.append(pixel, at: 100 + Double(frame) / 120), .accepted)
        }
        let image = try XCTUnwrap(scan.finish())
        XCTAssertEqual(image.width, 120)
        XCTAssertEqual(rollingValues(in: image), Array(0..<120).map(UInt8.init))
    }

    func testSlitSpeedControlsObjectWidthInActualJPEG() throws {
        let engine = try grainEngine()
        let white = Data(repeating: 255, count: 16 * 4)
        var black = Data(repeating: 0, count: 16 * 4)
        for i in 0..<16 { black[i * 4 + 3] = 255 }
        for fps in [30, 120] {
            for speed in SlitScanSpeed.allCases {
                var scan = SlitScanAccumulator(pixelsPerSecond: fps, speed: speed, maximumDuration: 600)
                for frame in 0..<(3 * fps) {
                    let strip = (fps..<(2 * fps)).contains(frame) ? white : black
                    XCTAssertEqual(scan.append(strip, at: Double(frame) / Double(fps)), .accepted)
                }
                let image = try XCTUnwrap(scan.finish())
                let expected = Int(Double(fps) * speed.rawValue)
                XCTAssertEqual(image.storedCount, 3 * fps)
                XCTAssertEqual(image.width, 3 * expected)
                let jpeg = try engine.jpeg(from: image.image(), parameters: .initialAA, grainSeed: 1)
                let decoded = try XCTUnwrap(CIImage(data: jpeg))
                XCTAssertEqual(decoded.extent.size, CGSize(width: 3 * expected, height: 16))
                let bytes = pixels(decoded, engine: engine)
                let bright = (0..<image.width).filter { bytes[$0 * 4] > 128 }
                XCTAssertEqual(bright.count, expected)
                XCTAssertEqual(bright.first, expected)
            }
        }
    }

    func testSlitSpeedChangesPreserveExistingStripsAndSurviveRelaunch() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        var scan = SlitScanAccumulator(pixelsPerSecond: 4, maximumDuration: 600)
        for i in 0..<6 {
            if i == 2 { scan.setSpeed(.double) }
            if i == 4 { scan.setSpeed(.half) }
            let value = UInt8((i + 1) * 32)
            XCTAssertEqual(scan.append(Data([value, value, value, 255]), at: Double(i) / 4), .accepted)
        }
        let preview = try XCTUnwrap(scan.preview(maxDimension: 420))
        let draft = SlitScanDraft(id: UUID(), image: try XCTUnwrap(scan.finish()), parameters: .initialAA,
                                  grainSeed: 3, wasInterrupted: true)
        try await SlitScanStore(directory: directory).persist(draft)
        let loaded = try await SlitScanStore(directory: directory).load()
        let image = try XCTUnwrap(loaded?.0.image)
        let engine = try grainEngine()
        XCTAssertEqual(image.width, 7)
        let bytes = pixels(image.image(), engine: engine)
        XCTAssertEqual(pixels(preview, engine: engine), bytes)
        XCTAssertEqual(stride(from: 0, to: bytes.count, by: 4).map { bytes[$0] }, [32, 64, 96, 96, 128, 128, 160])
    }

    func testFastSlitScanScalesWholeImageOnlyWhenWidthOverflows() throws {
        var scan = SlitScanAccumulator(pixelsPerSecond: 120, speed: .eight, maximumDuration: 600)
        for i in 0..<(120 * 600) {
            let level: UInt8 = i == 0 ? 40 : (i == 71999 ? 220 : 100)
            XCTAssertEqual(scan.append(Data([level, level, level, 255]), at: Double(i) / 120), .accepted)
            if i == 8186 { XCTAssertEqual(scan.preview(maxDimension: 65500)?.extent.width, 65496) }
            if i == 8187 { XCTAssertEqual(scan.preview(maxDimension: 65500)?.extent.width, 65500) }
        }
        XCTAssertEqual(scan.append(Data([0, 0, 0, 255]), at: 600), .limit)
        let image = try XCTUnwrap(scan.finish())
        XCTAssertEqual(image.width, 65500)
        XCTAssertEqual(image.storedCount, 72000)
        let engine = try grainEngine()
        let jpeg = try engine.jpeg(from: image.image(), parameters: .initialAA, grainSeed: 1)
        let decoded = try XCTUnwrap(CIImage(data: jpeg))
        XCTAssertEqual(decoded.extent.width, 65500)
        let bytes = pixels(decoded, engine: engine)
        XCTAssertEqual(Int(bytes[0]), 40, accuracy: 6)
        XCTAssertEqual(Int(bytes[(65500 - 1) * 4]), 220, accuracy: 6)
    }

    func testScanGrainMatchesFullFrameAcrossTileBoundaries() throws {
        let engine = try grainEngine()
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        // Nonuniform tones and partial edge tiles expose both origin and weighting errors.
        let width = 2081, height = 543
        var columns = Data()
        for x in 0..<width {
            let value = UInt8(50 + (x / 64) % 15 * 10)
            columns.append(Data(repeating: value, count: height * 4))
        }
        columns.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            for i in 0..<(width * height) {
                if i % height < 117 {
                    bytes[4 * i] = 130
                    bytes[4 * i + 1] = 130
                    bytes[4 * i + 2] = 130
                }
                bytes[4 * i + 3] = 255
            }
        }
        let image = SlitScanImage(height: height, columns: columns)
        var parameters = FilterParameters.initialAA
        parameters.grain = GrainSettings(brand: .kodak, iso: 1600, strength: 100)
        let toned = engine.previewTone(to: image.image(), parameters: parameters)
        let whole = try FilmGrainFilter.apply(to: toned, settings: parameters.grain, seed: 327)
        let tiled = try FilmGrainFilter.apply(to: toned, settings: parameters.grain, seed: 327,
                                             scan: (engine.context, device))
        for rect in [CGRect(x: 2000, y: 470, width: 81, height: 73),
                     CGRect(x: 10, y: 12, width: 200, height: 170)] {
            let a = pixels(whole.cropped(to: rect), engine: engine)
            let b = pixels(tiled.cropped(to: rect), engine: engine)
            XCTAssertLessThanOrEqual(zip(a, b).map { abs(Int($0) - Int($1)) }.max()!, 1)
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
        defer { try? FileManager.default.removeItem(at: file) }
        try engine.writeScanJPEG(image, parameters: parameters, grainSeed: 327, to: file)
        let saved = try XCTUnwrap(CIImage(contentsOf: file))
        let original = try engine.jpeg(from: image.image(), parameters: parameters, grainSeed: 327)
        let reference = try XCTUnwrap(CIImage(data: original))
        XCTAssertEqual(saved.extent, reference.extent)
        for rect in [CGRect(x: 2000, y: 259, width: 81, height: 73),
                     CGRect(x: 0, y: 0, width: 128, height: 543)] {
            let a = pixels(reference.cropped(to: rect), engine: engine)
            let b = pixels(saved.cropped(to: rect), engine: engine)
            let error = zip(a, b).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
            XCTAssertLessThan(Double(error) / Double(a.count), 1)
        }
    }

    func testScanJPEGWithGrainAtMaximumWidth() throws {
        let engine = try grainEngine()
        let fullSize = ProcessInfo.processInfo.environment["MONOCAMERA_FULL_SCAN"] == "1"
        let height = fullSize ? 1920 : 39
        let width = SlitScanConfiguration.maximumJPEGWidth
        let strip = [UInt32](repeating: 0xFF808080, count: height).withUnsafeBytes { Data($0) }
        var scan = SlitScanAccumulator(pixelsPerSecond: 120, speed: .eight, maximumDuration: 600)
        for i in 0..<72000 { XCTAssertEqual(scan.append(strip, at: Double(i) / 120), .accepted) }
        XCTAssertEqual(scan.append(strip, at: 600), .limit)
        let image = try XCTUnwrap(scan.finish())
        XCTAssertEqual(image.storedCount, 72000)
        if fullSize { XCTAssertNotNil(image.backingFile) }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
        defer { try? FileManager.default.removeItem(at: file) }
        var parameters = FilterParameters.initialAA
        parameters.grain = GrainSettings(brand: .ilford, iso: 800, strength: 100)
        try engine.writeScanJPEG(image, parameters: parameters, grainSeed: 831, to: file)
        let jpeg = try XCTUnwrap(CGImageSourceCreateWithURL(file as CFURL, nil))
        let info = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(jpeg, 0, nil) as? [String: Any])
        XCTAssertEqual(info[kCGImagePropertyPixelWidth as String] as? Int, width)
        XCTAssertEqual(info[kCGImagePropertyPixelHeight as String] as? Int, height)
        // Avoid including a 126 MP JPEG decode in export memory measurements.
        if fullSize { return }
        let result = try XCTUnwrap(CIImage(contentsOf: file))
        for x in [0, 2040, 32760, width - 40] {
            let region = result.cropped(to: CGRect(x: x, y: 0, width: 40, height: height))
            let bytes = pixels(region, engine: engine)
            let values = stride(from: 0, to: bytes.count, by: 4).map { Int(bytes[$0]) }
            XCTAssertGreaterThan(values.max()! - values.min()!, 25)
        }
    }

    func testScanExportRefusesInsufficientHeadroomBeforeCreatingFile() throws {
        let engine = try grainEngine()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
        defer { try? FileManager.default.removeItem(at: file) }
        let image = SlitScanImage(height: 1, columns: Data([0, 0, 0, 255]))
        let low = ScanExportBudget(available: { 10 * 1024 * 1024 })
        XCTAssertThrowsError(try engine.writeScanJPEG(image, parameters: .initialAA, grainSeed: 1,
                                                      to: file, budget: low)) {
            XCTAssertEqual($0 as? CameraError, .slitLowMemory)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testScanExportRechecksMemoryAndCanRetryAfterPressure() throws {
        let engine = try grainEngine()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
        defer { try? FileManager.default.removeItem(at: file) }
        let columns = [UInt32](repeating: 0xFF808080, count: 4100 * 12).withUnsafeBytes { Data($0) }
        let image = SlitScanImage(height: 12, columns: columns)
        var parameters = FilterParameters.initialAA
        parameters.grain.strength = 75
        var checks = 0
        let budget = ScanExportBudget {
            checks += 1
            return checks <= 2 ? 512 * 1024 * 1024 : 0
        }
        XCTAssertThrowsError(try engine.writeScanJPEG(image, parameters: parameters, grainSeed: 1,
                                                      to: file, budget: budget)) {
            XCTAssertEqual($0 as? CameraError, .slitLowMemory)
        }
        XCTAssertEqual(checks, 3)
        try engine.writeScanJPEG(image, parameters: parameters, grainSeed: 1, to: file)
        let result = try XCTUnwrap(CIImage(contentsOf: file))
        XCTAssertEqual(result.extent.width, 4100)
    }

    func testSlitSpeedPreviewAcrossSpilledStripsMatchesRestoredImage() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        var scan = SlitScanAccumulator(pixelsPerSecond: 120, speed: .double, maximumDuration: 600)
        for i in 0..<1200 {
            if i == 600 { scan.setSpeed(.eight) }
            let column = Data(repeating: UInt8(i % 255), count: 1920 * 4)
            _ = scan.append(column, at: Double(i) / 120)
        }
        let preview = try XCTUnwrap(scan.preview(maxDimension: 420))
        let image = try XCTUnwrap(scan.finish())
        XCTAssertNotNil(image.backingFile)
        XCTAssertEqual(image.width, 6000)
        XCTAssertEqual(image.columns.count, 1200 * 1920 * 4)
        let draft = SlitScanDraft(id: UUID(), image: image, parameters: .initialAA, grainSeed: 2, wasInterrupted: false)
        let staged = try await SlitScanStore(directory: directory).stage(draft)
        let engine = try grainEngine()
        XCTAssertEqual(staged.draft.image.width, image.width)
        XCTAssertEqual(pixels(preview, engine: engine), pixels(staged.draft.image.image(maxDimension: 420), engine: engine))
    }

    func testSlitSpeedStepsAndPreferenceAreIndependentOfRollingShutter() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(SlitScanSpeed.remembered(in: defaults), .normal)
        RollingShutterSpeed.remember(0.75, in: defaults)
        SlitScanSpeed.quadruple.remember(in: defaults)
        XCTAssertEqual(SlitScanSpeed.remembered(in: defaults), .quadruple)
        XCTAssertEqual(RollingShutterSpeed.remembered(in: defaults), 0.75)
        XCTAssertEqual(SlitScanSpeed.half.stepped(faster: false), .half)
        XCTAssertEqual(SlitScanSpeed.eight.stepped(faster: true), .eight)
        XCTAssertEqual(SlitScanSpeed.half.stepped(faster: true), .normal)
        XCTAssertEqual(SlitScanSpeed.quadruple.stepped(faster: false), .double)
    }

    func testSlitScanAt120FPSKeepsTenMinutesWithinJPEGWidth() {
        let column = Data([10, 20, 30, 255])
        var scan = SlitScanAccumulator(pixelsPerSecond: SlitScanFrameRate.fps120.pixelsPerSecond,
                                       maximumDuration: 600)
        for frame in 0..<(600 * 30) {
            XCTAssertEqual(scan.append(column, at: Double(frame) / 30), .accepted)
        }
        XCTAssertEqual(scan.append(column, at: 600), .limit)
        XCTAssertEqual(scan.finish()?.width, SlitScanConfiguration.maximumJPEGWidth)
    }

    func testFailedFirstSpoolWriteInterruptsAndRetainsOnlyBufferedColumns() throws {
        let column = Data(repeating: 42, count: 4096 * 4)
        var scan = SlitScanAccumulator(pixelsPerSecond: 120, maximumDuration: 600,
                                       write: { _, _ in throw CocoaError(.fileWriteOutOfSpace) })
        for i in 0..<256 { XCTAssertEqual(scan.append(column, at: Double(i) / 120), .accepted) }
        XCTAssertEqual(scan.append(column, at: 256.0 / 120), .interrupted)
        XCTAssertEqual(scan.append(column, at: 257.0 / 120), .interrupted)
        XCTAssertTrue(scan.storageFailed)
        let image = try XCTUnwrap(scan.finish())
        XCTAssertEqual(image.storedCount, 256)
        XCTAssertNil(image.backingFile)
    }

    func testPartialWriteRollsBackToMappedPrefixDuringCaptureAndAtFinish() throws {
        let column = Data(repeating: 82, count: 4096 * 4)
        for failAtFinish in [false, true] {
            var scan = SlitScanAccumulator(pixelsPerSecond: 120, maximumDuration: 600, write: { file, data in
                if try file.offset() > 0 {
                    try file.write(contentsOf: data.prefix(17))
                    throw CocoaError(.fileWriteOutOfSpace)
                }
                try file.write(contentsOf: data)
            })
            for i in 0..<(failAtFinish ? 300 : 511) {
                if i == 256 { scan.setSpeed(.eight) }
                XCTAssertEqual(scan.append(column, at: Double(i) / 120), .accepted)
            }
            if !failAtFinish { XCTAssertEqual(scan.append(column, at: 511.0 / 120), .interrupted) }
            let image = try XCTUnwrap(scan.finish())
            XCTAssertTrue(scan.storageFailed)
            XCTAssertEqual(image.storedCount, 255)
            XCTAssertEqual(image.width, 255)
            XCTAssertTrue(image.layout?.isValid(for: image.storedCount) == true)
            let file = try XCTUnwrap(image.backingFile)
            XCTAssertEqual(try file.url.resourceValues(forKeys: [.fileSizeKey]).fileSize, 255 * column.count)
        }
    }

    private func makeSpilledDraft() throws -> SlitScanDraft {
        var scan = SlitScanAccumulator(pixelsPerSecond: 4, maximumDuration: 600)
        for i in 0..<1200 {
            let strip = Data(repeating: UInt8(i % 255), count: 1920 * 4)
            XCTAssertEqual(scan.append(strip, at: Double(i) / 4), .accepted)
        }
        return SlitScanDraft(id: UUID(), image: try XCTUnwrap(scan.finish()), parameters: .initialAA,
                             grainSeed: 42, wasInterrupted: false)
    }

    func testSpilledPassPublishesSameFileAndSurvivesTemporaryCleanup() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SlitScanStore(directory: directory)
        let temporary: URL
        let job: SlitScanJob
        do {
            let draft = try makeSpilledDraft()
            temporary = try XCTUnwrap(draft.image.backingFile?.url)
            let pixels = directory.appendingPathComponent(draft.id.uuidString + ".bgra")
            let original = try FileManager.default.attributesOfItem(atPath: temporary.path)
            job = try await store.stage(draft)
            let published = try FileManager.default.attributesOfItem(atPath: pixels.path)
            let inode = try XCTUnwrap(original[.systemFileNumber] as? NSNumber)
            XCTAssertEqual(published[.systemFileNumber] as? NSNumber, inode, "No second pixel file")
            XCTAssertEqual(job.draft.image.columns, draft.image.columns)
            XCTAssertNil(job.draft.image.backingFile)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: temporary.path))
        let restored = try await SlitScanStore(directory: directory).load()
        XCTAssertEqual(restored?.0.image.columns, job.draft.image.columns)
        XCTAssertEqual(restored?.0.image.columns.count, 1200 * 1920 * 4)
        try await store.discard()
        XCTAssertEqual(job.draft.image.columns.last, UInt8(1199 % 255))
    }

    func testSpilledPassCanRetryAfterManifestFailureAndFallBackWithoutTemporaryName() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SlitScanStore(directory: directory)
        let draft = try makeSpilledDraft()
        let temporary = try XCTUnwrap(draft.image.backingFile?.url)
        let pixels = directory.appendingPathComponent(draft.id.uuidString + ".bgra")
        let manifest = directory.appendingPathComponent("draft.plist")
        try FileManager.default.createDirectory(at: manifest, withIntermediateDirectories: true)
        try Data([1]).write(to: manifest.appendingPathComponent("block"))
        do {
            try await store.persist(draft)
            XCTFail("Cannot publish a manifest over a non-empty directory")
        } catch {
            XCTAssertFalse(FileManager.default.fileExists(atPath: pixels.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: temporary.path))
        }
        try FileManager.default.removeItem(at: manifest)
        // The mapped bytes must still work if iOS purges the temporary directory.
        try FileManager.default.removeItem(at: temporary)
        let job = try await store.stage(draft)
        XCTAssertEqual(job.draft.image.columns, draft.image.columns)
        XCTAssertEqual(job.draft.grainSeed, draft.grainSeed)
    }

    func testSpilledSlitScanPreviewAndFinalImageMatchOriginalColumns() throws {
        var scan = SlitScanAccumulator(pixelsPerSecond: 4, maximumDuration: 600)
        var bytes = Data()
        for i in 0..<1200 {
            var strip = Data(repeating: UInt8(i % 255), count: 1920 * 4)
            strip[3] = 255
            XCTAssertEqual(scan.append(strip, at: Double(i) / 4), .accepted)
            bytes.append(strip)
        }
        let expected = SlitScanImage(height: 1920, columns: bytes)
        let preview = try XCTUnwrap(scan.preview(maxDimension: 420))
        let actual = try XCTUnwrap(scan.finish())
        XCTAssertEqual(actual.columns, bytes)
        let engine = try grainEngine()
        XCTAssertEqual(pixels(preview, engine: engine), pixels(expected.image(maxDimension: 420), engine: engine))
        let color = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let reference = CIImage(bitmapData: bytes, bytesPerRow: 1920 * 4,
                                size: CGSize(width: 1920, height: 1200), format: .BGRA8, colorSpace: color)
        XCTAssertEqual(actual.image().extent.size, CGSize(width: 1200, height: 1920))
        XCTAssertEqual(pixels(actual.image(), engine: engine), pixels(reference.oriented(.leftMirrored), engine: engine))
    }

    func testSlitScanCenterColumnMatchesPortraitPreviewRotation() throws {
        let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = CIContext(options: [.useSoftwareRenderer: true, .workingColorSpace: colorSpace])
        for (width, height) in [(2, 4), (4, 2)] {
            var pixelBuffer: CVPixelBuffer?
            XCTAssertEqual(CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA,
                                               nil, &pixelBuffer), kCVReturnSuccess)
            let buffer = try XCTUnwrap(pixelBuffer)
            XCTAssertEqual(CVPixelBufferLockBaseAddress(buffer, []), kCVReturnSuccess)
            let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer))
            let stride = CVPixelBufferGetBytesPerRow(buffer)
            for y in 0..<height {
                for x in 0..<width {
                    let pixel = UInt32(0xFF000000) | UInt32(15 + (y * width + x) * 22)
                    base.storeBytes(of: pixel, toByteOffset: y * stride + x * 4, as: UInt32.self)
                }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])

            let preview = DoubleExposureCompositor.portraitFrame(CIImage(cvPixelBuffer: buffer,
                                                                         options: [.colorSpace: colorSpace]))
            let expectedBounds = CGRect(x: Int(preview.extent.width) / 2, y: 0, width: 1, height: max(width, height))
            let column = try XCTUnwrap(SlitScanImage.centerColumn(of: buffer))
            let actual = SlitScanImage(height: max(width, height), columns: column).image()
            var expectedBytes = Data(count: column.count)
            var actualBytes = Data(count: column.count)
            expectedBytes.withUnsafeMutableBytes {
                context.render(preview, toBitmap: $0.baseAddress!, rowBytes: 4, bounds: expectedBounds,
                               format: .BGRA8, colorSpace: colorSpace)
            }
            actualBytes.withUnsafeMutableBytes {
                context.render(actual, toBitmap: $0.baseAddress!, rowBytes: 4, bounds: actual.extent,
                               format: .BGRA8, colorSpace: colorSpace)
            }
            XCTAssertEqual(actualBytes, expectedBytes)
        }
    }

    func testLegacySlitDraftMigratesWithoutLosingOrientationOrPixels() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let pixels = Data(repeating: 127, count: 256 * 256 * 4)
        let image = SlitScanImage(height: 256, columns: pixels, rollingOrientation: .portrait)
        let draft = SlitScanDraft(id: UUID(), image: image, parameters: .initialAA, grainSeed: 3, wasInterrupted: true)
        let url = directory.appendingPathComponent("draft.plist")
        try PropertyListEncoder().encode(draft).write(to: url)
        let store = SlitScanStore(directory: directory)
        let legacy = try await store.load()
        XCTAssertEqual(legacy?.0.image.columns, pixels)
        try await store.persist(draft)
        XCTAssertLessThan(try Data(contentsOf: url).count, 4096)
        let restored = try await store.load()
        XCTAssertEqual(restored?.0.image.rollingOrientation, .portrait)
        XCTAssertEqual(restored?.0.image.columns, pixels)
        try await store.discard()
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    func testRecoveryKeepsEachScanReceiptSeparateFromLegacyDraft() async throws {
        struct Receipt: Codable {
            let id: UUID
            let state: SlitScanStore.SaveState
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let root = SlitScanStore(directory: directory)
        let image = SlitScanImage(height: 1, columns: Data([1, 2, 3, 255]))
        let legacy = SlitScanDraft(id: UUID(), image: image, parameters: .initialAA, grainSeed: 1, wasInterrupted: true)
        try await root.persist(legacy)
        var expected: [UUID: SlitScanStore.SaveState] = [legacy.id: .pending]
        for state in [SlitScanStore.SaveState.saving, .failed, .saved] {
            let id = UUID()
            let draft = SlitScanDraft(id: id, image: image, parameters: .initialAA, grainSeed: 2, wasInterrupted: false)
            try await root.store(for: id).persist(draft)
            let receipt = try PropertyListEncoder().encode(Receipt(id: id, state: state))
            try receipt.write(to: directory.appendingPathComponent(id.uuidString).appendingPathComponent("receipt.plist"))
            if state != .saved { expected[id] = state }
        }
        var actual = [UUID: SlitScanStore.SaveState]()
        for store in try await SlitScanStore(directory: directory).recoveryStores() {
            if let (draft, state) = try await store.load() {
                actual[draft.id] = state
                try await store.discard()
            }
        }
        XCTAssertEqual(actual, expected)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    func testSlitScanDraftSurvivesStoreRelaunch() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let draft = SlitScanDraft(id: UUID(), image: SlitScanImage(height: 1, columns: Data([1, 2, 3, 255])),
                                  parameters: .initialAA, grainSeed: 803, wasInterrupted: true)
        try await SlitScanStore(directory: directory).persist(draft)

        let reopened = SlitScanStore(directory: directory)
        let loaded = try await reopened.load()
        let (restored, state) = try XCTUnwrap(loaded)
        XCTAssertEqual(state, .pending)
        XCTAssertEqual(restored.id, draft.id)
        XCTAssertEqual(restored.image.columns, draft.image.columns)
        XCTAssertEqual(restored.parameters, draft.parameters)
        XCTAssertEqual(restored.grainSeed, draft.grainSeed)
        XCTAssertTrue(restored.wasInterrupted)
        try await reopened.discard()
        let discarded = try await SlitScanStore(directory: directory).load()
        XCTAssertNil(discarded)
    }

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

        try repository.removeLUTs([first.id])
        XCTAssertEqual(repository.state.lutLibrary, [second])
        XCTAssertEqual(repository.selected.parameters.lut?.reference, second)
        XCTAssertEqual(repository.selected.toneDraft.luts, [second])
        let otherAfterRemoval = try XCTUnwrap(repository.state.presets.first { $0.number == otherProfile.number })
        XCTAssertNil(otherAfterRemoval.parameters.lut)
        XCTAssertEqual(otherAfterRemoval.parameters.contrast, -18)
        XCTAssertTrue(otherAfterRemoval.toneDraft.luts.isEmpty)

        try repository.removeLUTs([second.id])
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

    func testAutoMacroStartsOnPhysicalWideUntilEnabled() {
        var macro = AutoMacroState()
        XCTAssertEqual(macro.inputMode(at: .wide, supportsRAW: nil), .physical)

        macro.update(enabled: true, allowed: true, requiresRAW: false)
        XCTAssertEqual(macro.inputMode(at: .wide, supportsRAW: nil), .automatic)
        macro.update(enabled: false, allowed: true, requiresRAW: false)
        XCTAssertEqual(macro.inputMode(at: .wide, supportsRAW: true), .physical)
    }

    func testAutoMacroCanChangeSwitchingPolicyOnTheSameOneTimesInput() {
        var macro = AutoMacroState()
        macro.update(enabled: true, allowed: true, requiresRAW: false)
        XCTAssertEqual(macro.inputMode(at: .wide, supportsRAW: nil, usingVirtualCamera: true), .automatic)
        macro.update(enabled: false, allowed: true, requiresRAW: false)
        XCTAssertEqual(macro.inputMode(at: .wide, supportsRAW: nil, usingVirtualCamera: true), .mainOnly)

        macro.update(enabled: false, allowed: true, requiresRAW: true)
        XCTAssertEqual(macro.inputMode(at: .wide, supportsRAW: true, usingVirtualCamera: true), .physical)
        macro.update(enabled: false, allowed: false, requiresRAW: false)
        XCTAssertEqual(macro.inputMode(at: .wide, supportsRAW: nil, usingVirtualCamera: true), .physical)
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
        let prepared = engine.preparePreview(changed)
        var other = changed
        other.masterLevels.set(1, to: 0.75)
        _ = engine.preparePreview(other)
        let restored = engine.previewTone(to: gray, prepared: prepared)
        XCTAssertEqual(pixels(restored, engine: engine).first, value(changed))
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

    @MainActor
    func testPreviewDrawsLatestFrameOnDemandAndDoesNotReencodeIt() async throws {
        guard let renderer = MetalPreviewRenderer() else { throw XCTSkip("Metal unavailable") }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm,
                                                                  width: 2, height: 4, mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = [.renderTarget, .shaderWrite, .shaderRead]
        let texture = try XCTUnwrap(renderer.device.makeTexture(descriptor: descriptor))
        renderer.update(parameters: .initialAA)
        for index in 1...120 {
            let values = [UInt8](repeating: index == 120 ? 255 : 0, count: 8)
            renderer.submit(try rollingFrame(width: 4, height: 2, values: values))
        }
        let done = expectation(description: "GPU completed a single on-demand render")
        var generation: UInt64?
        for _ in 0..<100 {
            generation = renderer.draw(after: nil) {
                MetalPreviewRenderer.Target(texture: texture, scale: 1) { buffer in
                    XCTAssertFalse(Thread.isMainThread)
                    buffer.addCompletedHandler { finished in
                        XCTAssertEqual(finished.status, .completed)
                        done.fulfill()
                    }
                }
            }
            if generation != nil { break }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        let drawn = try XCTUnwrap(generation)
        await fulfillment(of: [done], timeout: 5)
        var pixels = [UInt8](repeating: 0, count: 32)
        pixels.withUnsafeMutableBytes {
            texture.getBytes($0.baseAddress!, bytesPerRow: 8, from: MTLRegionMake2D(0, 0, 2, 4), mipmapLevel: 0)
        }
        XCTAssertGreaterThan(pixels[0], 200, "The last frame is white, earlier frames were black")
        XCTAssertNil(renderer.draw(after: drawn) { XCTFail("Unchanged frame requested a drawable"); return nil })
        // A missing drawable must give back its slot, even after repeated failures.
        var requests = 0
        for _ in 0..<4 {
            XCTAssertNil(renderer.draw(after: nil) { requests += 1; return nil })
        }
        XCTAssertEqual(requests, 4)
        renderer.clear()
        XCTAssertNil(renderer.frameSize)
        XCTAssertNil(renderer.draw(after: nil) { XCTFail("Cleared frame requested a drawable"); return nil })
    }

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

    func testWideSlitJPEGKeepsFirstLastAndPartialStripInOrder() throws {
        let engine = try grainEngine()
        let width = 16_385
        let height = 81
        var pixelsBGRA = Data(count: height * 4)
        for row in 0..<height {
            let level = UInt8(row * 3)
            pixelsBGRA.replaceSubrange(row * 4..<(row * 4 + 4), with: [level, level, level, 255])
        }
        var columns = Data()
        for _ in 0..<width { columns.append(pixelsBGRA) }
        let source = SlitScanImage(height: height, columns: columns).image()
        let data = try engine.jpeg(from: source, parameters: .initialAA, grainSeed: 1)
        let decoded = try XCTUnwrap(CIImage(data: data))
        XCTAssertEqual(decoded.extent.size, CGSize(width: width, height: height))
        let bytes = pixels(decoded, engine: engine)
        for y in 0..<height {
            for x in [0, width / 2, width - 1] {
                XCTAssertEqual(Int(bytes[(y * width + x) * 4]), y * 3, accuracy: 4)
            }
        }
    }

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
    func testResponsiveShutterKeepsCaptureOrderAndIgnoresLateCallbacks() async throws {
        let processor = ControlledPhotoProcessor()
        let queue = PhotoProcessingQueue { job in await processor.process(job) }
        let drained = expectation(description: "Two completed frames")
        queue.onStateChange = { state in if state.pendingCount == 0 { drained.fulfill() } }
        let first = try XCTUnwrap(queue.beginCapture())
        XCTAssertEqual(queue.state.savingCount, 0)
        queue.releaseShutter(first)
        XCTAssertTrue(queue.state.isCapturing, "Lens and mode changes must still wait")
        XCTAssertTrue(queue.state.canCapture)
        let second = try XCTUnwrap(queue.beginCapture())
        queue.releaseShutter(first)
        XCTAssertNil(queue.beginCapture(), "An old callback must not release a new shutter")
        queue.finishCapture(second, original: Data([2]), parameters: .initialAA)
        XCTAssertEqual(queue.state.savingCount, 1)
        XCTAssertEqual(queue.state.pendingCount, 2)
        let third = try XCTUnwrap(queue.beginCapture())
        queue.releaseShutter(third)
        XCTAssertNil(queue.beginCapture())
        queue.finishCapture(first, original: Data([1]), parameters: .initialAA)
        queue.cancelCapture(first)
        queue.cancelCapture(third)
        await processor.waitUntilStarted(1)
        await processor.completeFirst(.saved)
        await processor.waitUntilStarted(2)
        await processor.completeFirst(.saved)
        await fulfillment(of: [drained], timeout: 3)
        let jobs = await processor.startedJobs
        XCTAssertEqual(jobs.map(\.original), [Data([1]), Data([2])])
        XCTAssertTrue(queue.state.canCapture)
    }

    @MainActor
    func testLateFailureUnblocksNextFrameAndPressureWaitsForDrain() async throws {
        let processor = ControlledPhotoProcessor()
        let queue = PhotoProcessingQueue { job in await processor.process(job) }
        let drained = expectation(description: "Next frame saved")
        queue.onStateChange = { state in if state.pendingCount == 0 { drained.fulfill() } }
        let first = try XCTUnwrap(queue.beginCapture())
        queue.releaseShutter(first)
        let second = try XCTUnwrap(queue.beginCapture())
        queue.handleMemoryWarning()
        queue.finishCapture(second, original: Data([2]), parameters: .initialAA)
        queue.cancelCapture(first)
        XCTAssertFalse(queue.state.canCapture)
        await processor.waitUntilStarted(1)
        await processor.completeFirst(.saved)
        await fulfillment(of: [drained], timeout: 3)
        XCTAssertTrue(queue.state.canCapture)
    }

    @MainActor
    func testSlowScanSaveAllowsAnotherPassAndKeepsFailedDraftIndependent() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let root = SlitScanStore(directory: directory)
        let processor = ControlledPhotoProcessor()
        let queue = PhotoProcessingQueue { job in await processor.process(job) }
        let drained = expectation(description: "Both scans processed")
        queue.onStateChange = { state in if state.pendingCount == 0 { drained.fulfill() } }
        var failed: SlitScanJob?
        queue.onCompletion = { job, outcome in if case .failed = outcome { failed = job.scan } }
        var ids = [UUID]()
        for index in 1...2 {
            let id = try XCTUnwrap(queue.beginCapture())
            ids.append(id)
            let store = root.store(for: id)
            let image = SlitScanImage(height: 1, columns: Data([UInt8(index), 2, 3, 255]),
                                      rollingOrientation: index == 1 ? .portrait : nil)
            let draft = SlitScanDraft(id: id, image: image, parameters: .initialAA,
                                      grainSeed: UInt32(index), wasInterrupted: false)
            let scan = try await store.stage(draft)
            queue.finishCapture(id, job: PhotoProcessingJob(scan: scan))
            XCTAssertTrue(queue.state.canCapture)
            if index == 1 { await processor.waitUntilStarted(1) }
        }
        XCTAssertEqual(queue.state.savingCount, 2)
        await processor.completeFirst(.failed(.saveFailed))
        await processor.waitUntilStarted(2)
        let jobs = await processor.startedJobs
        XCTAssertEqual(jobs.compactMap { $0.scan?.draft.id }, ids)
        XCTAssertEqual(failed?.draft.id, ids[0])
        try await root.store(for: ids[1]).discard()
        await processor.completeFirst(.saved)
        await fulfillment(of: [drained], timeout: 3)
        var restored = [SlitScanDraft]()
        for store in try await SlitScanStore(directory: directory).recoveryStores() {
            if let (draft, _) = try await store.load() { restored.append(draft) }
        }
        XCTAssertEqual(restored.map(\.id), [ids[0]])
        XCTAssertEqual(restored.first?.image.columns, Data([1, 2, 3, 255]))
        XCTAssertEqual(restored.first?.image.rollingOrientation, .portrait)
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

    func testPresetChangesRollBackWhenFileCannotBeReplaced() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let repo = PresetRepository(url: url)
        let profile = try XCTUnwrap(repo.create())
        let previous = repo.state.presets
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        XCTAssertFalse(repo.select(0))
        XCTAssertNil(repo.create())
        XCTAssertFalse(repo.setName("Test", for: profile.number))
        XCTAssertFalse(repo.rename(profile.number, to: 5))
        XCTAssertFalse(repo.delete(profile.number))
        XCTAssertEqual(repo.state.presets, previous)
        XCTAssertEqual(repo.state.selectedNumber, profile.number)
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
            // Bitmap row zero is at the top, CGRect's origin is at the bottom.
            let offset = ((y + Int(image.extent.maxY - crop.maxY)) * 384 + 84) * 4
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
