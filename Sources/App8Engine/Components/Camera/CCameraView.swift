//
//  CCameraView.swift
//  App8Engine
//
//  The `camera` component (docs/components/camera.md): an AVCaptureSession with
//  the wide-angle camera of the chosen side, shown aspect-fill in a preview
//  layer under the component's children. Photos through AVCapturePhotoOutput,
//  videos through AVCaptureMovieFileOutput. The session runs on its own queue,
//  only while `isActive` holds and the view is in a window of an active app.
//

import AVFoundation
import Combine
import UIKit

final class CCameraView: App8BaseView<DSL.Model.Component.Camera.C>, CViewProtocol {

    enum State: String { case starting, running, denied, unavailable }

    weak var materialView: MaterialView?
    let contentView = UIView()
    private let previewView = PreviewView()
    private(set) var viewModel: CCameraViewModel?
    private var trackedChildren: [String: UIView] = [:]
    private var propertiesCancellable: AnyCancellable?
    private var variablesCancellable: AnyCancellable?
    private let lifecycle = ObserverBag()

    /// The capture objects, used on `sessionQueue` (AVFoundation is not Sendable).
    private let capture = Capture()
    private var session: AVCaptureSession { capture.session }
    private var photoOutput: AVCapturePhotoOutput { capture.photoOutput }
    private var movieOutput: AVCaptureMovieFileOutput { capture.movieOutput }
    private let sessionQueue = DispatchQueue(label: "app8.camera.session")
    private var input: AVCaptureDeviceInput?
    private var audioInput: AVCaptureDeviceInput?
    /// What the session is set up for (side and mode); a change sets it up again.
    private var configured: (position: CCameraViewModel.Position, mode: CCameraViewModel.Mode, audio: Bool)?
    private var appActive = UIApplication.shared.applicationState != .background

    private(set) var state: State = .starting
    /// The zoom a pinch set; the next change of the `zoom` property wins again.
    private var pinchZoom: CGFloat?
    private var lastZoomProperty: Double?
    private var pinchStart: CGFloat = 1

    private var photoDelegates: [PhotoDelegate] = []
    private let metadataDelegate = MetadataDelegate()
    private var codeTracker = CodeTracker()
    private var recording: Recording?

