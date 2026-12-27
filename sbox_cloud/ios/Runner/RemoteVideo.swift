import AVFoundation
import Flutter
import UIKit
import VideoToolbox

/// Hình máy khách khi hỗ trợ từ xa: giải mã H.264 bằng chip (VideoToolbox), đưa vào texture của Flutter.
/// Cùng giao thức với RemoteVideo.kt bên Android.
final class RemoteVideo: NSObject, FlutterPlugin, FlutterTexture {
  private static let maxQueue = 12

  private let channel: FlutterMethodChannel
  private let textures: FlutterTextureRegistry
  private var textureId: Int64?

  private let lock = NSLock()
  private var latest: CVPixelBuffer?

  // Từ đây trở xuống chỉ dùng trên luồng giải mã
  private let work = DispatchQueue(label: "sbox.video", qos: .userInteractive)
  private var opened = false
  private var session: VTDecompressionSession?
  private var format: CMVideoFormatDescription?
  private var params = Data()
  private var waitKey = true
  private var fails = 0
  private var turn = 0
  // Cỡ hình chờ báo khi khung đầu tiên đã sẵn sàng
  private var size: [String: Int]?
  // Số gói đang chờ trong hàng (đếm từ luồng chính)
  private var queued = 0

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(name: "sbox/video", binaryMessenger: registrar.messenger())
    let me = RemoteVideo(channel: channel, textures: registrar.textures())
    registrar.addMethodCallDelegate(me, channel: channel)
    registrar.messenger().setMessageHandlerOnChannel("sbox/video/data") { [weak me] data, reply in
      if let data = data, data.count > 9 { me?.receive(data) }
      reply(nil)
    }
    registrar.publish(me)
  }

  init(channel: FlutterMethodChannel, textures: FlutterTextureRegistry) {
    self.channel = channel
    self.textures = textures
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "open":
      closeTexture()
      let id = textures.register(self)
      textureId = id
      work.async { self.fails = 0; self.drop(); self.opened = true }
      result(id)
    case "pause":
      work.async { self.drop() }
      result(nil)
    case "close":
      work.async { self.opened = false; self.drop() }
      closeTexture()
      result(nil)
    case "awake":
      UIApplication.shared.isIdleTimerDisabled = (call.arguments as? Bool) ?? false
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func closeTexture() {
    if let id = textureId { textures.unregisterTexture(id) }
    textureId = nil
    lock.lock()
    latest = nil
    lock.unlock()
  }

  func copyPixelBuffer() -> Unmanaged<CVPixelBuffer>? {
    lock.lock()
    defer { lock.unlock() }
    guard let b = latest else { return nil }
    return Unmanaged.passRetained(b)
  }

  private func tell(_ method: String, _ args: Any? = nil) {
    DispatchQueue.main.async { self.channel.invokeMethod(method, arguments: args) }
  }

  private func receive(_ raw: Data) {
    let bytes = [UInt8](raw)
    lock.lock()
    queued += 1
    let over = queued > RemoteVideo.maxQueue
    lock.unlock()
    work.async {
      self.lock.lock()
      self.queued -= 1
      self.lock.unlock()
      self.packet(bytes, over: over)
    }
  }

  private func drop() {
    turn += 1
    if let s = session { VTDecompressionSessionInvalidate(s) }
    session = nil
    format = nil
    params = Data()
    waitKey = true
  }

  /// Các khối trong gói Annex B (không kèm mã mở đầu).
  private func nals(_ d: [UInt8], from: Int) -> [ArraySlice<UInt8>] {
    var out: [ArraySlice<UInt8>] = []
    var start = -1
    var i = from
    while i + 2 < d.count {
      if d[i] == 0 && d[i + 1] == 0 && d[i + 2] == 1 {
        if start >= 0 {
          var end = i
          while end > start && d[end - 1] == 0 { end -= 1 }
          out.append(d[start..<end])
        }
        start = i + 3
        i += 3
      } else {
        i += 1
      }
    }
    if start >= 0 && start < d.count { out.append(d[start..<d.count]) }
    return out
  }

  private func packet(_ d: [UInt8], over: Bool) {
    guard opened else { return }
    let key = d[0] & 1 == 1
    if !key && (waitKey || session == nil || over) {
      waitKey = true
      tell("key")
      return
    }
    let list = nals(d, from: 9)
    if key {
      if let sps = list.first(where: { ($0.first ?? 0) & 0x1f == 7 }), let pps = list.first(where: { ($0.first ?? 0) & 0x1f == 8 }) {
        let now = Data(sps) + Data(pps)
        // Máy khách xoay hoặc đổi độ nét: dựng lại bộ giải mã
        if session == nil || now != params { start(Array(sps), Array(pps), now) }
      }
      if session == nil { return }
      waitKey = false
    }
    decode(list.filter { let t = ($0.first ?? 0) & 0x1f; return t >= 1 && t <= 5 })
  }

  private func start(_ sps: [UInt8], _ pps: [UInt8], _ all: Data) {
    drop()
    var f: CMVideoFormatDescription?
    let st = sps.withUnsafeBufferPointer { s in
      pps.withUnsafeBufferPointer { p -> OSStatus in
        let ptrs = [s.baseAddress!, p.baseAddress!]
        let sizes = [s.count, p.count]
        return CMVideoFormatDescriptionCreateFromH264ParameterSets(
          allocator: nil, parameterSetCount: 2, parameterSetPointers: ptrs, parameterSetSizes: sizes,
          nalUnitHeaderLength: 4, formatDescriptionOut: &f)
      }
    }
    guard st == noErr, let fmt = f else { return failed() }
    let attrs: [CFString: Any] = [
      kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
      kCVPixelBufferIOSurfacePropertiesKey: [String: Any](),
      kCVPixelBufferMetalCompatibilityKey: true,
    ]
    var s: VTDecompressionSession?
    let made = VTDecompressionSessionCreate(
      allocator: nil, formatDescription: fmt, decoderSpecification: nil, imageBufferAttributes: attrs as CFDictionary,
      outputCallback: nil, decompressionSessionOut: &s)
    guard made == noErr, let ses = s else { return failed() }
    VTSessionSetProperty(ses, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
    session = ses
    format = fmt
    params = all
    let dim = CMVideoFormatDescriptionGetDimensions(fmt)
    size = ["w": Int(dim.width), "h": Int(dim.height)]
  }

  private func failed() {
    drop()
    fails += 1
    tell(fails >= 3 ? "fail" : "key")
  }

  private func decode(_ list: [ArraySlice<UInt8>]) {
    guard let ses = session, let fmt = format, !list.isEmpty else { return }
    var avcc = Data()
    for n in list {
      var len = UInt32(n.count).bigEndian
      withUnsafeBytes(of: &len) { avcc.append(contentsOf: $0) }
      avcc.append(contentsOf: n)
    }
    var block: CMBlockBuffer?
    let size = avcc.count
    guard CMBlockBufferCreateWithMemoryBlock(
      allocator: nil, memoryBlock: nil, blockLength: size, blockAllocator: nil, customBlockSource: nil,
      offsetToData: 0, dataLength: size, flags: 0, blockBufferOut: &block) == noErr, let bb = block else { return }
    let copied = avcc.withUnsafeBytes { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: bb, offsetIntoDestination: 0, dataLength: size) }
    guard copied == noErr else { return }
    var sample: CMSampleBuffer?
    var sizes = [size]
    guard CMSampleBufferCreateReady(
      allocator: nil, dataBuffer: bb, formatDescription: fmt, sampleCount: 1, sampleTimingEntryCount: 0, sampleTimingArray: nil,
      sampleSizeEntryCount: 1, sampleSizeArray: &sizes, sampleBufferOut: &sample) == noErr, let sb = sample else { return }
    let mine = turn
    let st = VTDecompressionSessionDecodeFrame(ses, sampleBuffer: sb, flags: [._1xRealTimePlayback], infoFlagsOut: nil) { [weak self] status, _, image, _, _ in
      guard let self = self else { return }
      if status == noErr, let img = image {
        self.show(img)
        self.work.async {
          guard self.turn == mine else { return }
          self.fails = 0
          guard let s = self.size else { return }
          self.size = nil
          self.tell("size", s)
        }
      } else if status != noErr {
        self.work.async { if self.turn == mine { self.failed() } }
      }
    }
    if st != noErr {
      // App vừa từ nền trở lại: phiên giải mã bị hệ thống thu, dựng lại ở khung chính kế tiếp
      if st == kVTInvalidSessionErr { drop(); tell("key") } else { failed() }
    }
  }

  private func show(_ img: CVPixelBuffer) {
    lock.lock()
    latest = img
    lock.unlock()
    DispatchQueue.main.async { if let id = self.textureId { self.textures.textureFrameAvailable(id) } }
  }
}
