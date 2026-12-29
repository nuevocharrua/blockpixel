import Foundation

/// Lectura y escritura de paletas. Los colores quedan en el orden del archivo, como en Blockbench.
enum PaletteFile {
    static let extensions = ["gpl", "pal", "hex", "css", "txt", "act", "aco", "ase", "aseprite", "png", "gif", "bbpalette"]

    static func load(_ data: Data, fileExtension: String) -> [Pixel] {
        let bytes = Bytes(data)
        switch fileExtension.lowercased() {
        case "png", "gif": return Bitmap(data: data).map { ImageOps.colors(in: $0) } ?? []
        case "act": return distinct(act(bytes))
        case "aco": return distinct(aco(bytes))
        // Un .ase puede ser una paleta de Adobe o un dibujo de Aseprite, que lleva la suya.
        case "ase", "aseprite": return distinct(bytes.tag(0) == "ASEF" ? ase(bytes) : aseprite(bytes))
        case "bbpalette":
            let list = ((try? JSON.parse(data))?["colors"]?.array ?? []).compactMap { ($0.string ?? $0["color"]?.string).flatMap(Pixel.init(hex:)) }
            return distinct(list.isEmpty ? text(String(decoding: data, as: UTF8.self)) : list)
        default: return distinct(text(String(decoding: data, as: UTF8.self)))
        }
    }

    static func save(_ colors: [Pixel], name: String, fileExtension: String) -> Data {
        switch fileExtension.lowercased() {
        case "hex": return Data(colors.map { String($0.hex.dropFirst()) }.joined(separator: "\n").utf8)
        case "pal": return Data((["JASC-PAL", "0100", "\(colors.count)"] + colors.map { "\($0.x) \($0.y) \($0.z)" }).joined(separator: "\r\n").utf8)
        default:
            return Data((["GIMP Palette", "Name: \(name)", "Columns: 8", "#"] + colors.map { String(format: "%3d %3d %3d\t%@", $0.x, $0.y, $0.z, $0.hex) }).joined(separator: "\n").utf8)
        }
    }

    /// Quita repetidos sin cambiar el orden.
    static func distinct(_ colors: [Pixel]) -> [Pixel] {
        var seen = Set<Pixel>()
        return colors.filter { seen.insert($0).inserted }
    }

    // MARK: Texto

