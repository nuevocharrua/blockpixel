import Foundation
import simd

/// Lugar de una pieza sobre la textura: centro, tamaño (negativo si está espejada) y giro en radianes.
struct PixelBox: Equatable {
    var center: V2
    var size: V2
    var angle = 0.0

    init(center: V2, size: V2, angle: Double = 0) { (self.center, self.size, self.angle) = (center, size, angle) }

    init(_ rect: PixelRect) {
        size = V2(Double(rect.width), Double(rect.height))
        center = V2(Double(rect.x), Double(rect.y)) + size / 2
    }

    /// Cuartos de vuelta, si el giro es exacto.
    var quarters: Int? {
        let turns = angle / (.pi / 2)
        return abs(turns - turns.rounded()) < 1e-6 ? Int(turns.rounded()) : nil
    }

    /// Punto de la pieza (−1…1 en cada eje) llevado a la textura.
    func point(_ corner: V2) -> V2 { center + (corner * V2(abs(size.x), abs(size.y)) / 2).rotated(angle) }

    var corners: [V2] { [V2(-1, -1), V2(1, -1), V2(1, 1), V2(-1, 1)].map(point) }

    /// Píxeles que puede tocar.
    var area: PixelRect {
        let points = corners, low = points.reduce(points[0], simd_min), high = points.reduce(points[0], simd_max)
        let x = Int((low.x + 1e-6).rounded(.down)), y = Int((low.y + 1e-6).rounded(.down))
        return PixelRect(x: x, y: y, width: Int((high.x - 1e-6).rounded(.up)) - x, height: Int((high.y - 1e-6).rounded(.up)) - y)
    }

    /// Derecha o girada en cuartos, sus bordes caen siempre justo entre dos píxeles.
    var aligned: PixelBox {
        guard let quarters else { return self }
        var result = self
        result.angle = Double(((quarters % 4) + 4) % 4) * .pi / 2
        result.size = V2(max(1, abs(size.x).rounded()) * (size.x < 0 ? -1 : 1), max(1, abs(size.y).rounded()) * (size.y < 0 ? -1 : 1))
        let half = (quarters % 2 == 0 ? V2(abs(result.size.x), abs(result.size.y)) : V2(abs(result.size.y), abs(result.size.x))) / 2
        // Un giro de lado impar cae a medio píxel: de ida redondea para abajo y de vuelta para arriba, así cuatro giros no la corren.
        let low = center - half
        result.center = (quarters % 2 == 0 ? (low - 1e-6).rounded(.up) : (low + 1e-6).rounded(.down)) + half
        return result
    }
}

/// Píxeles recortados o pegados que se siguen pudiendo mover, escalar y girar.
///
/// Guarda la pieza original y lo que hay debajo: acomodarla varias veces no le quita calidad ni deja un agujero.
struct FloatingPixels {
    let texture: String
    private let layer: String?
    private let offset: PixelPoint
    private let image: Bitmap
    private let shape: PixelMask
    private let enlarged: Enlarged
    private var base: Bitmap
    var box: PixelBox
    /// Cómo quedó la capa la última vez; si cambió, la pieza ya es parte del dibujo.
    private var result: Bitmap
    private(set) var mask: PixelMask

    /// Versión ampliada para girar sin romper los bordes. Se calcula una sola vez y solo si hace falta.
    private final class Enlarged {
        private let source: Bitmap
        lazy var image: Bitmap? = source.width * source.height <= 262_144 ? source.doubled().doubled().doubled() : nil
        init(_ source: Bitmap) { self.source = source }
    }

    /// `texture` ya tiene lugar para la pieza en su capa activa; ver `makeRoom`.
    init(_ texture: Texture, image: Bitmap, shape: PixelMask? = nil, box: PixelBox, base: Bitmap? = nil) {
        let target = texture.paintTarget
        self.texture = texture.id
        layer = texture.activeLayer.map { texture.layers[$0].id }
        offset = target.offset
        self.image = image
        self.shape = shape ?? PixelMask(width: image.width, height: image.height, filled: true)
        enlarged = Enlarged(image)
        self.base = base ?? target.bitmap
        self.box = box
        result = target.bitmap
        mask = PixelMask(width: texture.width, height: texture.height)
    }

    /// Recorta lo elegido, o lo copia si `leavesCopy`.
    init?(lifting mask: PixelMask, from texture: Texture, leavesCopy: Bool) {
        guard let area = mask.bounds else { return nil }
        var rest = texture
        guard let piece = rest.extract(mask, erase: !leavesCopy) else { return nil }
        var shape = PixelMask(width: area.width, height: area.height)
        for y in 0..<area.height { for x in 0..<area.width where mask[area.x + x, area.y + y] { shape[x, y] = true } }
        self.init(texture, image: piece.image, shape: shape, box: PixelBox(area), base: rest.paintTarget.bitmap)
        self.mask = mask
    }

