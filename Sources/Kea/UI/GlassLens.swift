import AppKit
import KeaCore
import Metal
import QuartzCore
import WebKit

/// The glass an agent works with: a clear drop over the page that bends what is under it.
///
/// Apple's own glass was tried first. Over a website it turns cloudy when it thinks it should, and then hides the words
/// of the very button it sits on. This one is drawn by Kea from a live picture of the page under it, so it is always
/// clear. It lies on the page like a part of it and moves with it.
final class GlassLens: NSView {
    /// What is drawn, in the page's own points from its top left.
    struct Drop: Equatable {
        var box = CGRect.zero
        var radius = 25.0
        /// 0 nothing, 1 all there.
        var strength = 0.0
        /// How far it floats over the page: a longer shadow.
        var height = 26.0
        /// How much of the ring round it is closed, 0…1.
        var ring = 0.0
        var ringStrength = 0.0
        /// A soft blue light crossing it, 0…1. Under 0: none.
        var scan = -1.0
        /// The wave after a press: where, and how far along it is, 0…1. 1 or more: none.
        var wave = CGPoint.zero
        var waveTime = 1.0

        var shows: Bool { strength > 0.01 || waveTime < 1 }

        /// The part of the page that can be seen in the glass or the wave.
        var reach: CGRect {
            var all = strength > 0.01 ? box.insetBy(dx: -30, dy: -30) : .null
            if waveTime < 1 { all = all.union(CGRect(x: wave.x, y: wave.y, width: 0, height: 0).insetBy(dx: -GlassLens.waveReach, dy: -GlassLens.waveReach)) }
            return all
        }
    }

    static let waveReach = 300.0

    private let metal = CAMetalLayer()
    private var picture: (texture: MTLTexture, part: CGRect)?
    private var asking = false
    /// Goes up when the pictures so far are done with: one that is still being made then is thrown away.
    private var round = 0
    private var lastAsk = 0.0
    private var lastTook = 0.0
    private var drawn = Drop()
    private var pictureNew = false
    /// For tests: how long a picture of the page takes, and how many there were.
    private(set) var stats = (pictures: 0, slowest: 0.0, frames: 0, waited: 0.0)

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        metal.device = GlassShader.device
        metal.pixelFormat = .bgra8Unorm
        metal.colorspace = GlassShader.colours
        metal.isOpaque = false
        metal.framebufferOnly = true
        metal.maximumDrawableCount = 2
        metal.allowsNextDrawableTimeout = true
        metal.actions = ["bounds": NSNull(), "position": NSNull(), "contents": NSNull(), "hidden": NSNull()]
        layer?.addSublayer(metal)
        GlassShader.prepare()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    /// Never in the way of a click.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        metal.frame = bounds
        CATransaction.commit()
    }

    /// Lets go of the picture and the drawing surface: nothing is kept while no agent works.
    func rest() {
        picture = nil
        round += 1
        drawn = Drop()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        metal.isHidden = true
        metal.drawableSize = CGSize(width: 1, height: 1)
        CATransaction.commit()
    }

    /// Another page is under the glass now.
    func forget() { picture = nil; round += 1 }

    func draw(_ drop: Drop, over web: WKWebView?, now: Double) {
        guard drop.shows else {
            if !metal.isHidden { rest() }
            return
        }
        if let web { look(at: web, for: drop, now: now) }
        guard drop != drawn || pictureNew, let ready = GlassShader.ready, window?.occlusionState.contains(.visible) == true || GlassShader.testing else { return }
        let scale = window?.backingScaleFactor ?? 2
        let size = CGSize(width: max(1, (bounds.width * scale).rounded()), height: max(1, (bounds.height * scale).rounded()))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if metal.drawableSize != size { metal.drawableSize = size; metal.contentsScale = scale }
        if metal.isHidden { metal.isHidden = false }
        CATransaction.commit()
        let before = CACurrentMediaTime()
        let next = metal.nextDrawable()
        stats.waited = max(stats.waited, CACurrentMediaTime() - before)
        guard let drawable = next, let commands = ready.queue.makeCommandBuffer() else { return }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        // Only the part with something in it is worked out. The shadow reaches further than the glass.
        let part = drop.reach.insetBy(dx: -34, dy: -44).intersection(bounds)
        if !part.isNull, part.width >= 1, part.height >= 1 {
            let x = Int((part.minX * scale).rounded(.down)), y = Int((part.minY * scale).rounded(.down))
            encoder.setScissorRect(MTLScissorRect(x: x, y: y, width: max(1, min(Int(size.width) - x, Int((part.width * scale).rounded(.up)))),
                                                  height: max(1, min(Int(size.height) - y, Int((part.height * scale).rounded(.up))))))
            var say = GlassShader.Say(drop, scale: scale, picture: picture?.part)
            encoder.setRenderPipelineState(ready.pipeline)
            encoder.setFragmentBytes(&say, length: MemoryLayout<GlassShader.Say>.stride, index: 0)
            encoder.setFragmentTexture(picture?.texture ?? ready.blank, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        encoder.endEncoding()
        commands.present(drawable)
        commands.commit()
        drawn = drop
        pictureNew = false
        stats.frames += 1
    }

    /// Takes a fresh picture of the page around the glass, one at a time, and no more often than the page keeps up with.
    private func look(at web: WKWebView, for drop: Drop, now: Double) {
        guard !asking, now - lastAsk > min(max(1.0 / 30, lastTook * 2.5), 0.2) else { return }
        // A little more than it needs: the glass moves on while the picture is made.
        let part = drop.reach.insetBy(dx: -60, dy: -60).intersection(web.bounds).integral
        guard !part.isNull, part.width > 2, part.height > 2 else { return }
        asking = true
        lastAsk = now
        let mine = round
        let config = WKSnapshotConfiguration()
        config.rect = web.isFlipped ? part : CGRect(x: part.minX, y: web.bounds.height - part.maxY, width: part.width, height: part.height)
        config.afterScreenUpdates = false
        web.takeSnapshot(with: config) { [weak self] image, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let took = CACurrentMediaTime() - now
                self.lastTook = took
                self.stats.pictures += 1
                self.stats.slowest = max(self.stats.slowest, took)
                guard let picture = image?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { self.asking = false; return }
                Task.detached(priority: .userInitiated) {
                    let texture = GlassShader.texture(picture)
                    await MainActor.run {
                        self.asking = false
                        guard let texture, self.round == mine else { return }
                        self.picture = (texture, part)
                        self.pictureNew = true
                    }
                }
            }
        }
    }
}

