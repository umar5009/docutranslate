import AVFoundation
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
                Text(camera.denied ? "Camera access is off. Allow it in Settings, or import a document." : "Fit the whole page in the frame, then take the photo.")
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

                    Button {
                        AppAnalytics.tap("scan_capture_shutter")
                        camera.capture { image in
                            Task { await inspect(image) }
                        }
                    } label: {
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

    private func inspect(_ image: UIImage) async {
        guard image.size.width > 2, image.size.height > 2 else { return }
        checking = true
        let page = await ScannerService.shared.qualifiedDocumentImage(from: image)
        checking = false
        if let page {
            AppAnalytics.log("scan_capture_accepted")
            review = CaptureReview(display: page, page: page, message: nil)
        } else {
            AppAnalytics.log("scan_capture_rejected")
            review = CaptureReview(
                display: image,
                page: nil,
                message: "This photo is not a clear document page. Retake it with the whole page in view."
            )
        }
    }

    private func retake() {
        AppAnalytics.tap("scan_capture_retake")
        review = nil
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

private struct DocumentCameraPreview: UIViewControllerRepresentable {
    @ObservedObject var bridge: DocumentCameraBridge

    func makeUIViewController(context: Context) -> DocumentCameraController {
        let controller = DocumentCameraController()
        bridge.controller = controller
        return controller
    }

    func updateUIViewController(_ controller: DocumentCameraController, context: Context) {
        bridge.controller = controller
    }
}

final class DocumentCameraBridge: ObservableObject {
    weak var controller: DocumentCameraController?
    @Published var denied = false

    func prepare() async {
        let granted = await AVCaptureDevice.requestAccess(for: .video)
        await MainActor.run { denied = !granted }
    }

    func capture(_ handler: @escaping (UIImage) -> Void) {
        controller?.capture(handler)
    }
}

final class DocumentCameraController: UIViewController, AVCapturePhotoCaptureDelegate {
    private let session = AVCaptureSession()
    private let output = AVCapturePhotoOutput()
    private var preview: AVCaptureVideoPreviewLayer?
    private var handler: ((UIImage) -> Void)?
    private let queue = DispatchQueue(label: "docutranslate.camera")

    private var configured = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        session.sessionPreset = .photo
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input),
              session.canAddOutput(output) else { return }
        session.addInput(input)
        session.addOutput(output)
        configured = true
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        layer.frame = view.bounds
        view.layer.addSublayer(layer)
        preview = layer
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        preview?.frame = view.bounds
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        queue.async { [session] in
            if !session.isRunning { session.startRunning() }
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        queue.async { [session] in
            if session.isRunning { session.stopRunning() }
        }
    }

    func capture(_ handler: @escaping (UIImage) -> Void) {
        guard configured else {
            DispatchQueue.main.async { handler(UIImage()) }
            return
        }
        self.handler = handler
        queue.async { [weak self] in
            guard let self else { return }
            if !self.session.isRunning { self.session.startRunning() }
            DispatchQueue.main.async {
                self.output.capturePhoto(with: AVCapturePhotoSettings(), delegate: self)
            }
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        let image = photoImage(photo)
        let deliver = handler
        handler = nil
        DispatchQueue.main.async {
            if let image {
                deliver?(image)
            } else {
                deliver?(UIImage())
            }
        }
    }

    private func photoImage(_ photo: AVCapturePhoto) -> UIImage? {
        if let data = photo.fileDataRepresentation(), let image = UIImage(data: data) {
            return image
        }
        if let cg = photo.cgImageRepresentation() {
            let orientation = photo.metadata[String(kCGImagePropertyOrientation)] as? UInt32 ?? 6
            return UIImage(cgImage: cg, scale: 1, orientation: UIImage.Orientation(cgOrientation: orientation))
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
