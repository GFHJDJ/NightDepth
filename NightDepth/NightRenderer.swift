import CoreVideo
import MetalKit
import UIKit

enum VisionMode: Int, CaseIterable, Identifiable {
    case green, white, red, distance, lines

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .green: return "Green"
        case .white: return "White"
        case .red: return "Red"
        case .distance: return "Distance"
        case .lines: return "Lines"
        }
    }
}

/// Draws depth frames into a Metal view.
@MainActor
final class NightRenderer: NSObject, MTKViewDelegate {
    let view: MTKView
    var mode: VisionMode = .green
    var range: Float = 5
    var cameraMix: Float = 0

    /// Must match `Uniforms` in Shaders.swift.
    private struct Uniforms {
        var focal: SIMD2<Float>
        var center: SIMD2<Float>
        var texel: SIMD2<Float>
        var range: Float
        var time: Float
        var mode: Int32
        var cameraMix: Float
    }

    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let cleanPipeline: MTLRenderPipelineState
    private let nightPipeline: MTLRenderPipelineState
    private let textureCache: CVMetalTextureCache
    private let blackTexture: MTLTexture
    private var history: [MTLTexture] = []
    private var latest = 0
    private var frame: DepthFrame?
    private var frameIsNew = false
    private var hasPicture = false
    private var lumaTexture: CVMetalTexture?
    private let startTime = CACurrentMediaTime()

    init?(onError: (String) -> Void) {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            onError("This device can't run Metal graphics.")
            return nil
        }
        do {
            let library = try device.makeLibrary(source: shaderSource, options: nil)
            func pipeline(_ fragment: String, _ format: MTLPixelFormat) throws -> MTLRenderPipelineState {
                let descriptor = MTLRenderPipelineDescriptor()
                descriptor.vertexFunction = library.makeFunction(name: "fullscreen_vertex")
                descriptor.fragmentFunction = library.makeFunction(name: fragment)
                descriptor.colorAttachments[0].pixelFormat = format
                return try device.makeRenderPipelineState(descriptor: descriptor)
            }
            cleanPipeline = try pipeline("clean_fragment", .rg16Float)
            nightPipeline = try pipeline("night_fragment", .bgra8Unorm)
        } catch {
            onError("The graphics code didn't load. \(error.localizedDescription)")
            return nil
        }

        var cache: CVMetalTextureCache?
        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache)
        let blackDescriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r8Unorm, width: 1, height: 1, mipmapped: false)
        guard let cache, let black = device.makeTexture(descriptor: blackDescriptor) else {
            onError("There isn't enough graphics memory.")
            return nil
        }
        var zero: UInt8 = 0
        black.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &zero, bytesPerRow: 1)

        self.device = device
        self.queue = queue
        textureCache = cache
        blackTexture = black
        view = MTKView(frame: .zero, device: device)
        super.init()

        view.delegate = self
        view.colorPixelFormat = .bgra8Unorm
        view.clearColor = MTLClearColorMake(0, 0, 0, 1)
        // Draw once per LiDAR frame instead of on a timer.
        view.isPaused = true
        view.enableSetNeedsDisplay = false
    }

    func show(_ newFrame: DepthFrame) {
        frame = newFrame
        frameIsNew = true
        view.draw()
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard frame != nil,
              view.drawableSize.width > 0,
              let commands = queue.makeCommandBuffer() else { return }
        if frameIsNew {
            frameIsNew = false
            cleanDepth(commands)
        }
        if hasPicture, let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable {
            paint(commands, into: pass)
            commands.present(drawable)
        }
        commands.commit()
    }

    /// Renders the current picture at full quality for saving.
    func snapshot() -> UIImage? {
        let width = 1536, height = 2048
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .shared
        guard hasPicture,
              let target = device.makeTexture(descriptor: descriptor),
              let commands = queue.makeCommandBuffer() else { return nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        paint(commands, into: pass)
        commands.commit()
        commands.waitUntilCompleted()

        let info = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: space, bitmapInfo: info),
              let pixels = context.data else { return nil }
        target.getBytes(pixels, bytesPerRow: width * 4,
                        from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        return context.makeImage().map { UIImage(cgImage: $0) }
    }

    private func cleanDepth(_ commands: MTLCommandBuffer) {
        guard let frame, let raw = texture(from: frame.depth, format: .r16Float, plane: 0),
              let rawTexture = CVMetalTextureGetTexture(raw) else { return }
        prepareHistory(width: rawTexture.width, height: rawTexture.height)
        guard history.count == 2 else { return }

        let next = 1 - latest
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = history[next]
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.setRenderPipelineState(cleanPipeline)
        encoder.setFragmentTexture(rawTexture, index: 0)
        encoder.setFragmentTexture(history[latest], index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        latest = next
        hasPicture = true

        let luma = frame.video.flatMap { texture(from: $0, format: .r8Unorm, plane: 0) }
        lumaTexture = luma
        // The camera reuses these buffers, so hold them until the GPU is done.
        commands.addCompletedHandler { @Sendable _ in
            withExtendedLifetime((raw, luma, frame)) {}
        }
    }

    private func paint(_ commands: MTLCommandBuffer, into pass: MTLRenderPassDescriptor) {
        guard let frame, let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        let depth = history[latest]
        var uniforms = Uniforms(
            focal: frame.focal,
            center: frame.center,
            texel: SIMD2(1 / Float(depth.width), 1 / Float(depth.height)),
            range: range,
            time: Float((CACurrentMediaTime() - startTime).truncatingRemainder(dividingBy: 60)),
            mode: Int32(mode.rawValue),
            cameraMix: cameraMix
        )
        encoder.setRenderPipelineState(nightPipeline)
        encoder.setFragmentTexture(depth, index: 0)
        encoder.setFragmentTexture(lumaTexture.flatMap { CVMetalTextureGetTexture($0) } ?? blackTexture, index: 1)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }

    private func prepareHistory(width: Int, height: Int) {
        if let current = history.first, current.width == width, current.height == height { return }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rg16Float, width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .shared
        history = (0..<2).compactMap { _ in device.makeTexture(descriptor: descriptor) }
        latest = 0
        hasPicture = false
        // New textures hold leftover memory, so start from "nothing measured yet".
        let zeros = [UInt8](repeating: 0, count: width * height * 4)
        for texture in history {
            texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                            withBytes: zeros, bytesPerRow: width * 4)
        }
    }

    private func texture(from buffer: CVPixelBuffer, format: MTLPixelFormat, plane: Int) -> CVMetalTexture? {
        let planar = CVPixelBufferIsPlanar(buffer)
        let width = planar ? CVPixelBufferGetWidthOfPlane(buffer, plane) : CVPixelBufferGetWidth(buffer)
        let height = planar ? CVPixelBufferGetHeightOfPlane(buffer, plane) : CVPixelBufferGetHeight(buffer)
        var result: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault, textureCache, buffer, nil, format, width, height, plane, &result)
        return result
    }
}
