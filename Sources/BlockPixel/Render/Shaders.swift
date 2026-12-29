/// Código Metal, compilado al arrancar para no depender de las herramientas de Xcode.
enum Shaders {
    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct Frame {
        float4x4 viewProjection;
        float4x4 view;
        float4 eye;            // xyz cámara, w = 1 si es ortográfica
        float2 viewport;       // en píxeles
        float brightness;
        float time;
        uint viewMode;         // 0 textura, 1 sólido, 2 normales, 3 UV, 4 material, 5 pesos
        uint shading;
        uint toneMapping;
        float pixelScale;
    };

    struct NodeData {
        float4x4 model;
        float4x4 normal;
        float4 tint;           // rgb y fuerza del resaltado
    };

    struct Skin {
        ushort4 joints;
        float4 weights;
    };

    struct Vertex {
        packed_float3 position;
        packed_float3 normal;
        packed_float2 uv;
        uint node;
        uint color;
        uint skin;
        uint face;
    };

    struct Material {
        float frame;
        float nextFrame;
        float frameMix;
        float frameCount;
        uint wrap;             // 0 limitada, 1 repetir, 2 borde
        uint hasTexture;
        uint kind;             // 0 normal, 1 emisiva, 2 aditiva, 3 por capas
        uint sides;            // 0 ambas caras, 1 solo frente
        float2 size;
        uint maps;             // bits: 1 normal, 2 mer, 4 altura
        float opacity;
        float4 baseColor;
        float4 mer;
    };

    struct Varying {
        float4 clip [[position]];
        float3 world;
        float3 normal;
        float2 uv [[centroid_perspective]];
        float4 color;
        float4 tint [[flat]];
    };

    static float4 unpack(uint c) {
        return float4(float(c & 255), float((c >> 8) & 255), float((c >> 16) & 255), float(c >> 24)) / 255.0;
    }

    vertex Varying meshVertex(uint id [[vertex_id]],
                              const device Vertex *vertices [[buffer(0)]],
                              const device NodeData *nodes [[buffer(1)]],
                              constant Frame &frame [[buffer(2)]],
                              const device Skin *skins [[buffer(3)]],
                              const device float4x4 *joints [[buffer(4)]]) {
        Vertex v = vertices[id];
        NodeData node = nodes[v.node];
        float4 world = node.model * float4(float3(v.position), 1);
        float3 normal = (node.normal * float4(float3(v.normal), 0)).xyz;
        if (v.skin != 0xFFFFFFFF) {
            Skin skin = skins[v.skin];
            float4 p = 0;
            float3 n = 0;
            for (int i = 0; i < 4; i++) {
                if (skin.weights[i] <= 0) continue;
                float4x4 joint = joints[skin.joints[i]];
                p += joint * world * skin.weights[i];
                n += (joint * float4(normal, 0)).xyz * skin.weights[i];
            }
            world = float4(p.xyz, 1);
            normal = n;
        }
        Varying out;
        out.clip = frame.viewProjection * world;
        out.world = world.xyz;
        out.normal = normal;
        out.uv = float2(v.uv);
        out.color = unpack(v.color);
        out.tint = node.tint;
        return out;
    }

    // Sombreado por orientación de Blockbench: sin luces, estable al orbitar.
    static float blockShade(float3 n) {
        float y = (1.0 + n.y) * 0.5;
        return y * 0.5 + n.x * n.x * -0.15 + n.z * n.z * 0.05 + 0.5;
    }

    static float4 sampleFrame(texture2d<float> image, float2 uv, float index, constant Material &m) {
        // La UV mide un cuadro; las animadas apilan cuadros en vertical.
        if (m.wrap == 0 && (any(uv < 0) || any(uv > 1))) return float4(0);
        float2 local = m.wrap == 1 ? fract(uv) : clamp(uv, 0.0, 0.999999);
        float2 full = float2(local.x, (local.y + index) / m.frameCount);
        uint2 size = uint2(image.get_width(), image.get_height());
        uint2 texel = min(uint2(full * float2(size)), size - 1);
        return image.read(texel);
    }

    static float4 sampleTexture(texture2d<float> image, float2 uv, constant Material &m) {
        float4 color = sampleFrame(image, uv, m.frame, m);
        if (m.frameMix > 0) color = mix(color, sampleFrame(image, uv, m.nextFrame, m), m.frameMix);
        return color;
    }

