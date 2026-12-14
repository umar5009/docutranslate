import AVFoundation
import CoreImage
import SwiftUI

enum ScanCaptureImport {
    case photos
    case file
}

/// Camera review used instead of the system scanner screen.
/// A page is kept only after a document is found. Retake throws the shot away, Next adds another page, and the blue tick finishes.
struct ScanCaptureView: View {
    var onFinish: ([UIImage]) -> Void
    var onImportNext: ([UIImage], ScanCaptureImport) -> Void
    var onCancel: () -> Void

    @StateObject private var camera = DocumentCameraBridge()
    @State private var kept: [UIImage] = []
    @State private var review: CaptureReview?
    @State private var checking = false
    @State private var showNextChoices = false
    @State private var captureError: String?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let review {
                reviewScreen(review)
            } else {
                cameraScreen
            }
            if checking {
                Color.black.opacity(0.45).ignoresSafeArea()
                ProgressView("Checking the page…")
                    .tint(.white)
                    .foregroundColor(.white)
            }
        }
        .confirmationDialog("Add the next document", isPresented: $showNextChoices, titleVisibility: .visible) {
            Button("Scan next page") { keepAndContinueScanning() }
            Button("Choose from Photos") { keepAndImport(.photos) }
            Button("Choose a file") { keepAndImport(.file) }
            Button("Cancel", role: .cancel) {}
        }
        .task { await camera.prepare() }
    }

    private var cameraScreen: some View {
        ZStack {
            DocumentCameraPreview(bridge: camera)
                .ignoresSafeArea()
                .allowsHitTesting(false)
            if camera.outline.count == 4 {
                DocumentOutline(points: camera.outline, aspect: camera.outlineAspect)
                    .fill(Color.green.opacity(0.22))
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                DocumentOutline(points: camera.outline, aspect: camera.outlineAspect)
                    .stroke(Color.green, style: StrokeStyle(lineWidth: 4, lineJoin: .round))
                    .shadow(color: .black.opacity(0.85), radius: 2)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }
            VStack {
                HStack {
                    Button(action: closeCamera) {
                        Image(systemName: "xmark")
                            .font(.body.weight(.semibold))
                            .foregroundColor(.white)
                            .frame(width: 36, height: 36)
                            .background(Color.black.opacity(0.45), in: Circle())
                    }
                    Spacer()
                    if !kept.isEmpty {
                        Text("\(kept.count) added")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.white)
                    }
                }
                .padding()
                Spacer()
                Text(captureHint)
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(.white)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 8)
                    .background(Color.black.opacity(0.45), in: Capsule())
                HStack(spacing: 28) {
                    Button {
                        AppAnalytics.tap("scan_capture_import")
                        showNextChoices = true
                    } label: {
                        Image(systemName: "square.and.arrow.down")
                            .font(.title3)
                            .foregroundColor(.white)
                            .frame(width: 52, height: 52)
                    }
                    .disabled(kept.isEmpty && review == nil)
                    .opacity(kept.isEmpty ? 0.35 : 1)

                    Button(action: takePhoto) {
                        Circle()
                            .stroke(Color.white, lineWidth: 4)
                            .frame(width: 72, height: 72)
                            .overlay(Circle().fill(Color.white).padding(6))
                    }
                    .disabled(checking || camera.denied)

                    Color.clear.frame(width: 52, height: 52)
                }
                .padding(.bottom, 28)
            }
        }
    }

    private func reviewScreen(_ shot: CaptureReview) -> some View {
        VStack(spacing: 0) {
            HStack {
                Button(action: closeCamera) {
                    Image(systemName: "chevron.left")
                        .font(.body.weight(.semibold))
                        .foregroundColor(.white)
                        .frame(width: 36, height: 36)
                        .background(Color.white.opacity(0.16), in: Circle())
                }
                Spacer()
                if !kept.isEmpty || shot.page != nil {
                    Text(kept.isEmpty ? "1 of 1" : "\(kept.count + 1) of \(kept.count + 1)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.white)
                }
                Spacer()
                Button("Retake") { retake() }
                    .font(.headline)
                    .foregroundColor(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Color.white.opacity(0.16), in: Capsule())
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)

            Image(uiImage: shot.display)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 12)

            if let message = shot.message {
                Text(message)
                    .font(.footnote)
                    .foregroundColor(.white)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 8)
            }

            HStack(spacing: 16) {
                Button(action: askForNext) {
                    Text("Next")
                        .font(.headline)
                        .foregroundColor(shot.page == nil ? .white.opacity(0.35) : .white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(Color.white.opacity(shot.page == nil ? 0.08 : 0.16), in: RoundedRectangle(cornerRadius: 14))
                }
                .disabled(shot.page == nil)

                Button(action: finish) {
                    Image(systemName: "checkmark")
                        .font(.title2.weight(.bold))
                        .foregroundColor(.white)
                        .frame(width: 56, height: 56)
                        .background(shot.page == nil ? Color.gray : Color.blue, in: Circle())
                }
                .disabled(shot.page == nil)
                .accessibilityLabel("Done")
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 24)
        }
    }

    private var captureHint: String {
        if camera.denied { return "Camera access is off. Allow it in Settings, or import a document." }
        if let captureError { return captureError }
        if camera.outline.count == 4 { return "Document found. Tap the shutter when it looks right." }
        return "Fit the whole page in the frame, then tap the shutter."
    }

    private func takePhoto() {
        guard review == nil, !checking else { return }
        AppAnalytics.tap("scan_capture_shutter")
        captureError = nil
        checking = true
        let liveCorners = camera.outline
        let liveAspect = camera.outlineAspect
        camera.setAutoScan(false)
        camera.capture { image in
            Task { await inspect(image, liveCorners: liveCorners, liveAspect: liveAspect) }
        }
    }

    private func inspect(_ image: UIImage, liveCorners: [CGPoint], liveAspect: CGFloat) async {
        guard image.size.width > 2, image.size.height > 2 else {
            checking = false
            captureError = "Couldn't take the photo. Tap the shutter again."
            camera.setAutoScan(true)
            AppAnalytics.log("scan_capture_failed")
            return
        }
        let page = await ScannerService.shared.straightenedScan(
            from: image,
            liveCorners: liveCorners,
            liveAspect: liveAspect
        )
        checking = false
        captureError = nil
        AppAnalytics.log("scan_capture_accepted")
        review = CaptureReview(display: page, page: page, message: nil)
    }

    private func retake() {
        AppAnalytics.tap("scan_capture_retake")
        review = nil
        captureError = nil
        camera.setAutoScan(true)
    }

    private func askForNext() {
        guard review?.page != nil else { return }
        AppAnalytics.tap("scan_capture_next")
        showNextChoices = true
    }

    private func keepAndContinueScanning() {
        guard let page = review?.page else { return }
        kept.append(page)
        review = nil
        camera.setAutoScan(true)
    }

    private func keepAndImport(_ kind: ScanCaptureImport) {
        var pages = kept
        if let page = review?.page {
            pages.append(page)
        }
        guard !pages.isEmpty else { return }
        onImportNext(pages, kind)
    }

    private func finish() {
        guard let page = review?.page else { return }
        AppAnalytics.tap("scan_capture_done")
        onFinish(kept + [page])
    }

    private func closeCamera() {
        if kept.isEmpty {
            onCancel()
        } else {
            onFinish(kept)
        }
    }
}

