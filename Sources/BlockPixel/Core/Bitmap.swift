import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// RGBA de 8 bits, sRGB, con alfa sin premultiplicar (como un PNG).
typealias Pixel = SIMD4<UInt8>

extension SIMD4 where Scalar == UInt8 {
    static let clear = Pixel(0, 0, 0, 0)
    static let white = Pixel(255, 255, 255, 255)
    static let black = Pixel(0, 0, 0, 255)

    /// Acepta #rgb, #rrggbb y #rrggbbaa, con o sin almohadilla.
    init?(hex: String) {
        var text = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("#") { text.removeFirst() }
        if text.count == 3 || text.count == 4 { text = text.map { "\($0)\($0)" }.joined() }
        if text.count == 6 { text += "ff" }
        guard text.count == 8, let value = UInt32(text, radix: 16) else { return nil }
        self.init(UInt8(value >> 24 & 255), UInt8(value >> 16 & 255), UInt8(value >> 8 & 255), UInt8(value & 255))
    }

    var hex: String {
        let rgb = String(format: "#%02x%02x%02x", x, y, z)
        return w == 255 ? rgb : rgb + String(format: "%02x", w)
    }

    var floats: SIMD4<Float> { SIMD4<Float>(self) / 255 }

    init(floats value: SIMD4<Float>) {
        self.init(clamping: SIMD4<Int32>((value.clamped(lowerBound: .zero, upperBound: .one) * 255).rounded(.toNearestOrAwayFromZero)))
    }

    /// Tono 0…360, saturación y valor 0…1.
    var hsv: (h: Double, s: Double, v: Double) {
        let r = Double(x) / 255, g = Double(y) / 255, b = Double(z) / 255
        let high = Swift.max(r, g, b), low = Swift.min(r, g, b), delta = high - low
        var h = 0.0
        if delta > 0 {
            if high == r { h = 60 * ((g - b) / delta).truncatingRemainder(dividingBy: 6) }
            else if high == g { h = 60 * ((b - r) / delta + 2) }
            else { h = 60 * ((r - g) / delta + 4) }
        }
        return (h < 0 ? h + 360 : h, high == 0 ? 0 : delta / high, high)
    }

    init(h: Double, s: Double, v: Double, alpha: UInt8 = 255) {
        var hue = h.truncatingRemainder(dividingBy: 360)
        if hue < 0 { hue += 360 }
        let c = v * s, m = v - c
        let k = c * (1 - abs((hue / 60).truncatingRemainder(dividingBy: 2) - 1))
        let rgb: (Double, Double, Double)
        switch Int(hue / 60) {
        case 0: rgb = (c, k, 0)
        case 1: rgb = (k, c, 0)
        case 2: rgb = (0, c, k)
        case 3: rgb = (0, k, c)
        case 4: rgb = (k, 0, c)
        default: rgb = (c, 0, k)
        }
        func byte(_ value: Double) -> UInt8 { UInt8(Swift.min(Swift.max(((value + m) * 255).rounded(), 0), 255)) }
        self.init(byte(rgb.0), byte(rgb.1), byte(rgb.2), alpha)
    }

    /// Brillo percibido.
    var luminance: UInt8 {
        let r = Double(x) * 0.3, g = Double(y) * 0.59, b = Double(z) * 0.11
        return UInt8(Swift.min(255, (r + g + b).rounded()))
    }

    /// Mayor diferencia entre canales; dos píxeles transparentes son iguales.
    func distance(to other: Pixel) -> Int {
        if w == 0, other.w == 0 { return 0 }
        var result = 0
        for i in 0..<4 { result = Swift.max(result, abs(Int(self[i]) - Int(other[i]))) }
        return result
    }
}

enum BlendMode: String, CaseIterable {
    case normal = "default"
    case setOpacity = "set_opacity"
    case color, multiply, add, darken, lighten, screen, overlay, difference
    case alphaMask = "alpha_mask"

    /// Mezcla `source` sobre `base` con alfa sin premultiplicar.
    func blend(_ base: Pixel, _ source: Pixel, opacity: Float = 1) -> Pixel {
        if self == .normal {
            if opacity >= 1, source.w == 255 { return source }
            if source.w == 0 { return base }
        }
        let b = base.floats, s = source.floats
        let alpha = s.w * opacity
        switch self {
        case .setOpacity:
            return Pixel(floats: SIMD4(s.x, s.y, s.z, alpha))
        case .alphaMask:
            var result = b
            result.w *= s.x * opacity
            return Pixel(floats: result)
        default:
            break
        }
        let outAlpha = alpha + b.w * (1 - alpha)
        if outAlpha <= 0 { return .clear }
        let mixed = mix(SIMD3(b.x, b.y, b.z), SIMD3(s.x, s.y, s.z))
        // Donde la base es transparente se usa el color de origen sin mezclar.
        let target = SIMD3(s.x, s.y, s.z) * (1 - b.w) + mixed * b.w
        let rgb = (target * alpha + SIMD3(b.x, b.y, b.z) * b.w * (1 - alpha)) / outAlpha
        return Pixel(floats: SIMD4(rgb, outAlpha))
    }

