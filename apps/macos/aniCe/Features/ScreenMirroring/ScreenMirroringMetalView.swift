// SPDX-License-Identifier: GPL-3.0-or-later
// Presents decoded CVPixelBuffers zero-copy via CVMetalTextureCache and Metal in a resizable NSView.
import AppKit
import CoreVideo
import Metal
import os
import QuartzCore

final class ScreenMirroringMetalView: NSView {
  private let renderer = ScreenMirroringMetalRenderer()

  private var latestPixelBuffer: CVPixelBuffer?
  private var latestRotation: Int = 0
  private var latestPresentationTime: CFTimeInterval?
  private var renderRequest = 0
  private var rendering = false
  private var frameEpoch = 0
  var inputOverlay: NSView?
  var onFirstPresentation: (() -> Void)?
  var presentationMeasurementStart: CFTimeInterval?
  private var previousPresentation: CFTimeInterval?
  private var measurementWindowStart: CFTimeInterval = 0
  private var presentationIntervals = 0
  private var longestPresentationGap: CFTimeInterval = 0
  private var decodeAttempts = 0
  private var decodeFailures = 0
  private var longestDecodeTime: CFTimeInterval = 0
  private static let presentationLog = Logger(subsystem: MacAppStorage.previewBundleIdentifier, category: "ScreenMirroring")
  var isAvailable: Bool { renderer.isAvailable }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func makeBackingLayer() -> CALayer { renderer.layer }

  override func layout() {
    super.layout()
    let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
    renderer.layer.contentsScale = scale
    renderer.layer.drawableSize = CGSize(
      width: max(1, bounds.width * scale),
      height: max(1, bounds.height * scale))
    layoutInputOverlay()
    scheduleRender()
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    layout()
  }

  func enqueue(pixelBuffer: CVPixelBuffer, rotation: Int, presentationTime: CFTimeInterval? = nil) {
    let previous = latestPixelBuffer
    let geometryChanged = previous.map {
      CVPixelBufferGetWidth($0) != CVPixelBufferGetWidth(pixelBuffer) ||
        CVPixelBufferGetHeight($0) != CVPixelBufferGetHeight(pixelBuffer)
    } ?? true
    let rotationChanged = latestRotation != rotation
    latestPixelBuffer = pixelBuffer
    latestRotation = rotation
    latestPresentationTime = presentationTime
    if geometryChanged || rotationChanged { layoutInputOverlay() }
    scheduleRender()
  }

  func clear() {
    frameEpoch = renderer.invalidate()
    latestPixelBuffer = nil
    latestRotation = 0
    latestPresentationTime = nil
  }

  func scheduleRender() {
    guard let buffer = latestPixelBuffer else { return }
    renderRequest = renderer.setFrame(ScreenMirroringDecodedImage(pixelBuffer: buffer), rotation: latestRotation,
      presentationTime: latestPresentationTime)
    if !rendering { renderLatest() }
  }

  private func renderLatest() {
    guard latestPixelBuffer != nil, window?.occlusionState.contains(.visible) == true else { return }
    rendering = true
    let epoch = frameEpoch
    let requested = renderRequest
    renderer.render(epoch: epoch,
      watchPresentation: onFirstPresentation != nil || presentationMeasurementStart != nil,
      presented: { [weak self] time in
        guard let self, self.frameEpoch == epoch else { return }
        self.didPresent(at: time)
      },
      completed: { [weak self] rendered in
        guard let self else { return }
        self.rendering = false
        if self.renderRequest != (rendered ?? requested) { self.renderLatest() }
      })
  }

  private func didPresent(at time: CFTimeInterval) {
    let notify = onFirstPresentation
    onFirstPresentation = nil
    notify?()
    guard let started = presentationMeasurementStart else { return }
    guard let previous = previousPresentation else {
      previousPresentation = time
      measurementWindowStart = time
      Self.presentationLog.notice("first_frame_ms=\(max(0, (time - started) * 1000), format: .fixed(precision: 1), privacy: .public)")
      return
    }
    guard time > previous else { return }
    previousPresentation = time
    presentationIntervals += 1
    longestPresentationGap = max(longestPresentationGap, time - previous)
    let elapsed = time - measurementWindowStart
    guard elapsed >= 5 else { return }
    let fps = Double(presentationIntervals) / elapsed
    let gapMilliseconds = longestPresentationGap * 1000
    Self.presentationLog.notice("presented_fps=\(fps, format: .fixed(precision: 1), privacy: .public) max_gap_ms=\(gapMilliseconds, format: .fixed(precision: 1), privacy: .public) decode_attempts=\(self.decodeAttempts, privacy: .public) decode_failures=\(self.decodeFailures, privacy: .public) decode_wait_max_ms=\(self.longestDecodeTime * 1000, format: .fixed(precision: 1), privacy: .public)")
    measurementWindowStart = time
    presentationIntervals = 0
    longestPresentationGap = 0
    decodeAttempts = 0
    decodeFailures = 0
    longestDecodeTime = 0
  }