private struct CaptureReview {
    var display: UIImage
    var page: UIImage?
    var message: String?
}

private struct DocumentOutline: Shape {
    var points: [CGPoint]
    var aspect: CGFloat

    func path(in rect: CGRect) -> Path {
        guard points.count == 4, aspect > 0 else { return Path() }
        let imageSize = CGSize(width: aspect, height: 1)
        let scale = max(rect.width / imageSize.width, rect.height / imageSize.height)
        let drawn = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        let origin = CGPoint(x: rect.midX - drawn.width / 2, y: rect.midY - drawn.height / 2)
        func map(_ point: CGPoint) -> CGPoint {
            CGPoint(x: origin.x + point.x * drawn.width, y: origin.y + point.y * drawn.height)
        }
        var path = Path()
        path.move(to: map(points[0]))
        path.addLine(to: map(points[1]))
        path.addLine(to: map(points[2]))
        path.addLine(to: map(points[3]))
        path.closeSubpath()
        return path
    }
}

private struct DocumentCameraPreview: UIViewControllerRepresentable {
    @ObservedObject var bridge: DocumentCameraBridge

    func makeUIViewController(context: Context) -> DocumentCameraController {
        let controller = DocumentCameraController()
        controller.bridge = bridge
        bridge.controller = controller
        return controller
    }

    func updateUIViewController(_ controller: DocumentCameraController, context: Context) {
        controller.bridge = bridge
        bridge.controller = controller
    }
}

final class DocumentCameraBridge: ObservableObject {
    weak var controller: DocumentCameraController?
    @Published var denied = false
    @Published var outline: [CGPoint] = []
    @Published var outlineAspect: CGFloat = 0.75

    func prepare() async {
        let granted = await AVCaptureDevice.requestAccess(for: .video)
        await MainActor.run { denied = !granted }
    }

    func capture(_ handler: @escaping (UIImage) -> Void) {
        guard let controller else {
            DispatchQueue.main.async { handler(UIImage()) }
            return
        }
        controller.capture(handler)
    }

    func setAutoScan(_ enabled: Bool) {
        controller?.setAutoScanEnabled(enabled)
    }
}

