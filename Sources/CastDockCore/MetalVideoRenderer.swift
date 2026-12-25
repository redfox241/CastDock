import CoreVideo
import Foundation
import Metal
import MetalKit
import simd

/// A single textured quad vertex in normalized device coordinates plus texture
/// coordinates (metal `float2 position; float2 texCoord;` memory layout).
public struct MetalVideoVertex: Equatable, Sendable {
    public var position: SIMD2<Float>
    public var texCoord: SIMD2<Float>

    public init(position: SIMD2<Float>, texCoord: SIMD2<Float>) {
        self.position = position
        self.texCoord = texCoord
    }
}

public enum MetalVideoMath {
    /// Computes aspect-fit quad vertices for a video texture inside a viewport.
    /// Triangle-strip order: top-left, bottom-left, top-right, bottom-right.
    public static func aspectFitVertices(videoSize: CGSize, viewSize: CGSize) -> [MetalVideoVertex] {
        guard videoSize.width > 0, videoSize.height > 0,
              viewSize.width > 0, viewSize.height > 0
        else {
            return [
                MetalVideoVertex(position: [-1, 1], texCoord: [0, 0]),
                MetalVideoVertex(position: [-1, -1], texCoord: [0, 1]),
                MetalVideoVertex(position: [1, 1], texCoord: [1, 0]),
                MetalVideoVertex(position: [1, -1], texCoord: [1, 1]),
            ]
        }
        let videoAspect = videoSize.width / videoSize.height
        let viewAspect = viewSize.width / viewSize.height
        let xScale = Float(min(1.0, videoAspect / viewAspect))
        let yScale = Float(min(1.0, viewAspect / videoAspect))
        return [
            MetalVideoVertex(position: [-xScale, yScale], texCoord: [0, 0]),
            MetalVideoVertex(position: [-xScale, -yScale], texCoord: [0, 1]),
            MetalVideoVertex(position: [xScale, yScale], texCoord: [1, 0]),
            MetalVideoVertex(position: [xScale, -yScale], texCoord: [1, 1]),
        ]
    }
}

/// Retains CoreVideo-backed Metal textures until the GPU command buffer that
/// sampled them has completed.
private final class MetalTextureRetainer: @unchecked Sendable {
    private let textures: [CVMetalTexture]

    init(_ textures: [CVMetalTexture]) {
        self.textures = textures
    }

    func keepAlive() {
        _ = textures
    }
}

/// Native Metal renderer for decoded VideoToolbox pixel buffers.
///
/// Supports NV12 (`420v` video range, `420f` full range) and BGRA pixel buffers,
/// zero-copy via `CVMetalTextureCache`, aspect-fit letterboxing, and retaining
/// `CVMetalTexture` wrappers until the GPU command buffer completes.
@MainActor
public final class MetalVideoRenderer: NSObject, MTKViewDelegate {
    public let device: MTLDevice
    public let commandQueue: MTLCommandQueue
    public private(set) var lastPixelFormat: OSType?
    public private(set) var renderedFrameCount: Int = 0

    /// Optional callback for diagnostics/tests after a frame is submitted.
    public var onFrameSubmitted: (@MainActor () -> Void)?

    private let textureCache: CVMetalTextureCache
    private let nv12Pipeline: MTLRenderPipelineState
    private let bgraPipeline: MTLRenderPipelineState
    private weak var view: MTKView?
    private var latestPixelBuffer: CVPixelBuffer?

    public init?(device: MTLDevice? = nil) {
        guard let device = device ?? MTLCreateSystemDefaultDevice() else { return nil }
        guard let queue = device.makeCommandQueue() else { return nil }
        guard let library = try? device.makeLibrary(source: Self.shaderSource, options: nil) else {
            return nil
        }
        guard let vertexFunction = library.makeFunction(name: "video_vertex"),
              let nv12Function = library.makeFunction(name: "video_fragment_nv12"),
              let bgraFunction = library.makeFunction(name: "video_fragment_bgra")
        else {
            return nil
        }

        func makePipeline(fragment: MTLFunction) -> MTLRenderPipelineState? {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = vertexFunction
            descriptor.fragmentFunction = fragment
            descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
            return try? device.makeRenderPipelineState(descriptor: descriptor)
        }
        guard let nv12Pipeline = makePipeline(fragment: nv12Function),
              let bgraPipeline = makePipeline(fragment: bgraFunction)
        else {
            return nil
        }

        var cache: CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache) == kCVReturnSuccess,
              let cache
        else {
            return nil
        }