/// The glass's own small drawing program. It is made on the Mac it runs on, once.
enum GlassShader {
    struct Ready: @unchecked Sendable {
        let pipeline: MTLRenderPipelineState
        let queue: MTLCommandQueue
        let blank: MTLTexture
    }

    nonisolated static let device = MTLCreateSystemDefaultDevice()
    nonisolated static let colours = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
    @MainActor private(set) static var ready: Ready?
    @MainActor private static var begun = false
    @MainActor static let testing = ProcessInfo.processInfo.environment["KEA_UI_TEST"] == "1"

    @MainActor static func prepare() {
        guard !begun, let device else { return }
        begun = true
        Task.detached(priority: .userInitiated) {
            guard let made = make(device) else { return }
            await MainActor.run { ready = made }
        }
    }

    private nonisolated static func make(_ device: MTLDevice) -> Ready? {
        do {
            let library = try device.makeLibrary(source: source, options: nil)
            let plan = MTLRenderPipelineDescriptor()
            plan.vertexFunction = library.makeFunction(name: "glassCorners")
            plan.fragmentFunction = library.makeFunction(name: "glassPixel")
            plan.colorAttachments[0].pixelFormat = .bgra8Unorm
            let pipeline = try device.makeRenderPipelineState(descriptor: plan)
            let one = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 1, height: 1, mipmapped: false)
            guard let queue = device.makeCommandQueue(), let blank = device.makeTexture(descriptor: one) else { return nil }
            var clear: UInt32 = 0
            blank.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &clear, bytesPerRow: 4)
            return Ready(pipeline: pipeline, queue: queue, blank: blank)
        } catch {
            NSLog("Kea: the glass could not be made: \(error)")
            return nil
        }
    }

    nonisolated static func texture(_ image: CGImage) -> MTLTexture? {
        let w = image.width, h = image.height
        guard let device, w > 0, h > 0, w <= 8192, h <= 8192,
              let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: colours,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
              let bytes = context.data else { return nil }
        context.setBlendMode(.copy)
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let plan = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        guard let texture = device.makeTexture(descriptor: plan) else { return nil }
        texture.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: bytes, bytesPerRow: w * 4)
        return texture
    }

    /// What the program is told for one picture. The same order and sizes as `Say` in the source below.
    struct Say {
        var box: SIMD4<Float>
        var part: SIMD4<Float>
        var wave: SIMD4<Float>
        var a: SIMD4<Float>
        var b: SIMD4<Float>

        init(_ drop: GlassLens.Drop, scale: CGFloat, picture: CGRect?) {
            box = SIMD4(Float(drop.box.midX), Float(drop.box.midY), Float(drop.box.width / 2), Float(drop.box.height / 2))
            let p = picture ?? .zero
            part = SIMD4(Float(p.minX), Float(p.minY), Float(p.width), Float(p.height))
            wave = SIMD4(Float(drop.wave.x), Float(drop.wave.y), Float(drop.waveTime), picture == nil ? 0 : 1)
            a = SIMD4(Float(scale), Float(drop.radius), Float(drop.strength), Float(drop.height))
            b = SIMD4(Float(drop.ring), Float(drop.ringStrength), Float(drop.scan), 0)
        }
    }

    private nonisolated static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct Say { float4 box; float4 part; float4 wave; float4 a; float4 b; };

    vertex float4 glassCorners(uint i [[vertex_id]]) {
        return float4(i == 1 ? 3.0 : -1.0, i == 2 ? 3.0 : -1.0, 0.0, 1.0);
    }

    // How far p is from the edge of a box with round corners. Inside is under 0.
    static float edge(float2 p, float2 half_, float r) {
        float2 q = abs(p) - half_ + r;
        return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
    }

    static float2 outward(float2 p, float2 half_, float r) {
        float2 e = float2(0.5, 0.0);
        float2 g = float2(edge(p + e.xy, half_, r) - edge(p - e.xy, half_, r), edge(p + e.yx, half_, r) - edge(p - e.yx, half_, r));
        float l = length(g);
        return l > 0.0001 ? g / l : float2(0.0);
    }

    static float4 page(texture2d<float> t, float2 p, float4 part) {
        constexpr sampler s(filter::linear, address::clamp_to_edge);
        return t.sample(s, (p - part.xy) / max(part.zw, float2(1.0)));
    }

    // 1 where there is a picture of the page, 0 where there is none.
    static float known(float2 p, float4 part) {
        float2 a = step(part.xy, p) * step(p, part.xy + part.zw);
        return a.x * a.y;
    }

    static float4 over(float4 top, float4 under) { return top + under * (1.0 - top.a); }

    fragment float4 glassPixel(float4 at [[position]], constant Say &say [[buffer(0)]], texture2d<float> t [[texture(0)]]) {
        float scale = say.a.x, strength = say.a.z, height = say.a.w;
        float2 here = at.xy / scale;
        float2 mid = say.box.xy, half_ = max(say.box.zw, float2(1.0));
        float r = min(say.a.y, min(half_.x, half_.y));
        float4 out = float4(0.0);
        float has = say.wave.w;

        // The wave from where it pressed: a ring that bends the page as it runs out.
        float w = say.wave.z;
        if (w < 1.0) {
            float e = 1.0 - pow(1.0 - w, 2.2), reach = 20.0 + e * 270.0, band = 16.0 + e * 26.0, left = 1.0 - w;
            float2 v = here - say.wave.xy;
            float d = length(v), u = (reach - d) / band;
            if (u > 0.0 && u < 1.0 && d > 0.5) {
                float hill = sin(u * M_PI_F), slope = cos(u * M_PI_F);
                float2 dir = v / d, from = here - dir * slope * 7.0 * left;
                float a = hill * min(1.0, left * 1.6) * known(from, say.part) * has;
                float3 c = page(t, from, say.part).rgb + 0.10 * hill * left * (slope > 0.0 ? 1.0 : -0.5);
                out = float4(saturate(c) * a, a);
            }
        }

        if (strength > 0.01) {
            float2 p = here - mid;
            float d = edge(p, half_, r);

            // Its shadow on the page, softer and further down the higher it floats.
            float blur = 9.0 + height * 0.45;
            float s = edge(p - float2(0.0, 3.0 + height * 0.28), half_, r);
            float shade = 0.26 * (1.0 - smoothstep(-blur, blur, s)) * smoothstep(-1.0, 1.0, d);
            out = over(float4(0.0, 0.0, 0.0, shade * strength), out);

            float in_ = saturate(0.5 - d * scale);
            if (in_ > 0.0) {
                float2 n = outward(p, half_, r);
                float room = min(1.0, half_.y / 32.0);
                float rim = min(11.0, min(half_.x, half_.y) * 0.6);
                float k = saturate(1.0 + d / rim);
                // The middle is a little closer. The rim shows what lies just outside it, squeezed in.
                float grow = 1.0 + clamp(15.0 / (half_.x * 2.0), 0.012, 0.2) * (1.0 - k * k);
                float bend = 17.0 * room * k * k;
                float2 base = mid + p / grow;
                float2 g = base + n * bend;
                float split = 1.1 * k * k;
                float3 c = float3(page(t, g + n * split, say.part).r, page(t, g, say.part).g, page(t, g - n * split, say.part).b);
                float a = known(g, say.part) * has;
                // Light from the top left, and a little back from the other side.
                float facing = dot(n, normalize(float2(-0.55, -0.83)));
                float line = 1.0 - smoothstep(0.0, 1.5, abs(d + 0.9));
                float shine = line * (0.30 + 0.62 * pow(saturate(facing), 1.6) + 0.34 * pow(saturate(-facing), 2.0));
                float sheen = 0.07 * saturate(1.0 - (p.y + half_.y) / (half_.y * 1.3)) + 0.10 * k * k * saturate(facing);
                c = mix(c, float3(1.0), sheen);
                c *= 1.0 - 0.10 * k * k * saturate(-facing);
                float4 body = float4(c * a, a);
                body = over(float4(float3(1.0) * sheen, sheen) * (1.0 - a), body);
                if (say.b.z >= 0.0) {
                    float x = mid.x - half_.x - 95.0 + say.b.z * (half_.x * 2.0 + 190.0);
                    float glow = 0.30 * exp(-pow((here.x - x) / 46.0, 2.0));
                    body = over(float4(float3(0.10, 0.48, 1.0) * glow, glow), body);
                }
                body = over(float4(float3(1.0) * shine, shine), body);
                out = over(body * in_ * strength, out);
            }
            // A hair of dark round it, so it shows on a white page.
            float hair = 0.16 * (1.0 - smoothstep(0.0, 0.9, abs(d - 0.45)));
            out = over(float4(0.02, 0.05, 0.12, 1.0) * hair * strength, out);

            // The blue ring that closes before the press.
            if (say.b.y > 0.01) {
                float band = saturate(1.6 - abs(d - 4.4) + 0.5 / scale);
                // How far round the edge this is, from the top middle, by length: it closes at one even speed.
                float2 m = float2(half_.x, half_.y), o = abs(p) - m;
                float all = 4.0 * (m.x + m.y), way;
                float2 q = clamp(p, -m, m);
                if (o.y > o.x) way = q.y < 0.0 ? (q.x >= 0.0 ? q.x : all + q.x) : m.x + 2.0 * m.y + (m.x - q.x);
                else way = q.x > 0.0 ? m.x + (q.y + m.y) : 3.0 * m.x + 2.0 * m.y + (m.y - q.y);
                float turn = way / all;
                float closed = say.b.x >= 1.0 ? 1.0 : saturate((say.b.x - turn) * 90.0);
                float a = saturate(band) * closed * say.b.y * strength;
                out = over(float4(float3(0.04, 0.46, 1.0) * a, a), out);
            }
        }
        return out;
    }
    """
}