final class DocumentCameraController: UIViewController, AVCapturePhotoCaptureDelegate, AVCaptureVideoDataOutputSampleBufferDelegate {
    weak var bridge: DocumentCameraBridge?

    private let session = AVCaptureSession()
    private let photoOutput = AVCapturePhotoOutput()
    private let videoOutput = AVCaptureVideoDataOutput()
    private var preview: AVCaptureVideoPreviewLayer?
    private let sessionQueue = DispatchQueue(label: "docutranslate.camera.session")
    private let videoQueue = DispatchQueue(label: "docutranslate.camera.video")
    private let ciContext = CIContext()

    private var configured = false
    private var autoScanEnabled = true
    private var detecting = false
    private var lastDetect = CFAbsoluteTime(0)
    private var missedDetections = 0
    private var cgOrientation: CGImagePropertyOrientation = .right
    private var latestSample: CMSampleBuffer?
    private let sampleLock = NSLock()
    private var handler: ((UIImage) -> Void)?
    private var captureTicket = 0
    private let handlerLock = NSLock()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        view.isUserInteractionEnabled = false
        sessionQueue.sync { configureSession() }
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        layer.frame = view.bounds
        view.layer.addSublayer(layer)
        preview = layer
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        preview?.frame = view.bounds
        let orientation: CGImagePropertyOrientation
        switch view.window?.windowScene?.interfaceOrientation {
        case .portraitUpsideDown: orientation = .left
        case .landscapeLeft: orientation = .down
        case .landscapeRight: orientation = .up
        default: orientation = .right
        }
        sampleLock.lock()
        cgOrientation = orientation
        sampleLock.unlock()
        applyPreviewRotation()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        applyPreviewRotation()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        sessionQueue.async { [weak self] in
            guard let self, !self.session.isRunning else { return }
            self.session.startRunning()
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        sessionQueue.async { [weak self] in
            guard let self, self.session.isRunning else { return }
            self.session.stopRunning()
        }
    }

    func setAutoScanEnabled(_ enabled: Bool) {
        videoQueue.async { [weak self] in
            guard let self else { return }
            self.autoScanEnabled = enabled
            self.missedDetections = 0
            if enabled {
                DispatchQueue.main.async { self.bridge?.outline = [] }
            }
        }
    }

    func capture(_ handler: @escaping (UIImage) -> Void) {
        handlerLock.lock()
        captureTicket += 1
        let ticket = captureTicket
        self.handler = handler
        handlerLock.unlock()
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if !self.session.isRunning { self.session.startRunning() }
            self.applyPhotoRotation()
            guard self.configured, self.session.outputs.contains(where: { $0 === self.photoOutput }) else {
                self.deliverFallback(ticket: ticket)
                return
            }
            self.photoOutput.capturePhoto(with: self.makeSettings(), delegate: self)
        }
        videoQueue.asyncAfter(deadline: .now() + 4) { [weak self] in
            self?.finishCapture(self?.latestUprightImage(), ticket: ticket)
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        guard let image = photoImage(photo) else { return }
        handlerLock.lock()
        let ticket = captureTicket
        handlerLock.unlock()
        finishCapture(image, ticket: ticket)
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings, error: Error?) {
        handlerLock.lock()
        let ticket = captureTicket
        handlerLock.unlock()
        deliverFallback(ticket: ticket)
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        sampleLock.lock()
        latestSample = sampleBuffer
        let orientation = cgOrientation
        sampleLock.unlock()

        let now = CFAbsoluteTimeGetCurrent()
        guard autoScanEnabled, !detecting, now - lastDetect > 0.22 else { return }
        lastDetect = now
        guard let buffer = CMSampleBufferGetImageBuffer(sampleBuffer),
              let image = uprightImage(from: buffer, orientation: orientation) else { return }
        detecting = true
        Task { [weak self] in
            let corners = await ScannerService.shared.detectDocumentBounds(in: image)
            self?.videoQueue.async {
                self?.noteDetection(corners, image: image)
            }
        }
    }

