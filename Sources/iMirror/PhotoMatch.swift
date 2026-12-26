import CoreGraphics
import Foundation

// Compare the square, centre-cropped thumbnails in the Photos grid. The
// vertical offset of the rows changes continuously as the library scrolls.
struct PhotoMatch {
    struct Raster {
        let width: Int, height: Int
        let pixels: [UInt8]

        init(_ image: CGImage, width: Int, height: Int) {
            self.width = width
            self.height = height
            var buffer = [UInt8](repeating: 0, count: width * height * 4)
            buffer.withUnsafeMutableBytes { ptr in
                let ctx = CGContext(data: ptr.baseAddress, width: width, height: height,
                                    bitsPerComponent: 8, bytesPerRow: width * 4,
                                    space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
                ctx.interpolationQuality = .high
                ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            }
            pixels = buffer
        }

        func patch(x: Int, y: Int, side: Int) -> [UInt8] {
            var values = [UInt8]()
            values.reserveCapacity(16 * 16 * 3)
            for row in 0..<16 {
                for col in 0..<16 {
                    let i = ((y + (row * 2 + 1) * side / 32) * width + x + (col * 2 + 1) * side / 32) * 4
                    for c in 0..<3 { values.append(pixels[i+c]) }
                }
            }
            return values
        }
    }

    struct Sample {
        let rgb: [UInt8]
        let video: Bool

        init?(cached: Data, video: Bool) {
            guard cached.count == 16 * 16 * 3 else { return nil }
            rgb = Array(cached)
            self.video = video
        }

        init(_ image: CGImage, video: Bool = false) {
            let side = min(image.width, image.height)
            let rect = CGRect(x: (image.width-side)/2, y: (image.height-side)/2, width: side, height: side)
            let square = image.cropping(to: rect) ?? image
            rgb = Raster(square, width: 64, height: 64).patch(x: 0, y: 0, side: 64)
            self.video = video
        }
    }

    static func identify(frame: CGImage, point: CGPoint, images: [CGImage]) -> Int? {
        identify(frame: frame, point: point, samples: images.map { Sample($0) })
    }

    static func identify(frame: CGImage, point: CGPoint, samples: [Sample]) -> Int? {
        guard let grid = Grid(frame) else { return nil }
        return grid.identify(point, samples: samples)
    }

    // Indices belong to one immutable USB index. Edges describe actual
    // screen order, including skips, rather than consecutive filenames.
    struct Neighbours: Equatable {
        private var next = [Int: Int]()
        private var previous = [Int: Int]()

        struct Link: Codable {
            let from: String
            let to: String
            let gap: Int
        }

        func links(keys: [String]) -> [Link] {
            next.compactMap { a, b in
                guard keys.indices.contains(a), keys.indices.contains(b),
                      !keys[a].isEmpty, !keys[b].isEmpty else { return nil }
                return Link(from: keys[a], to: keys[b], gap: b - a)
            }
        }

        init() {}

        init(links: [Link], keys: [String]) {
            var positions = [String: Int]()
            for (i, key) in keys.enumerated() where !key.isEmpty {
                guard positions.updateValue(i, forKey: key) == nil else { return }
            }
            for link in links {
                guard let a = positions[link.from], let b = positions[link.to],
                      a != b, b - a == link.gap, next[a] == nil, previous[b] == nil else { continue }
                next[a] = b
                previous[b] = a
            }
        }

        mutating func resolve(_ visible: [Int?], matches: (Int, Int) -> Bool) -> [Int?] {
            let known = visible.indices.filter { visible[$0] != nil }
            guard !known.isEmpty, Set(visible.compactMap { $0 }).count == known.count else { return visible }
            var result = visible
            var conflict = false
            // Walk only from fresh observations. Backfilled cells never
            // teach new edges, even if the same frame recurs many times.
            for position in known {
                guard let origin = visible[position] else { continue }
                for step in [-1, 1] {
                    var file = origin
                    var i = position + step
                    while visible.indices.contains(i),
                          let candidate = step == 1 ? next[file] : previous[file] {
                        if let observed = result[i] {
                            if observed != candidate { conflict = true }
                            break
                        }
                        if result.contains(candidate) { conflict = true; break }
                        guard matches(i, candidate) else { break }
                        result[i] = candidate
                        file = candidate
                        i += step
                    }
                }
            }
            if conflict {
                self = Neighbours()
                result = visible
            }
            for i in known where i + 1 < visible.count {
                guard let a = visible[i], let b = visible[i+1], next[a] != b else { continue }
                next[a] = b
                previous[b] = a
            }
            return result
        }
    }