        self.device = device
        self.commandQueue = queue
        self.textureCache = cache
        self.nv12Pipeline = nv12Pipeline
        self.bgraPipeline = bgraPipeline
        super.init()
    }

    /// Configures an `MTKView` to draw through this renderer. The view is paused
    /// and redraws on demand when new frames arrive.
    public func attach(to view: MTKView) {
        self.view = view
        view.device = device
        view.delegate = self
        view.colorPixelFormat = .bgra8Unorm
        view.framebufferOnly = true
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        view.autoResizeDrawable = true
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        view.setNeedsDisplay(view.bounds)
    }

    /// Stores the latest decoded frame (main actor) and schedules a redraw.
    public func enqueue(_ pixelBuffer: CVPixelBuffer) {
        latestPixelBuffer = pixelBuffer
        view?.setNeedsDisplay(view?.bounds ?? .zero)
    }

    public func clear() {
        latestPixelBuffer = nil
        view?.setNeedsDisplay(view?.bounds ?? .zero)
    }

    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        view.setNeedsDisplay(view.bounds)
    }

    public func draw(in view: MTKView) {
        guard let renderPassDescriptor = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable,
              let commandBuffer = commandQueue.makeCommandBuffer()
        else {
            return
        }
        let viewSize = view.drawableSize.width > 0 && view.drawableSize.height > 0
            ? view.drawableSize
            : view.bounds.size
        _ = encode(
            pixelBuffer: latestPixelBuffer,
            into: renderPassDescriptor,
            commandBuffer: commandBuffer,
            viewSize: viewSize
        )
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    /// Encodes one render pass into a caller-owned command buffer. Exposed so
    /// tests and future capture/export paths can render into an offscreen
    /// texture without an `MTKView`.
    @discardableResult
    public func encode(
        pixelBuffer: CVPixelBuffer?,
        into renderPassDescriptor: MTLRenderPassDescriptor,
        commandBuffer: MTLCommandBuffer,
        viewSize: CGSize
    ) -> Bool {
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: renderPassDescriptor) else {
            return false
        }

        var vertices = MetalVideoMath.aspectFitVertices(
            videoSize: pixelBuffer.map { CGSize(width: CVPixelBufferGetWidth($0), height: CVPixelBufferGetHeight($0)) } ?? .zero,
            viewSize: viewSize
        )

        if let pixelBuffer, let textures = makeTextures(for: pixelBuffer) {
            let retainer = MetalTextureRetainer(textures.cvTextures)
            commandBuffer.addCompletedHandler { @Sendable _ in
                retainer.keepAlive()
            }
            encoder.setRenderPipelineState(textures.isNV12 ? nv12Pipeline : bgraPipeline)
            encoder.setVertexBytes(
                &vertices,
                length: MemoryLayout<MetalVideoVertex>.stride * vertices.count,
                index: 0
            )
            encoder.setFragmentTexture(textures.primary, index: 0)
            if textures.isNV12, let chroma = textures.secondary {
                encoder.setFragmentTexture(chroma, index: 1)
                var fullRange: Float = textures.isFullRange ? 1 : 0
                encoder.setFragmentBytes(&fullRange, length: MemoryLayout<Float>.size, index: 0)
            }
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: vertices.count)
            renderedFrameCount += 1
        } else {
            // No frame yet: still clear the render target to black.
        }

        encoder.endEncoding()
        onFrameSubmitted?()
        return true
    }

    private struct FrameTextures {
        var primary: MTLTexture
        var secondary: MTLTexture?
        var cvTextures: [CVMetalTexture]
        var isNV12: Bool
        var isFullRange: Bool
    }

    private func makeTextures(for pixelBuffer: CVPixelBuffer) -> FrameTextures? {
        let pixelFormat = CVPixelBufferGetPixelFormatType(pixelBuffer)
        if pixelFormat != lastPixelFormat {
            lastPixelFormat = pixelFormat
        }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)

        switch pixelFormat {
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
             kCVPixelFormatType_420YpCbCr8BiPlanarFullRange:
            var yRef: CVMetalTexture?
            var cbcrRef: CVMetalTexture?
            let yStatus = CVMetalTextureCacheCreateTextureFromImage(
                kCFAllocatorDefault,
                textureCache,
                pixelBuffer,
                nil,
                .r8Unorm,
                width,
                height,
                0,
                &yRef
            )
            let chromaWidth = CVPixelBufferGetWidthOfPlane(pixelBuffer, 1)
            let chromaHeight = CVPixelBufferGetHeightOfPlane(pixelBuffer, 1)
            let cbcrStatus = CVMetalTextureCacheCreateTextureFromImage(
                kCFAllocatorDefault,
                textureCache,
                pixelBuffer,
                nil,
                .rg8Unorm,
                chromaWidth,
                chromaHeight,
                1,
                &cbcrRef
            )
            guard yStatus == kCVReturnSuccess, cbcrStatus == kCVReturnSuccess,
                  let yRef, let cbcrRef,
                  let yTexture = CVMetalTextureGetTexture(yRef),
                  let cbcrTexture = CVMetalTextureGetTexture(cbcrRef)
            else {
                return nil
            }
            return FrameTextures(
                primary: yTexture,
                secondary: cbcrTexture,
                cvTextures: [yRef, cbcrRef],
                isNV12: true,
                isFullRange: pixelFormat == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            )

        case kCVPixelFormatType_32BGRA:
            var bgraRef: CVMetalTexture?
            let status = CVMetalTextureCacheCreateTextureFromImage(
                kCFAllocatorDefault,
                textureCache,
                pixelBuffer,
                nil,
                .bgra8Unorm,
                width,
                height,
                0,
                &bgraRef
            )
            guard status == kCVReturnSuccess, let bgraRef,
                  let texture = CVMetalTextureGetTexture(bgraRef)
            else {
                return nil
            }
            return FrameTextures(
                primary: texture,
                secondary: nil,
                cvTextures: [bgraRef],
                isNV12: false,
                isFullRange: true
            )

        default:
            return nil
        }
    }

    private static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct VertexIn {
        float2 position;
        float2 texCoord;
    };

    struct VertexOut {
        float4 position [[position]];
        float2 texCoord;
    };

    vertex VertexOut video_vertex(const device VertexIn *vertices [[buffer(0)]],
                                  uint vid [[vertex_id]]) {
        VertexOut out;
        out.position = float4(vertices[vid].position, 0.0, 1.0);
        out.texCoord = vertices[vid].texCoord;
        return out;
    }

    fragment float4 video_fragment_nv12(VertexOut in [[stage_in]],
                                        texture2d<float> luma [[texture(0)]],
                                        texture2d<float> chroma [[texture(1)]],
                                        constant float &fullRange [[buffer(0)]]) {
        constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
        float y = luma.sample(s, in.texCoord).r;
        float2 uv = chroma.sample(s, in.texCoord).rg;
        if (fullRange < 0.5) {
            y = (y * 255.0 - 16.0) / 219.0;
            uv = (uv * 255.0 - 128.0) / 224.0;
        } else {
            uv = uv - 0.5;
        }
        // BT.709 YCbCr -> RGB
        float r = y + 1.5748 * uv.y;
        float g = y - 0.1873 * uv.x - 0.4681 * uv.y;
        float b = y + 1.8556 * uv.x;
        return float4(saturate(float3(r, g, b)), 1.0);
    }

    fragment float4 video_fragment_bgra(VertexOut in [[stage_in]],
                                        texture2d<float> image [[texture(0)]]) {
        constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
        return image.sample(s, in.texCoord);
    }
    """
}