    private func configureSession() {
        session.beginConfiguration()
        session.sessionPreset = session.canSetSessionPreset(.high) ? .high : .photo

        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
                ?? AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else {
            session.commitConfiguration()
            return
        }
        session.addInput(input)

        if session.canAddOutput(photoOutput) {
            session.addOutput(photoOutput)
            let supported = device.activeFormat.supportedMaxPhotoDimensions
            if let best = supported.max(by: { Int($0.width) * Int($0.height) < Int($1.width) * Int($1.height) }),
               best.width > 0, best.height > 0 {
                photoOutput.maxPhotoDimensions = best
            }
        }

        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: NSNumber(value: kCVPixelFormatType_32BGRA)]
        videoOutput.setSampleBufferDelegate(self, queue: videoQueue)
        if session.canAddOutput(videoOutput) {
            session.addOutput(videoOutput)
        }
        configured = session.outputs.contains { $0 === photoOutput } || session.outputs.contains { $0 === videoOutput }
        session.commitConfiguration()
    }

    private func makeSettings() -> AVCapturePhotoSettings {
        let settings: AVCapturePhotoSettings
        if photoOutput.availablePhotoCodecTypes.contains(.jpeg) {
            settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.jpeg])
        } else {
            settings = AVCapturePhotoSettings()
        }
        let maxDimension = photoOutput.maxPhotoDimensions
        if maxDimension.width > 0, maxDimension.height > 0 {
            settings.maxPhotoDimensions = maxDimension
        }
        return settings
    }

    private func applyPhotoRotation() {
        let angle = currentRotationAngle()
        guard let connection = photoOutput.connection(with: .video),
              connection.isVideoRotationAngleSupported(angle) else { return }
        connection.videoRotationAngle = angle
    }

    private func applyPreviewRotation() {
        let angle = currentRotationAngle()
        guard let connection = preview?.connection,
              connection.isVideoRotationAngleSupported(angle) else { return }
        connection.videoRotationAngle = angle
    }

    private func currentRotationAngle() -> CGFloat {
        sampleLock.lock()
        let orientation = cgOrientation
        sampleLock.unlock()
        switch orientation {
        case .left: return 270
        case .down: return 180
        case .up: return 0
        default: return 90
        }
    }

    private func noteDetection(_ corners: [CGPoint]?, image: UIImage) {
        detecting = false
        guard autoScanEnabled else { return }
        let pixelSize = CGSize(
            width: CGFloat(image.cgImage?.width ?? Int(image.size.width)),
            height: CGFloat(image.cgImage?.height ?? Int(image.size.height))
        )
        guard let corners, corners.count == 4, pixelSize.width > 1, pixelSize.height > 1 else {
            missedDetections += 1
            if missedDetections >= 4 {
                DispatchQueue.main.async { self.bridge?.outline = [] }
            }
            return
        }
        missedDetections = 0
        let normalized = corners.map { CGPoint(x: $0.x / pixelSize.width, y: $0.y / pixelSize.height) }
        let aspect = pixelSize.width / pixelSize.height
        DispatchQueue.main.async {
            self.bridge?.outline = normalized
            self.bridge?.outlineAspect = aspect
        }
    }

    private func deliverFallback(ticket: Int) {
        videoQueue.async { [weak self] in
            self?.finishCapture(self?.latestUprightImage(), ticket: ticket)
        }
    }

    private func finishCapture(_ image: UIImage?, ticket: Int) {
        handlerLock.lock()
        guard ticket == captureTicket else {
            handlerLock.unlock()
            return
        }
        let callback = handler
        handler = nil
        handlerLock.unlock()
        guard let callback else { return }
        let result = image ?? UIImage()
        DispatchQueue.main.async { callback(result) }
    }

    private func latestUprightImage() -> UIImage? {
        sampleLock.lock()
        let sample = latestSample
        let orientation = cgOrientation
        sampleLock.unlock()
        guard let sample, let buffer = CMSampleBufferGetImageBuffer(sample) else { return nil }
        return uprightImage(from: buffer, orientation: orientation)
    }

    private func uprightImage(from buffer: CVPixelBuffer, orientation: CGImagePropertyOrientation) -> UIImage? {
        var image = CIImage(cvPixelBuffer: buffer).oriented(orientation)
        let longest = max(image.extent.width, image.extent.height)
        if longest > 1280 {
            let scale = 1280 / longest
            image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        }
        guard let cg = ciContext.createCGImage(image, from: image.extent) else { return nil }
        return UIImage(cgImage: cg, scale: 1, orientation: .up)
    }

    private func photoImage(_ photo: AVCapturePhoto) -> UIImage? {
        if let data = photo.fileDataRepresentation(), let image = UIImage(data: data), image.size.width > 2 {
            return image
        }
        if let cg = photo.cgImageRepresentation() {
            let orientation = photo.metadata[String(kCGImagePropertyOrientation)] as? UInt32 ?? 6
            let image = UIImage(cgImage: cg, scale: 1, orientation: UIImage.Orientation(cgOrientation: orientation))
            if image.size.width > 2 { return image }
        }
        return nil
    }
}

private extension UIImage.Orientation {
    init(cgOrientation: UInt32) {
        switch cgOrientation {
        case 1: self = .up
        case 2: self = .upMirrored
        case 3: self = .down
        case 4: self = .downMirrored
        case 5: self = .leftMirrored
        case 6: self = .right
        case 7: self = .rightMirrored
        case 8: self = .left
        default: self = .right
        }
    }
}
