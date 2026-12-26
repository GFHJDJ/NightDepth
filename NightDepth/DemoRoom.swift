#if targetEnvironment(simulator)
import CoreVideo
import simd

/// A made-up room for the simulator, measured the way the LiDAR Scanner would.
enum DemoRoom {
    static func makeFrame() -> DepthFrame? {
        let width = 320, height = 240
        let focal = SIMD2<Float>(0.72, 0.96)
        var buffer: CVPixelBuffer?
        let options = [
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()
        ] as [String: Any]
        CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_DepthFloat16,
                            options as CFDictionary, &buffer)
        guard let buffer else { return nil }

        // Measure a coarse grid, then blur it up to full size like the real scanner does.
        let columns = 128, rows = 96
        var coarse = [Float](repeating: 0, count: columns * rows)
        var random = SystemRandomNumberGenerator()
        for y in 0..<rows {
            for x in 0..<columns {
                let u = (Float(x) + 0.5) / Float(columns) - 0.5
                let v = (Float(y) + 0.5) / Float(rows) - 0.5
                let distance = trace(SIMD3(-v / focal.y, u / focal.x, 1))
                coarse[y * columns + x] = distance * (1 + Float.random(in: -0.004...0.004, using: &random))
            }
        }

        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        for y in 0..<height {
            let row = (base + y * rowBytes).assumingMemoryBound(to: Float16.self)
            for x in 0..<width {
                let cx = min(max((Float(x) + 0.5) / Float(width) * Float(columns) - 0.5, 0), Float(columns - 1))
                let cy = min(max((Float(y) + 0.5) / Float(height) * Float(rows) - 0.5, 0), Float(rows - 1))
                let x0 = Int(cx), y0 = Int(cy)
                let x1 = min(x0 + 1, columns - 1), y1 = min(y0 + 1, rows - 1)
                let fx = cx - Float(x0), fy = cy - Float(y0)
                let top = coarse[y0 * columns + x0] * (1 - fx) + coarse[y0 * columns + x1] * fx
                let bottom = coarse[y1 * columns + x0] * (1 - fx) + coarse[y1 * columns + x1] * fx
                row[x] = Float16(top * (1 - fy) + bottom * fy)
            }
        }
        return DepthFrame(depth: buffer, video: nil, focal: focal, center: SIMD2(0.5, 0.5),
                          centerDistance: 3.1, nearestDistance: 1.7)
    }

    /// Distance along one ray. X points right, y down, and z away from the phone.
    private static func trace(_ ray: SIMD3<Float>) -> Float {
        var nearest: Float = 1000

        func wall(_ position: Float, _ axis: Int) {
            let t = position / ray[axis]
            if t > 0 { nearest = min(nearest, t) }
        }
        func box(_ a: SIMD3<Float>, _ b: SIMD3<Float>) {
            let p = a / ray, q = b / ray
            let enter = simd_reduce_max(simd_min(p, q)), leave = simd_reduce_min(simd_max(p, q))
            if enter > 0, enter <= leave { nearest = min(nearest, enter) }
        }
        func ball(_ center: SIMD3<Float>, _ radius: SIMD3<Float>) {
            let p = -center / radius, q = ray / radius
            let a = simd_dot(q, q), b = simd_dot(p, q), c = simd_dot(p, p) - 1
            let root = b * b - a * c
            if root > 0 {
                let t = (-b - root.squareRoot()) / a
                if t > 0 { nearest = min(nearest, t) }
            }
        }
        func limb(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ radius: Float) {
            for i in 0...16 {
                ball(a + (b - a) * (Float(i) / 16), SIMD3(repeating: radius))
            }
        }

        wall(1.35, 1); wall(-1.15, 1); wall(-1.7, 0); wall(1.9, 0); wall(4.6, 2)
        // Sofa and cushion
        box(SIMD3(-1.7, 0.75, 2.7), SIMD3(-0.75, 1.35, 4.3))
        box(SIMD3(-1.7, 0.3, 2.7), SIMD3(-1.45, 1.35, 4.3))
        ball(SIMD3(-1.1, 0.62, 3.2), SIMD3(0.2, 0.18, 0.2))
        // Table and vase
        box(SIMD3(-0.45, 0.82, 1.75), SIMD3(0.45, 0.88, 2.35))
        for x: Float in [-0.42, 0.37] {
            for z: Float in [1.78, 2.27] { box(SIMD3(x, 0.88, z), SIMD3(x + 0.05, 1.35, z + 0.05)) }
        }
        ball(SIMD3(-0.18, 0.70, 2.0), SIMD3(0.09, 0.13, 0.09))
        limb(SIMD3(-0.18, 0.6, 2.0), SIMD3(-0.18, 0.5, 2.0), 0.035)
        // Person
        let x: Float = 0.12, z: Float = 3.2
        ball(SIMD3(x, -0.32, z), SIMD3(0.1, 0.135, 0.12))
        limb(SIMD3(x, -0.2, z), SIMD3(x, -0.1, z), 0.055)
        ball(SIMD3(x, 0.18, z), SIMD3(0.21, 0.33, 0.13))
        limb(SIMD3(x - 0.14, -0.02, z), SIMD3(x + 0.14, -0.02, z), 0.075)
        limb(SIMD3(x - 0.2, 0, z), SIMD3(x - 0.3, 0.28, z - 0.03), 0.052)
        limb(SIMD3(x - 0.3, 0.28, z - 0.03), SIMD3(x - 0.2, 0.5, z - 0.2), 0.045)
        limb(SIMD3(x + 0.2, 0, z), SIMD3(x + 0.27, 0.3, z), 0.052)
        limb(SIMD3(x + 0.27, 0.3, z), SIMD3(x + 0.27, 0.55, z - 0.08), 0.045)
        limb(SIMD3(x - 0.1, 0.45, z), SIMD3(x - 0.13, 1.28, z), 0.085)
        limb(SIMD3(x + 0.1, 0.45, z), SIMD3(x + 0.13, 1.28, z), 0.085)
        return nearest
    }
}
#endif