    // Coordinates are top-down in a three-column raster, including one pixel of gutter.
    struct Grid {
        let screen: Raster
        private(set) var phase: Int?
        let pitch = 65

        init?(_ frame: CGImage) {
            let height = Int((192 * Double(frame.height) / Double(frame.width)).rounded())
            guard height >= 64 else { return nil }
            screen = Raster(frame, width: 192, height: height)
            phase = Self.rowOffset(screen, pitch: pitch)
        }

        private static func rowOffset(_ screen: Raster, pitch: Int) -> Int? {
            let height = screen.height
            // Repeated row boundaries across columns locate the tile even when
            // the selected screenshot is mostly blank. Include the thin gutter.
            var edges = [Int](repeating: 0, count: height)
            for row in 1..<height {
                for col in stride(from: 1, to: 192, by: 3) {
                    let i = (row * 192 + col) * 4 + 1
                    edges[row] += min(40, abs(Int(screen.pixels[i]) - Int(screen.pixels[i - screen.width * 4])))
                }
            }
            var phase = 0, strongest = 0
            for offset in 0..<pitch {
                var score = 0
                for row in stride(from: offset, to: height-1, by: pitch) where row > height/9 && row < height*9/10 {
                    score += edges[row-1] + 2*edges[row] + edges[row+1]
                }
                if score > strongest { phase = offset; strongest = score }
            }
            return strongest > 3500 ? phase : nil
        }

        func rect(at point: CGPoint) -> CGRect? {
            guard let phase, (0..<1).contains(point.x), (0..<1).contains(point.y) else { return nil }
            let y = Int(point.y * CGFloat(screen.height))
            let top = y - (y - phase + pitch) % pitch
            guard top >= 0, top + 64 <= screen.height else { return nil }
            return CGRect(x: Int(point.x * 3) * 64, y: top, width: 64, height: 64)
        }

        func sameContent(as other: Grid) -> Bool {
            guard screen.height == other.screen.height else { return false }
            let stride = screen.width * 4
            let range = (screen.height / 12 * stride)..<((screen.height * 19 / 20) * stride)
            return screen.pixels[range].elementsEqual(other.screen.pixels[range])
        }

        // Repeated buttons inside screenshots can form a stronger edge than
        // the real gutter. Try other offsets only on badly aligned screens.
        mutating func align(samples: [Sample], memory: Neighbours = .init()) -> [Int: Int] {
            // Score each candidate against a copy. A rejected offset must
            // never teach the persistent map or invalidate real links.
            func score(_ grid: Grid, _ files: [Int: Int]) -> [Int: Int] {
                var trial = memory
                return grid.restore(files, samples: samples, memory: &trial)
            }
            var result = bindings(samples: samples)
            var best = result.count >= 4 ? result.count : score(self, result).count
            guard best < 4 else { return result }
            let initial = phase ?? 0
            // Cover the full 65-pixel period at 5-pixel intervals when
            // the initial edge was misleading. The patch search spans ±3.
            let offsets = phase == nil ? [0,10,20,30,40,50,60] : [-10,10,-20,20,30,-30,25,-25,15,-15,5,-5]
            for shift in offsets {
                if abs(shift) % 10 == 5 && best >= 4 { break }
                var candidate = self
                candidate.phase = (initial + shift + pitch) % pitch
                let files = candidate.bindings(samples: samples)
                let resolved = score(candidate, files)
                guard resolved.count >= 4, resolved.count > best else { continue }
                let ordered = resolved.sorted { $0.key < $1.key }.map(\.value)
                let neighbours = zip(ordered, ordered.dropFirst()).filter { (1...5).contains($1 - $0) }
                guard neighbours.count >= 3 else { continue }
                phase = candidate.phase
                result = files
                best = resolved.count
                if best >= 7 { break }
            }
            return result
        }

        static func uniqueBindings(_ cells: [Int: Int]) -> [Int: Int] {
            let counts = Dictionary(grouping: cells.keys, by: { cells[$0]! })
            return cells.filter { counts[$0.value]?.count == 1 }
        }

