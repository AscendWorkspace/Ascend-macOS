import Foundation
import QuartzCore
import Metal
import CoreGraphics

// One instanced draw per frame. Each float4 contains center x/y (AppKit points,
// y up), radius (points), and opacity, in the original particle index order.
@MainActor final class OrbMetalRenderer {
  private final class Resources {
    let device: MTLDevice
    let queue: MTLCommandQueue
    let pipeline: MTLRenderPipelineState

    init() throws {
      guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
        throw RendererError.unavailable
      }
      self.device = device
      self.queue = queue
      // Compile once for the lifetime of the app; no separate Metal toolchain
      // or runtime shader file is needed by the existing build script.
      let library = try device.makeLibrary(source: OrbMetalRenderer.shader, options: nil)
      guard let vertex = library.makeFunction(name: "orbVertex"),
            let fragment = library.makeFunction(name: "orbFragment") else {
        throw RendererError.unavailable
      }
      let descriptor = MTLRenderPipelineDescriptor()
      descriptor.label = "ASCEND orb particles"
      descriptor.vertexFunction = vertex
      descriptor.fragmentFunction = fragment
      let attachment = descriptor.colorAttachments[0]!
      attachment.pixelFormat = .bgra8Unorm
      attachment.isBlendingEnabled = true
      // Premultiplied source-over, retaining overlapping particles and alpha.
      attachment.sourceRGBBlendFactor = .one
      attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
      attachment.sourceAlphaBlendFactor = .one
      attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
      pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
    }
  }

  private enum RendererError: Error { case unavailable }
  private static let resources: Resources? = {
    do {
      let resources = try Resources()
      NSLog("ASCEND: orb renderer = Metal (%@)", resources.device.name)
      return resources
    } catch {
      NSLog("ASCEND: Metal orb unavailable, using Core Graphics: %@", String(describing: error))
      return nil
    }
  }()

  private final class Slot {
    let buffer: MTLBuffer
    let available = DispatchSemaphore(value: 1)
    init(_ buffer: MTLBuffer) { self.buffer = buffer }
  }

  let layer = CAMetalLayer()
  private let resources: Resources
  private let slots: [Slot]
  private let count: Int
  private var nextSlot = 0

  init?(count: Int) {
    guard count > 0, let resources = Self.resources else { return nil }
    var slots: [Slot] = []
    for _ in 0..<3 {
      guard let buffer = resources.device.makeBuffer(length: count * MemoryLayout<SIMD4<Float>>.stride,
                                                      options: .storageModeShared) else {
        NSLog("ASCEND: orb buffer allocation failed, using Core Graphics")
        return nil
      }
      buffer.label = "ASCEND orb instances"
      slots.append(Slot(buffer))
    }
    self.resources = resources
    self.slots = slots
    self.count = count
    layer.device = resources.device
    layer.pixelFormat = .bgra8Unorm
    layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
    layer.isOpaque = false
    layer.framebufferOnly = true
    layer.maximumDrawableCount = 3
    // Keep particle presentation synchronized with the lightning CAShapeLayers.
    layer.presentsWithTransaction = true
    layer.allowsNextDrawableTimeout = true
  }

  // Main-thread only, called within the same CA transaction as lightning.
  // Completion handlers release just their own buffer; CPU never overwrites a
  // buffer still in use by the GPU. Skip a frame rather than queue unlimited work.
  func render(_ dots: [SIMD4<Float>], bounds: CGRect, scale: CGFloat, ink: Float) -> Bool {
    guard dots.count == count, bounds.width > 0, bounds.height > 0, scale > 0 else { return false }
    let slot = slots[nextSlot]
    guard slot.available.wait(timeout: .now()) == .success else { return false }
    var submitted = false
    defer { if !submitted { slot.available.signal() } }
    if layer.frame != bounds { layer.frame = bounds }
    if layer.contentsScale != scale { layer.contentsScale = scale }
    let pixels = CGSize(width: max(1, (bounds.width * scale).rounded()),
                        height: max(1, (bounds.height * scale).rounded()))
    if layer.drawableSize != pixels { layer.drawableSize = pixels }

    return autoreleasepool {
      // Obtain a drawable only when all CPU-side frame data is ready.
      guard let command = resources.queue.makeCommandBuffer(), let drawable = layer.nextDrawable() else {
        return false
      }
      dots.withUnsafeBufferPointer { source in
        if let base = source.baseAddress {
          slot.buffer.contents().copyMemory(from: UnsafeRawPointer(base), byteCount: source.count * MemoryLayout<SIMD4<Float>>.stride)
        }
      }
      let pass = MTLRenderPassDescriptor()
      let attachment = pass.colorAttachments[0]!
      attachment.texture = drawable.texture
      attachment.loadAction = .clear
      attachment.storeAction = .store
      attachment.clearColor = MTLClearColorMake(0, 0, 0, 0)
      guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return false }
      command.label = "ASCEND orb frame"
      encoder.label = "1800 particle instances"
      encoder.setRenderPipelineState(resources.pipeline)
      encoder.setVertexBuffer(slot.buffer, offset: 0, index: 0)
      // Use the actual backing size (including rounding) for antialiasing.
      var viewport = SIMD4<Float>(Float(bounds.width), Float(bounds.height),
                                  Float(drawable.texture.width) / Float(bounds.width),
                                  Float(drawable.texture.height) / Float(bounds.height))
      var gray = ink
      encoder.setVertexBytes(&viewport, length: MemoryLayout<SIMD4<Float>>.stride, index: 1)
      encoder.setFragmentBytes(&viewport, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
      encoder.setFragmentBytes(&gray, length: MemoryLayout<Float>.stride, index: 1)
      encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count)
      encoder.endEncoding()
      command.addCompletedHandler { [available = slot.available] _ in available.signal() }
      submitted = true
      nextSlot = (nextSlot + 1) % slots.count
      command.commit()
      // Apple's transaction-presentation contract requires scheduling before
      // drawable.present(); this is NOT a wait for GPU completion.
      command.waitUntilScheduled()
      drawable.present()
      return true
    }
  }

  nonisolated private static let shader = """
  #include <metal_stdlib>
  using namespace metal;

  struct OrbVarying {
    float4 position [[position]];
    float2 local;
    float radius;
    float opacity;
  };

  vertex OrbVarying orbVertex(uint vertexID [[vertex_id]], uint instanceID [[instance_id]],
                              const device float4 *dots [[buffer(0)]],
                              constant float4 &viewport [[buffer(1)]]) {
    const float4 dot = dots[instanceID];
    const float2 corner = float2((vertexID & 1u) ? 1.0f : -1.0f,
                                 (vertexID & 2u) ? 1.0f : -1.0f);
    // Expand the quad by a backing pixel so the circle's antialiased edge
    // never gets clipped. AppKit and Metal NDC both have y increasing up.
    const float2 local = corner * (dot.z + 1.0f / viewport.zw);
    const float2 ndc = 2.0f * (dot.xy + local) / viewport.xy - 1.0f;
    OrbVarying out;
    out.position = float4(ndc, 0.0f, 1.0f);
    out.local = local;
    out.radius = dot.z;
    out.opacity = dot.w;
    return out;
  }

  fragment float4 orbFragment(OrbVarying in [[stage_in]],
                              constant float4 &viewport [[buffer(0)]],
                              constant float &ink [[buffer(1)]]) {
    const float2 pixel = 1.0f / viewport.zw;
    const float edge = length(pixel * 0.5f);
    const float distance = length(in.local);
    float coverage = 0.0f;
    if (distance + edge <= in.radius) {
      coverage = 1.0f;
    } else if (distance - edge < in.radius) {
      // Smooth subpixel integration for tiny particles. Interior fragments
      // take the fast path; only edge pixels need the extra samples.
      const float smoothing = min(pixel.x, pixel.y) * 0.25f;
      for (uint y = 0; y < 4; ++y) {
        for (uint x = 0; x < 4; ++x) {
          const float2 offset = (float2(float(x), float(y)) - 1.5f) * pixel * 0.25f;
          const float delta = in.radius - length(in.local + offset);
          coverage += saturate(delta / smoothing + 0.5f);
        }
      }
      coverage *= 0.0625f;
    }
    const float a = in.opacity * coverage;
    return float4(float3(ink * a), a);
  }
  """
}