    /// Tests: no camera hardware is looked up when set (the simulator has none anyway).
    nonisolated(unsafe) static var deviceLookup: (AVCaptureDevice.Position) -> AVCaptureDevice? = {
        AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: $0)
    }

    // MARK: - Setup

    override func setup() {
        super.setup()
        clipsToBounds = true
        addSubview(previewView)
        previewView.cMakeEqualToSuperview()
        previewView.previewLayer.videoGravity = .resizeAspectFill
        previewView.previewLayer.session = session
        previewView.isHidden = true
        addSubview(contentView)
        contentView.cMakeEqualToSuperview()
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        pinch.cancelsTouchesInView = false
        metadataDelegate.found = { [weak self] objects in self?.read(objects) }
        addGestureRecognizer(pinch)
        let center = NotificationCenter.default
        lifecycle.items = [
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.appActive = false; self?.update() }
            },
            center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.appActive = true; self?.update() }
            },
        ]
    }

    deinit {
        lifecycle.items.forEach(NotificationCenter.default.removeObserver)
        let capture = capture
        sessionQueue.async { if capture.session.isRunning { capture.session.stopRunning() } }
    }

    func configure(viewModel: CCameraViewModel, superview: UIView? = nil, animated: Bool = true) {
        guard let superview = superview ?? self.superview else { return }
        self.viewModel = viewModel
        bindLayout(
            viewModel.layout,
            in: superview,
            viewRegistry: viewModel.service.componentRegistry.viewRegistry,
            parentComponentPath: viewModel.parentPath,
            keyboardService: viewModel.service.context.keyboardService,
            animated: animated
        )
        bindStyle(viewModel.style, animation: viewModel.animation)
        configureContent(viewModel: viewModel)
        propertiesCancellable = viewModel.properties.receiveOnMain().sink { [weak self] _ in self?.update() }
        variablesCancellable = viewModel.variablesChanged.receiveOnMain().sink { [weak self] _ in self?.update() }
        update()
    }

    private func configureContent(viewModel: CCameraViewModel) {
        for child in viewModel.component.children where trackedChildren[child.id] == nil {
            let result = viewModel.service.renderComponent(child, superview: contentView, parentPath: viewModel.componentPath, parentVariableStore: viewModel.variableStore)
            trackedChildren[child.id] = result.view
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        update()
    }

    override func applyStyle(_ style: Content.Style?, animated: Bool = true, duration: TimeInterval = 0.25, options: UIView.AnimationOptions = [.curveEaseInOut], useSpring: Bool = false) {
        super.applyStyle(style, animated: animated, duration: duration, options: options, useSpring: useSpring)
        applyBaseStyle(style, animated: animated, duration: duration, options: options, useSpring: useSpring)
    }

    // MARK: - State

    private func setState(_ new: State) {
        guard new != state || new == .starting else { return }
        state = new
        previewView.isHidden = new != .running
        viewModel?.output("state", new.rawValue)
    }

    /// Starts, stops or sets up the session again from the properties, the window and the app state.
    private func update() {
        guard let vm = viewModel else { return }
        let wanted = vm.isActive && window != nil && appActive
        if !wanted {
            stopRecording()
            sessionQueue.async { [capture] in if capture.session.isRunning { capture.session.stopRunning() } }
            return
        }
        applyZoom()
        let position = vm.position, mode = vm.mode
        if let c = configured, c.position == position, c.mode == mode {
            if state == .running || state == .starting {
                sessionQueue.async { [capture] in if !capture.session.isRunning { capture.session.startRunning() } }
            }
            return
        }
        stopRecording()
        start(position: position, mode: mode)
    }

    private func start(position: CCameraViewModel.Position, mode: CCameraViewModel.Mode) {
        guard let vm = viewModel else { return }
        guard Permissions.declares("NSCameraUsageDescription") else {
            vm.service.context.logger.warning("camera.usageDescriptionMissing: add NSCameraUsageDescription to the host Info.plist; the camera stays unavailable")
            configured = (position, mode, false)
            return setState(.unavailable)
        }
        guard let device = Self.deviceLookup(position == .front ? .front : .back) else {
            configured = (position, mode, false)
            return setState(.unavailable)
        }
        if state != .running { setState(.starting) }
        let host = (vm.service.dataSource as? A8.DataSource)?.ds as? App8PermissionSource
        Task { @MainActor [weak self] in
            let camera = await Permissions.request("camera", host: host)
            NotificationCenter.default.post(name: .app8PermissionsChanged, object: nil)
            guard let self, camera == .authorized else {
                self?.configured = (position, mode, false)
                self?.setState(camera == .unavailable ? .unavailable : .denied)
                return
            }
            // Sound only with the host's microphone permission (camera.md, Sound).
            var audio = false
            if mode == .video, let host {
                audio = await Permissions.request("microphone", host: host) == .authorized
            }
            self.configured = (position, mode, audio)
            self.configureSession(device: device, mode: mode, audio: audio, mirrored: position == .front && (self.viewModel?.mirrorFront ?? true), codes: self.viewModel?.codes ?? [])
        }
    }

    private func configureSession(device: AVCaptureDevice, mode: CCameraViewModel.Mode, audio: Bool, mirrored: Bool, codes: [String]) {
        let metadataDelegate = metadataDelegate
        let capture = capture
        let session = capture.session, photoOutput = capture.photoOutput, movieOutput = capture.movieOutput
        let old = Inputs(video: input, audio: audioInput)
        let device = DeviceBox(device)
        sessionQueue.async { [weak self] in
            let oldInput = old.video, oldAudio = old.audio
            let device = device.device
            session.beginConfiguration()
            if let oldInput { session.removeInput(oldInput) }
            if let oldAudio { session.removeInput(oldAudio) }
            session.sessionPreset = mode == .video ? .high : .photo
            guard let newInput = try? AVCaptureDeviceInput(device: device), session.canAddInput(newInput) else {
                session.commitConfiguration()
                DispatchQueue.main.async { self?.setState(.unavailable) }
                return
            }
            session.addInput(newInput)
            var newAudio: AVCaptureDeviceInput?
            if audio, let mic = AVCaptureDevice.default(for: .audio), let a = try? AVCaptureDeviceInput(device: mic), session.canAddInput(a) {
                session.addInput(a)
                newAudio = a
            }
            if !session.outputs.contains(photoOutput), session.canAddOutput(photoOutput) { session.addOutput(photoOutput) }
            if mode == .video {
                if !session.outputs.contains(movieOutput), session.canAddOutput(movieOutput) { session.addOutput(movieOutput) }
            } else if session.outputs.contains(movieOutput) {
                session.removeOutput(movieOutput)
            }
            // Codes (camera.md, Reading codes): a metadata output only when asked for.
            let metadataOutput = capture.metadataOutput
            if codes.isEmpty {
                if session.outputs.contains(metadataOutput) { session.removeOutput(metadataOutput) }
            } else {
                if !session.outputs.contains(metadataOutput), session.canAddOutput(metadataOutput) { session.addOutput(metadataOutput) }
                let wanted = codes.compactMap(MetadataDelegate.objectType(_:))
                metadataOutput.metadataObjectTypes = wanted.filter(metadataOutput.availableMetadataObjectTypes.contains)
                metadataOutput.setMetadataObjectsDelegate(metadataDelegate, queue: .main)
            }
            // Stored as the camera sees it (not mirrored), upright in portrait.
            for connection in [photoOutput.connection(with: .video), movieOutput.connection(with: .video)].compactMap({ $0 }) {
                if connection.isVideoMirroringSupported { connection.automaticallyAdjustsVideoMirroring = false; connection.isVideoMirrored = false }
                if connection.isVideoRotationAngleSupported(90) { connection.videoRotationAngle = 90 }
            }
            session.commitConfiguration()
            if !session.isRunning { session.startRunning() }
            let running = session.isRunning
            let made = Inputs(video: newInput, audio: newAudio)
            DispatchQueue.main.async {
                guard let self else { return }
                self.input = made.video
                self.audioInput = made.audio
                if let preview = self.previewView.previewLayer.connection {
                    if preview.isVideoMirroringSupported { preview.automaticallyAdjustsVideoMirroring = false; preview.isVideoMirrored = mirrored }
                    if preview.isVideoRotationAngleSupported(90) { preview.videoRotationAngle = 90 }
                }
                self.setState(running ? .running : .unavailable)
                self.applyZoom()
            }
        }
    }

    // MARK: - Codes

    private func read(_ objects: [AVMetadataObject]) {
        guard let vm = viewModel, vm.isActive, window != nil, appActive, state == .running else { return }
        let seen: [CodeTracker.Seen] = objects.compactMap { object in
            guard let code = object as? AVMetadataMachineReadableCodeObject, let value = code.stringValue,
                  let type = MetadataDelegate.name(code.type) else { return nil }
            return .init(type: type, value: value, area: Double(code.bounds.width * code.bounds.height))
        }
        for code in codeTracker.see(seen, now: CACurrentMediaTime()) {
            vm.codeDetected(type: code.type, value: code.value)
        }
    }

    // MARK: - Zoom

    private func applyZoom() {
        guard let vm = viewModel else { return }
        let property = vm.zoom
        if property != lastZoomProperty { lastZoomProperty = property; pinchZoom = nil }
        let wanted = pinchZoom ?? CGFloat(property)
        guard let device = input?.device else { return vm.output("zoom", Double(wanted)) }
        let z = min(max(wanted, device.minAvailableVideoZoomFactor), min(device.maxAvailableVideoZoomFactor, 10))
        let box = DeviceBox(device)
        sessionQueue.async {
            let device = box.device
            guard (try? device.lockForConfiguration()) != nil else { return }
            device.videoZoomFactor = z
            device.unlockForConfiguration()
        }
        vm.output("zoom", Double(z))
    }

    @objc private func handlePinch(_ g: UIPinchGestureRecognizer) {
        guard viewModel?.pinchToZoom == true else { return }
        let current = pinchZoom ?? CGFloat(viewModel?.zoom ?? 1)
        if g.state == .began { pinchStart = current }
        pinchZoom = max(1, pinchStart * g.scale)
        applyZoom()
    }

    // MARK: - Photo and video (CBaseViewModel+Camera.swift calls these)

    func takePhoto(_ done: @escaping (Result<UIImage, CameraFailure>) -> Void) {
        guard state == .running, session.outputs.contains(photoOutput) else { return done(.failure(.unavailable("the camera is not running"))) }
        let delegate = PhotoDelegate()
        delegate.done = { [weak self, weak delegate] result in
            self?.photoDelegates.removeAll { $0 === delegate }
            done(result)
        }
        photoDelegates.append(delegate)
        let capture = capture
        sessionQueue.async { capture.photoOutput.capturePhoto(with: AVCapturePhotoSettings(), delegate: delegate) }
    }

    var canRecord: Bool { viewModel?.mode == .video && state == .running && session.outputs.contains(movieOutput) }

    /// Starts a recording; `done` gets the movie file (a temporary file the caller stores and removes).
    @discardableResult
    func startRecording(maxDuration: Double?, _ done: @escaping (Result<URL, CameraFailure>) -> Void) -> Bool {
        guard recording == nil, canRecord else { return false }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("app8-camera-\(UUID().uuidString).mov")
        let rec = Recording()
        rec.done = { [weak self] result in
            guard let self else { return done(result) }
            self.recording?.timer?.invalidate()
            self.recording = nil
            self.viewModel?.output("isRecording", false)
            self.viewModel?.output("recorded", 0)
            done(result)
        }
        recording = rec
        let started = Date()
        rec.timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.viewModel?.output("recorded", (Date().timeIntervalSince(started) * 10).rounded() / 10) }
        }
        viewModel?.output("isRecording", true)
        viewModel?.output("recorded", 0)
        let capture = capture
        let max = maxDuration ?? viewModel?.maxDuration
        sessionQueue.async {
            let output = capture.movieOutput
            output.maxRecordedDuration = max.map { CMTime(seconds: $0, preferredTimescale: 600) } ?? .invalid
            output.startRecording(to: url, recordingDelegate: rec)
        }
        return true
    }

    func stopRecording() {
        guard recording != nil else { return }
        let capture = capture
        sessionQueue.async { if capture.movieOutput.isRecording { capture.movieOutput.stopRecording() } }
    }
}