        // Each anchor pair constrains the intervening cells to a short
        // ordered subsequence. Allow hidden files, but bind a cell only
        // when every visually plausible sequence agrees on its file.
        static func bridge(first: Int, last: Int, count: Int,
                           matches: (Int, Int) -> Bool) -> [Int: Int] {
            guard (1...6).contains(count), (count+1...count+3).contains(last-first) else { return [:] }
            var choices = Array(repeating: Set<Int>(), count: count)
            var path = [Int]()
            func visit(_ next: Int) {
                let position = path.count
                if position == count {
                    for (i, index) in path.enumerated() { choices[i].insert(index) }
                    return
                }
                for index in next...(last - (count - position)) where matches(position, index) {
                    path.append(index)
                    visit(index + 1)
                    path.removeLast()
                }
            }
            visit(first + 1)
            var result = [Int: Int]()
            for (i, options) in choices.enumerated() where options.count == 1 { result[i] = options.first }
            return result
        }

        private func complete(_ anchors: [Int: Int], samples: [Sample]) -> [Int: Int] {
            var cells = anchors
            let keys = anchors.keys.sorted()
            for (a,b) in zip(keys, keys.dropFirst()) {
                guard let first = anchors[a], let last = anchors[b] else { continue }
                let count = ((b/3 - a/3) / pitch) * 3 + b%3 - a%3 - 1
                guard (1...6).contains(count), (count+1...count+3).contains(last-first),
                      distance(samples[first], [samples[last].rgb]) > 12 else { continue }
                let gap = (1...count).map { step -> Int in
                    let col = a%3 + step
                    return (a/3 + col/3 * pitch)*3 + col%3
                }
                let candidates = gap.map { key in
                    (max(0,key/3-4)...min(screen.height-64,key/3+4)).map {
                        screen.patch(x: key%3 * 64, y: $0, side: 64)
                    }
                }
                let resolved = Self.bridge(first: first, last: last, count: count) { i, index in
                    distance(samples[index], candidates[i]) < 15
                }
                for (i,index) in resolved where !cells.values.contains(index) {
                    cells[gap[i]] = index
                }
            }
            return cells
        }

        func bindings(samples: [Sample]) -> [Int: Int] {
            guard let phase else { return [:] }
            var cells = [Int: Int]()
            for top in stride(from: phase, through: screen.height - 64, by: pitch) {
                let y = CGFloat(top + 32) / CGFloat(screen.height)
                guard (0.11...0.91).contains(y) else { continue }
                for col in 0..<3 {
                    let point = CGPoint(x: CGFloat(col * 64 + 32) / 192, y: y)
                    cells[top * 3 + col] = identify(point, samples: samples)
                }
            }
            return complete(Self.uniqueBindings(cells), samples: samples)
        }

        func restore(_ files: [Int: Int], samples: [Sample], memory: inout Neighbours) -> [Int: Int] {
            guard let phase, !files.isEmpty else { return files }
            var keys = [Int]()
            for top in stride(from: phase, through: screen.height - 64, by: pitch) {
                let y = CGFloat(top + 32) / CGFloat(screen.height)
                guard (0.11...0.91).contains(y) else { continue }
                for col in 0..<3 { keys.append(top * 3 + col) }
            }
            let restored = memory.resolve(keys.map { files[$0] }) { position, index in
                guard samples.indices.contains(index) else { return false }
                let key = keys[position], top = key / 3
                let patches = (max(0, top-3)...min(screen.height-64, top+3)).map {
                    screen.patch(x: key % 3 * 64, y: $0, side: 64)
                }
                return distance(samples[index], patches) < 13
            }
            var result = files
            for (key, index) in zip(keys, restored) { result[key] = index }
            return result
        }

        func key(at point: CGPoint) -> Int? {
            guard let rect = rect(at: point), rect.insetBy(dx: 1, dy: 1).contains(
                CGPoint(x: point.x * 192, y: point.y * CGFloat(screen.height))) else { return nil }
            return Int(rect.minY) * 3 + Int(rect.minX) / 64
        }

