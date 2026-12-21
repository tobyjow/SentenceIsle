import UIKit

// IllustrationCache is injected by bench_media.sh directly from production.
private func requireValue<T>(_ value: T?) throws -> T {
    guard let value else { throw NSError(domain: "Missing benchmark input", code: 1) }
    return value
}

private func equal<T: Equatable>(_ lhs: T, _ rhs: T) {
    precondition(lhs == rhs, "Cache changed measured output")
}

@MainActor func measure() throws {
    let wanted = ["thursday", "abandon", "ability", "city", "conversation", "morning"]
    let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    let paths = wanted.map { directory.appendingPathComponent($0 + ".webp").path }
    let size = 512, row = 512 * 4
    let bitmap = try requireValue(CGContext(
        data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: row,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    let data = try requireValue(bitmap.data).assumingMemoryBound(to: UInt8.self)
    let rect = CGRect(x: 0, y: 0, width: size, height: size)
    var cache = IllustrationCache()
    let urls = Dictionary(uniqueKeysWithValues: paths.map { ($0, URL(fileURLWithPath: $0)) })
    func fromDisk(_ path: String) -> UIImage {
        UIImage(contentsOfFile: path)!
    }
    func reused(_ path: String) -> UIImage {
        cache.image(at: urls[path]!)!
    }
    func sample(_ iterations: Int, draw: Bool, load: (String) -> UIImage) -> (Double, Int) {
        let start = DispatchTime.now().uptimeNanoseconds
        var sampleChecksum = 0
        for _ in 0..<iterations {
            for path in paths {
                autoreleasepool {
                    let image = load(path)
                    if draw {
                        bitmap.clear(rect)
                        bitmap.draw(image.cgImage!, in: rect)
                        for (x, y) in [(128, 128), (256, 256), (384, 384)] {
                            let address = y * row + x * 4
                            for component in 0..<4 {
                                sampleChecksum &+= Int(data[address + component])
                            }
                        }
                    } else {
                        sampleChecksum &+= Int(image.size.width + image.size.height)
                    }
                }
            }
        }
        return (Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6, sampleChecksum)
    }
    func median(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }

    for draw in [false, true] {
        let repeats = draw ? 40 : 100
        cache = IllustrationCache()
        let cold = sample(1, draw: draw, load: reused)
        let baselineCold = sample(1, draw: draw, load: fromDisk)
        equal(cold.1, baselineCold.1)
        var baseline = [Double](), warm = [Double]()
        for round in 0..<7 {
            let b: (Double, Int), a: (Double, Int)
            if round % 2 == 0 {
                b = sample(repeats, draw: draw, load: fromDisk)
                a = sample(repeats, draw: draw, load: reused)
            } else {
                a = sample(repeats, draw: draw, load: reused)
                b = sample(repeats, draw: draw, load: fromDisk)
            }
            equal(b.1, a.1)
            baseline.append(b.0); warm.append(a.0)
        }
        print("UIKIT_MEDIA_BENCH draw=\(draw) loads=\(repeats * paths.count) baseline_ms=\(baseline) warm_ms=\(warm) baseline_median=\(median(baseline)) warm_median=\(median(warm)) speedup=\(median(baseline) / median(warm)) six_miss_ms=\(cold.0) six_uncached_ms=\(baselineCold.0) six_checksum=\(cold.1)")
    }
}

try MainActor.assumeIsolated { try measure() }
