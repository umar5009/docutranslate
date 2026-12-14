import UIKit
import CoreImage
import Vision

// MARK: - Scanner Service

class ScannerService {
    static let shared = ScannerService()
    private init() {}

    private let ciContext = CIContext()

    // MARK: - Auto detect document corners

    func detectDocumentBounds(in image: UIImage) async -> [CGPoint]? {
        let upright = normalizedUp(image)
        let working = downscaled(upright, maxSide: 1600)
        guard let cg = working.cgImage, let full = upright.cgImage else { return nil }
        let size = CGSize(width: cg.width, height: cg.height)

        var candidates: [(corners: [CGPoint], score: CGFloat)] = []
        if let document = segmentedDocument(in: cg, size: size) {
            let score = documentScore(corners: document, size: size, confidence: 1)
            if score > 0 { candidates.append((document, score + 0.4)) }
        }

        let observations = await rectangles(in: cg)
        for observation in observations {
            let corners = corners(of: observation, size: size)
            let score = documentScore(corners: corners, size: size, confidence: CGFloat(observation.confidence))
            if score > 0 { candidates.append((corners, score)) }
        }
        for corners in rectangleFeatures(in: working) {
            let score = documentScore(corners: corners, size: size, confidence: 0.75)
            if score > 0 { candidates.append((corners, score)) }
        }
        guard let best = candidates.max(by: { $0.score < $1.score })?.corners else { return nil }
        return scaled(best, from: size, to: full)
    }

    /// Straightens the page the camera framed. A live outline is used when the still photo locks onto a smaller region.
    func straightenedScan(from image: UIImage, liveCorners: [CGPoint] = [], liveAspect: CGFloat = 0) async -> UIImage {
        let upright = normalizedUp(image)
        guard let cg = upright.cgImage else { return upright }
        let photoSize = CGSize(width: cg.width, height: cg.height)
        let photoCorners = await detectDocumentBounds(in: upright)
        let photoScore = photoCorners.map { documentScore(corners: $0, size: photoSize, confidence: 0.9) } ?? -1

        var liveMapped: [CGPoint] = []
        var liveScore: CGFloat = -1
        if liveCorners.count == 4, liveAspect > 0.05 {
            liveMapped = liveCorners.map { mapLivePoint($0, liveAspect: liveAspect, photoSize: photoSize) }
            liveScore = documentScore(corners: liveMapped, size: photoSize, confidence: 0.8)
        }

        let chosen: [CGPoint]?
        if let photoCorners, photoScore > 0, liveScore > photoScore * 1.35 {
            chosen = liveMapped
        } else if let photoCorners, photoScore > 0 {
            chosen = photoCorners
        } else if liveScore > 0 {
            chosen = liveMapped
        } else {
            chosen = nil
        }
        guard let chosen else { return upright }
        let grown = expanded(chosen, size: photoSize, amount: 0.012)
        let corrected = applyPerspectiveCorrection(to: upright, corners: grown)
        return isFrontFacingPage(corrected) ? corrected : upright
    }

    private func downscaled(_ image: UIImage, maxSide: CGFloat) -> UIImage {
        let longest = max(image.size.width, image.size.height)
        guard longest > maxSide, longest > 0 else { return image }
        let ratio = maxSide / longest
        let size = CGSize(width: image.size.width * ratio, height: image.size.height * ratio)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }

    private func segmentedDocument(in cg: CGImage, size: CGSize) -> [CGPoint]? {
        let request = VNDetectDocumentSegmentationRequest()
        do {
            try VNImageRequestHandler(cgImage: cg, options: [:]).perform([request])
        } catch {
            return nil
        }
        guard let observation = request.results?.first, observation.confidence >= 0.2 else { return nil }
        let corners = corners(of: observation, size: size)
        guard documentScore(corners: corners, size: size, confidence: CGFloat(observation.confidence)) > 0 else { return nil }
        return corners
    }