    static float3 toneMap(float3 c, uint mode) {
        switch (mode) {
        case 2: return c / (1 + c) * 2.0;
        case 3: { float3 x = max(float3(0), c - 0.004); return pow((x * (6.2 * x + 0.5)) / (x * (6.2 * x + 1.7) + 0.06), 1.0); }
        case 4: case 5: case 6: return saturate((c * (2.51 * c + 0.03)) / (c * (2.43 * c + 0.59) + 0.14));
        default: return c;
        }
    }

    static float3 heat(float w) {
        return saturate(float3(w * 2 - 0.6, 1 - abs(w * 2 - 1), 1 - w * 2));
    }

    /// Cara vista desde atrás al editar: puntos de su color y un velo tenue, para saber que está sin tapar lo demás.
    static float4 dotted(float4 color, float2 pixel, constant Frame &frame) {
        if (color.a < 0.004) discard_fragment();
        float2 p = pixel / (8.0 * frame.pixelScale);
        p.x += fmod(floor(p.y), 2.0) * 0.5;
        color.a = length(fract(p) - 0.5) < 0.2 ? 1.0 : 0.17;
        return color;
    }

    static float4 shade(Varying in, bool front, constant Frame &frame, constant Material &m,
                        texture2d<float> image, texture2d<float> normalMap, texture2d<float> merMap) {
        if (m.sides == 1 && !front) discard_fragment();
        float3 n = normalize(in.normal);
        if (!front) n = -n;
        float4 color = m.hasTexture ? sampleTexture(image, in.uv, m) : float4(in.color.rgb, 1);
        color.a *= m.opacity;
        float light = frame.shading ? blockShade(n) : 1.0;

        if (frame.viewMode == 1) {
            color = float4(float3(0.72, 0.74, 0.78), 1);
        } else if (frame.viewMode == 2) {
            float4 normals = float4(front ? n * 0.5 + 0.5 : float3(1, 0, 0.2), 1);
            return m.sides == 2 && !front ? dotted(normals, in.clip.xy, frame) : normals;
        } else if (frame.viewMode == 3) {
            // Damero para detectar UV estiradas o espejadas.
            float2 cell = in.uv * m.size;
            float check = fmod(floor(cell.x) + floor(cell.y), 2.0);
            float3 base = float3(fract(in.uv.x), fract(in.uv.y), 0.6);
            color = float4(mix(base * 0.75, base, abs(check)), 1);
        } else if (frame.viewMode == 5) {
            color = float4(heat(in.color.a), 1);
        } else if (frame.viewMode == 4) {
            float3 mer = m.mer.rgb;
            if (m.maps & 2) mer = sampleTexture(merMap, in.uv, m).rgb;
            if (m.maps & 1) {
                float3 t = sampleTexture(normalMap, in.uv, m).xyz * 2 - 1;
                float3 px = dfdx(in.world), py = dfdy(in.world);
                float2 ux = dfdx(in.uv), uy = dfdy(in.uv);
                float det = ux.x * uy.y - uy.x * ux.y;
                if (abs(det) > 1e-12) {
                    float3 tangent = normalize((px * uy.y - py * ux.y) / det);
                    float3 bitangent = normalize((py * ux.x - px * uy.x) / det);
                    n = normalize(tangent * t.x + bitangent * t.y + n * t.z);
                }
            }
            if (!m.hasTexture) color = m.baseColor;
            float3 view = frame.eye.w > 0.5 ? normalize(float3(frame.view[0][2], frame.view[1][2], frame.view[2][2]))
                                            : normalize(frame.eye.xyz - in.world);
            float3 sun = normalize(float3(0.4, 0.8, 0.45));
            float3 h = normalize(sun + view);
            float rough = clamp(mer.b, 0.04, 1.0);
            float a2 = pow(rough, 4);
            float nh = saturate(dot(n, h)), nl = saturate(dot(n, sun)), nv = max(dot(n, view), 1e-3);
            float d = a2 / (M_PI_F * pow(nh * nh * (a2 - 1) + 1, 2));
            float3 f0 = mix(float3(0.04), color.rgb, mer.r);
            float3 fresnel = f0 + (1 - f0) * pow(1 - saturate(dot(h, view)), 5);
            float k = pow(rough + 1, 2) / 8;
            float g = 1.0 / ((nv * (1 - k) + k) * (max(nl, 1e-3) * (1 - k) + k) * 4);
            float3 diffuse = color.rgb * (1 - mer.r);
            float3 r = reflect(-view, n);
            float3 sky = mix(float3(0.32, 0.30, 0.28), float3(0.75, 0.85, 1.0), saturate(r.y * 0.5 + 0.5));
            float3 lit = (diffuse + min(d, 40.0) * fresnel * g) * nl * 1.6 + diffuse * mix(0.35, 0.6, n.y * 0.5 + 0.5)
                       + sky * fresnel * (1 - rough * 0.8) * 0.8;
            color.rgb = mix(lit, color.rgb * 1.4, mer.g);
            light = 1;
        } else if (m.kind == 1) {
            light = 1;
        }
        color.rgb = toneMap(color.rgb * light * frame.brightness, frame.toneMapping);
        color.rgb = mix(color.rgb, in.tint.rgb, in.tint.a);
        return m.sides == 2 && !front ? dotted(color, in.clip.xy, frame) : color;
    }