  func recordDecodeTime(_ duration: CFTimeInterval, succeeded: Bool) {
    decodeAttempts += 1
    if !succeeded { decodeFailures += 1 }
    longestDecodeTime = max(longestDecodeTime, duration)
  }

  private func layoutInputOverlay() {
    guard let inputOverlay, let buffer = latestPixelBuffer else { return }
    let width = CGFloat(CVPixelBufferGetWidth(buffer))
    let height = CGFloat(CVPixelBufferGetHeight(buffer))
    let sideways = latestRotation == 90 || latestRotation == 270
    let fit = Self.aspectFitRect(contentWidth: sideways ? height : width, contentHeight: sideways ? width : height,
      containerWidth: bounds.width, containerHeight: bounds.height)
    if inputOverlay.frame != fit { inputOverlay.frame = fit }
  }

  nonisolated static func aspectFitRect(
    contentWidth: CGFloat,
    contentHeight: CGFloat,
    containerWidth: CGFloat,
    containerHeight: CGFloat
  ) -> CGRect {
    guard contentWidth > 0, contentHeight > 0, containerWidth > 0, containerHeight > 0 else {
      return CGRect(x: 0, y: 0, width: max(1, containerWidth), height: max(1, containerHeight))
    }
    let contentAspect = contentWidth / contentHeight
    let containerAspect = containerWidth / containerHeight
    if contentAspect > containerAspect {
      let width = containerWidth
      let height = width / contentAspect
      return CGRect(x: 0, y: (containerHeight - height) * 0.5, width: width, height: height)
    } else {
      let height = containerHeight
      let width = height * contentAspect
      return CGRect(x: (containerWidth - width) * 0.5, y: 0, width: width, height: height)
    }
  }
}

// Only the render worker uses the texture cache and waits for drawables. AppKit updates layer geometry.
private final class ScreenMirroringMetalRenderer: @unchecked Sendable {
  private struct Frame: Sendable {
    let image: ScreenMirroringDecodedImage
    let rotation: Int
    let presentationTime: CFTimeInterval?
    let revision: Int
  }
  private struct State {
    var epoch = 0
    var revision = 0
    var latest: Frame?
  }
  private struct FrameResources: @unchecked Sendable {
    let image: ScreenMirroringDecodedImage
    let texture: CVMetalTexture
  }

  let layer = CAMetalLayer()
  private let queue = DispatchQueue(label: "io.github.anisharyal09.anice.mirroring-render", qos: .userInteractive)
  private let state = OSAllocatedUnfairLock(initialState: State())
  private let commandQueue: MTLCommandQueue?
  private let pipelineState: MTLRenderPipelineState?
  private let textureCache: CVMetalTextureCache?

  var isAvailable: Bool { commandQueue != nil && pipelineState != nil && textureCache != nil }