enum CameraFailure: Error {
    case unavailable(String), failed(String)
    var code: String { if case .unavailable = self { return "unavailable" }; return "failed" }
    var message: String { switch self { case .unavailable(let m), .failed(let m): return m } }
}

/// A view whose layer is the preview layer, so it follows the view's size and corners.
private final class PreviewView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
}

/// AVFoundation objects handed between the main actor and the session queue, which serialises their use.
private final class Capture: @unchecked Sendable {
    let session = AVCaptureSession()
    let photoOutput = AVCapturePhotoOutput()
    let movieOutput = AVCaptureMovieFileOutput()
    let metadataOutput = AVCaptureMetadataOutput()
}

/// Codes from the metadata output, on the main queue.
private final class MetadataDelegate: NSObject, AVCaptureMetadataOutputObjectsDelegate, @unchecked Sendable {
    var found: (([AVMetadataObject]) -> Void)?
    private static let types: [(String, AVMetadataObject.ObjectType)] = [
        ("qr", .qr), ("ean8", .ean8), ("ean13", .ean13), ("upce", .upce), ("code128", .code128),
        ("code39", .code39), ("pdf417", .pdf417), ("aztec", .aztec), ("dataMatrix", .dataMatrix),
    ]
    static func objectType(_ name: String) -> AVMetadataObject.ObjectType? { types.first { $0.0 == name }?.1 }
    static func name(_ type: AVMetadataObject.ObjectType) -> String? { types.first { $0.1 == type }?.0 }
    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject], from connection: AVCaptureConnection) {
        let objects = Objects(list: metadataObjects)
        MainActor.assumeIsolated { found?(objects.list) }
    }
}
private struct Objects: @unchecked Sendable { let list: [AVMetadataObject] }
private struct Inputs: @unchecked Sendable { let video: AVCaptureDeviceInput?; let audio: AVCaptureDeviceInput? }
private struct DeviceBox: @unchecked Sendable { let device: AVCaptureDevice; init(_ d: AVCaptureDevice) { device = d } }
private final class ObserverBag: @unchecked Sendable { var items: [NSObjectProtocol] = [] }