    fragment float4 opaqueFragment(Varying in [[stage_in]], bool front [[front_facing]],
                                   constant Frame &frame [[buffer(0)]], constant Material &m [[buffer(1)]],
                                   texture2d<float> image [[texture(0)]], texture2d<float> normalMap [[texture(1)]],
                                   texture2d<float> merMap [[texture(2)]]) {
        float4 color = shade(in, front, frame, m, image, normalMap, merMap);
        if (color.a < 0.996) discard_fragment();
        return float4(color.rgb, 1);
    }

    fragment float4 blendedFragment(Varying in [[stage_in]], bool front [[front_facing]],
                                    constant Frame &frame [[buffer(0)]], constant Material &m [[buffer(1)]],
                                    texture2d<float> image [[texture(0)]], texture2d<float> normalMap [[texture(1)]],
                                    texture2d<float> merMap [[texture(2)]]) {
        float4 color = shade(in, front, frame, m, image, normalMap, merMap);
        if (m.kind != 2 && (color.a >= 0.996 || color.a < 0.004)) discard_fragment();
        return float4(color.rgb * color.a, m.kind == 2 ? 0 : color.a);
    }

    // MARK: Líneas con grosor en pantalla

    struct Line {
        packed_float3 a;
        float width;
        packed_float3 b;
        uint color;
    };

    struct LineVarying {
        float4 clip [[position]];
        float4 color;
    };

    vertex LineVarying lineVertex(uint id [[vertex_id]], uint instance [[instance_id]],
                                  const device Line *lines [[buffer(0)]], constant Frame &frame [[buffer(2)]],
                                  constant float &bias [[buffer(5)]]) {
        Line line = lines[instance];
        float4 a = frame.viewProjection * float4(float3(line.a), 1);
        float4 b = frame.viewProjection * float4(float3(line.b), 1);
        // Recorta contra el plano cercano para que no se inviertan las líneas que cruzan la cámara.
        const float near = 1e-4;
        if (a.w < near && b.w >= near) a = mix(a, b, (near - a.w) / (b.w - a.w));
        else if (b.w < near && a.w >= near) b = mix(b, a, (near - b.w) / (a.w - b.w));
        LineVarying out;
        out.color = unpack(line.color);
        if (a.w < near && b.w < near) { out.clip = float4(2, 2, 2, 1); return out; }
        float2 pa = a.xy / a.w * frame.viewport * 0.5, pb = b.xy / b.w * frame.viewport * 0.5;
        float2 direction = pb - pa;
        float size = length(direction);
        direction = size > 1e-5 ? direction / size : float2(1, 0);
        float2 side = float2(-direction.y, direction.x) * (id & 1 ? 0.5 : -0.5) * line.width * frame.pixelScale;
        float4 p = id < 2 ? a : b;
        p.xy += side / (frame.viewport * 0.5) * p.w;
        p.z -= bias * p.w;
        out.clip = p;
        return out;
    }

    fragment float4 flatFragment(LineVarying in [[stage_in]]) {
        return float4(in.color.rgb * in.color.a, in.color.a);
    }

    // MARK: Puntos

    struct Point {
        packed_float3 position;
        float size;
        uint color;
        uint border;
        uint round;
        uint pad;
    };

    struct PointVarying {
        float4 clip [[position]];
        float2 local;
        float size [[flat]];
        float4 color [[flat]];
        float4 border [[flat]];
        uint round [[flat]];
    };

