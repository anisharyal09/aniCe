// SPDX-License-Identifier: GPL-3.0-or-later
// Presents decoded CVPixelBuffers zero-copy via CVMetalTextureCache and Metal in a resizable NSView.
import AppKit
import CoreVideo
import Metal
import os
import QuartzCore

final class ScreenMirroringMetalView: NSView {
  private let device: MTLDevice?
  private let commandQueue: MTLCommandQueue?
  private let pipelineState: MTLRenderPipelineState?
  private var textureCache: CVMetalTextureCache?
  private let metalLayer = CAMetalLayer()

  private var latestPixelBuffer: CVPixelBuffer?
  private var latestRotation: Int = 0
  private var renderScheduled = false
  private var presentedFrame: (CVMetalTexture, CVPixelBuffer)?
  private var frameEpoch = 0
  var inputOverlay: NSView?
  var onFirstPresentation: (() -> Void)?
  var presentationMeasurementStart: CFTimeInterval?
  private var previousPresentation: CFTimeInterval?
  private var measurementWindowStart: CFTimeInterval = 0
  private var presentationIntervals = 0
  private var longestPresentationGap: CFTimeInterval = 0
  private static let presentationLog = Logger(subsystem: MacAppStorage.previewBundleIdentifier, category: "ScreenMirroring")
  var isAvailable: Bool { commandQueue != nil && pipelineState != nil && textureCache != nil }

  override init(frame frameRect: NSRect) {
    device = MTLCreateSystemDefaultDevice()
    commandQueue = device?.makeCommandQueue()
    pipelineState = device.flatMap { Self.makePipelineState(device: $0) }
    super.init(frame: frameRect)
    wantsLayer = true
    metalLayer.device = device
    metalLayer.pixelFormat = .bgra8Unorm
    metalLayer.framebufferOnly = true
    metalLayer.presentsWithTransaction = false
    metalLayer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2.0
    metalLayer.backgroundColor = NSColor.black.cgColor
    if let device {
      CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &textureCache)
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func makeBackingLayer() -> CALayer { metalLayer }

  override func layout() {
    super.layout()
    let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
    metalLayer.contentsScale = scale
    metalLayer.drawableSize = CGSize(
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
    if geometryChanged || rotationChanged { layoutInputOverlay() }
    scheduleRender()
  }

  func clear() {
    frameEpoch &+= 1
    latestPixelBuffer = nil
    latestRotation = 0
    if let cache = textureCache {
      CVMetalTextureCacheFlush(cache, 0)
    }
  }

  func scheduleRender() {
    guard latestPixelBuffer != nil, !renderScheduled else { return }
    renderScheduled = true
    if presentedFrame == nil {
      DispatchQueue.main.async { [weak self] in self?.renderLatest() }
    }
  }

  private func renderLatest() {
    renderScheduled = false

    guard let buffer = latestPixelBuffer,
      window?.occlusionState.contains(.visible) == true,
      let commandQueue,
      let pipelineState,
      let textureCache,
      let drawable = metalLayer.nextDrawable() else { return }
    let rotation = latestRotation

    let texWidth = CVPixelBufferGetWidth(buffer)
    let texHeight = CVPixelBufferGetHeight(buffer)
    var cvTexture: CVMetalTexture?
    let status = CVMetalTextureCacheCreateTextureFromImage(
      kCFAllocatorDefault,
      textureCache,
      buffer,
      nil,
      .bgra8Unorm,
      texWidth,
      texHeight,
      0,
      &cvTexture)
    guard status == kCVReturnSuccess,
      let cvTexture,
      let texture = CVMetalTextureGetTexture(cvTexture) else { return }

    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = drawable.texture
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
    pass.colorAttachments[0].storeAction = .store

    guard let commandBuffer = commandQueue.makeCommandBuffer(),
      let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }

    let drawableSize = metalLayer.drawableSize
    let effectiveW = (rotation == 90 || rotation == 270) ? CGFloat(texHeight) : CGFloat(texWidth)
    let effectiveH = (rotation == 90 || rotation == 270) ? CGFloat(texWidth) : CGFloat(texHeight)
    let fit = Self.aspectFitRect(
      contentWidth: effectiveW,
      contentHeight: effectiveH,
      containerWidth: drawableSize.width,
      containerHeight: drawableSize.height)

    encoder.setViewport(MTLViewport(
      originX: Double(fit.origin.x),
      originY: Double(fit.origin.y),
      width: Double(fit.width),
      height: Double(fit.height),
      znear: 0,
      zfar: 1))
    encoder.setRenderPipelineState(pipelineState)
    var rotIndex: UInt32 = UInt32((rotation / 90) % 4)
    encoder.setVertexBytes(&rotIndex, length: MemoryLayout<UInt32>.size, index: 0)
    encoder.setFragmentTexture(texture, index: 0)
    encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    encoder.endEncoding()
    // Core Video may reuse the source surface once the texture's owning objects are released.
    presentedFrame = (cvTexture, buffer)
    commandBuffer.addCompletedHandler { [self] _ in
      DispatchQueue.main.async {
        self.presentedFrame = nil
        if self.renderScheduled { self.renderLatest() }
      }
    }
    if onFirstPresentation != nil || presentationMeasurementStart != nil {
      let epoch = frameEpoch
      drawable.addPresentedHandler { [weak self] presented in
        let time = presented.presentedTime
        guard time > 0 else { return }
        DispatchQueue.main.async { [weak self] in
          guard let self, self.frameEpoch == epoch else { return }
          self.didPresent(at: time)
        }
      }
    }
    commandBuffer.present(drawable)
    commandBuffer.commit()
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
    Self.presentationLog.notice("presented_fps=\(fps, format: .fixed(precision: 1), privacy: .public) max_gap_ms=\(gapMilliseconds, format: .fixed(precision: 1), privacy: .public)")
    measurementWindowStart = time
    presentationIntervals = 0
    longestPresentationGap = 0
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

  static func aspectFitRect(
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
