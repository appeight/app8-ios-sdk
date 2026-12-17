//
//  PhotoCapture.swift
//  App8Engine
//
//  The system UI of `capturePhoto` (docs/photos.md): the chooser (action
//  sheet), the camera (UIImagePickerController, after the camera permission)
//  and the library (PHPickerViewController, no permission). Answers once with
//  an image, a cancel or an error. `captureVideo` (photos.md, "Videos") uses the
//  same flow for a movie: the camera records (it also needs the microphone usage
//  text), the library picks one.
//

import AVFoundation
import PhotosUI
import UIKit
import UniformTypeIdentifiers

enum PhotoPick {
    case image(UIImage, source: String)
    /// A movie in a temporary file that belongs to the receiver.
    case movie(URL, source: String)
    case cancel
    case error(code: String, message: String)
}

struct PhotoCaptureRequest {
    enum Source: String { case camera, library, cameraOrLibrary }
    var source: Source = .cameraOrLibrary
    var front = false
    /// A movie instead of a photo (`captureVideo`).
    var video = false
    /// `captureVideo`: the camera stops recording after this many seconds.
    var maxDuration: Double?
    var cameraLabel = "Take Photo"
    var libraryLabel = "Choose from Library"
    var cancelLabel = "Cancel"
}

@MainActor
final class PhotoCapture: NSObject {

    /// The capture in progress (one at a time).
    private(set) static var current: PhotoCapture?
    static var isBusy: Bool { current != nil }

    private let request: PhotoCaptureRequest
    private var completion: ((PhotoPick) -> Void)?
    private weak var logger: A8Log?

    private init(_ request: PhotoCaptureRequest, logger: A8Log?, completion: @escaping (PhotoPick) -> Void) {
        self.request = request
        self.logger = logger
        self.completion = completion
    }

    /// Opens the UI for `request`; `completion` runs once on the main actor.
    static func start(_ request: PhotoCaptureRequest, logger: A8Log?, completion: @escaping (PhotoPick) -> Void) {
        guard current == nil else {
            logger?.warning("photo.capture.busy: a capturePhoto is already open — ignored")
            return
        }
        let capture = PhotoCapture(request, logger: logger, completion: completion)
        current = capture
        capture.begin()
    }

    private func finish(_ pick: PhotoPick) {
        guard let completion else { return }
        self.completion = nil
        Self.current = nil
        completion(pick)
    }

    // MARK: - Flow

    private func begin() {
        switch request.source {
        case .camera: openCamera()
        case .library: openLibrary()
        case .cameraOrLibrary:
            if cameraHardware || simulatorStandIn { showChooser() } else { openLibrary() }
        }
    }

    private var cameraHardware: Bool { UIImagePickerController.isSourceTypeAvailable(.camera) }

    /// Simulator only: `APP8_SIMULATOR_CAMERA_IMAGE=<file>` stands in for the
    /// camera, whose simulated preview takes no pictures (tests and demos),
    /// after the permission check. Ignored on devices.
    private var simulatorImage: UIImage? {
        #if targetEnvironment(simulator)
        if let path = ProcessInfo.processInfo.environment["APP8_SIMULATOR_CAMERA_IMAGE"], !path.isEmpty {
            return UIImage(contentsOfFile: path)
        }
        #endif
        return nil
    }