    /// Sigue siendo la misma pieza: nadie pintó ni cambió la selección desde que se acomodó.
    func matches(_ texture: Texture, _ mask: PixelMask?) -> Bool {
        let target = texture.paintTarget
        return texture.id == self.texture && texture.activeLayer.map { texture.layers[$0].id } == layer && target.offset == offset && target.bitmap.isSame(as: result) && mask == self.mask
    }

    /// Cambia cada vez que se la acomoda.
    var version: [UInt64] { result.stamps }

    /// Deja lo que se ve ahora como fondo: lo próximo que se mueva es una copia.
    mutating func stamp() { base = result }

    /// Dibuja la pieza en su lugar.
    mutating func place(in texture: inout Texture) {
        let (pixels, mask) = drawn(on: base, width: texture.width, height: texture.height)
        texture.editTarget { bitmap, _ in bitmap = pixels }
        (result, self.mask) = (pixels, mask)
    }

    /// Quita la pieza y deja lo que había debajo.
    func remove(from texture: inout Texture) { texture.editTarget { bitmap, _ in bitmap = base } }

    /// Solo la pieza, tal como se ve, para copiarla sin lo que tiene debajo.
    func piece(width: Int, height: Int) -> (image: Bitmap, origin: PixelPoint)? {
        let empty = Bitmap(width: base.width, height: base.height), (pixels, mask) = drawn(on: empty, width: width, height: height)
        guard let area = mask.bounds else { return nil }
        return (pixels.cropped(to: PixelRect(x: area.x - offset.x, y: area.y - offset.y, width: area.width, height: area.height)), PixelPoint(area.x, area.y))
    }

    private func drawn(on background: Bitmap, width: Int, height: Int) -> (Bitmap, PixelMask) {
        var pixels = background, mask = PixelMask(width: width, height: height)
        let area = box.area, w = Double(image.width), h = Double(image.height), big = box.quarters == nil ? enlarged.image : nil
        // El giro se redondea en cuartos para que no se cuele ruido en los bordes.
        let turn = V2(cos(box.angle), sin(box.angle)), c = box.quarters == nil ? turn : turn.rounded(.toNearestOrAwayFromZero)
        let frame = PixelRect(x: offset.x, y: offset.y, width: background.width, height: background.height)
        let visible = area.intersection(frame.union(PixelRect(x: 0, y: 0, width: width, height: height)))
        guard !visible.isEmpty else { return (pixels, mask) }
        for y in visible.y..<visible.maxY {
            for x in visible.x..<visible.maxX {
                let d = V2(Double(x) + 0.5, Double(y) + 0.5) - box.center
                let local = V2(d.x * c.x + d.y * c.y, d.y * c.x - d.x * c.y) / box.size + 0.5
                guard local.x >= 0, local.y >= 0, local.x < 1, local.y < 1 else { continue }
                let u = min(Int(local.x * w), image.width - 1), v = min(Int(local.y * h), image.height - 1)
                guard shape[u, v] else { continue }
                mask[x, y] = true
                let color = big.map { $0[min(Int(local.x * w * 8), $0.width - 1), min(Int(local.y * h * 8), $0.height - 1)] } ?? image[u, v]
                guard color.w > 0 else { continue }
                pixels[x - offset.x, y - offset.y] = BlendMode.normal.blend(pixels[x - offset.x, y - offset.y], color)
            }
        }
        return (pixels, mask)
    }
}

extension Bitmap {
    /// Mismo contenido sin comparar píxeles: cada escritura renueva la marca de su mosaico y las copias la conservan.
    func isSame(as other: Bitmap) -> Bool { width == other.width && height == other.height && stamps == other.stamps }

    /// El doble de grande redondeando las escaleras (Scale2x), la base del giro limpio de RotSprite.
    func doubled() -> Bitmap {
        let source = pixels, w = width, h = height
        var output = [Pixel](repeating: .clear, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let p = source[y * w + x], up = y > 0 ? source[(y - 1) * w + x] : p, down = y < h - 1 ? source[(y + 1) * w + x] : p
                let left = x > 0 ? source[y * w + x - 1] : p, right = x < w - 1 ? source[y * w + x + 1] : p
                let differs = up != down && left != right, i = y * 2 * (w * 2) + x * 2
                output[i] = differs && left == up ? left : p
                output[i + 1] = differs && up == right ? right : p
                output[i + w * 2] = differs && left == down ? left : p
                output[i + w * 2 + 1] = differs && down == right ? right : p
            }
        }
        return Bitmap(width: w * 2, height: h * 2, pixels: output)
    }
}