  @MainActor init() {
    let device = MTLCreateSystemDefaultDevice()
    commandQueue = device?.makeCommandQueue()
    pipelineState = device.flatMap { Self.makePipelineState(device: $0) }
    var cache: CVMetalTextureCache?
    if let device { CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache) }
    textureCache = cache
    layer.device = device
    layer.pixelFormat = .bgra8Unorm
    layer.framebufferOnly = true
    layer.maximumDrawableCount = 2
    layer.presentsWithTransaction = false
    layer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
    layer.backgroundColor = NSColor.black.cgColor
  }

  func setFrame(_ image: ScreenMirroringDecodedImage, rotation: Int, presentationTime: CFTimeInterval?) -> Int {
    state.withLock {
      $0.revision &+= 1
      $0.latest = Frame(image: image, rotation: rotation, presentationTime: presentationTime, revision: $0.revision)
      return $0.revision
    }
  }

  func invalidate() -> Int {
    let epoch = state.withLock {
      $0.epoch &+= 1
      $0.latest = nil
      return $0.epoch
    }
    if let cache = textureCache {
      queue.async { CVMetalTextureCacheFlush(cache, 0) }
    }
    return epoch
  }

  func render(epoch: Int, watchPresentation: Bool,
    presented: @escaping @MainActor @Sendable (CFTimeInterval) -> Void,
    completed: @escaping @MainActor @Sendable (Int?) -> Void) {
    queue.async { [self] in
      autoreleasepool {
        if !submit(epoch: epoch, watchPresentation: watchPresentation, presented: presented, completed: completed) {
          DispatchQueue.main.async { completed(nil) }
        }
      }
    }
  }

  private func submit(epoch: Int, watchPresentation: Bool,
    presented: @escaping @MainActor @Sendable (CFTimeInterval) -> Void,
    completed: @escaping @MainActor @Sendable (Int?) -> Void) -> Bool {
    guard state.withLock({ $0.epoch == epoch }), let commandQueue, let pipelineState, let textureCache,
      let drawable = layer.nextDrawable() else { return false }
    // Drawing may have been blocked. Sample the newest frame only once a drawable is available.
    guard let frame = state.withLock({ $0.epoch == epoch ? $0.latest : nil }) else { return false }
    let buffer = frame.image.pixelBuffer
    let texWidth = CVPixelBufferGetWidth(buffer)
    let texHeight = CVPixelBufferGetHeight(buffer)
    var cvTexture: CVMetalTexture?
    let status = CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, textureCache, buffer,
      nil, .bgra8Unorm, texWidth, texHeight, 0, &cvTexture)
    guard status == kCVReturnSuccess, let cvTexture, let texture = CVMetalTextureGetTexture(cvTexture) else { return false }

    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = drawable.texture
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
    pass.colorAttachments[0].storeAction = .store
    guard let commandBuffer = commandQueue.makeCommandBuffer(),
      let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return false }

    let sideways = frame.rotation == 90 || frame.rotation == 270
    let fit = ScreenMirroringMetalView.aspectFitRect(contentWidth: CGFloat(sideways ? texHeight : texWidth),
      contentHeight: CGFloat(sideways ? texWidth : texHeight),
      containerWidth: CGFloat(drawable.texture.width), containerHeight: CGFloat(drawable.texture.height))
    encoder.setViewport(MTLViewport(originX: Double(fit.minX), originY: Double(fit.minY),
      width: Double(fit.width), height: Double(fit.height), znear: 0, zfar: 1))
    encoder.setRenderPipelineState(pipelineState)
    var rotIndex = UInt32((frame.rotation / 90) % 4)
    encoder.setVertexBytes(&rotIndex, length: MemoryLayout<UInt32>.size, index: 0)
    encoder.setFragmentTexture(texture, index: 0)
    encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    encoder.endEncoding()

    // Keep the Core Video surface alive until Metal has finished sampling it.
    let resources = FrameResources(image: frame.image, texture: cvTexture)
    let revision = frame.revision
    commandBuffer.addCompletedHandler { _ in
      withExtendedLifetime(resources) {}
      DispatchQueue.main.async { completed(revision) }
    }
    if watchPresentation {
      drawable.addPresentedHandler { drawable in
        let time = drawable.presentedTime
        if time > 0 { DispatchQueue.main.async { presented(time) } }
      }
    }
    if let time = frame.presentationTime, time > CACurrentMediaTime() {
      commandBuffer.present(drawable, atTime: time)
    } else {
      commandBuffer.present(drawable)
    }
    // The worker owns the command buffer; the lock orders submission against clear().
    return state.withLockUnchecked {
      guard $0.epoch == epoch else { return false }
      commandBuffer.commit()
      return true
    }
  }

  private static func makePipelineState(device: MTLDevice) -> MTLRenderPipelineState? {
    let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct VertexOut {
      float4 position [[position]];
      float2 texCoord;
    };

    vertex VertexOut sm_vertex(uint vid [[vertex_id]], constant uint &rotation [[buffer(0)]]) {
      const float2 positions[4] = {
        float2(-1.0, -1.0),
        float2( 1.0, -1.0),
        float2(-1.0,  1.0),
        float2( 1.0,  1.0)
      };
      const float2 baseUV[4] = {
        float2(0.0, 1.0),
        float2(1.0, 1.0),
        float2(0.0, 0.0),
        float2(1.0, 0.0)
      };
      float2 uv = baseUV[vid];
      if (rotation == 1) {
        uv = float2(uv.y, 1.0 - uv.x);
      } else if (rotation == 2) {
        uv = float2(1.0 - uv.x, 1.0 - uv.y);
      } else if (rotation == 3) {
        uv = float2(1.0 - uv.y, uv.x);
      }
      VertexOut out;
      out.position = float4(positions[vid], 0.0, 1.0);
      out.texCoord = uv;
      return out;
    }

    fragment float4 sm_fragment(VertexOut in [[stage_in]], texture2d<float> tex [[texture(0)]]) {
      constexpr sampler s(mag_filter::linear, min_filter::linear, address::clamp_to_edge);
      return tex.sample(s, in.texCoord);
    }
    """
    guard let library = try? device.makeLibrary(source: source, options: nil),
      let vert = library.makeFunction(name: "sm_vertex"),
      let frag = library.makeFunction(name: "sm_fragment") else { return nil }
    let descriptor = MTLRenderPipelineDescriptor()
    descriptor.vertexFunction = vert
    descriptor.fragmentFunction = frag
    descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
    return try? device.makeRenderPipelineState(descriptor: descriptor)
  }
}