    private func mix(_ b: SIMD3<Float>, _ s: SIMD3<Float>) -> SIMD3<Float> {
        switch self {
        case .multiply: return b * s
        case .add: return (b + s).clamped(lowerBound: .zero, upperBound: .one)
        case .darken: return pointwiseMin(b, s)
        case .lighten: return pointwiseMax(b, s)
        case .screen: return 1 - (1 - b) * (1 - s)
        case .difference: return pointwiseMax(b, s) - pointwiseMin(b, s)
        case .overlay:
            var result = SIMD3<Float>()
            for i in 0..<3 { result[i] = b[i] < 0.5 ? 2 * b[i] * s[i] : 1 - 2 * (1 - b[i]) * (1 - s[i]) }
            return result
        case .color:
            // Tono y saturación de origen con la luminosidad de la base.
            func luma(_ c: SIMD3<Float>) -> Float { c.x * 0.3 + c.y * 0.59 + c.z * 0.11 }
            let target = luma(b)
            var c = s + (target - luma(s))
            let low = c.min(), high = c.max()
            if low < 0 { c = target + (c - target) * target / (target - low) }
            if high > 1 { c = target + (c - target) * (1 - target) / (high - target) }
            return c
        default: return s
        }
    }
}

struct PixelRect: Equatable {
    var x: Int, y: Int, width: Int, height: Int

    var maxX: Int { x + width }
    var maxY: Int { y + height }
    var isEmpty: Bool { width <= 0 || height <= 0 }

    init(x: Int, y: Int, width: Int, height: Int) {
        (self.x, self.y, self.width, self.height) = (x, y, width, height)
    }

    /// Rectángulo que incluye los dos píxeles, en cualquier orden.
    init(from a: SIMD2<Int>, to b: SIMD2<Int>) {
        self.init(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x) + 1, height: abs(a.y - b.y) + 1)
    }

    func contains(_ px: Int, _ py: Int) -> Bool { px >= x && py >= y && px < maxX && py < maxY }

    func intersection(_ other: PixelRect) -> PixelRect {
        let x0 = max(x, other.x), y0 = max(y, other.y)
        return PixelRect(x: x0, y: y0, width: max(0, min(maxX, other.maxX) - x0), height: max(0, min(maxY, other.maxY) - y0))
    }

    func union(_ other: PixelRect) -> PixelRect {
        if isEmpty { return other }
        if other.isEmpty { return self }
        let x0 = min(x, other.x), y0 = min(y, other.y)
        return PixelRect(x: x0, y: y0, width: max(maxX, other.maxX) - x0, height: max(maxY, other.maxY) - y0)
    }
}

/// Imagen por mosaicos de 64×64 con copia al escribir.
///
/// Copiar un Bitmap cuesta casi nada y comparte los mosaicos sin cambios, así que
/// el historial guarda solo lo pintado. `stamps` indica qué mosaicos subir a la GPU.
struct Bitmap {
    static let shift = 6
    static let side = 1 << shift
    private static let mask = side - 1
    private static let emptyTile = [Pixel](repeating: .clear, count: side * side)
    nonisolated(unsafe) private static var clock: UInt64 = 1

    let width: Int
    let height: Int
    let columns: Int
    let rows: Int
    private(set) var tiles: [[Pixel]]
    private(set) var stamps: [UInt64]

    var bounds: PixelRect { PixelRect(x: 0, y: 0, width: width, height: height) }

    init(width: Int, height: Int, fill: Pixel = .clear) {
        self.width = max(1, width)
        self.height = max(1, height)
        columns = (self.width + Bitmap.side - 1) >> Bitmap.shift
        rows = (self.height + Bitmap.side - 1) >> Bitmap.shift
        let tile = fill == .clear ? Bitmap.emptyTile : [Pixel](repeating: fill, count: Bitmap.side * Bitmap.side)
        tiles = Array(repeating: tile, count: columns * rows)
        Bitmap.clock += 1
        stamps = Array(repeating: Bitmap.clock, count: columns * rows)
    }

