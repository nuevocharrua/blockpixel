import AppKit
import simd

/// Lo elegido en la textura: copiar, pegar, acomodar con manijas, dibujar adentro, texto y lazo por puntos.
extension UITest {
    private static let red = Pixel(255, 0, 0, 255), green = Pixel(0, 200, 0, 255), blue = Pixel(0, 0, 255, 255), white = Pixel.white

    /// Textura blanca de `size` con una "L" de colores en (2, 2), de 3 × 2, para notar giros y espejos.
    private static func board(_ renderer: Renderer, _ tool: Tool = .select, size: Int = 32, layout: PaintLayout = .split) -> Driver {
        var project = cubeProject(texture: true)
        var image = Bitmap(width: size, height: size, fill: .white)
        for (x, y, color) in [(2, 2, red), (3, 2, green), (4, 2, blue), (2, 3, red)] { image[x, y] = color }
        project.textures[0].bitmap = image
        let d = Driver(project, renderer)
        d.editor.document.mode = .paint
        d.editor.paintLayout = layout
        d.editor.tool = tool
        d.editor.selectionShape = .rectangle
        d.editor.color = blue
        d.settle(0.05)
        d.canvas.fit()
        return d
    }

    private static func image(_ d: Driver) -> Bitmap { d.editor.project.textures[0].paintTarget.bitmap }
    /// Punto del lienzo en el centro de un píxel, o en cualquier coordenada de la textura con `at`.
    private static func spot(_ d: Driver, at p: V2) -> CGPoint {
        let size = Double(d.editor.project.textures[0].width) * d.canvas.zoom
        return CGPoint(x: (Double(d.canvas.bounds.width) - size) / 2 + p.x * d.canvas.zoom, y: (Double(d.canvas.bounds.height) - size) / 2 + p.y * d.canvas.zoom)
    }
    private static func spot(_ d: Driver, _ x: Int, _ y: Int) -> CGPoint { spot(d, at: V2(Double(x) + 0.5, Double(y) + 0.5)) }
    private static func choose(_ d: Driver, _ x: Int, _ y: Int, _ w: Int, _ h: Int) { d.drag(d.canvas, [spot(d, x, y), spot(d, x + w - 1, y + h - 1)]) }
    private static func colors(_ d: Driver, _ x: Int, _ y: Int, _ w: Int, _ h: Int) -> [Pixel] { (0..<h).flatMap { r in (0..<w).map { image(d)[x + $0, y + r] } } }
    private static func count(_ d: Driver, _ color: Pixel) -> Int { image(d).pixels.filter { $0 == color }.count }