    private func rectangles(in cg: CGImage) async -> [VNRectangleObservation] {
        await withCheckedContinuation { continuation in
            let lock = NSLock()
            var resumed = false
            let finish: ([VNRectangleObservation]) -> Void = { value in
                lock.lock()
                let shouldResume = !resumed
                resumed = true
                lock.unlock()
                if shouldResume { continuation.resume(returning: value) }
            }
            let request = VNDetectRectanglesRequest { request, _ in
                finish((request.results as? [VNRectangleObservation]) ?? [])
            }
            request.minimumAspectRatio = 0.15
            request.maximumAspectRatio = 1
            request.minimumSize = 0.08
            request.minimumConfidence = 0.3
            request.maximumObservations = 8
            request.quadratureTolerance = 45
            do {
                try VNImageRequestHandler(cgImage: cg, options: [:]).perform([request])
            } catch {
                finish([])
            }
        }
    }

    private func rectangleFeatures(in image: UIImage) -> [[CGPoint]] {
        guard let ci = CIImage(image: image) else { return [] }
        guard let detector = CIDetector(
            ofType: CIDetectorTypeRectangle,
            context: ciContext,
            options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]
        ) else { return [] }
        let height = ci.extent.height
        let features = detector.features(in: ci) as? [CIRectangleFeature] ?? []
        return features.map { feature in
            func flip(_ point: CGPoint) -> CGPoint {
                CGPoint(x: point.x, y: height - point.y)
            }
            return [
                flip(feature.topLeft),
                flip(feature.topRight),
                flip(feature.bottomRight),
                flip(feature.bottomLeft)
            ]
        }
    }

    private func corners(of observation: VNRectangleObservation, size: CGSize) -> [CGPoint] {
        [
            point(observation.topLeft, size: size),
            point(observation.topRight, size: size),
            point(observation.bottomRight, size: size),
            point(observation.bottomLeft, size: size)
        ]
    }

    private func point(_ normalized: CGPoint, size: CGSize) -> CGPoint {
        CGPoint(x: normalized.x * size.width, y: (1 - normalized.y) * size.height)
    }

    private func scaled(_ corners: [CGPoint], from size: CGSize, to image: CGImage) -> [CGPoint] {
        let scaleX = CGFloat(image.width) / max(size.width, 1)
        let scaleY = CGFloat(image.height) / max(size.height, 1)
        return corners.map { CGPoint(x: $0.x * scaleX, y: $0.y * scaleY) }
    }

    /// Higher is better. A page shot at an angle, or one that fills the frame, still counts.
    private func documentScore(corners: [CGPoint], size: CGSize, confidence: CGFloat) -> CGFloat {
        guard corners.count == 4, isConvex(corners) else { return -1 }
        let imageArea = size.width * size.height
        guard imageArea > 0 else { return -1 }
        let coverage = abs(polygonArea(corners)) / imageArea
        guard coverage >= 0.08, coverage <= 0.985 else { return -1 }
        let width = hypot(corners[1].x - corners[0].x, corners[1].y - corners[0].y)
        let height = hypot(corners[3].x - corners[0].x, corners[3].y - corners[0].y)
        let longSide = max(width, height)
        let shortSide = max(min(width, height), 1)
        let aspect = longSide / shortSide
        guard aspect <= 3.6, longSide > size.width * 0.12 else { return -1 }
        return confidence * 2 + coverage * 5
    }

    private func isConvex(_ corners: [CGPoint]) -> Bool {
        var sign: CGFloat = 0
        for index in corners.indices {
            let a = corners[index]
            let b = corners[(index + 1) % corners.count]
            let c = corners[(index + 2) % corners.count]
            let cross = (b.x - a.x) * (c.y - b.y) - (b.y - a.y) * (c.x - b.x)
            if abs(cross) < 0.5 { continue }
            if sign == 0 { sign = cross }
            else if cross * sign < 0 { return false }
        }
        return sign != 0
    }

    private func expanded(_ corners: [CGPoint], size: CGSize, amount: CGFloat) -> [CGPoint] {
        let centerX = corners.map(\.x).reduce(0, +) / CGFloat(corners.count)
        let centerY = corners.map(\.y).reduce(0, +) / CGFloat(corners.count)
        return corners.map { corner in
            CGPoint(
                x: min(size.width, max(0, corner.x + (corner.x - centerX) * amount)),
                y: min(size.height, max(0, corner.y + (corner.y - centerY) * amount))
            )
        }
    }

    /// Maps a corner from the live camera image onto the still photo. The video frame is a center crop of the photo.
    private func mapLivePoint(_ point: CGPoint, liveAspect: CGFloat, photoSize: CGSize) -> CGPoint {
        let photoAspect = photoSize.width / max(photoSize.height, 1)
        guard photoAspect > 0, liveAspect > 0 else {
            return CGPoint(x: point.x * photoSize.width, y: point.y * photoSize.height)
        }
        if liveAspect + 0.02 < photoAspect {
            let visible = liveAspect / photoAspect
            let x = (1 - visible) / 2 + point.x * visible
            return CGPoint(x: x * photoSize.width, y: point.y * photoSize.height)
        }
        if photoAspect + 0.02 < liveAspect {
            let visible = photoAspect / liveAspect
            let y = (1 - visible) / 2 + point.y * visible
            return CGPoint(x: point.x * photoSize.width, y: y * photoSize.height)
        }
        return CGPoint(x: point.x * photoSize.width, y: point.y * photoSize.height)
    }

    private func isFrontFacingPage(_ image: UIImage) -> Bool {
        let width = image.size.width * image.scale
        let height = image.size.height * image.scale
        guard width > 80, height > 80 else { return false }
        return max(width, height) / max(min(width, height), 1) < 5
    }

    private func polygonArea(_ corners: [CGPoint]) -> CGFloat {
        var sum: CGFloat = 0
        for index in corners.indices {
            let next = corners[(index + 1) % corners.count]
            sum += corners[index].x * next.y - next.x * corners[index].y
        }
        return sum / 2
    }

    /// Crops to the page when one is visible. A page that fills the frame is kept as the photo. A blurry shot with no page is rejected.
    func qualifiedDocumentImage(from image: UIImage) async -> UIImage? {
        let upright = normalizedUp(image)
        guard let cg = upright.cgImage else { return nil }
        let corrected = await straightenedScan(from: upright)
        if isFrontFacingPage(corrected) { return corrected }
        guard estimateBlurScore(upright) >= 12 else { return nil }
        let width = CGFloat(cg.width)
        let height = CGFloat(cg.height)
        guard width > 80, height > 80 else { return nil }
        return upright
    }

    private func normalizedUp(_ image: UIImage) -> UIImage {
        guard image.imageOrientation != .up else { return image }
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        return UIGraphicsImageRenderer(size: image.size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: image.size))
        }
    }

    // MARK: - Perspective correction

    func applyPerspectiveCorrection(to image: UIImage, corners: [CGPoint]) -> UIImage {
        let upright = normalizedUp(image)
        guard corners.count == 4, let ci = CIImage(image: upright) else { return image }
        let pixelW = max(CGFloat(upright.cgImage?.width ?? Int(upright.size.width * upright.scale)), 1)
        let pixelH = max(CGFloat(upright.cgImage?.height ?? Int(upright.size.height * upright.scale)), 1)
        let scaleX = ci.extent.width / pixelW
        let scaleY = ci.extent.height / pixelH
        let h = ci.extent.height
        func vector(_ corner: CGPoint) -> CIVector {
            CIVector(x: corner.x * scaleX, y: h - corner.y * scaleY)
        }
        let tl = vector(corners[0])
        let tr = vector(corners[1])
        let br = vector(corners[2])
        let bl = vector(corners[3])
        guard let f = CIFilter(name: "CIPerspectiveCorrection") else { return image }
        f.setValue(ci, forKey: kCIInputImageKey)
        f.setValue(tl, forKey: "inputTopLeft")
        f.setValue(tr, forKey: "inputTopRight")
        f.setValue(br, forKey: "inputBottomRight")
        f.setValue(bl, forKey: "inputBottomLeft")
        guard let out = f.outputImage,
              let cg = ciContext.createCGImage(out, from: out.extent) else { return image }
        return UIImage(cgImage: cg)
    }

    // MARK: - Document enhancement (deblur & sharpen)

    /// Sharpens a page after its filter is applied.
    func enhanceDocument(_ image: UIImage, strength: Double = 0.65) -> UIImage {
        guard var ci = CIImage(image: image) else { return image }
        let extent = ci.extent.integral
        guard extent.isInfinite == false, extent.isNull == false, extent.width > 1, extent.height > 1 else { return image }
        let s = max(0.2, min(1.0, strength))
        let blurScore = estimateBlurScore(image)

        // Upscale low-resolution or blurry captures
        let maxDim = max(ci.extent.width, ci.extent.height)
        let upscaleTarget: CGFloat = blurScore < 120 ? 2000 : 1600
        if maxDim < upscaleTarget {
            let scale = upscaleTarget / maxDim
            if let f = CIFilter(name: "CILanczosScaleTransform") {
                f.setValue(ci, forKey: kCIInputImageKey)
                f.setValue(scale, forKey: kCIInputScaleKey)
                f.setValue(1.0, forKey: kCIInputAspectRatioKey)
                if let o = f.outputImage { ci = o }
            }
        }

        // Reduce compression noise before sharpening
        if let f = CIFilter(name: "CINoiseReduction") {
            f.setValue(ci, forKey: kCIInputImageKey)
            f.setValue(0.015 + s * 0.025, forKey: "inputNoiseLevel")
            f.setValue(0.35 + s * 0.25, forKey: "inputSharpness")
            if let o = f.outputImage { ci = o }
        }

        // Deblur / sharpen — stronger when blur is detected
        let sharpenIntensity = s * (blurScore < 100 ? 1.35 : 1.0)
        if let f = CIFilter(name: "CIUnsharpMask") {
            f.setValue(ci, forKey: kCIInputImageKey)
            f.setValue(1.5 + sharpenIntensity * 2.5, forKey: kCIInputRadiusKey)
            f.setValue(0.45 + sharpenIntensity * 0.55, forKey: kCIInputIntensityKey)
            if let o = f.outputImage { ci = o }
        }

        if let f = CIFilter(name: "CISharpenLuminance") {
            f.setValue(ci, forKey: kCIInputImageKey)
            f.setValue(0.35 + sharpenIntensity * 0.65, forKey: kCIInputSharpnessKey)
            if let o = f.outputImage { ci = o }
        }

        // Lift shadows & recover faded text
        if let f = CIFilter(name: "CIHighlightShadowAdjust") {
            f.setValue(ci, forKey: kCIInputImageKey)
            f.setValue(0.25 + s * 0.35, forKey: "inputShadowAmount")
            f.setValue(0.15 + s * 0.2, forKey: "inputHighlightAmount")
            if let o = f.outputImage { ci = o }
        }

        // Boost contrast for crisp text edges
        if let f = CIFilter(name: "CIColorControls") {
            f.setValue(ci, forKey: kCIInputImageKey)
            f.setValue(0.02 + s * 0.05, forKey: kCIInputBrightnessKey)
            f.setValue(1.05 + s * 0.3, forKey: kCIInputContrastKey)
            f.setValue(1.0, forKey: kCIInputSaturationKey)
            if let o = f.outputImage { ci = o }
        }

        let output = ci.extent
        let renderRect = (output.isInfinite || output.isNull) ? extent : output.integral
        let bounded = ci.cropped(to: renderRect)
        guard let cg = ciContext.createCGImage(bounded, from: renderRect) else { return image }
        return UIImage(cgImage: cg, scale: image.scale, orientation: .up)
    }

    /// Laplacian variance — lower score = blurrier image.
    func estimateBlurScore(_ image: UIImage) -> Double {
        guard let ci = CIImage(image: image) else { return 100 }

        let scale = 400 / max(ci.extent.width, ci.extent.height)
        var input = ci
        if scale < 1, let f = CIFilter(name: "CILanczosScaleTransform") {
            f.setValue(ci, forKey: kCIInputImageKey)
            f.setValue(scale, forKey: kCIInputScaleKey)
            f.setValue(1.0, forKey: kCIInputAspectRatioKey)
            if let o = f.outputImage { input = o }
        }

        guard let matrix = CIFilter(name: "CIConvolution3X3") else { return 100 }
        matrix.setValue(input, forKey: kCIInputImageKey)
        matrix.setValue(CIVector(values: [0, 1, 0, 1, -4, 1, 0, 1, 0], count: 9), forKey: "inputWeights")
        matrix.setValue(0, forKey: "inputBias")

        guard let output = matrix.outputImage,
              let cg = ciContext.createCGImage(output, from: output.extent) else { return 100 }

        let w = cg.width, h = cg.height
        guard let data = cg.dataProvider?.data,
              let ptr = CFDataGetBytePtr(data) else { return 100 }

        let bpp = cg.bitsPerPixel / 8
        var sum: Double = 0, sumSq: Double = 0
        var count = 0

        for y in stride(from: 0, to: h, by: max(1, h / 90)) {
            for x in stride(from: 0, to: w, by: max(1, w / 90)) {
                let i = (y * w + x) * bpp
                let v = Double(ptr[i])
                sum += v; sumSq += v * v; count += 1
            }
        }

        guard count > 0 else { return 100 }
        let mean = sum / Double(count)
        return sumSq / Double(count) - mean * mean
    }

    // MARK: - Scan filters

    func applyFilter(_ filter: ScanFilter, to image: UIImage,
                     brightness: Double = 0, contrast: Double = 0) -> UIImage {
        guard var ci = CIImage(image: image) else { return image }
        let extent = ci.extent.integral
        guard extent.isInfinite == false, extent.isNull == false, extent.width > 1, extent.height > 1 else { return image }

        // Brightness / contrast
        if brightness != 0 || contrast != 0, let f = CIFilter(name: "CIColorControls") {
            f.setValue(ci, forKey: kCIInputImageKey)
            f.setValue(brightness * 0.5, forKey: kCIInputBrightnessKey)
            f.setValue(1.0 + contrast,   forKey: kCIInputContrastKey)
            f.setValue(1.0,              forKey: kCIInputSaturationKey)
            if let o = f.outputImage { ci = o }
        }

        switch filter {
        case .none: break

        case .blackWhite:
            applyMonochrome(&ci, color: .white, brightness: 0.05, contrast: 3.0)

        case .grayscale:
            applyMonochrome(&ci, color: CIColor(red: 0.72, green: 0.72, blue: 0.72), brightness: 0.02, contrast: 0.82)

        case .enhanced:
            applySharpen(&ci, radius: 2.2, intensity: 1.1)
            applyColorControls(&ci, brightness: 0.06, contrast: 1.55, saturation: 0.85)

        case .document:
            applyMonochrome(&ci, color: CIColor(red: 0.9, green: 0.9, blue: 0.9), brightness: 0.04, contrast: 1.45)

        case .highContrast:
            applyMonochrome(&ci, color: .white, brightness: 0.08, contrast: 3.5)
            applySharpen(&ci, radius: 1.2, intensity: 0.5)

        case .textBoost:
            applySharpen(&ci, radius: 2.0, intensity: 0.85)
            applyMonochrome(&ci, color: CIColor(red: 0.92, green: 0.92, blue: 0.92), brightness: 0.06, contrast: 2.2)
            applyColorControls(&ci, brightness: 0.04, contrast: 1.6, saturation: 0)

        case .cleanScan:
            applyColorControls(&ci, brightness: 0.08, contrast: 1.7, saturation: 0.35)
            applySharpen(&ci, radius: 1.8, intensity: 0.85)

        case .sharpPlus:
            applySharpen(&ci, radius: 2.8, intensity: 1.6)
            if let f = CIFilter(name: "CISharpenLuminance") {
                f.setValue(ci, forKey: kCIInputImageKey)
                f.setValue(1.4, forKey: kCIInputSharpnessKey)
                if let o = f.outputImage { ci = o }
            }
            applyColorControls(&ci, brightness: 0.02, contrast: 1.45, saturation: 1.0)

        case .fadedInk:
            if let f = CIFilter(name: "CIHighlightShadowAdjust") {
                f.setValue(ci, forKey: kCIInputImageKey)
                f.setValue(0.5, forKey: "inputShadowAmount")
                f.setValue(0.1, forKey: "inputHighlightAmount")
                if let o = f.outputImage { ci = o }
            }
            applyMonochrome(&ci, color: CIColor(red: 0.15, green: 0.15, blue: 0.2), brightness: 0.1, contrast: 2.8)

        case .softLight:
            if let f = CIFilter(name: "CIHighlightShadowAdjust") {
                f.setValue(ci, forKey: kCIInputImageKey)
                f.setValue(0.85, forKey: "inputShadowAmount")
                f.setValue(0.45, forKey: "inputHighlightAmount")
                if let o = f.outputImage { ci = o }
            }
            applyColorControls(&ci, brightness: 0.16, contrast: 0.82, saturation: 0.9)

        case .magazine:
            applySharpen(&ci, radius: 1.4, intensity: 0.7)
            applyColorControls(&ci, brightness: 0.04, contrast: 1.45, saturation: 1.7)
            applyTint(&ci, red: 1.08, green: 0.98, blue: 0.92)

        case .vivid:
            applyColorControls(&ci, brightness: 0.04, contrast: 1.4, saturation: 2.0)
            applyTint(&ci, red: 1.12, green: 1.0, blue: 0.9)

        case .newspaper:
            applyMonochrome(&ci, color: CIColor(red: 0.82, green: 0.78, blue: 0.68), brightness: 0.02, contrast: 1.7)
            applyTint(&ci, red: 1.12, green: 1.02, blue: 0.78)

        case .aged:
            applyColorControls(&ci, brightness: 0.06, contrast: 0.85, saturation: 0.2)
            if let f = CIFilter(name: "CISepiaTone") {
                f.setValue(ci, forKey: kCIInputImageKey)
                f.setValue(0.85, forKey: kCIInputIntensityKey)
                if let o = f.outputImage { ci = o }
            }

        case .scan:
            applyMonochrome(&ci, color: CIColor(red: 0.96, green: 0.96, blue: 0.94), brightness: 0.1, contrast: 1.15)
            applySharpen(&ci, radius: 1.2, intensity: 0.4)

        case .magicColor:
            applyColorControls(&ci, brightness: 0.05, contrast: 1.4, saturation: 1.45)
            applyTint(&ci, red: 1.1, green: 1.02, blue: 0.9)
            applySharpen(&ci, radius: 1.3, intensity: 0.55)

        case .bw2:
            applyMonochrome(&ci, color: .white, brightness: 0.1, contrast: 4.0)
            applySharpen(&ci, radius: 1.5, intensity: 0.65)

        case .color:
            applyColorControls(&ci, brightness: 0.03, contrast: 1.25, saturation: 1.65)
            applySharpen(&ci, radius: 1.0, intensity: 0.4)

        case .photo:
            applyColorControls(&ci, brightness: 0.03, contrast: 1.12, saturation: 1.2)

        case .denoise:
            if let f = CIFilter(name: "CINoiseReduction") {
                f.setValue(ci, forKey: kCIInputImageKey)
                f.setValue(0.08, forKey: "inputNoiseLevel")
                f.setValue(0.35, forKey: "inputSharpness")
                if let o = f.outputImage { ci = o }
            }
            if let f = CIFilter(name: "CIGaussianBlur") {
                f.setValue(ci, forKey: kCIInputImageKey)
                f.setValue(0.7, forKey: kCIInputRadiusKey)
                if let o = f.outputImage { ci = o.cropped(to: extent) }
            }
            applyColorControls(&ci, brightness: 0.04, contrast: 1.15, saturation: 0.9)

        case .inkSaver:
            applyMonochrome(&ci, color: CIColor(red: 0.2, green: 0.2, blue: 0.2), brightness: 0.15, contrast: 2.0)
            applyColorControls(&ci, brightness: 0.12, contrast: 1.1, saturation: 0)

        case .nostalgic:
            applyColorControls(&ci, brightness: 0.05, contrast: 1.05, saturation: 0.35)
            if let f = CIFilter(name: "CISepiaTone") {
                f.setValue(ci, forKey: kCIInputImageKey)
                f.setValue(0.9, forKey: kCIInputIntensityKey)
                if let o = f.outputImage { ci = o }
            }

        case .warmTone:
            applyColorControls(&ci, brightness: 0.05, contrast: 1.2, saturation: 1.1)
            applyTint(&ci, red: 1.22, green: 1.02, blue: 0.72)

        case .coolTone:
            applyColorControls(&ci, brightness: 0.04, contrast: 1.25, saturation: 0.9)
            applySharpen(&ci, radius: 1.0, intensity: 0.45)
            applyTint(&ci, red: 0.75, green: 0.95, blue: 1.25)

        case .invert:
            if let f = CIFilter(name: "CIColorInvert") {
                f.setValue(ci, forKey: kCIInputImageKey)
                if let o = f.outputImage { ci = o }
            }
        }

        let bounded = ci.cropped(to: extent)
        guard let cg = ciContext.createCGImage(bounded, from: extent) else { return image }
        return UIImage(cgImage: cg, scale: image.scale, orientation: .up)
    }

    private func applyTint(_ ci: inout CIImage, red: CGFloat, green: CGFloat, blue: CGFloat) {
        guard let f = CIFilter(name: "CIColorMatrix") else { return }
        f.setValue(ci, forKey: kCIInputImageKey)
        f.setValue(CIVector(x: red, y: 0, z: 0, w: 0), forKey: "inputRVector")
        f.setValue(CIVector(x: 0, y: green, z: 0, w: 0), forKey: "inputGVector")
        f.setValue(CIVector(x: 0, y: 0, z: blue, w: 0), forKey: "inputBVector")
        f.setValue(CIVector(x: 0, y: 0, z: 0, w: 1), forKey: "inputAVector")
        f.setValue(CIVector(x: 0, y: 0, z: 0, w: 0), forKey: "inputBiasVector")
        if let output = f.outputImage { ci = output }
    }

    // MARK: - Filter helpers

    private func applyMonochrome(_ ci: inout CIImage, color: CIColor, brightness: CGFloat, contrast: CGFloat) {
        if let f = CIFilter(name: "CIColorMonochrome") {
            f.setValue(ci, forKey: kCIInputImageKey)
            f.setValue(color, forKey: kCIInputColorKey)
            f.setValue(1.0, forKey: kCIInputIntensityKey)
            if let o = f.outputImage { ci = o }
        }
        applyColorControls(&ci, brightness: brightness, contrast: contrast, saturation: 1.0)
    }

    private func applySharpen(_ ci: inout CIImage, radius: CGFloat, intensity: CGFloat) {
        let longSide = max(ci.extent.width, ci.extent.height)
        let scale: CGFloat = longSide.isFinite ? max(1, longSide / 1200) : 1
        if let f = CIFilter(name: "CIUnsharpMask") {
            f.setValue(ci, forKey: kCIInputImageKey)
            f.setValue(radius * scale, forKey: kCIInputRadiusKey)
            f.setValue(intensity, forKey: kCIInputIntensityKey)
            if let o = f.outputImage { ci = o }
        }
    }

    private func applyColorControls(_ ci: inout CIImage, brightness: CGFloat, contrast: CGFloat, saturation: CGFloat) {
        if let f = CIFilter(name: "CIColorControls") {
            f.setValue(ci, forKey: kCIInputImageKey)
            f.setValue(brightness, forKey: kCIInputBrightnessKey)
            f.setValue(contrast, forKey: kCIInputContrastKey)
            f.setValue(saturation, forKey: kCIInputSaturationKey)
            if let o = f.outputImage { ci = o }
        }
    }

    // MARK: - Crop

    func crop(image: UIImage, to rect: CGRect) -> UIImage {
        let s = image.scale
        let scaled = CGRect(x: rect.minX * s, y: rect.minY * s, width: rect.width * s, height: rect.height * s)
        guard let cg = image.cgImage?.cropping(to: scaled) else { return image }
        return UIImage(cgImage: cg, scale: s, orientation: image.imageOrientation)
    }

    // MARK: - Rotate

    func rotate(image: UIImage, degrees: Double) -> UIImage {
        let rad = CGFloat(degrees) * .pi / 180
        let newSize = CGRect(origin: .zero, size: image.size)
            .applying(CGAffineTransform(rotationAngle: rad)).size
        UIGraphicsBeginImageContextWithOptions(newSize, false, image.scale)
        let ctx = UIGraphicsGetCurrentContext()!
        ctx.translateBy(x: newSize.width / 2, y: newSize.height / 2)
        ctx.rotate(by: rad)
        image.draw(in: CGRect(x: -image.size.width / 2, y: -image.size.height / 2,
                              width: image.size.width, height: image.size.height))
        let result = UIGraphicsGetImageFromCurrentImageContext()
        UIGraphicsEndImageContext()
        return result ?? image
    }

    // MARK: - Thumbnail

    func generateThumbnail(from image: UIImage, size: CGSize = CGSize(width: 200, height: 280)) -> UIImage {
        UIGraphicsImageRenderer(size: size).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            let ir = image.size.width / image.size.height
            let tr = size.width / size.height
            let drawRect: CGRect = ir > tr
                ? CGRect(x: 0, y: (size.height - size.width/ir)/2, width: size.width, height: size.width/ir)
                : CGRect(x: (size.width - size.height*ir)/2, y: 0, width: size.height*ir, height: size.height)
            image.draw(in: drawRect)
        }
    }
}