    private static func text(_ string: String) -> [Pixel] {
        let lines = string.components(separatedBy: .newlines)
        // GPL y PAL: una fila “r g b” por color, que puede traer además su nombre.
        let rows = lines.compactMap { line -> Pixel? in
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count >= 3, let r = UInt8(parts[0]), let g = UInt8(parts[1]), let b = UInt8(parts[2]) else { return nil }
            return Pixel(r, g, b, 255)
        }
        if !rows.isEmpty { return rows }
        // HEX, TXT de Paint.NET (AARRGGBB) y CSS, en el orden en que aparecen.
        let source = lines.filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix(";") }.joined(separator: "\n") as NSString
        let pattern = try! NSRegularExpression(pattern: "(#?)\\b([0-9a-f]{8}|[0-9a-f]{6}|(?<=#)[0-9a-f]{3})\\b|rgba?\\(\\s*(\\d{1,3})\\s*,\\s*(\\d{1,3})\\s*,\\s*(\\d{1,3})", options: .caseInsensitive)
        return pattern.matches(in: source as String, range: NSRange(location: 0, length: source.length)).compactMap { match in
            func group(_ i: Int) -> String? { match.range(at: i).location == NSNotFound ? nil : source.substring(with: match.range(at: i)) }
            if let r = group(3).flatMap({ UInt8($0) }), let g = group(4).flatMap({ UInt8($0) }), let b = group(5).flatMap({ UInt8($0) }) { return Pixel(r, g, b, 255) }
            guard var hex = group(2) else { return nil }
            // Con # la opacidad va al final; sin #, adelante.
            if hex.count == 8 { hex = String(group(1) == "#" ? hex.prefix(6) : hex.suffix(6)) }
            return Pixel(hex: hex)
        }
    }

    // MARK: Binarios

    /// Lector de enteros en orden de red; fuera del archivo devuelve cero.
    private struct Bytes {
        let data: [UInt8]
        init(_ data: Data) { self.data = [UInt8](data) }
        var count: Int { data.count }
        func u8(_ i: Int) -> Int { data.indices.contains(i) ? Int(data[i]) : 0 }
        func u16(_ i: Int) -> Int { u8(i) << 8 | u8(i + 1) }
        func u32(_ i: Int) -> Int { u16(i) << 16 | u16(i + 2) }
        func float(_ i: Int) -> Double { Double(Float(bitPattern: UInt32(u32(i)))) }
        func tag(_ i: Int) -> String { String(decoding: (0..<4).map { UInt8(u8(i + $0)) }, as: UTF8.self) }
    }

    private static func color(_ r: Double, _ g: Double, _ b: Double) -> Pixel {
        func byte(_ v: Double) -> UInt8 { v.isFinite ? UInt8(clamp((v * 255).rounded(), 0, 255)) : 0 }
        return Pixel(byte(r), byte(g), byte(b), 255)
    }

    private static func cmyk(_ c: Double, _ m: Double, _ y: Double, _ k: Double) -> Pixel { color((1 - c) * (1 - k), (1 - m) * (1 - k), (1 - y) * (1 - k)) }

    /// Tabla de color de Photoshop: 256 ternas y, a veces, cuántas se usan.
    private static func act(_ b: Bytes) -> [Pixel] {
        let used = b.count == 772 ? b.u16(768) : 256
        return (0..<min(used == 0 ? 256 : used, b.count / 3)).map { Pixel(UInt8(b.u8($0 * 3)), UInt8(b.u8($0 * 3 + 1)), UInt8(b.u8($0 * 3 + 2)), 255) }
    }

    /// Muestras de Photoshop.
    private static func aco(_ b: Bytes) -> [Pixel] {
        let version = b.u16(0), count = b.u16(2)
        var result: [Pixel] = [], i = 4
        for _ in 0..<count where i + 10 <= b.count {
            let v = (1...4).map { Double(b.u16(i + $0 * 2)) / 65535 }
            switch b.u16(i) {
            case 0: result.append(color(v[0], v[1], v[2]))
            case 1: result.append(Pixel(h: v[0] * 360, s: v[1], v: v[2]))
            case 2: result.append(cmyk(1 - v[0], 1 - v[1], 1 - v[2], 1 - v[3]))
            case 8: let gray = 1 - Double(b.u16(i + 2)) / 10000; result.append(color(gray, gray, gray))
            default: break
            }
            i += 10
            if version == 2 { i += 4 + b.u16(i + 2) * 2 }
        }
        return result
    }

    /// Adobe Swatch Exchange: bloques de grupo y de color.
    private static func ase(_ b: Bytes) -> [Pixel] {
        var result: [Pixel] = [], i = 12
        while i + 6 <= b.count {
            let kind = b.u16(i), length = b.u32(i + 2), start = i + 6
            if kind == 1 {
                let at = start + 2 + b.u16(start) * 2, v = (0..<4).map { b.float(at + 4 + $0 * 4) }
                switch b.tag(at) {
                case "RGB ": result.append(color(v[0], v[1], v[2]))
                case "CMYK": result.append(cmyk(v[0], v[1], v[2], v[3]))
                case "Gray": result.append(color(v[0], v[0], v[0]))
                default: break
                }
            }
            i = start + length
        }
        return result
    }

    /// Paleta del primer cuadro de un archivo de Aseprite (enteros con el byte bajo primero).
    private static func aseprite(_ b: Bytes) -> [Pixel] {
        func w(_ i: Int) -> Int { b.u8(i) | b.u8(i + 1) << 8 }
        func d(_ i: Int) -> Int { w(i) | w(i + 2) << 16 }
        guard w(4) == 0xA5E0, w(132) == 0xF1FA else { return [] }
        var result: [Pixel] = [], i = 144
        let end = min(b.count, 128 + d(128))
        while i + 6 <= end {
            let length = d(i)
            guard length >= 6 else { break }
            if w(i + 4) == 0x2019 {
                var at = i + 26
                for _ in d(i + 10)...max(d(i + 10), d(i + 14)) where at + 6 <= end {
                    if b.u8(at + 5) > 0 { result.append(Pixel(UInt8(b.u8(at + 2)), UInt8(b.u8(at + 3)), UInt8(b.u8(at + 4)), 255)) }
                    at += 6 + (w(at) & 1 == 1 ? 2 + w(at + 6) : 0)
                }
            }
            i += length
        }
        return result
    }
}

