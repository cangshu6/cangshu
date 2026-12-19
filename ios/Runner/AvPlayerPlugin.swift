import AVFoundation
import AVKit
import Flutter
import UIKit

// AVPlayer 內核（iOS）：單例 AVPlayer + AVPlayerLayer platform view。
// Dart 側經 duanju/avplayer（MethodChannel）+ duanju/avplayer/events
// （EventChannel）溝通，協定同 macOS 版一致。
// 鎖屏 Now Playing + remote commands 沿用 AppDelegate 嘅 MediaControls
// （Dart 側 _syncMedia 內核無關），呢度唔重複註冊免衝突。
// 最低 iOS 15.1：所用 API（AVRoutePickerView iOS 11+、自動 PiP iOS 14.2+、
// preferredForwardBufferDuration iOS 10+）全部可用。

func registerAvPlayerPlugin(registry: FlutterPluginRegistry) {
  guard let registrar = registry.registrar(forPlugin: "AvPlayerPlugin") else {
    return
  }
  AvPlayerEngine.shared.register(messenger: registrar.messenger())
  registrar.register(
    AvPlayerViewFactory(), withId: "duanju/avplayer_view")
}

final class AvPlayerEngine: NSObject, FlutterStreamHandler,
  AVPictureInPictureControllerDelegate
{
  static let shared = AvPlayerEngine()

  let player = AVPlayer()
  private(set) lazy var playerLayer: AVPlayerLayer = {
    let layer = AVPlayerLayer(player: player)
    layer.videoGravity = .resizeAspectFill
    layer.backgroundColor = UIColor.black.cgColor
    return layer
  }()

  private var eventSink: FlutterEventSink?
  private var timeObserver: Any?
  private var itemObservers: [NSKeyValueObservation] = []
  private var pipController: AVPictureInPictureController?
  // platform view host 登記：單例 layer 同一時間只可以喺一個
  // host 度。迷你窗／PiP view dispose 之後要綁返剩低嗰個
  // host，唔係主頁黑畫面；舊 host layout 亦唔可以改 layer
  // frame 搶走新 host 嘅尺寸。
  private final class WeakHost {
    weak var view: AvPlayerHostView?
    init(_ view: AvPlayerHostView) { self.view = view }
  }
  private var hosts: [WeakHost] = []

  func attach(host: AvPlayerHostView) {
    hosts.removeAll { $0.view == nil || $0.view === host }
    hosts.append(WeakHost(host))
    playerLayer.removeFromSuperlayer()
    host.layer.addSublayer(playerLayer)
    playerLayer.frame = host.bounds
  }

  func detach(host: AvPlayerHostView) {
    hosts.removeAll { $0.view == nil || $0.view === host }
    guard playerLayer.superlayer === host.layer else { return }
    playerLayer.removeFromSuperlayer()
    if let next = hosts.last?.view {
      next.layer.addSublayer(playerLayer)
      playerLayer.frame = next.bounds
    }
  }

  private var desiredRate: Float = 1
  private var wantsPlay = false
  private var autoPiP = false
  private var completed = false

  func register(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(
      name: "duanju/avplayer", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }
    let events = FlutterEventChannel(
      name: "duanju/avplayer/events", binaryMessenger: messenger)
    events.setStreamHandler(self)
    player.allowsExternalPlayback = true
    player.usesExternalPlaybackWhileExternalScreenIsActive = true
    player.automaticallyWaitsToMinimizeStalling = true
  }

  // MARK: - FlutterStreamHandler

  func onListen(
    withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink
  ) -> FlutterError? {
    eventSink = events
    emitState()
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    eventSink = nil
    return nil
  }

  // MARK: - MethodChannel

  private func handle(_ call: FlutterMethodCall, result: FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "open":
      open(args, result: result)
    case "play":
      completed = false
      wantsPlay = true
      activateAudioSession()
      player.rate = desiredRate
      emitState()
      result(nil)
    case "pause":
      wantsPlay = false
      player.pause()
      emitState()
      result(nil)
    case "seek":
      completed = false
      let ms = (args["positionMs"] as? NSNumber)?.doubleValue ?? 0
      let target = CMTime(seconds: ms / 1000, preferredTimescale: 600)
      player.seek(
        to: target, toleranceBefore: CMTime(seconds: 1, preferredTimescale: 600),
        toleranceAfter: CMTime(seconds: 1, preferredTimescale: 600)
      ) { [weak self] _ in self?.emitState() }
      result(nil)
    case "setRate":
      desiredRate = Float((args["rate"] as? NSNumber)?.doubleValue ?? 1)
      if wantsPlay { player.rate = desiredRate }
      emitState()
      result(nil)
    case "setVolume":
      player.volume = Float((args["volume"] as? NSNumber)?.doubleValue ?? 1)
      emitState()
      result(nil)
    case "stop", "dispose":
      completed = false
      wantsPlay = false
      player.pause()
      if call.method == "dispose" {
        player.replaceCurrentItem(with: nil)
        clearItemObservers()
      }
      emitState()
      result(nil)
    case "setVideoGravity":
      // Dart OverflowBox 已按 videoFit 定盒：stretch／4:3／16:9
      // 盒比例唔等於片源比例，要 .resize 拉伸填盒（同 mpv
      // BoxFit.fill 一致）；其餘 fill 裁切等於 fit。
      playerLayer.videoGravity =
        (args["stretch"] as? Bool ?? false) ? .resize : .resizeAspectFill
      result(nil)
    case "showRoutePicker":
      showRoutePicker()
      result(nil)
    case "startPictureInPicture":
      ensurePiP()
      pipController?.startPictureInPicture()
      result(nil)
    case "stopPictureInPicture":
      pipController?.stopPictureInPicture()
      result(nil)
    case "setAutoPictureInPicture":
      autoPiP = args["enabled"] as? Bool ?? false
      ensurePiP()
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func open(_ args: [String: Any], result: FlutterResult) {
    guard let raw = args["url"] as? String else {
      result(
        FlutterError(code: "bad_url", message: "invalid url", details: nil))
      return
    }
    // 本地裸路徑（無 scheme）用 fileURL，唔好俾 URL(string:) 食唔到中文/空格。
    let url =
      raw.contains("://") ? URL(string: raw) : URL(fileURLWithPath: raw)
    guard let url else {
      result(
        FlutterError(code: "bad_url", message: "invalid url", details: nil))
      return
    }
    let headers = args["headers"] as? [String: String] ?? [:]
    let asset: AVURLAsset
    if headers.isEmpty {
      asset = AVURLAsset(url: url)
    } else {
      asset = AVURLAsset(
        url: url,
        options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
    }
    let item = AVPlayerItem(asset: asset)
    item.preferredForwardBufferDuration = 30
    completed = false
    desiredRate = Float((args["rate"] as? NSNumber)?.doubleValue ?? 1)
    player.volume = Float((args["volume"] as? NSNumber)?.doubleValue ?? 1)
    wantsPlay = args["play"] as? Bool ?? false
    clearItemObservers()
    player.replaceCurrentItem(with: item)
    observe(item)
    ensurePiP()
    let startMs = (args["startMs"] as? NSNumber)?.doubleValue ?? 0
    let begin: () -> Void = { [weak self] in
      guard let self else { return }
      if self.wantsPlay {
        self.activateAudioSession()
        self.player.rate = self.desiredRate
      }
      self.emitState()
    }
    if startMs > 0 {
      player.seek(
        to: CMTime(seconds: startMs / 1000, preferredTimescale: 600),
        toleranceBefore: CMTime(seconds: 1, preferredTimescale: 600),
        toleranceAfter: CMTime(seconds: 1, preferredTimescale: 600)
      ) { _ in begin() }
    } else {
      begin()
    }
    result(nil)
  }

  private func activateAudioSession() {
    let session = AVAudioSession.sharedInstance()
    try? session.setCategory(.playback, mode: .moviePlayback)
    try? session.setActive(true)
  }

  // MARK: - Observation / events

  private func clearItemObservers() {
    for observer in itemObservers { observer.invalidate() }
    itemObservers.removeAll()
    NotificationCenter.default.removeObserver(
      self, name: .AVPlayerItemDidPlayToEndTime, object: nil)
    NotificationCenter.default.removeObserver(
      self, name: .AVPlayerItemFailedToPlayToEndTime, object: nil)
  }

  private func observe(_ item: AVPlayerItem) {
    itemObservers.append(
      item.observe(\.status, options: [.new]) { [weak self] item, _ in
        guard let self else { return }
        if item.status == .failed {
          self.emitError(item.error?.localizedDescription ?? "avplayer failed")
        }
        self.emitState()
      })
    itemObservers.append(
      item.observe(\.isPlaybackBufferEmpty, options: [.new]) {
        [weak self] _, _ in self?.emitState()
      })
    itemObservers.append(
      item.observe(\.isPlaybackLikelyToKeepUp, options: [.new]) {
        [weak self] _, _ in self?.emitState()
      })
    itemObservers.append(
      item.observe(\.presentationSize, options: [.new]) {
        [weak self] _, _ in self?.emitState()
      })
    itemObservers.append(
      item.observe(\.loadedTimeRanges, options: [.new]) {
        [weak self] _, _ in self?.emitState()
      })
    let center = NotificationCenter.default
    center.addObserver(
      self, selector: #selector(itemDidPlayToEnd),
      name: .AVPlayerItemDidPlayToEndTime, object: item)
    center.addObserver(
      self, selector: #selector(itemFailedToPlayToEnd(_:)),
      name: .AVPlayerItemFailedToPlayToEndTime, object: item)
    if timeObserver == nil {
      timeObserver = player.addPeriodicTimeObserver(
        forInterval: CMTime(seconds: 0.25, preferredTimescale: 600),
        queue: .main
      ) { [weak self] _ in self?.emitState() }
    }
  }

  @objc private func itemDidPlayToEnd() {
    completed = true
    wantsPlay = false
    emitState()
  }

  @objc private func itemFailedToPlayToEnd(_ note: Notification) {
    let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey]
      as? Error
    emitError(error?.localizedDescription ?? "avplayer failed to play to end")
  }

  private func emitError(_ message: String) {
    eventSink?(["type": "error", "message": message])
  }

  private func emitState() {
    guard let sink = eventSink else { return }
    let item = player.currentItem
    let duration = item?.duration.seconds ?? 0
    let position = player.currentTime().seconds
    var buffer = 0.0
    for value in item?.loadedTimeRanges ?? [] {
      let range = value.timeRangeValue
      let end = CMTimeGetSeconds(range.start) + CMTimeGetSeconds(range.duration)
      if end.isFinite { buffer = max(buffer, end) }
    }
    // 純音頻判定睇軌道：item ready 而且無 video track 先算，
    // 未 ready 唔好誤判（Dart 會出封面圖同豁免 watchdog）。
    let audioOnly =
      item?.status == .readyToPlay
      && !(item?.tracks.contains {
        $0.assetTrack?.mediaType == .video
      } ?? false)
    let size = item?.presentationSize ?? .zero
    let buffering =
      item != nil && (item!.isPlaybackBufferEmpty
        || !item!.isPlaybackLikelyToKeepUp && wantsPlay && player.rate == 0)
    sink([
      "type": "state",
      "positionMs": position.isFinite ? position * 1000 : 0,
      "durationMs": duration.isFinite && duration > 0 ? duration * 1000 : 0,
      "bufferMs": buffer.isFinite ? buffer * 1000 : 0,
      "playing": player.rate > 0,
      "buffering": buffering,
      "completed": completed,
      "volume": Double(player.volume) * 100,
      "rate": Double(desiredRate),
      "videoWidth": Double(size.width),
      "videoHeight": Double(size.height),
      "audioOnly": audioOnly,
    ])
  }

  // MARK: - AirPlay / PiP

  private func showRoutePicker() {
    guard
      let window = UIApplication.shared.connectedScenes
        .compactMap({ $0 as? UIWindowScene })
        .flatMap({ $0.windows })
        .first(where: { $0.isKeyWindow })
    else { return }
    let picker = AVRoutePickerView(
      frame: CGRect(x: -100, y: -100, width: 44, height: 44))
    picker.alpha = 0.01
    window.addSubview(picker)
    for subview in picker.subviews {
      if let button = subview as? UIButton {
        button.sendActions(for: .touchUpInside)
        break
      }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
      picker.removeFromSuperview()
    }
  }

  private func ensurePiP() {
    guard AVPictureInPictureController.isPictureInPictureSupported() else {
      return
    }
    if pipController == nil {
      pipController = AVPictureInPictureController(playerLayer: playerLayer)
      pipController?.delegate = self
    }
    pipController?.canStartPictureInPictureAutomaticallyFromInline = autoPiP
  }
}

final class AvPlayerViewFactory: NSObject, FlutterPlatformViewFactory {
  func create(
    withFrame frame: CGRect, viewIdentifier viewId: Int64,
    arguments args: Any?
  ) -> FlutterPlatformView {
    AvPlayerPlatformView(frame: frame)
  }
}

final class AvPlayerHostView: UIView {
  override func layoutSubviews() {
    super.layoutSubviews()
    // layer 唔喺呢個 host 度（俾迷你窗拎走咗）就唔好改佢
    // frame，唔係兩個 host 互搶尺寸。
    let layer = AvPlayerEngine.shared.playerLayer
    if layer.superlayer === self.layer {
      layer.frame = bounds
    }
  }
}

final class AvPlayerPlatformView: NSObject, FlutterPlatformView {
  private let host: AvPlayerHostView

  init(frame: CGRect) {
    host = AvPlayerHostView(frame: frame)
    host.backgroundColor = .black
    super.init()
    AvPlayerEngine.shared.attach(host: host)
  }

  deinit {
    AvPlayerEngine.shared.detach(host: host)
  }

  func view() -> UIView { host }
}