extension Texture {
    /// Agranda la capa activa si no cubre toda la textura: así lo que se mueve no se corta en su borde.
    mutating func makeRoom() {
        guard let index = activeLayer else { return }
        let frame = layers[index].frame, whole = PixelRect(x: 0, y: 0, width: width, height: height), needed = frame.union(whole)
        guard needed != frame else { return }
        layers[index].bitmap = layers[index].bitmap.canvas(width: needed.width, height: needed.height, offsetX: frame.x - needed.x, offsetY: frame.y - needed.y)
        (layers[index].x, layers[index].y) = (needed.x, needed.y)
    }
}

/// Selección de píxeles de cada textura y la pieza que todavía se puede acomodar. Viaja con el historial.
struct PixelState {
    var masks: [String: PixelMask] = [:]
    var floating: FloatingPixels?

    func isSame(as other: PixelState) -> Bool { masks == other.masks && floating?.version == other.floating?.version }
}

extension Editor {
    /// Pieza que se puede seguir acomodando.
    var floatingPixels: FloatingPixels? {
        guard let piece = document.pixels.floating, let texture = project.textures.first(where: { $0.id == piece.texture }), piece.matches(texture, maskByTexture[texture.id]) else { return nil }
        return piece
    }

    /// Lugar de lo elegido, para sus manijas.
    var pixelBox: PixelBox? { floatingPixels?.box ?? mask?.bounds.map(PixelBox.init) }

    /// Toma lo elegido para acomodarlo. Hay que llamarla con una edición abierta.
    func liftPixels(_ id: String, leavesCopy: Bool = false) -> FloatingPixels? {
        guard let index = project.textureIndex(id), let mask = maskByTexture[id], !mask.isEmpty else { return nil }
        if var piece = document.pixels.floating, piece.matches(project.textures[index], mask) {
            if leavesCopy { piece.stamp() }
            return piece
        }
        document.update(.textures) { project, _ in project.textures[index].makeRoom() }
        return FloatingPixels(lifting: mask, from: project.textures[index], leavesCopy: leavesCopy)
    }

    /// Dibuja la pieza donde indica su caja y deja seleccionado lo que ocupa.
    func placePixels(_ piece: FloatingPixels) {
        guard let index = project.textureIndex(piece.texture) else { return }
        var piece = piece
        piece.box = piece.box.aligned
        // Siempre queda algo adentro para volver a agarrarla.
        let area = piece.box.area, width = project.textures[index].width, height = project.textures[index].height
        piece.box.center.x += Double(max(0, 1 - area.maxX) - max(0, area.x - (width - 1)))
        piece.box.center.y += Double(max(0, 1 - area.maxY) - max(0, area.y - (height - 1)))
        document.update(.textures) { project, _ in
            piece.place(in: &project.textures[index])
            project.textures[index].isSaved = false
        }
        document.pixels.floating = piece
        maskByTexture[piece.texture] = piece.mask
    }

    /// Cambia el lugar de lo elegido en un paso de historial.
    func transformPixels(_ name: String, _ body: (inout PixelBox) -> Void) {
        guard let id = activeTexture?.id, mask != nil else { return }
        document.begin(name)
        guard var piece = liftPixels(id) else { document.cancel(); return }
        body(&piece.box)
        placePixels(piece)
        document.commit()
    }

    /// Pone una imagen sobre la textura como pieza suelta, centrada en `center`.
    func insertPixels(_ image: Bitmap, _ name: String, center: V2) {
        guard let index = project.textureIndex(selection.texture) else { return }
        document.begin(name)
        document.update(.textures) { project, _ in
            // Con capas, lo pegado va en una propia.
            if project.textures[index].layersEnabled {
                let texture = project.textures[index], layer = Layer(name: tr("pegado", "pasted"), bitmap: Bitmap(width: texture.width, height: texture.height))
                project.textures[index].layers.append(layer)
                project.textures[index].selectedLayer = layer.id
            }
            project.textures[index].makeRoom()
        }
        placePixels(FloatingPixels(project.textures[index], image: image, box: PixelBox(center: center, size: V2(Double(image.width), Double(image.height)))))
        document.commit()
        tool = .select
    }

    /// Combina una zona nueva con la selección que había.
    func combine(_ mask: PixelMask, with old: PixelMask?, _ operation: PixelMask.Operation, texture id: String) {
        var mask = mask
        if operation != .replace {
            var combined = old ?? PixelMask(width: mask.width, height: mask.height)
            combined.apply(mask, operation)
            mask = combined
        }
        maskByTexture[id] = mask
    }
}