    init(width: Int, height: Int, pixels: [Pixel]) {
        self.init(width: width, height: height)
        precondition(pixels.count >= self.width * self.height)
        pixels.withUnsafeBufferPointer { source in
            for row in 0..<rows {
                for column in 0..<columns {
                    let x0 = column << Bitmap.shift, y0 = row << Bitmap.shift
                    let w = min(Bitmap.side, self.width - x0), h = min(Bitmap.side, self.height - y0)
                    tiles[row * columns + column].withUnsafeMutableBufferPointer { tile in
                        for y in 0..<h {
                            (tile.baseAddress! + y * Bitmap.side)
                                .update(from: source.baseAddress! + (y0 + y) * self.width + x0, count: w)
                        }
                    }
                }
            }
        }
    }

    /// Fuera de la imagen devuelve transparente e ignora las escrituras.
    subscript(x: Int, y: Int) -> Pixel {
        get {
            guard x >= 0, y >= 0, x < width, y < height else { return .clear }
            return tiles[(y >> Bitmap.shift) * columns + (x >> Bitmap.shift)][(y & Bitmap.mask) << Bitmap.shift | (x & Bitmap.mask)]
        }
        set {
            guard x >= 0, y >= 0, x < width, y < height else { return }
            let tile = (y >> Bitmap.shift) * columns + (x >> Bitmap.shift)
            tiles[tile][(y & Bitmap.mask) << Bitmap.shift | (x & Bitmap.mask)] = newValue
            Bitmap.clock &+= 1
            stamps[tile] = Bitmap.clock
        }
    }

    /// Todos los píxeles por filas.
    var pixels: [Pixel] {
        [Pixel](unsafeUninitializedCapacity: width * height) { output, count in
            for row in 0..<rows {
                for column in 0..<columns {
                    let x0 = column << Bitmap.shift, y0 = row << Bitmap.shift
                    let w = min(Bitmap.side, width - x0), h = min(Bitmap.side, height - y0)
                    tiles[row * columns + column].withUnsafeBufferPointer { tile in
                        for y in 0..<h {
                            (output.baseAddress! + (y0 + y) * width + x0)
                                .initialize(from: tile.baseAddress! + y * Bitmap.side, count: w)
                        }
                    }
                }
            }
            count = width * height
        }
    }

    // MARK: Transformaciones

    func cropped(to rect: PixelRect) -> Bitmap {
        var result = Bitmap(width: rect.width, height: rect.height)
        let area = rect.intersection(bounds)
        for y in area.y..<max(area.y, area.maxY) {
            for x in area.x..<max(area.x, area.maxX) { result[x - rect.x, y - rect.y] = self[x, y] }
        }
        return result
    }

    /// Cambia el tamaño del lienzo sin escalar el contenido.
    func canvas(width: Int, height: Int, offsetX: Int = 0, offsetY: Int = 0) -> Bitmap {
        cropped(to: PixelRect(x: -offsetX, y: -offsetY, width: width, height: height))
    }

    /// Escala por vecino más cercano.
    func scaled(width newWidth: Int, height newHeight: Int) -> Bitmap {
        let source = pixels
        let w = max(1, newWidth), h = max(1, newHeight)
        var output = [Pixel](repeating: .clear, count: w * h)
        for y in 0..<h {
            let sy = min(height - 1, (2 * y + 1) * height / (2 * h))
            for x in 0..<w { output[y * w + x] = source[sy * width + min(width - 1, (2 * x + 1) * width / (2 * w))] }
        }
        return Bitmap(width: w, height: h, pixels: output)
    }

    func flipped(horizontal: Bool) -> Bitmap {
        mapped(width: width, height: height) { x, y in horizontal ? (width - 1 - x, y) : (x, height - 1 - y) }
    }

    func rotated(clockwise: Bool) -> Bitmap {
        mapped(width: height, height: width) { x, y in clockwise ? (y, height - 1 - x) : (width - 1 - y, x) }
    }

