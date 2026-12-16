// swift-tools-version: 6.0
import PackageDescription

// Runs pure model tests on macOS when an iOS simulator is unavailable.
let package = Package(
    name: "MonoCameraCore",
    platforms: [.macOS(.v12)],
    products: [.library(name: "MonoCameraCore", targets: ["MonoCameraCore"])],
    targets: [
        .target(name: "MonoCameraCore", path: "MonoCamera",
                exclude: ["App", "Rendering/CameraPreviewView.swift", "Views", "Info.plist",
                          "Assets.xcassets", "Camera/CameraController.swift", "PrivacyInfo.xcprivacy"],
                sources: ["Rendering/MetalPreviewRenderer.swift", "Camera/CameraRun.swift", "Filters/CameraDraw.swift", "Filters/FilterParameters.swift", "Filters/FilterEngine.swift", "Filters/FilmGrainFilter.swift",
                          "Filters/DoubleExposure.swift", "Filters/CubeLUT.swift", "Filters/ViewfinderClipping.swift", "Storage/DoubleExposureStore.swift",
                          "Presets/PresetRepository.swift", "Camera/CameraError.swift", "Camera/CameraLens.swift",
                          "Camera/SlitScan.swift", "Camera/RollingShutter.swift", "Camera/CameraButtonInput.swift",
                          "Camera/CameraGamepad.swift", "Storage/SlitScanStore.swift",
                          "Storage/PhotoProcessingQueue.swift", "Storage/PhotoLibraryService.swift", "Storage/ProvisioningProfile.swift"],
                resources: [.copy("Filters/FilmGrain.metal")]),
        .testTarget(name: "MonoCameraCoreTests", dependencies: ["MonoCameraCore"],
                    path: "MonoCameraTests")
    ]
)