private final class PhotoDelegate: NSObject, AVCapturePhotoCaptureDelegate, @unchecked Sendable {
    var done: ((Result<UIImage, CameraFailure>) -> Void)?
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        let result: Result<UIImage, CameraFailure>
        if let data = photo.fileDataRepresentation(), let image = UIImage(data: data) { result = .success(image) }
        else { result = .failure(.failed(error?.localizedDescription ?? "the photo could not be read")) }
        DispatchQueue.main.async { self.done?(result) }
    }
}

private final class Recording: NSObject, AVCaptureFileOutputRecordingDelegate, @unchecked Sendable {
    var done: ((Result<URL, CameraFailure>) -> Void)?
    var timer: Timer?
    func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo url: URL, from connections: [AVCaptureConnection], error: Error?) {
        // Reaching maxRecordedDuration ends with an error whose file is still complete.
        let finished = (error as NSError?)?.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool ?? (error == nil)
        let result: Result<URL, CameraFailure> = finished ? .success(url) : .failure(.failed(error?.localizedDescription ?? "the recording failed"))
        DispatchQueue.main.async { self.done?(result) }
    }
}

// MARK: - StreamingUpdatable

extension CCameraView: StreamingUpdatable {
    @discardableResult
    func streamingUpdate(component: DSL.Model.Component.`Any`, service: ComponentService, parentVariableStore: VariableStoreProtocol, componentPath: String, animated: Bool) -> ComponentViewModelAbstract? {
        guard let entity = component.asEntity(),
              let vm = CCameraViewModel(component: entity, service: service, componentPath: componentPath, parentVariableStore: parentVariableStore) else { return nil }
        viewModel = vm
        bindStyle(vm.style, animation: vm.animation)
        configureContent(viewModel: vm)
        propertiesCancellable = vm.properties.receiveOnMain().sink { [weak self] _ in self?.update() }
        variablesCancellable = vm.variablesChanged.receiveOnMain().sink { [weak self] _ in self?.update() }
        update()
        return vm
    }
}