    /// `source` indica de qué píxel sale cada píxel nuevo.
    private func mapped(width w: Int, height h: Int, source: (Int, Int) -> (Int, Int)) -> Bitmap {
        let input = pixels
        var output = [Pixel](repeating: .clear, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                let (sx, sy) = source(x, y)
                output[y * w + x] = input[sy * width + sx]
            }
        }
        return Bitmap(width: w, height: h, pixels: output)
    }

    /// Aplica una función a cada píxel; solo escribe los que cambian.
    mutating func transform(in area: PixelRect? = nil, _ body: (Int, Int, Pixel) -> Pixel) {
        let rect = (area ?? bounds).intersection(bounds)
        guard !rect.isEmpty else { return }
        for y in rect.y..<rect.maxY {
            for x in rect.x..<rect.maxX {
                let old = self[x, y], new = body(x, y, old)
                if new != old { self[x, y] = new }
            }
        }
    }

    mutating func draw(_ image: Bitmap, atX originX: Int, y originY: Int, mode: BlendMode = .normal, opacity: Float = 1) {
        let area = PixelRect(x: originX, y: originY, width: image.width, height: image.height)
        transform(in: area) { x, y, base in mode.blend(base, image[x - originX, y - originY], opacity: opacity) }
    }

    /// Rectángulo mínimo con contenido visible, o nil si está vacía.
    var contentBounds: PixelRect? {
        var x0 = width, y0 = height, x1 = -1, y1 = -1
        for y in 0..<height {
            for x in 0..<width where self[x, y].w > 0 {
                x0 = min(x0, x); x1 = max(x1, x)
                y0 = min(y0, y); y1 = max(y1, y)
            }
        }
        return x1 < 0 ? nil : PixelRect(x: x0, y: y0, width: x1 - x0 + 1, height: y1 - y0 + 1)
    }
}

// MARK: - Archivos de imagen

extension Bitmap {
    init?(data: Data) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        self.init(image: image)
    }

    init?(dataURL: String) {
        guard dataURL.hasPrefix("data:"), let comma = dataURL.firstIndex(of: ","),
              let data = Data(base64Encoded: String(dataURL[dataURL.index(after: comma)...]), options: .ignoreUnknownCharacters)
        else { return nil }
        self.init(data: data)
    }

    init?(image: CGImage) {
        let w = image.width, h = image.height
        guard w > 0, h > 0, w <= 16384, h <= 16384 else { return nil }
        if let exact = Bitmap.exactPixels(of: image) {
            self.init(width: w, height: h, pixels: exact)
            return
        }
        // Otros formatos (indexado, gris, 16 bits): se dibujan y se deshace el premultiplicado.
        var raw = [Pixel](repeating: .clear, count: w * h)
        let drawn = raw.withUnsafeMutableBytes { buffer -> Bool in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                          space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .none
            context.setBlendMode(.copy)
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        for i in raw.indices {
            let p = raw[i]
            guard p.w != 0, p.w != 255 else { continue }
            let a = Int(p.w)
            func restore(_ c: UInt8) -> UInt8 { UInt8(min(255, (Int(c) * 255 + a / 2) / a)) }
            raw[i] = Pixel(restore(p.x), restore(p.y), restore(p.z), p.w)
        }
        self.init(width: w, height: h, pixels: raw)
    }

    /// Lee los bytes sin conversión cuando la imagen ya es RGB(A) de 8 bits.
    private static func exactPixels(of image: CGImage) -> [Pixel]? {
        guard image.bitsPerComponent == 8, image.colorSpace?.model == .rgb,
              image.byteOrderInfo == .orderDefault || image.byteOrderInfo == .order32Big else { return nil }
        let step = image.bitsPerPixel / 8
        let hasAlpha: Bool
        switch (image.alphaInfo, step) {
        case (.last, 4): hasAlpha = true
        case (.noneSkipLast, 4), (.none, 3): hasAlpha = false
        default: return nil
        }
        guard let data = image.dataProvider?.data as Data?, data.count >= image.bytesPerRow * (image.height - 1) + image.width * step else { return nil }
        let (w, h, stride) = (image.width, image.height, image.bytesPerRow)
        return data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            [Pixel](unsafeUninitializedCapacity: w * h) { output, count in
                for y in 0..<h {
                    for x in 0..<w {
                        let i = y * stride + x * step
                        (output.baseAddress! + y * w + x)
                            .initialize(to: Pixel(bytes[i], bytes[i + 1], bytes[i + 2], hasAlpha ? bytes[i + 3] : 255))
                    }
                }
                count = w * h
            }
        }
    }

    var cgImage: CGImage? {
        let data = pixels.withUnsafeBytes { Data($0) }
        guard let provider = CGDataProvider(data: data as CFData), let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue), provider: provider,
                       decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    func encoded(as type: UTType = .png) -> Data? {
        guard let image = cgImage else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }

    var pngData: Data { encoded() ?? Data() }
    var dataURL: String { "data:image/png;base64," + pngData.base64EncodedString() }
}