extension ImageOps {
    /// Colores distintos de una imagen en orden de aparición: fila por fila, de izquierda a derecha.
    static func colors(in image: Bitmap, limit: Int = 4096) -> [Pixel] {
        var seen = Set<Pixel>(), result: [Pixel] = []
        for p in image.pixels where p.w >= 12 {
            let color = Pixel(p.x, p.y, p.z, 255)
            guard seen.insert(color).inserted else { continue }
            result.append(color)
            if result.count == limit { break }
        }
        return result
    }

    /// Paleta de una textura, agrupada por familia de color y sin tonos casi iguales, como la genera Blockbench.
    static func generatePalette(from image: Bitmap, mask: PixelMask? = nil, threshold: Double = 10) -> [Pixel] {
        var counts: [Pixel: Int] = [:], order: [Pixel] = []
        let pixels = image.pixels
        for (i, p) in pixels.enumerated() where p.w >= 12 {
            if let mask, !mask[i % image.width, i / image.width] { continue }
            let color = Pixel(p.x, p.y, p.z, 255)
            if counts[color] == nil { order.append(color) }
            counts[color, default: 0] += 1
        }
        func distance(_ a: Pixel, _ b: (Double, Double, Double)) -> Double {
            let r = Double(a.x) - b.0, g = Double(a.y) - b.1, c = Double(a.z) - b.2
            return (r * r + g * g + c * c).squareRoot()
        }
        let families: [(center: (Double, Double, Double), weight: Double)] = [
            ((250, 0, 0), 1), ((240, 127, 0), 1.4), ((265, 240, 0), 1.4), ((0, 255, 0), 1), ((0, 50, 240), 1), ((255, 0, 255), 1.4),
        ]
        var groups = Array(repeating: [Pixel](), count: families.count + 1)
        for color in order {
            let r = Int(color.x), g = Int(color.y), b = Int(color.z)
            if abs(r - g) + abs(g - b) + abs(r - b) < 74 { groups[0].append(color); continue }
            let best = families.indices.min { distance(color, families[$0].center) * families[$0].weight < distance(color, families[$1].center) * families[$1].weight }!
            groups[best + 1].append(color)
        }
        func brightness(_ p: Pixel) -> Int { Int(p.x) + Int(p.y) + Int(p.z) }
        return groups.flatMap { group -> [Pixel] in
            var list = group.sorted { (brightness($0), $0.packed) < (brightness($1), $1.packed) }
            for i in list.indices.dropLast().reversed() where distance(list[i], (Double(list[i + 1].x), Double(list[i + 1].y), Double(list[i + 1].z))) < threshold {
                // De dos tonos casi iguales queda el más usado.
                list.remove(at: counts[list[i]]! < counts[list[i + 1]]! ? i : i + 1)
            }
            return list
        }
    }
}

/// La paleta en uso se conserva entre sesiones y es la misma para todos los modelos.
enum PaletteMemory {
    private static var url: URL { AppFolders.support.appendingPathComponent("palette.hex") }

    static func load() -> [Pixel] {
        let saved = (try? Data(contentsOf: url)).map { PaletteFile.load($0, fileExtension: "hex") } ?? []
        return saved.isEmpty ? Palette.defaultColors : saved
    }

    static func save(_ colors: [Pixel]) {
        try? FileManager.default.createDirectory(at: AppFolders.support, withIntermediateDirectories: true)
        try? PaletteFile.save(colors, name: "", fileExtension: "hex").write(to: url, options: .atomic)
    }
}
