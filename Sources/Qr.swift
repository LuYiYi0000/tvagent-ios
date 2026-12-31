import Foundation
import CoreImage
import CoreImage.CIFilterBuiltins
import AVFoundation
import PhotosUI
import SwiftUI

/// 二维码：把「地址 + 令牌」做成一张图给对方扫
enum QrImage {
    static func make(_ text: String, size: CGFloat = 260) -> UIImage? {
        guard !text.isEmpty else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let out = filter.outputImage else { return nil }
        let scale = size / out.extent.width
        let scaled = out.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let ctx = CIContext()
        guard let cg = ctx.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cg)
    }

    /// 从一张图片（相册里的图、截图）里认二维码，认不出会反色、缩小再试一次
    static func read(from image: UIImage) -> String? {
        guard let ci = CIImage(image: image) else { return nil }
        let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil,
                                  options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])
        func scan(_ img: CIImage) -> String? {
            let features = detector?.features(in: img) ?? []
            for f in features {
                if let q = f as? CIQRCodeFeature, let s = q.messageString, !s.isEmpty { return s }
            }
            return nil
        }
        if let s = scan(ci) { return s }
        let invert = CIFilter.colorInvert()
        invert.inputImage = ci
        if let out = invert.outputImage, let s = scan(out) { return s }
        let small = ci.transformed(by: CGAffineTransform(scaleX: 0.5, y: 0.5))
        if let s = scan(small) { return s }
        let big = ci.transformed(by: CGAffineTransform(scaleX: 1.6, y: 1.6))
        return scan(big)
    }
}

/// 扫一扫：系统相机 + AVFoundation 元数据识别，不需第三方库
struct QrScanView: UIViewControllerRepresentable {
    let onResult: (String) -> Void
    let onClose: () -> Void

    func makeUIViewController(context: Context) -> QrScannerController {
        let vc = QrScannerController()
        vc.onResult = onResult
        vc.onClose = onClose
        return vc
    }

    func updateUIViewController(_ uiViewController: QrScannerController, context: Context) {}
}

final class QrScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate, PHPickerViewControllerDelegate {
    var onResult: ((String) -> Void)?
    var onClose: (() -> Void)?

    private let session = AVCaptureSession()
    private var preview: AVCaptureVideoPreviewLayer?
    private var handled = false
    private var tipLabel: UILabel?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        setupCamera()
        setupOverlay()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if !session.isRunning {
            DispatchQueue.global(qos: .userInitiated).async { self.session.startRunning() }
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if session.isRunning { session.stopRunning() }
    }

    private func setupCamera() {
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device) else {
            return
        }
        session.beginConfiguration()
        if session.canAddInput(input) { session.addInput(input) }
        let output = AVCaptureMetadataOutput()
        if session.canAddOutput(output) {
            session.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: DispatchQueue.main)
            output.metadataObjectTypes = [.qr]
        }
        session.commitConfiguration()

        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        layer.frame = view.bounds
        view.layer.addSublayer(layer)
        preview = layer
    }

    private func setupOverlay() {
        let tip = UILabel()
        tip.text = "对准对方屏幕上的二维码\n扫到会自动填好地址和令牌"
        tip.numberOfLines = 0
        tip.textAlignment = .center
        tip.textColor = .white
        tip.font = .systemFont(ofSize: 14)
        tip.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(tip)

        let frame = UIView()
        frame.layer.borderColor = UIColor(red: 0.49, green: 0.88, blue: 0.66, alpha: 1).cgColor
        frame.layer.borderWidth = 3
        frame.layer.cornerRadius = 18
        frame.backgroundColor = UIColor.white.withAlphaComponent(0.08)
        frame.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(frame)

        let close = UIButton(type: .system)
        close.setTitle("关闭", for: .normal)
        close.setTitleColor(.white, for: .normal)
        close.titleLabel?.font = .systemFont(ofSize: 15, weight: .semibold)
        close.backgroundColor = UIColor.white.withAlphaComponent(0.16)
        close.layer.cornerRadius = 15
        close.translatesAutoresizingMaskIntoConstraints = false
        close.addTarget(self, action: #selector(doClose), for: .touchUpInside)
        view.addSubview(close)

        // 右下角圆形按钮：从相册/截图里认二维码
        let photo = UIButton(type: .system)
        photo.setTitle("图片", for: .normal)
        photo.setTitleColor(.white, for: .normal)
        photo.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
        photo.backgroundColor = UIColor.white.withAlphaComponent(0.22)
        photo.layer.cornerRadius = 31
        photo.layer.borderWidth = 1
        photo.layer.borderColor = UIColor.white.withAlphaComponent(0.4).cgColor
        photo.translatesAutoresizingMaskIntoConstraints = false
        photo.addTarget(self, action: #selector(pickPhoto), for: .touchUpInside)
        view.addSubview(photo)

        let photoTip = UILabel()
        photoTip.text = "也可以从相册选图/截图识别"
        photoTip.textColor = UIColor.white.withAlphaComponent(0.6)
        photoTip.font = .systemFont(ofSize: 11)
        photoTip.textAlignment = .right
        photoTip.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(photoTip)

        NSLayoutConstraint.activate([
            tip.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 24),
            tip.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            frame.widthAnchor.constraint(equalToConstant: 240),
            frame.heightAnchor.constraint(equalToConstant: 240),
            frame.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            frame.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            close.widthAnchor.constraint(equalToConstant: 64),
            close.heightAnchor.constraint(equalToConstant: 30),
            close.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            close.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            photo.widthAnchor.constraint(equalToConstant: 62),
            photo.heightAnchor.constraint(equalToConstant: 62),
            photo.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -22),
            photo.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -40),
            photoTip.trailingAnchor.constraint(equalTo: photo.trailingAnchor),
            photoTip.topAnchor.constraint(equalTo: photo.bottomAnchor, constant: 4)
        ])

        tipLabel = tip
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        preview?.frame = view.bounds
    }

    @objc private func doClose() {
        onClose?()
    }

    // MARK: - 从相册/截图里认码

    @objc private func pickPhoto() {
        var config = PHPickerConfiguration()
        config.filter = .images
        config.selectionLimit = 1
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = self
        present(picker, animated: true)
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        guard let provider = results.first?.itemProvider,
              provider.canLoadObject(ofClass: UIImage.self) else { return }
        tipLabel?.text = "正在识别这张图…"
        provider.loadObject(ofClass: UIImage.self) { [weak self] obj, _ in
            guard let self = self, let img = obj as? UIImage else { return }
            DispatchQueue.main.async {
                if let text = QrImage.read(from: img) {
                    self.handled = true
                    self.session.stopRunning()
                    self.onResult?(text)
                } else {
                    self.tipLabel?.text = "这张图里没找到二维码，换一张试试"
                }
            }
        }
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput,
                        didOutput metadataObjects: [AVMetadataObject],
                        from connection: AVCaptureConnection) {
        guard !handled,
              let obj = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              let text = obj.stringValue, !text.isEmpty else { return }
        handled = true
        session.stopRunning()
        onResult?(text)
    }
}
