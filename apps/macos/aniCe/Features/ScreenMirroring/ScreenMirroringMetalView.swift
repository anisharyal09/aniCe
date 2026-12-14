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
  private var frameEpoch = 0
  var inputOverlay: NSView?
  var onFirstPresentation: (() -> Void)?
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

  func enqueue(pixelBuffer: CVPixelBuffer, rotation: Int) {
    let previous = latestPixelBuffer
    let geometryChanged = previous.map {
      CVPixelBufferGetWidth($0) != CVPixelBufferGetWidth(pixelBuffer) ||
        CVPixelBufferGetHeight($0) != CVPixelBufferGetHeight(pixelBuffer)
    } ?? true
    let rotationChanged = latestRotation != rotation
    latestPixelBuffer = pixelBuffer
    latestRotation = rotation
    if renderer.layer.isHidden { renderer.layer.isHidden = false }
    if geometryChanged || rotationChanged { layoutInputOverlay() }
    scheduleRender()
  }

  func clear() {
    frameEpoch = renderer.invalidate()
    latestPixelBuffer = nil
    latestRotation = 0
    renderer.layer.isHidden = true
  }

  func scheduleRender() {
    let visible = window?.occlusionState.contains(.visible) == true
    guard let buffer = latestPixelBuffer else {
      renderer.setVisible(visible)
      return
    }
    let epoch = frameEpoch
    let watch = onFirstPresentation != nil
    renderer.enqueue(
      ScreenMirroringDecodedImage(pixelBuffer: buffer),
      rotation: latestRotation,
      epoch: epoch,
      visible: visible,
      watchPresentation: watch
    ) { [weak self] in
      guard let self, self.frameEpoch == epoch else { return }
      let notify = self.onFirstPresentation
      self.onFirstPresentation = nil
      notify?()
    }
  }

  private func layoutInputOverlay() {
    guard let inputOverlay, let buffer = latestPixelBuffer else { return }
    let width = CGFloat(CVPixelBufferGetWidth(buffer))
    let height = CGFloat(CVPixelBufferGetHeight(buffer))
    let sideways = latestRotation == 90 || latestRotation == 270
    let fit = Self.aspectFitRect(contentWidth: sideways ? height : width, contentHeight: sideways ? width : height,
      containerWidth: bounds.width, containerHeight: bounds.height)
    if inputOverlay.frame != fit {
      inputOverlay.frame = fit
      window?.invalidateCursorRects(for: inputOverlay)
    }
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
    let revision: Int
  }
  private struct State {
    var epoch = 0
    var revision = 0
    var renderedRevision = 0
    var latest: Frame?
    var visible = true
    var drainScheduled = false
    var watchPresentation = false
    var presented: (@MainActor @Sendable () -> Void)?
  }
  private enum SubmitResult {
    case rendered(Int)
    case retryDrawable
    case aborted
  }
  private struct FrameResources: @unchecked Sendable {
    let image: ScreenMirroringDecodedImage
    let yTexture: CVMetalTexture
    let cbcrTexture: CVMetalTexture
  }

  private static let maxDrawableRetries = 15
  @MainActor private static var cachedNV12Pipelines: [UInt64: MTLRenderPipelineState] = [:]

  let layer = CAMetalLayer()
  private let queue = DispatchQueue(label: "io.github.anisharyal09.anice.mirroring-render", qos: .userInteractive)
  private let state = OSAllocatedUnfairLock(initialState: State())
  private let commandQueue: MTLCommandQueue?
  private let nv12PipelineState: MTLRenderPipelineState?
  private let textureCache: CVMetalTextureCache?
  private var submittedSinceFlush = 0
  private var consecutiveDrawableRetries = 0

  var isAvailable: Bool {
    commandQueue != nil && nv12PipelineState != nil && textureCache != nil
  }

  @MainActor init() {
    let device = MTLCreateSystemDefaultDevice()
    commandQueue = device?.makeCommandQueue()
    nv12PipelineState = device.flatMap { Self.nv12Pipeline(for: $0) }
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

  func setVisible(_ visible: Bool) {
    let shouldSchedule = state.withLock { state -> Bool in
      state.visible = visible
      guard visible, state.latest != nil, state.latest?.revision != state.renderedRevision,
        !state.drainScheduled else { return false }
      state.drainScheduled = true
      return true
    }
    if shouldSchedule {
      queue.async { [self] in drainRenderLoop() }
    }
  }

  func enqueue(
    _ image: ScreenMirroringDecodedImage,
    rotation: Int,
    epoch: Int,
    visible: Bool,
    watchPresentation: Bool,
    presented: @escaping @MainActor @Sendable () -> Void
  ) {
    let shouldSchedule = state.withLock { state -> Bool in
      guard state.epoch == epoch else { return false }
      state.revision &+= 1
      state.latest = Frame(image: image, rotation: rotation, revision: state.revision)
      state.visible = visible
      state.watchPresentation = watchPresentation
      state.presented = watchPresentation ? presented : nil
      guard visible, !state.drainScheduled else { return false }
      state.drainScheduled = true
      return true
    }
    if shouldSchedule {
      queue.async { [self] in drainRenderLoop() }
    }
  }

  func invalidate() -> Int {
    let epoch = state.withLock { state -> Int in
      state.epoch &+= 1
      state.latest = nil
      state.renderedRevision = 0
      state.watchPresentation = false
      state.presented = nil
      return state.epoch
    }
    if textureCache != nil {
      queue.async { [self] in
        submittedSinceFlush = 0
        if let cache = textureCache { CVMetalTextureCacheFlush(cache, 0) }
      }
    }
    return epoch
  }

  private func drainRenderLoop() {
    while true {
      let work = state.withLock { state -> (epoch: Int, watch: Bool, presented: (@MainActor @Sendable () -> Void)?)? in
        guard state.visible, let latest = state.latest, latest.revision != state.renderedRevision else {
          state.drainScheduled = false
          return nil
        }
        return (state.epoch, state.watchPresentation, state.presented)
      }
      guard let work else { return }
      let result: SubmitResult = autoreleasepool {
        submit(epoch: work.epoch, watchPresentation: work.watch, presented: work.presented)
      }
      let renderedRevision: Int
      switch result {
      case .rendered(let revision):
        consecutiveDrawableRetries = 0
        renderedRevision = revision
      case .retryDrawable:
        consecutiveDrawableRetries += 1
        let canRetry = consecutiveDrawableRetries <= Self.maxDrawableRetries
        let retry = state.withLock { state -> Bool in
          let shouldRetry = canRetry && state.epoch == work.epoch && state.visible &&
            state.latest != nil && state.latest?.revision != state.renderedRevision
          if !shouldRetry { state.drainScheduled = false }
          return shouldRetry
        }
        if retry {
          queue.asyncAfter(deadline: .now() + .milliseconds(16)) { [weak self] in self?.drainRenderLoop() }
        } else {
          consecutiveDrawableRetries = 0
        }
        return
      case .aborted:
        consecutiveDrawableRetries = 0
        state.withLock { $0.drainScheduled = false }
        return
      }
      let keepGoing = state.withLock { state -> Bool in
        if state.epoch == work.epoch {
          state.renderedRevision = renderedRevision
        }
        if state.visible, let latest = state.latest, latest.revision != state.renderedRevision {
          return true
        }
        state.drainScheduled = false
        return false
      }
      if !keepGoing { return }
    }
  }

  private func submit(
    epoch: Int,
    watchPresentation: Bool,
    presented: (@MainActor @Sendable () -> Void)?
  ) -> SubmitResult {
    guard state.withLock({ $0.epoch == epoch }), let commandQueue, let nv12PipelineState, let textureCache else {
      return .aborted
    }
    guard let drawable = layer.nextDrawable() else { return .retryDrawable }
    guard let frame = state.withLock({ $0.epoch == epoch ? $0.latest : nil }) else { return .aborted }
    let buffer = frame.image.pixelBuffer
    let pixelFormat = CVPixelBufferGetPixelFormatType(buffer)
    guard pixelFormat == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange ||
      pixelFormat == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange else { return .aborted }

    let texWidth = CVPixelBufferGetWidth(buffer)
    let texHeight = CVPixelBufferGetHeight(buffer)
    var yCVTex: CVMetalTexture?
    var cbcrCVTex: CVMetalTexture?
    let yStatus = CVMetalTextureCacheCreateTextureFromImage(
      kCFAllocatorDefault, textureCache, buffer, nil, .r8Unorm,
      CVPixelBufferGetWidthOfPlane(buffer, 0), CVPixelBufferGetHeightOfPlane(buffer, 0), 0, &yCVTex)
    let cbcrStatus = CVMetalTextureCacheCreateTextureFromImage(
      kCFAllocatorDefault, textureCache, buffer, nil, .rg8Unorm,
      CVPixelBufferGetWidthOfPlane(buffer, 1), CVPixelBufferGetHeightOfPlane(buffer, 1), 1, &cbcrCVTex)
    guard yStatus == kCVReturnSuccess, cbcrStatus == kCVReturnSuccess,
      let yCVTex, let cbcrCVTex,
      let yMetalTex = CVMetalTextureGetTexture(yCVTex),
      let cbcrMetalTex = CVMetalTextureGetTexture(cbcrCVTex) else { return .aborted }

    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = drawable.texture
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
    pass.colorAttachments[0].storeAction = .store
    guard let commandBuffer = commandQueue.makeCommandBuffer(),
      let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return .aborted }

    let sideways = frame.rotation == 90 || frame.rotation == 270
    let fit = ScreenMirroringMetalView.aspectFitRect(contentWidth: CGFloat(sideways ? texHeight : texWidth),
      contentHeight: CGFloat(sideways ? texWidth : texHeight),
      containerWidth: CGFloat(drawable.texture.width), containerHeight: CGFloat(drawable.texture.height))
    encoder.setViewport(MTLViewport(originX: Double(fit.minX), originY: Double(fit.minY),
      width: Double(fit.width), height: Double(fit.height), znear: 0, zfar: 1))
    encoder.setRenderPipelineState(nv12PipelineState)
    var rotIndex = UInt32((frame.rotation / 90) % 4)
    encoder.setVertexBytes(&rotIndex, length: MemoryLayout<UInt32>.size, index: 0)
    encoder.setFragmentTexture(yMetalTex, index: 0)
    encoder.setFragmentTexture(cbcrMetalTex, index: 1)
    var fullRange: UInt32 = pixelFormat == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange ? 1 : 0
    encoder.setFragmentBytes(&fullRange, length: MemoryLayout<UInt32>.size, index: 0)
    encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    encoder.endEncoding()

    let resources = FrameResources(image: frame.image, yTexture: yCVTex, cbcrTexture: cbcrCVTex)
    commandBuffer.addCompletedHandler { _ in withExtendedLifetime(resources) {} }
    if watchPresentation, let presented {
      drawable.addPresentedHandler { _ in DispatchQueue.main.async { presented() } }
    }
    commandBuffer.present(drawable)
    guard state.withLock({ $0.epoch == epoch }) else { return .aborted }
    commandBuffer.commit()
    submittedSinceFlush += 1
    if submittedSinceFlush >= 120 {
      submittedSinceFlush = 0
      CVMetalTextureCacheFlush(textureCache, 0)
    }
    return .rendered(frame.revision)
  }

  @MainActor private static func nv12Pipeline(for device: MTLDevice) -> MTLRenderPipelineState? {
    if let cached = cachedNV12Pipelines[device.registryID] { return cached }
    let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct VertexOut {
      float4 position [[position]];
      float2 texCoord;
    };

    vertex VertexOut sm_vertex(uint vid [[vertex_id]], constant uint &rotation [[buffer(0)]]) {
      const float2 positions[4] = {
        float2(-1.0, -1.0), float2( 1.0, -1.0), float2(-1.0,  1.0), float2( 1.0,  1.0)
      };
      const float2 baseUV[4] = {
        float2(0.0, 1.0), float2(1.0, 1.0), float2(0.0, 0.0), float2(1.0, 0.0)
      };
      float2 uv = baseUV[vid];
      if (rotation == 1) { uv = float2(uv.y, 1.0 - uv.x); }
      else if (rotation == 2) { uv = float2(1.0 - uv.x, 1.0 - uv.y); }
      else if (rotation == 3) { uv = float2(1.0 - uv.y, uv.x); }
      VertexOut out;
      out.position = float4(positions[vid], 0.0, 1.0);
      out.texCoord = uv;
      return out;
    }

    fragment float4 sm_fragment_nv12(
      VertexOut in [[stage_in]],
      texture2d<float> yTex [[texture(0)]],
      texture2d<float> cbcrTex [[texture(1)]],
      constant uint &fullRange [[buffer(0)]]
    ) {
      constexpr sampler s(mag_filter::linear, min_filter::linear, address::clamp_to_edge);
      float ySample = yTex.sample(s, in.texCoord).r;
      float2 cbcr = cbcrTex.sample(s, in.texCoord).rg - float2(128.0 / 255.0);
      float y = fullRange ? ySample : (ySample - (16.0 / 255.0)) * (255.0 / 219.0);
      float2 uv = fullRange ? cbcr : cbcr * (255.0 / 224.0);
      float r = y + 1.5748 * uv.y;
      float g = y - 0.187324 * uv.x - 0.468124 * uv.y;
      float b = y + 1.8556 * uv.x;
      return float4(saturate(float3(r, g, b)), 1.0);
    }
    """
    guard let library = try? device.makeLibrary(source: source, options: nil),
      let vert = library.makeFunction(name: "sm_vertex"),
      let fragNV12 = library.makeFunction(name: "sm_fragment_nv12") else { return nil }
    let descriptor = MTLRenderPipelineDescriptor()
    descriptor.vertexFunction = vert
    descriptor.fragmentFunction = fragNV12
    descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
    guard let pipeline = try? device.makeRenderPipelineState(descriptor: descriptor) else { return nil }
    cachedNV12Pipelines[device.registryID] = pipeline
    return pipeline
  }
}
