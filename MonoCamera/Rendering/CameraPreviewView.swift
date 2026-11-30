import MetalKit
import SwiftUI

struct CameraPreviewView: UIViewRepresentable {
    let renderer: MetalPreviewRenderer

    func makeCoordinator() -> Coordinator { Coordinator(renderer: renderer) }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: renderer.device)
        view.delegate = context.coordinator
        view.colorPixelFormat = .bgra8Unorm
        view.framebufferOnly = false
        view.preferredFramesPerSecond = 30
        view.enableSetNeedsDisplay = false
        view.isPaused = false
        view.clearColor = MTLClearColorMake(0, 0, 0, 1)
        return view
    }

    func updateUIView(_ uiView: MTKView, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, MTKViewDelegate {
        private let renderer: MetalPreviewRenderer
        // The viewfinder and the levels panel can both display the latest frame.
        private var drawnGeneration: UInt64?

        init(renderer: MetalPreviewRenderer) { self.renderer = renderer }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
            drawnGeneration = nil
        }

        func draw(in view: MTKView) {
            if let generation = renderer.draw(in: view, after: drawnGeneration) {
                drawnGeneration = generation
            }
        }
    }
}
