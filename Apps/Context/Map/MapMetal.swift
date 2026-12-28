import CoreGraphics
import Foundation
import IOSurface
import Metal

/// Draws the faint lines and dots of the network on the graphics chip: with
/// Core Graphics the 20,000 lines of a large vault take seconds. The few lines
/// of shader are compiled when the app runs, so nothing has to be packaged.
/// It draws a picture and hands it back; the screen has nothing to do with it.
final class MapMetal: @unchecked Sendable {
    /// Made at the first use, off the main thread. Nil without a chip for it.
    static let shared = MapMetal()

    /// A line with round ends, or a dot where both ends are the same.
    /// Laid out as in the shader.
    struct Stroke {
        var from: SIMD2<Float>, to: SIMD2<Float>
        /// Half its width, in points.
        var half: Float
        var alpha: Float
        var isDot: Float
        var unused: Float = 0
    }

    private let device: any MTLDevice
    private let queue: any MTLCommandQueue
    private let pipeline: any MTLRenderPipelineState

    private static let source = """
    #include <metal_stdlib>
    using namespace metal;
    struct Stroke { float2 from; float2 to; float half_width; float alpha; float is_dot; float unused; };
    struct Look { float2 size; float scale; float unused; float4 line; float4 dot; };
    struct Point { float4 position [[position]]; float2 at; float2 from [[flat]]; float2 to [[flat]]; float half_width [[flat]]; float4 color [[flat]]; };

    vertex Point stroke_vertex(uint corner [[vertex_id]], uint number [[instance_id]],
                               constant Stroke *strokes [[buffer(0)]], constant Look &look [[buffer(1)]]) {
        Stroke s = strokes[number];
        float2 way = s.to - s.from;
        float far = length(way);
        float2 along = far > 0.001 ? way / far : float2(1, 0), across = float2(-along.y, along.x);
        float room = s.half_width + 1;
        float2 at = (corner & 2 ? s.to + along * room : s.from - along * room) + across * (corner & 1 ? room : -room);
        Point p;
        p.position = float4(at.x / look.size.x * 2 - 1, 1 - at.y / look.size.y * 2, 0, 1);
        p.at = at; p.from = s.from; p.to = s.to; p.half_width = s.half_width;
        p.color = float4((s.is_dot > 0.5 ? look.dot : look.line).rgb, s.alpha);
        return p;
    }

    fragment float4 stroke_fragment(Point p [[stage_in]], constant Look &look [[buffer(1)]]) {
        float2 way = p.to - p.from, off = p.at - p.from;
        float t = saturate(dot(off, way) / max(dot(way, way), 0.0001));
        float cover = saturate(0.5 + (p.half_width - length(off - way * t)) * look.scale) * p.color.a;
        return float4(p.color.rgb * cover, cover);
    }
    """

    private struct Look {
        var size: SIMD2<Float>, scale: Float, unused: Float = 0
        var line: SIMD4<Float>, dot: SIMD4<Float>
    }

    private init?() {
        // The chip that saves power, where there are two.
        guard let device = MTLCopyAllDevices().first(where: \.isLowPower) ?? MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(), let library = try? device.makeLibrary(source: Self.source, options: nil) else { return nil }
        let plan = MTLRenderPipelineDescriptor()
        plan.vertexFunction = library.makeFunction(name: "stroke_vertex")
        plan.fragmentFunction = library.makeFunction(name: "stroke_fragment")
        guard let target = plan.colorAttachments[0] else { return nil }
        target.pixelFormat = .bgra8Unorm
        target.isBlendingEnabled = true
        (target.sourceRGBBlendFactor, target.destinationRGBBlendFactor) = (.one, .oneMinusSourceAlpha)
        (target.sourceAlphaBlendFactor, target.destinationAlphaBlendFactor) = (.one, .oneMinusSourceAlpha)
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: plan) else { return nil }
        (self.device, self.queue, self.pipeline) = (device, queue, pipeline)
    }

    /// Fills the image with the sky and the strokes on it, in their order.
    /// False when it couldn't, and then the image is as it was.
    func draw(_ strokes: [Stroke], into image: IOSurface, scale: Double, palette: MapPalette) -> Bool {
        let form = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: image.width, height: image.height, mipmapped: false)
        form.usage = .renderTarget
        form.storageMode = device.hasUnifiedMemory ? .shared : .managed
        let sky = palette.sky.parts
        let pass = MTLRenderPassDescriptor()
        guard !strokes.isEmpty, let texture = device.makeTexture(descriptor: form), let target = pass.colorAttachments[0],
              let list = device.makeBuffer(bytes: strokes, length: MemoryLayout<Stroke>.stride * strokes.count), let work = queue.makeCommandBuffer()
        else { return false }
        target.texture = texture
        (target.loadAction, target.storeAction) = (.clear, .store)
        target.clearColor = MTLClearColor(red: Double(sky.x), green: Double(sky.y), blue: Double(sky.z), alpha: 1)
        guard let pen = work.makeRenderCommandEncoder(descriptor: pass) else { return false }
        var look = Look(
            size: SIMD2(Float(image.width), Float(image.height)) / Float(scale), scale: Float(scale), line: palette.web.parts, dot: palette.dot.parts)
        pen.setRenderPipelineState(pipeline)
        pen.setVertexBuffer(list, offset: 0, index: 0)
        pen.setVertexBytes(&look, length: MemoryLayout<Look>.stride, index: 1)
        pen.setFragmentBytes(&look, length: MemoryLayout<Look>.stride, index: 1)
        pen.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: strokes.count)
        pen.endEncoding()
        if texture.storageMode == .managed, let copy = work.makeBlitCommandEncoder() {
            copy.synchronize(resource: texture)
            copy.endEncoding()
        }
        work.commit()
        work.waitUntilCompleted()
        guard work.status == .completed else { return false }
        texture.getBytes(image.baseAddress, bytesPerRow: image.bytesPerRow, from: MTLRegionMake2D(0, 0, image.width, image.height), mipmapLevel: 0)
        return true
    }
}

private extension CGColor {
    /// Red, green, blue and alpha.
    var parts: SIMD4<Float> {
        let parts = (components ?? []).map { Float($0) }
        return parts.count >= 4 ? SIMD4(parts[0], parts[1], parts[2], parts[3]) : SIMD4(0, 0, 0, 1)
    }
}