    vertex PointVarying pointVertex(uint id [[vertex_id]], uint instance [[instance_id]],
                                    const device Point *points [[buffer(0)]], constant Frame &frame [[buffer(2)]],
                                    constant float &bias [[buffer(5)]]) {
        Point point = points[instance];
        float2 corner = float2(id & 1 ? 1 : -1, id & 2 ? 1 : -1);
        PointVarying out;
        out.clip = frame.viewProjection * float4(float3(point.position), 1);
        float size = point.size * frame.pixelScale;
        out.clip.xy += corner * size / frame.viewport * out.clip.w;
        out.clip.z -= bias * out.clip.w;
        out.local = corner;
        out.size = size;
        out.color = unpack(point.color);
        out.border = unpack(point.border);
        out.round = point.round;
        return out;
    }

    fragment float4 pointFragment(PointVarying in [[stage_in]]) {
        float distance = in.round ? length(in.local) : max(abs(in.local.x), abs(in.local.y));
        float edge = 2.0 / in.size;
        float alpha = in.round ? 1 - smoothstep(1 - edge, 1.0, distance) : 1;
        if (alpha <= 0) discard_fragment();
        float4 color = distance > 1 - edge * 1.8 ? in.border : in.color;
        color.a *= alpha;
        return float4(color.rgb * color.a, color.a);
    }

    // MARK: Triángulos de color y fondo

    struct Flat {
        packed_float3 position;
        uint color;
    };

    vertex LineVarying flatVertex(uint id [[vertex_id]], const device Flat *vertices [[buffer(0)]],
                                  constant Frame &frame [[buffer(2)]], constant float &bias [[buffer(5)]]) {
        LineVarying out;
        out.clip = frame.viewProjection * float4(float3(vertices[id].position), 1);
        out.clip.z -= bias * out.clip.w;
        out.color = unpack(vertices[id].color);
        return out;
    }

    struct BackgroundVarying { float4 clip [[position]]; };

    vertex BackgroundVarying backgroundVertex(uint id [[vertex_id]]) {
        BackgroundVarying out;
        out.clip = float4(id == 1 ? 3 : -1, id == 2 ? 3 : -1, 1, 1);
        return out;
    }

    struct Background { float4 top; float4 bottom; uint checker; float cell; };

    fragment float4 backgroundFragment(BackgroundVarying in [[stage_in]], constant Frame &frame [[buffer(0)]],
                                       constant Background &b [[buffer(1)]]) {
        float4 color = mix(b.top, b.bottom, in.clip.y / frame.viewport.y);
        if (b.checker) {
            float2 cell = floor(in.clip.xy / (b.cell * frame.pixelScale));
            if (fmod(cell.x + cell.y, 2.0) > 0.5) color.rgb += 0.018;
        }
        return color;
    }

    // MARK: Editor 2D

    struct Canvas {
        float4 rect;           // origen y tamaño del área dibujada, en píxeles de la textura
        float2 size;
        float opacity;
        uint checker;
        float4 checkerA;
        float4 checkerB;
        float shift;           // desplazamiento vertical, para el papel cebolla
        float pad;
    };

    struct CanvasVarying {
        float4 clip [[position]];
        float2 pixel;
    };

    vertex CanvasVarying canvasVertex(uint id [[vertex_id]], constant Canvas &canvas [[buffer(0)]], constant Frame &frame [[buffer(2)]]) {
        CanvasVarying out;
        out.pixel = canvas.rect.xy + float2(id & 1, id >> 1) * canvas.rect.zw;
        out.clip = frame.viewProjection * float4(out.pixel, 0, 1);
        return out;
    }

    fragment float4 canvasFragment(CanvasVarying in [[stage_in]], constant Canvas &canvas [[buffer(1)]], texture2d<float> image [[texture(0)]]) {
        float2 wrapped = fract((in.pixel + float2(0, canvas.shift)) / canvas.size) * canvas.size;
        uint2 texel = min(uint2(wrapped), uint2(image.get_width() - 1, image.get_height() - 1));
        float4 color = image.read(texel);
        color.a *= canvas.opacity;
        if (!canvas.checker) return float4(color.rgb * color.a, color.a);
        // Cuadros de fondo del tamaño de medio bloque, alineados con los píxeles.
        float cell = canvas.size.x >= 64 ? 8.0 : 4.0;
        float2 tile = floor(in.pixel / cell);
        float3 base = fmod(abs(tile.x + tile.y), 2.0) > 0.5 ? canvas.checkerA.rgb : canvas.checkerB.rgb;
        bool outside = any(in.pixel < 0) || any(in.pixel >= canvas.size);
        float3 mixed = mix(base, color.rgb, color.a);
        return float4(outside ? mix(base, mixed, 0.55) : mixed, 1);
    }
    """
}
