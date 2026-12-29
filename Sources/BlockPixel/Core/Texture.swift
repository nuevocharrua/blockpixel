import Foundation

struct Layer {
    var id = newUUID()
    /// Un grupo no tiene píxeles propios; sus hijas lo señalan con `parent`.
    var isGroup = false
    var name = "layer"
    var parent = ""
    var x = 0
    var y = 0
    var scale = V2(1, 1)
    var opacity = 100.0
    var visible = true
    var blend = BlendMode.normal
    var folded = false
    var bitmap: Bitmap
    var extra = JSONObject()

    init(name: String, bitmap: Bitmap) {
        self.name = name
        self.bitmap = bitmap
    }

    /// Área que cubre dentro de la textura.
    var frame: PixelRect { PixelRect(x: x, y: y, width: bitmap.width, height: bitmap.height) }
}

struct Texture {
    enum RenderMode: String, CaseIterable { case normal = "default", emissive, additive, layered }
    enum Sides: String, CaseIterable { case auto, front, double }
    enum Wrap: String, CaseIterable { case limited, `repeat`, clamp }
    enum PBRChannel: String, CaseIterable { case color, normal, height, mer }
    enum FrameOrder: String, CaseIterable { case loop, backwards, backAndForth = "back_and_forth", custom }

    /// Fondo de las texturas nuevas. Transparente dejaría invisible al modelo que la usa.
    static let plainColor = Pixel(218, 216, 226, 255)

    let id: String
    var name = "texture.png"
    var path = ""
    var relativePath = ""
    var folder = ""
    var group = ""
    var uvWidth = 16.0
    var uvHeight = 16.0
    var useAsDefault = false
    var renderMode = RenderMode.normal
    var sides = Sides.auto
    var wrap = Wrap.limited
    var pbrChannel = PBRChannel.color
    var fps = 7.0
    var frameTime = 1.0
    var frameOrder = FrameOrder.loop
    var customFrames = ""
    var frameInterpolate = false
    var visible = true
    /// Los píxeles viven en el proyecto y no en un archivo aparte.
    var isInternal = true
    var isSaved = false
    var layersEnabled = false
    var layers: [Layer] = []
    var selectedLayer = ""
    /// Imagen final. Con capas activas es el resultado de componerlas.
    var bitmap: Bitmap
    var extra = JSONObject()

    init(name: String, bitmap: Bitmap, id: String = newUUID()) {
        self.id = id
        self.name = name
        self.bitmap = bitmap
        uvWidth = Double(bitmap.width)
        uvHeight = Double(bitmap.height)
    }

    var width: Int { bitmap.width }
    var height: Int { bitmap.height }
    var uvSize: V2 { V2(uvWidth, uvHeight) }

    /// Cuadros apilados en vertical si la imagen es más alta que su proporción UV.
    var frameCount: Int {
        let ratio = Double(width) / Double(height), expected = uvWidth / max(uvHeight, 1e-9)
        guard abs(ratio - expected) > 1e-9 else { return 1 }
        return clamp(Int(saturating: (expected / ratio - 0.05).rounded(.up)), 1, height)
    }

    var frameHeight: Int { max(1, height / frameCount) }

    /// Secuencia de cuadros que se reproduce.
    var playbackFrames: [Int] {
        let count = frameCount
        switch frameOrder {
        case .loop: return Array(0..<count)
        case .backwards: return (0..<count).reversed()
        case .backAndForth: return count < 3 ? Array(0..<count) : Array(0..<count) + (1..<(count - 1)).reversed()
        case .custom:
            let list = customFrames.split(whereSeparator: { " ,;".contains($0) }).compactMap { Int($0) }.filter { (0..<count).contains($0) }
            return list.isEmpty ? Array(0..<count) : list
        }
    }

    /// Índice de la capa activa, o nil si se pinta directo sobre la textura.
    var activeLayer: Int? {
        guard layersEnabled else { return nil }
        if let index = layers.firstIndex(where: { $0.id == selectedLayer && !$0.isGroup }) { return index }
        return layers.lastIndex { !$0.isGroup }
    }

    func isLayerVisible(_ layer: Layer) -> Bool {
        var current = layer
        // El límite evita un ciclo si el archivo trae grupos que se contienen entre sí.
        for _ in 0...layers.count {
            guard current.visible else { return false }
            guard !current.parent.isEmpty, let parent = layers.first(where: { $0.id == current.parent }) else { return true }
            current = parent
        }
        return false
    }

    /// Recompone las capas. Con `area` solo rehace esa zona.
    mutating func composite(area: PixelRect? = nil) {
        guard layersEnabled else { return }
        let visibleLayers = layers.filter { !$0.isGroup && $0.opacity > 0 && isLayerVisible($0) }
        let rect = (area ?? bitmap.bounds).intersection(bitmap.bounds)
        bitmap.transform(in: rect) { x, y, _ in
            var result = Pixel.clear
            for layer in visibleLayers {
                let lx = layer.scale.x == 1 ? x - layer.x : Int(saturating: (Double(x - layer.x) / layer.scale.x).rounded(.down))
                let ly = layer.scale.y == 1 ? y - layer.y : Int(saturating: (Double(y - layer.y) / layer.scale.y).rounded(.down))
                guard lx >= 0, ly >= 0, lx < layer.bitmap.width, ly < layer.bitmap.height else { continue }
                result = layer.blend.blend(result, layer.bitmap[lx, ly], opacity: Float(layer.opacity / 100))
            }
            return result
        }
    }

    mutating func enableLayers() {
        guard !layersEnabled else { return }
        let base = Layer(name: name.replacingOccurrences(of: ".png", with: ""), bitmap: bitmap)
        layers = [base]
        selectedLayer = base.id
        layersEnabled = true
    }

    mutating func disableLayers() {
        guard layersEnabled else { return }
        composite()
        layers = []
        selectedLayer = ""
        layersEnabled = false
    }
}

struct TextureGroup {
    var id = newUUID()
    var name = tr("Grupo de texturas", "Texture group")
    var isMaterial = false
    var folded = false
    var color = V4(255, 255, 255, 255)
    /// Metal, emisión y rugosidad uniformes cuando no hay mapa.
    var mer = V3.zero
    var subsurface = 0.0
    var extra = JSONObject()
}

struct ReferenceImage {
    var id = newUUID()
    var name = "Referencia"
    var layer = "background"
    var position = V2.zero
    var size = V2(400, 300)
    var rotation = 0.0
    var opacity = 1.0
    var visible = true
    var flipX = false
    var flipY = false
    /// data URL o ruta de archivo.
    var source = ""
    var extra = JSONObject()
}

struct Collection {
    var id = newUUID()
    var name = tr("Colección", "Collection")
    var children: [NodeID] = []
    var exportCodec = ""
    var exportPath = ""
    var visible = true
    var extra = JSONObject()
}