        func identify(_ point: CGPoint, samples: [Sample]) -> Int? {
            guard (0..<1).contains(point.x), (0..<1).contains(point.y) else { return nil }
            let height = screen.height
            let x = Int(point.x * 192), y = Int(point.y * CGFloat(height))
            let left = x / 64 * 64
            guard (4...59).contains(x % 64) else { return nil }
            let tile = rect(at: point)
            let top = Int(tile?.minY ?? 0)
            let aligned = tile != nil
            let lo = aligned ? max(0,top-3) : max(0, y-59)
            let hi = aligned ? min(height-64,top+3) : min(height-64, y-4)
            guard lo <= hi else { return nil }
            let candidates = (lo...hi).map { screen.patch(x: left, y: $0, side: 64) }
            var best = 23.0, second = 23.0
            var result: Int?
            var close = [(Int, Double)]()
            for (index, sample) in samples.enumerated() {
                let score = distance(sample, candidates)
                if score < 18.25 { close.append((index, score)) }
                if score < best {
                    second = best
                    best = score
                    result = index
                } else if score < second { second = score }
            }
            guard best < 13, let result else { return nil }
            // A video ignores the timestamp band. Check if a neighbouring
            // tile matches that same video better before using this shortcut.
            if aligned, samples[result].video {
                for dx in [-64, 64] where (0...128).contains(left + dx) {
                    let other = (lo...hi).map { screen.patch(x: left + dx, y: $0, side: 64) }
                    if distance(samples[result], other) <= best + 0.5 { return nil }
                }
            }
            if second > best * 1.25 + 2 { return result }
            // Only resolve near-duplicates if two other distinct cells uniquely
            // support the same position in DCIM order. Albums can be reordered.
            let contenders = close.filter { $0.1 <= best * 1.25 + 2 }
            guard contenders.count <= 24 else { return nil }
            let mixed = contenders.contains { samples[$0.0].video != samples[result].video }
            var supported = [Int]()
            for (index, _) in contenders {
                let count = samples[index].video ? 13 * 16 * 3 : samples[index].rgb.count
                let rgb = samples[index].rgb
                let errors = candidates.map { patch -> Int in
                    var sum = 0
                    for j in 0..<count { sum += abs(Int(rgb[j]) - Int(patch[j])) }
                    return sum
                }
                guard let row = errors.indices.min(by: { errors[$0] < errors[$1] }) else { continue }
                var anchors = [[UInt8]]()
                var sides = Set<Int>()
                for delta in [-1,1,-2,2,-3,3,-4,4,-5,5] {
                    let cell = left / 64 + delta + 6
                    let top = lo + row + (cell / 3 - 2) * (aligned ? pitch : 64)
                    guard top >= 2, top + 66 <= height else { continue }
                    let options = (-2...2).map { screen.patch(x: cell % 3 * 64, y: top + $0, side: 64) }
                    // A hidden asset can shift DCIM by one. Never use the same
                    // visual neighbour twice or count it as its own evidence.
                    for skip in 0...(aligned ? 1 : 0) {
                        let nearbyIndex = index + delta + skip * delta.signum()
                        guard samples.indices.contains(nearbyIndex) else { continue }
                        let nearby = samples[nearbyIndex]
                        guard distance(nearby, options) < 12 else { continue }
                        let mean = nearby.rgb.reduce(0) { $0 + Int($1) } / nearby.rgb.count
                        guard nearby.rgb.reduce(0, { $0 + abs(Int($1) - mean) }) > 8 * nearby.rgb.count,
                              distance(nearby, anchors + [rgb]) > 15 else { continue }
                        anchors.append(nearby.rgb)
                        sides.insert(delta.signum())
                        break
                    }
                    if anchors.count >= 2 && (!mixed || sides.count == 2) { supported.append(index); break }
                }
            }
            return supported.count == 1 && supported.first == result ? result : nil
        }

    }

    // Test a dispersed subset first. Skip the duration badge for video.
    private static func distance(_ sample: Sample, _ candidates: [[UInt8]]) -> Double {
        var best = 23.0
        let count = sample.video ? 13 * 16 * 3 : 16 * 16 * 3
        sample.rgb.withUnsafeBufferPointer { rgb in
            for candidate in candidates {
                candidate.withUnsafeBufferPointer { patch in
                    var coarse = 0
                    for i in stride(from: 7, to: count, by: 19) {
                        coarse += abs(Int(rgb[i]) - Int(patch[i]))
                    }
                    guard coarse < 31 * ((count + 18) / 19) else { return }
                    var sum = 0
                    let limit = Int(best * Double(count))
                    for i in 0..<count {
                        sum += abs(Int(rgb[i]) - Int(patch[i]))
                        if sum >= limit { return }
                    }
                    best = Double(sum) / Double(count)
                }
            }
        }
        return best
    }
}