    static func pixelSelection(_ renderer: Renderer) {
        let mark = [red, green, blue, red, white, white]

        // Copiar y pegar, y mover lo pegado sin arruinar lo de abajo.
        do {
            let d = board(renderer)
            choose(d, 2, 2, 3, 2)
            SelfTest.expect(d.editor.mask?.count == 6, "elige 3 × 2: \(d.editor.mask?.count ?? 0)")
            let before = image(d).pixels
            d.key("c", code: 8, .command)
            SelfTest.expect(d.editor.document.undoSteps.isEmpty && image(d).pixels == before, "copiar no cambia nada")
            d.key("v", code: 9, .command)
            SelfTest.expect(colors(d, 2, 2, 3, 2) == mark && d.editor.tool == .select && d.editor.mask?.count == 6, "pegar lo pone en su lugar y queda elegido")
            d.drag(d.canvas, [spot(d, 3, 2), spot(d, 13, 12)])
            SelfTest.expect(colors(d, 12, 12, 3, 2) == mark, "lo pegado se arrastra")
            SelfTest.expect(colors(d, 2, 2, 3, 2) == mark, "y lo original sigue ahí")
            d.drag(d.canvas, [spot(d, 13, 12), spot(d, 23, 22)])
            SelfTest.expect(colors(d, 12, 12, 3, 2).allSatisfy { $0 == white } && colors(d, 22, 22, 3, 2) == mark, "moverlo otra vez no deja un agujero")
            SelfTest.expect(d.canvas.measure.isHidden, "la medida se va al soltar")
            d.key("z", code: 6, .command)
            SelfTest.expect(colors(d, 12, 12, 3, 2) == mark && d.editor.mask?.bounds == PixelRect(x: 12, y: 12, width: 3, height: 2), "deshacer trae la pieza y su selección: \(String(describing: d.editor.mask?.bounds))")
            d.drag(d.canvas, [spot(d, 13, 12), spot(d, 13, 20)])
            SelfTest.expect(colors(d, 12, 12, 3, 2).allSatisfy { $0 == white }, "después de deshacer sigue siendo la misma pieza")
            d.key("z", code: 6, .command); d.key("z", code: 6, .command); d.key("z", code: 6, .command)
            SelfTest.expect(image(d).pixels == before && !d.editor.document.canUndo, "deshacer todo vuelve al principio")
        }
        do {
            let d = board(renderer)
            choose(d, 2, 2, 3, 2)
            d.key("x", code: 7, .command)
            SelfTest.expect(colors(d, 2, 2, 3, 2).allSatisfy { $0.w == 0 }, "cortar deja transparente")
            d.key("v", code: 9, .command)
            SelfTest.expect(colors(d, 2, 2, 3, 2) == mark, "y pegar lo devuelve al mismo lugar")
            d.key("", code: 51)
            SelfTest.expect(colors(d, 2, 2, 3, 2).allSatisfy { $0.w == 0 } && d.editor.mask == nil, "borrar una pieza deja lo que había debajo")
        }
        // Una imagen de otro programa va al centro de lo que se ve.
        do {
            let d = board(renderer)
            Clipboard.board.clearContents()
            Clipboard.board.setData(Bitmap(width: 6, height: 4, fill: green).pngData, forType: .png)
            d.key("v", code: 9, .command)
            SelfTest.expect(d.editor.mask?.bounds == PixelRect(x: 13, y: 14, width: 6, height: 4) && count(d, green) == 25, "una imagen de afuera se pega al centro: \(String(describing: d.editor.mask?.bounds))")
            Clipboard.board.clearContents()
            let steps = d.editor.document.undoSteps.count
            d.key("v", code: 9, .command)
            SelfTest.expect(d.editor.document.undoSteps.count == steps && !d.editor.statusText.isEmpty, "sin nada copiado, avisa")
        }

        // Manijas: escalar, volver y girar sin perder nada.
        do {
            let d = board(renderer)
            choose(d, 2, 2, 3, 2)
            let gap = 9 / d.canvas.zoom
            d.drag(d.canvas, [spot(d, at: V2(5 + gap, 4 + gap)), spot(d, at: V2(8 + gap, 6 + gap))])
            SelfTest.expect(d.editor.mask?.bounds == PixelRect(x: 2, y: 2, width: 6, height: 4), "la esquina escala: \(String(describing: d.editor.mask?.bounds))")
            SelfTest.expect(image(d)[2, 2] == red && image(d)[3, 3] == red && image(d)[4, 3] == green && image(d)[7, 2] == blue && image(d)[2, 5] == red, "cada píxel queda de 2 × 2")
            d.drag(d.canvas, [spot(d, at: V2(8 + gap, 6 + gap)), spot(d, at: V2(5 + gap, 4 + gap))])
            SelfTest.expect(colors(d, 2, 2, 3, 2) == mark && colors(d, 5, 2, 3, 4).allSatisfy { $0.w == 0 || $0 == white }, "volver al tamaño original devuelve el mismo dibujo")
            d.drag(d.canvas, [spot(d, at: V2(5 + gap, 4 + gap)), spot(d, at: V2(5 + gap, 14 + gap))], flags: .shift)
            let area = d.editor.mask!.bounds!
            SelfTest.expect(area.width * 2 == area.height * 3 && area.height > 6, "⇧ mantiene la proporción: \(area.width) × \(area.height)")
        }
        do {
            let d = board(renderer)
            choose(d, 2, 2, 3, 2)
            d.drag(d.canvas, [spot(d, 3, 2), spot(d, 15, 15)])
            let base = d.editor.mask!.bounds!, center = V2(Double(base.x) + 1.5, Double(base.y) + 1), reach = 1 + 9 * 3.2 / d.canvas.zoom
            // Un cuarto de vuelta desde la manija redonda.
            d.drag(d.canvas, [spot(d, at: center + V2(0, -reach)), spot(d, at: center + V2(reach * 0.7, -reach * 0.7)), spot(d, at: center + V2(reach, 0))], flags: .shift)
            let turned = d.editor.mask!.bounds!
            SelfTest.expect(turned.width == 2 && turned.height == 3, "girar 90° da vuelta la pieza: \(turned.width) × \(turned.height)")
            SelfTest.expect(colors(d, turned.x, turned.y, 2, 3) == [red, red, white, green, white, blue], "con cada color en su sitio")
            for _ in 0..<3 { d.editor.perform("rotate_texture_cw") }
            SelfTest.expect(d.editor.mask?.bounds == base && colors(d, base.x, base.y, 3, 2) == mark, "cuatro giros la dejan donde estaba: \(String(describing: d.editor.mask?.bounds))")
            d.key("h", code: 4, .shift)
            SelfTest.expect(colors(d, base.x, base.y, 3, 2) == [blue, green, red, white, white, red], "⇧H la espeja")
            d.key("v", code: 9, .shift)
            SelfTest.expect(colors(d, base.x, base.y, 3, 2) == [white, white, red, blue, green, red], "⇧V la da vuelta")
            d.key("h", code: 4, .shift); d.key("v", code: 9, .shift)
            SelfTest.expect(colors(d, base.x, base.y, 3, 2) == mark, "repetir las deshace")
            // Un giro libre y de vuelta: la pieza guarda su original.
            d.editor.transformPixels("prueba") { $0.angle = radians(33) }
            SelfTest.expect((d.editor.mask?.count ?? 0) >= 4 && d.editor.mask?.count ?? 0 <= 9, "un giro libre conserva el tamaño: \(d.editor.mask?.count ?? 0)")
            d.editor.transformPixels("prueba") { $0.angle = 0 }
            SelfTest.expect(colors(d, base.x, base.y, 3, 2) == mark, "volver a cero devuelve el dibujo original")
            d.key("", code: 124); d.key("", code: 125); d.key("", code: 125)
            SelfTest.expect(d.editor.mask?.bounds == PixelRect(x: base.x + 1, y: base.y + 2, width: 3, height: 2), "las flechas la corren de a un píxel")
        }
        // Sin nada elegido, voltear es de toda la textura.
        do {
            let d = board(renderer)
            d.key("h", code: 4, .shift)
            SelfTest.expect(image(d)[29, 2] == red && image(d)[27, 2] == blue, "sin selección voltea la textura entera")
            d.editor.document.mode = .edit
            let before = image(d).pixels
            for (key, code) in [("h", UInt16(4)), ("v", 9)] { d.key(key, code: code, .shift) }
            SelfTest.expect(image(d).pixels == before, "mientras se modela, ⇧H y ⇧V no tocan la textura")
        }
        // Una pieza grande se arrastra sin tirones.
        do {
            let d = board(renderer, size: 512)
            d.key("a", code: 0, .command)
            d.editor.document.begin("prueba")
            if var piece = d.editor.liftPixels(d.editor.activeTexture!.id) {
                let start = Date()
                for _ in 0..<3 { piece.box.center.x += 3; d.editor.placePixels(piece) }
                print("mover 512 × 512: \(Int(Date().timeIntervalSince(start) / 3 * 1000)) ms")
                piece.box.angle = 0.4
                let turn = Date()
                for _ in 0..<2 { piece.box.angle += 0.1; d.editor.placePixels(piece) }
                print("girar 512 × 512: \(Int(Date().timeIntervalSince(turn) / 2 * 1000)) ms")
            }
            d.editor.document.cancel()
        }
        do {
            let d = board(renderer)
            choose(d, 2, 2, 3, 2)
            d.key("d", code: 2, .command)
            SelfTest.expect(colors(d, 5, 2, 3, 2) == mark && colors(d, 2, 2, 3, 2) == mark && d.editor.mask?.bounds?.x == 5, "duplicar la deja al lado")
            d.drag(d.canvas, [spot(d, 6, 2), spot(d, 6, 10)], flags: .option)
            SelfTest.expect(colors(d, 5, 2, 3, 2) == mark && colors(d, 5, 10, 3, 2) == mark, "⌥ arrastrar deja otra copia")
            d.click(d.canvas, spot(d, 6, 10))
            SelfTest.expect(d.editor.mask != nil && d.editor.document.undoSteps.count == 2, "un clic sobre la pieza no la suelta ni agrega pasos: \(d.editor.document.undoSteps.count)")
            d.key("\r", code: 36)
            SelfTest.expect(d.editor.mask == nil && colors(d, 5, 10, 3, 2) == mark, "Intro la suelta en su lugar")
            // Afuera no se pierde del todo.
            choose(d, 2, 2, 3, 2)
            d.drag(d.canvas, [spot(d, 3, 2), spot(d, 3, -20)])
            SelfTest.expect(d.editor.mask?.isEmpty == false, "arrastrada afuera siempre queda un borde para agarrarla")
        }

        // Dibujar dentro de lo elegido, con cada herramienta y en las dos vistas.
        for tool in [Tool.pencil, .eraser, .spray, .fill, .shape, .gradient, .blur] {
            let d = board(renderer, tool), inside = PixelRect(x: 10, y: 10, width: 8, height: 8)
            d.editor.setMask(.rectangle(inside, width: 32, height: 32))
            d.editor.brush.size = tool == .spray ? 4 : [.pencil, .eraser].contains(tool) ? 3 : 1
            d.editor.eraserSize = 3
            d.editor.shapeKind = .filledRectangle
            if tool == .blur { d.editor.editTexture("prueba") { for y in 0..<32 { $0.bitmap[13, y] = red } } }
            let before = image(d)
            d.drag(d.canvas, [spot(d, 12, 12), tool == .spray ? spot(d, 16, 16) : spot(d, 26, 26)], release: {
                // Las gotas caen de a poco: con la Mac ocupada puede tardar en pintar la primera adentro.
                let limit = Date().addingTimeInterval(4)
                while tool == .spray, image(d).isSame(as: before), Date() < limit { d.settle(0.05) }
            })
            var changed: [PixelPoint] = []
            for y in 0..<32 { for x in 0..<32 where image(d)[x, y] != before[x, y] { changed.append(PixelPoint(x, y)) } }
            SelfTest.expect(!changed.isEmpty && changed.allSatisfy { inside.contains($0.x, $0.y) }, "\(tool.title): pinta solo dentro de lo elegido, \(changed.count) píxeles")
            SelfTest.expect(d.editor.mask?.bounds == inside, "\(tool.title): la selección queda")
        }
        do {
            let d = board(renderer, .pencil)
            d.editor.setMask(.rectangle(PixelRect(x: 10, y: 10, width: 8, height: 8), width: 32, height: 32))
            d.drag(d.canvas, [spot(d, 20, 25), spot(d, 28, 25)])
            SelfTest.expect(!d.editor.document.canUndo && !d.editor.statusText.isEmpty, "pintar afuera explica por qué no pinta y no deja un paso vacío")
            d.key("a", code: 0, [.command, .shift])
            d.drag(d.canvas, [spot(d, 20, 25), spot(d, 28, 25)])
            SelfTest.expect(count(d, blue) == 10, "sin selección vuelve a pintar en todos lados: \(count(d, blue))")
        }
        do {
            // Sobre el modelo, la selección también limita.
            let d = board(renderer, .pencil, layout: .model)
            d.editor.brush.size = 5
            d.editor.setMask(.rectangle(PixelRect(x: 0, y: 0, width: 8, height: 32), width: 32, height: 32))
            let before = image(d)
            d.drag(d.viewport, [d.screen(V3(-3, 4, -4)), d.screen(V3(3, 4, -4))])
            var outside = 0, inside = 0
            for y in 0..<32 { for x in 0..<32 where image(d)[x, y] != before[x, y] { if x < 8 { inside += 1 } else { outside += 1 } } }
            SelfTest.expect(inside > 0 && outside == 0, "sobre el modelo pinta dentro de lo elegido: \(inside) adentro y \(outside) afuera")
        }

        // Rellenar, borde y elegir lo pintado.
        do {
            let d = board(renderer)
            choose(d, 10, 10, 6, 5)
            d.key("", code: 51, .option)
            SelfTest.expect(count(d, blue) == 31, "⌥⌫ rellena lo elegido: \(count(d, blue))")
            d.key("z", code: 6, .command)
            d.editor.brush.size = 1
            d.editor.perform("stroke_pixels")
            SelfTest.expect(count(d, blue) == 1 + 18, "el borde pinta solo el contorno: \(count(d, blue))")
            d.key("z", code: 6, .command)
            d.key("a", code: 0, .command)
            d.editor.perform("stroke_pixels")
            SelfTest.expect(count(d, blue) == 1 + 124, "con todo elegido, el borde es el de la textura: \(count(d, blue))")
            let c = board(renderer)
            c.editor.editTexture("prueba") { texture in texture.bitmap = Bitmap(width: 32, height: 32); for x in 4..<9 { texture.bitmap[x, 6] = red } }
            c.editor.perform("select_painted_pixels")
            SelfTest.expect(c.editor.mask?.count == 5, "elige lo que tiene color: \(c.editor.mask?.count ?? 0)")
            c.editor.setMask(nil)
            let before = image(c).pixels
            c.editor.perform("wrap_texture_half")
            SelfTest.expect(image(c)[20, 22] == red && image(c)[4, 6].w == 0, "corre media textura")
            c.editor.perform("wrap_texture_half")
            SelfTest.expect(image(c).pixels == before, "y otra vez la deja igual")
        }

        // Lazo por puntos.
        do {
            let d = board(renderer)
            d.key("q", code: 12, .shift)
            SelfTest.expect(d.editor.selectionShape == .polygon && d.editor.tool == .select, "⇧Q pasa al lazo por puntos")
            let corners = [(4, 4), (20, 4), (20, 20), (4, 20)]
            for (x, y) in corners { d.click(d.canvas, spot(d, x, y)) }
            SelfTest.expect(d.canvas.lassoPoints.count == 4 && d.editor.mask == nil, "cada clic marca un punto: \(d.canvas.lassoPoints.count)")
            d.click(d.canvas, spot(d, 4, 4))
            SelfTest.expect(d.editor.mask?.count == 17 * 17 && d.canvas.lassoPoints.isEmpty, "el primer punto cierra: \(d.editor.mask?.count ?? 0)")
            d.editor.setMask(nil)
            for (x, y) in corners + [(28, 28)] { d.click(d.canvas, spot(d, x, y)) }
            d.key("", code: 51)
            SelfTest.expect(d.canvas.lassoPoints.count == 4 && !d.editor.document.canUndo, "Retroceso quita el último punto")
            d.key("\r", code: 36)
            SelfTest.expect(d.editor.mask?.count == 17 * 17, "Intro cierra")
            d.editor.setMask(nil)
            d.click(d.canvas, spot(d, 4, 4)); d.click(d.canvas, spot(d, 9, 4))
            d.key("\u{1b}", code: 53)
            SelfTest.expect(d.canvas.lassoPoints.isEmpty && d.editor.mask == nil, "Escape lo abandona")
            d.click(d.canvas, spot(d, 4, 4)); d.click(d.canvas, spot(d, 9, 4))
            d.key("b", code: 11)
            SelfTest.expect(d.editor.tool == .pencil && d.canvas.lassoPoints.isEmpty, "cambiar de herramienta también")
            for (key, code, flags, shape) in [("q", UInt16(12), NSEvent.ModifierFlags(), SelectionShape.lasso), ("w", 13, [], .wand), ("m", 46, .shift, .ellipse)] {
                d.key(key, code: code, flags)
                SelfTest.expect(d.editor.selectionShape == shape && d.editor.tool == .select, "atajo de \(shape.title)")
            }
            // La varita elige de nuevo aunque el clic caiga dentro de lo elegido.
            d.editor.selectionShape = .wand
            d.key("a", code: 0, .command)
            d.click(d.canvas, spot(d, 3, 2))
            SelfTest.expect(d.editor.mask?.count == 1, "la varita elige de nuevo dentro de lo elegido: \(d.editor.mask?.count ?? 0)")
        }

        // Texto.
        do {
            for smooth in [false, true] {
                let text = PixelCommands.render("Hola", font: "", size: 12, smooth: smooth, color: blue)
                let alphas = Set((text?.pixels ?? []).map(\.w))
                SelfTest.expect((text?.width ?? 0) > 12 && (text?.height ?? 0) > 5 && (smooth ? alphas.count > 2 : alphas == [0, 255]), "texto \(smooth ? "suave" : "en píxeles enteros"): \(text?.width ?? 0) × \(text?.height ?? 0), \(alphas.count) niveles")
            }
            // Las letras no se tocan: entre las tres hay columnas vacías.
            if let text = PixelCommands.render("ABC", font: "Geneva", size: 9, smooth: false, color: blue) {
                let empty = (0..<text.width).filter { x in (0..<text.height).allSatisfy { text[x, $0].w == 0 } }
                SelfTest.expect(empty.count == 2 && text.height <= 8, "ABC separadas, \(text.width) × \(text.height), columnas vacías \(empty)")
                if let path = ProcessInfo.processInfo.environment["BLOCKPIXEL_SHOTS"] {
                    let all = ["Hola ABC año 123", "¡Ñandú! Çedilla", "日本語 한국어", "مرحبا"].compactMap { PixelCommands.render($0, font: "Geneva", size: 9, smooth: false, color: .black) }
                    var sheet = Bitmap(width: 110, height: all.reduce(4) { $0 + $1.height + 4 }, fill: .white), y = 4
                    for image in all { sheet.draw(image, atX: 4, y: y); y += image.height + 4 }
                    try? sheet.scaled(width: sheet.width * 6, height: sheet.height * 6).pngData.write(to: URL(fileURLWithPath: path + "/texto.png"))
                }
            }
            SelfTest.expect(PixelCommands.render("  ", font: "", size: 12, smooth: false, color: blue) == nil, "sin letras no hay nada que insertar")
            let d = board(renderer, size: 64), window = d.window.window!, before = image(d).pixels
            window.orderFrontRegardless()
            d.editor.perform("insert_pixel_text")
            d.settle(0.4)
            SelfTest.expect(SheetPresenter.current(window) != nil && image(d).pixels != before && d.editor.mask != nil, "el texto se ve mientras se escribe")
            if let panel = SheetPresenter.current(window) {
                let canvas = window.convertToScreen(d.canvas.convert(d.canvas.bounds, to: nil)), overlap = panel.frame.intersection(canvas)
                SelfTest.expect(overlap.isEmpty || overlap.width < canvas.width * 0.15, "el diálogo no tapa la textura: \(overlap)")
            }
            pressReturn(d, window)
            SelfTest.expect(d.editor.document.undoSteps.count == 1 && d.editor.floatingPixels != nil, "queda como pieza para acomodarla")
            let area = d.editor.mask!.bounds!
            d.drag(d.canvas, [spot(d, area.x + 2, area.y + 2), spot(d, area.x + 2, area.y + 12)])
            SelfTest.expect((area.y..<area.y + 10).allSatisfy { y in (0..<64).allSatisfy { image(d)[$0, y] == before[y * 64 + $0] } }, "moverlo no deja rastro")
            d.key("z", code: 6, .command); d.key("z", code: 6, .command)
            SelfTest.expect(image(d).pixels == before && d.editor.mask == nil, "deshacer lo quita con su selección")
            window.orderBack(nil)
        }

        // Con capas: pegar crea una, y mover más allá de una capa chica no corta nada.
        do {
            let d = board(renderer)
            d.editor.editTexture("prueba") { texture in
                texture.enableLayers()
                var small = Layer(name: "chica", bitmap: Bitmap(width: 4, height: 4, fill: red))
                (small.x, small.y) = (6, 6)
                texture.layers.append(small)
                texture.selectedLayer = small.id
                texture.composite()
            }
            choose(d, 6, 6, 4, 4)
            d.drag(d.canvas, [spot(d, 7, 7), spot(d, 21, 21)])
            let whole = d.editor.project.textures[0].bitmap
            SelfTest.expect((20..<24).allSatisfy { y in (20..<24).allSatisfy { whole[$0, y] == red } } && whole[7, 7] == white, "mover fuera de una capa chica no corta la pieza")
            d.key("c", code: 8, .command); d.key("v", code: 9, .command)
            SelfTest.expect(d.editor.project.textures[0].layers.count == 3 && d.editor.mask?.count == 16, "con capas, pegar crea una nueva")
        }
    }
}