    /// Simulator only: `APP8_SIMULATOR_CAMERA_VIDEO=<file>` stands in for a recording, as the image does for a photo.
    private var simulatorMovie: URL? {
        #if targetEnvironment(simulator)
        if let path = ProcessInfo.processInfo.environment["APP8_SIMULATOR_CAMERA_VIDEO"], !path.isEmpty,
           FileManager.default.fileExists(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        #endif
        return nil
    }

    private var simulatorStandIn: Bool { request.video ? simulatorMovie != nil : simulatorImage != nil }

    private func showChooser() {
        guard let top = Self.topViewController() else { return finish(.error(code: "unavailable", message: "no view controller to present from")) }
        let sheet = UIAlertController(title: nil, message: nil, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: request.cameraLabel, style: .default) { [weak self] _ in self?.openCamera() })
        sheet.addAction(UIAlertAction(title: request.libraryLabel, style: .default) { [weak self] _ in self?.openLibrary() })
        sheet.addAction(UIAlertAction(title: request.cancelLabel, style: .cancel) { [weak self] _ in self?.finish(.cancel) })
        // Only iPad needs an anchor. On iPhone an anchor makes iOS 26 present
        // the sheet as a popover stuck to it, without the sheet's animation.
        if UIDevice.current.userInterfaceIdiom == .pad, let pop = sheet.popoverPresentationController {
            pop.sourceView = top.view
            pop.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 0, height: 0)
            pop.permittedArrowDirections = []
        }
        top.app8PresentInScreenStyle(sheet)
    }

    private func openCamera() {
        // Without the usage string iOS would terminate the app on access.
        guard Bundle.main.object(forInfoDictionaryKey: "NSCameraUsageDescription") != nil else {
            logger?.warning("photo.camera.usageDescriptionMissing: add NSCameraUsageDescription to the host Info.plist")
            return finish(.error(code: "unavailable", message: "NSCameraUsageDescription missing"))
        }
        // A recording has sound: without the microphone text iOS would terminate the app too.
        if request.video, Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") == nil {
            logger?.warning("photo.camera.usageDescriptionMissing: captureVideo from the camera needs NSMicrophoneUsageDescription in the host Info.plist")
            return finish(.error(code: "unavailable", message: "NSMicrophoneUsageDescription missing"))
        }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            presentCamera()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                Task { @MainActor [weak self] in
                    if granted { self?.presentCamera() } else { self?.finish(.error(code: "permissionDenied", message: "camera access was denied")) }
                }
            }
        case .denied, .restricted:
            finish(.error(code: "permissionDenied", message: "camera access was denied"))
        @unknown default:
            finish(.error(code: "permissionDenied", message: "camera access is not allowed"))
        }
    }

    private func presentCamera() {
        // Simulator: its camera shows no frames, so a configured image or movie stands in.
        if request.video, let movie = simulatorMovie {
            guard let copy = Self.temporaryCopy(of: movie) else { return finish(.error(code: "failed", message: "the video could not be read")) }
            return finish(.movie(copy, source: "camera"))
        }
        if !request.video, let image = simulatorImage {
            return finish(.image(image, source: "camera"))
        }
        guard cameraHardware, let top = Self.topViewController() else {
            return finish(.error(code: "unavailable", message: "this device has no camera"))
        }
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.mediaTypes = [request.video ? UTType.movie.identifier : UTType.image.identifier]
        if request.video {
            picker.cameraCaptureMode = .video
            if let max = request.maxDuration, max > 0 { picker.videoMaximumDuration = max }
        }
        let device: UIImagePickerController.CameraDevice = request.front ? .front : .rear
        if UIImagePickerController.isCameraDeviceAvailable(device) { picker.cameraDevice = device }
        picker.delegate = self
        picker.presentationController?.delegate = self
        top.app8PresentInScreenStyle(picker)
    }

    private func openLibrary() {
        guard let top = Self.topViewController() else { return finish(.error(code: "unavailable", message: "no view controller to present from")) }
        var config = PHPickerConfiguration()
        config.filter = request.video ? .videos : .images
        config.selectionLimit = 1
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = self
        picker.presentationController?.delegate = self
        top.app8PresentInScreenStyle(picker)
    }

    /// A copy in the temporary directory (the system removes its own file when the callback returns).
    nonisolated static func temporaryCopy(of url: URL) -> URL? {
        let ext = url.pathExtension.isEmpty ? "mov" : url.pathExtension
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("app8-pick-\(UUID().uuidString).\(ext)")
        do { try FileManager.default.copyItem(at: url, to: copy) } catch { return nil }
        return copy
    }

    static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        guard var top = scene?.keyWindow?.rootViewController ?? scene?.windows.first?.rootViewController else { return nil }
        while let presented = top.presentedViewController, !presented.isBeingDismissed { top = presented }
        return top
    }
}

extension PhotoCapture: UIImagePickerControllerDelegate, UINavigationControllerDelegate {
    nonisolated func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
        let image = info[.originalImage] as? UIImage
        let movie = (info[.mediaURL] as? URL).flatMap { Self.temporaryCopy(of: $0) }
        MainActor.assumeIsolated {
            picker.dismiss(animated: true)
            if request.video {
                if let movie { finish(.movie(movie, source: "camera")) } else { finish(.error(code: "failed", message: "the camera returned no video")) }
            } else if let image { finish(.image(image, source: "camera")) } else { finish(.error(code: "failed", message: "the camera returned no image")) }
        }
    }

    nonisolated func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
        MainActor.assumeIsolated {
            picker.dismiss(animated: true)
            finish(.cancel)
        }
    }
}

extension PhotoCapture: PHPickerViewControllerDelegate {
    nonisolated func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        MainActor.assumeIsolated { picker.dismiss(animated: true) }
        guard let provider = results.first?.itemProvider else {
            MainActor.assumeIsolated { finish(.cancel) }
            return
        }
        if MainActor.assumeIsolated({ request.video }) {
            guard provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier) else {
                MainActor.assumeIsolated { finish(.error(code: "failed", message: "the video could not be read")) }
                return
            }
            provider.loadFileRepresentation(forTypeIdentifier: UTType.movie.identifier) { url, error in
                let copy = url.flatMap { Self.temporaryCopy(of: $0) }
                let message = error?.localizedDescription ?? "the video could not be read"
                Task { @MainActor [weak self] in
                    if let copy { self?.finish(.movie(copy, source: "library")) } else { self?.finish(.error(code: "failed", message: message)) }
                }
            }
            return
        }
        guard provider.canLoadObject(ofClass: UIImage.self) else {
            MainActor.assumeIsolated { finish(.error(code: "failed", message: "the photo could not be read")) }
            return
        }
        provider.loadObject(ofClass: UIImage.self) { object, error in
            let image = object as? UIImage
            let message = error?.localizedDescription ?? "the photo could not be read"
            Task { @MainActor [weak self] in
                if let image { self?.finish(.image(image, source: "library")) } else { self?.finish(.error(code: "failed", message: message)) }
            }
        }
    }
}

extension PhotoCapture: UIAdaptivePresentationControllerDelegate {
    /// Swiped down: the same as Cancel.
    nonisolated func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        MainActor.assumeIsolated { finish(.cancel) }
    }
}
