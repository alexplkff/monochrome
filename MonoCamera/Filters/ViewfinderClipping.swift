import CoreImage
import CoreImage.CIFilterBuiltins

enum ViewfinderClipping {
    static var highlightColor: CIColor { CIColor(red: 1, green: 76 / 255, blue: 80 / 255) }
    static var shadowColor: CIColor { CIColor(red: 99 / 255, green: 189 / 255, blue: 1) }

    // These thresholds are in encoded sRGB, like the viewfinder output.
    private static let highlightThreshold: Float = 247 / 255
    private static let shadowThreshold: Float = 9 / 255

    static func overlay(on image: CIImage, using tone: CIImage, stripeWidth: Float) -> CIImage {
        let matrix = CIFilter.colorMatrix()
        let luminance = CIVector(x: 54 / 256, y: 183 / 256, z: 19 / 256, w: 0)
        matrix.inputImage = tone
        matrix.rVector = luminance
        matrix.gVector = luminance
        matrix.bVector = luminance
        guard let gray = matrix.outputImage else { return image }

        let highlightCutoff = CIFilter.colorThreshold()
        highlightCutoff.inputImage = gray
        highlightCutoff.threshold = highlightThreshold

        let shadowCutoff = CIFilter.colorThreshold()
        shadowCutoff.inputImage = gray
        shadowCutoff.threshold = shadowThreshold
        guard let highlights = highlightCutoff.outputImage, let brightTones = shadowCutoff.outputImage else { return image }
        let shadows = brightTones.applyingFilter("CIColorInvert")

        let red = hatch(highlightColor, direction: -.pi / 4, width: stripeWidth, extent: image.extent)
        let blue = hatch(shadowColor, direction: .pi / 4, width: stripeWidth, extent: image.extent)
        let highlightComposite = blend(red, with: image, mask: highlights)
        return blend(blue, with: highlightComposite, mask: shadows)
    }

    private static func hatch(_ color: CIColor, direction: CGFloat, width: Float, extent: CGRect) -> CIImage {
        let stripes = CIFilter.stripesGenerator()
        stripes.color0 = CIColor(red: color.red, green: color.green, blue: color.blue, alpha: 0.85)
        stripes.color1 = CIColor(red: color.red, green: color.green, blue: color.blue, alpha: 0.12)
        stripes.width = width
        stripes.sharpness = 1
        return (stripes.outputImage ?? CIImage.empty()).transformed(by: CGAffineTransform(rotationAngle: direction))
            .cropped(to: extent)
    }

    private static func blend(_ overlay: CIImage, with image: CIImage, mask: CIImage) -> CIImage {
        let blend = CIFilter.blendWithMask()
        blend.inputImage = overlay.composited(over: image)
        blend.backgroundImage = image
        blend.maskImage = mask
        return blend.outputImage ?? image
    }
}
