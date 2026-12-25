/// 仿真翻頁的 Metal 著色器。執行時才編譯（device.makeLibrary(source:)），不需要額外的編譯步驟。
/// 公式與 CurlGeometry.swift 相同，見 docs/page-turn.md 第 5 節。
enum CurlShaders {
    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct SheetUniforms {
        float2 size;      // 紙的寬高（點）
        float2 axis;      // 捲軸上一點 A
        float2 n;         // 從捲軸指向紙的自由端
        float2 origin;    // 書脊上端在畫面上的位置
        float2 stage;     // 畫面大小（點）
        float r;
        float active;
        float dir;        // 書脊在左：1；在右：-1
        float spread;
        float show;       // 單頁模式背面透字的程度
        float minShade;
        float edge;       // 紙邊陰影的不透明度
        float fade;       // 翻過書脊的部分淡成桌面的程度
        float4 paper;
        float4 desk;
    };

    struct QuadUniforms {
        float4 rect;
        float2 stage;
        float2 axis;
        float2 n;
        float2 origin;
        float shadow;
        float r;
        float shadowWidth;
        float dir;
        float2 size;
        float edge;
        float desk;       // 1：書頁外面的桌面
    };

    struct SheetVertex {
        float4 position [[position]];
        float2 uv [[centroid_perspective]];   // 在三角形裡面取樣，捲起的邊緣才不會有雜點
        float d [[centroid_perspective]];     // 離捲軸的距離
        float fromSpine [[centroid_perspective]];   // 捲起後離書脊多遠；負的是翻過去了
    };

    struct QuadVertex {
        float4 position [[position]];
        float2 uv;
        float2 stagePoint;
    };

    constexpr sampler pageSampler(filter::linear, address::clamp_to_edge);

    static float4 toClip(float2 s, float2 stage, float depth) {
        return float4(s.x / stage.x * 2.0 - 1.0, 1.0 - s.y / stage.y * 2.0, depth, 1.0);
    }

    // 翻過去平躺的紙，自由邊在底下留的淡影。q 是頁面座標，s 是離捲軸的距離
    static float edgeShade(float2 q, float s, float2 n, float2 size, float r, float edge) {
        if (edge <= 0.0 || s > 0.0) { return 1.0; }
        float2 p = q + n * (M_PI_F * r - 2.0 * s);
        float e = length(max(max(-p, p - size), 0.0));
        return 1.0 - edge * (1.0 - smoothstep(0.0, max(r, 4.0), e));
    }

    // 桌面上的影子：書頁外面沒有捲起的紙蓋著，影子要算過整個捲筒再淡掉，不能停在捲軸線上。
    // 捲筒正上方有兩層紙：上半圈離捲軸 r(π − φ)，下半圈離捲軸 rφ（越貼近桌面影子越淡）
    static float deskShade(float2 q, float s, float2 n, float2 size, float r, float edge) {
        float over = max(s - r, 0.0), w = max(r, 4.0);
        float t = r > 0.01 ? clamp(s / r, 0.0, 1.0) : 0.0;
        float2 foot = q - n * s;
        float2 p = foot + n * (s > 0.0 ? r * (M_PI_F - asin(t)) : M_PI_F * r - s);
        float2 l = foot + n * (r * asin(t));
        float e = length(float2(length(max(max(-p, p - size), 0.0)), over));
        float f = length(float2(length(max(max(-l, l - size), 0.0)), over));
        return 1.0 - edge * max(1.0 - smoothstep(0.0, w, e), t * (1.0 - smoothstep(0.0, w, f)));
    }

    vertex SheetVertex sheetVertex(uint id [[vertex_id]],
                                   const device float2 *mesh [[buffer(0)]],
                                   constant SheetUniforms &u [[buffer(1)]]) {
        float2 m = mesh[id];
        float2 p = m * u.size;
        float2 q = p;
        float z = 0.0;
        float d = -1.0;
        if (u.active > 0.5) {
            d = dot(p - u.axis, u.n);
            if (d > 0.0) {
                if (u.r > 0.01 && d < M_PI_F * u.r) {
                    float phi = d / u.r;
                    q = p - u.n * d + u.n * (u.r * sin(phi));
                    z = u.r * (1.0 - cos(phi));
                } else {
                    q = p - u.n * d - u.n * (d - M_PI_F * u.r);
                    z = 2.0 * u.r + 0.5;
                }
            }
        }
        SheetVertex out;
        float2 s = float2(u.origin.x + u.dir * q.x, u.origin.y + q.y);
        out.position = toClip(s, u.stage, 0.5 - z / 8000.0);
        out.uv = float2(u.dir > 0.0 ? m.x : 1.0 - m.x, m.y);
        out.d = d;
        out.fromSpine = q.x;
        return out;
    }

    fragment float4 sheetFragment(SheetVertex in [[stage_in]],
                                  constant SheetUniforms &u [[buffer(1)]],
                                  texture2d<float> front [[texture(0)]],
                                  texture2d<float> back [[texture(1)]]) {
        float phi = 0.0;
        if (u.active > 0.5 && in.d > 0.0) {
            phi = u.r > 0.01 ? min(in.d / u.r, M_PI_F) : M_PI_F;
        }
        float shade = mix(u.minShade, 1.0, abs(cos(phi)));
        float3 c;
        if (phi <= M_PI_2_F) {
            c = front.sample(pageSampler, in.uv).rgb;                                   // 正面
            if (u.active > 0.5) {
                float2 q = float2(u.dir > 0.0 ? in.uv.x : 1.0 - in.uv.x, in.uv.y) * u.size;
                shade *= edgeShade(q, in.d, u.n, u.size, u.r, u.edge);
            }
        } else if (u.spread > 0.5) {
            c = back.sample(pageSampler, float2(1.0 - in.uv.x, in.uv.y)).rgb;           // 背面：下一個跨頁
        } else {
            c = mix(u.paper.rgb, front.sample(pageSampler, in.uv).rgb, u.show);         // 背面：透字
        }
        // 深色的紙變暗看不出來，捲起的地方改用一道微光
        float dark = 1.0 - smoothstep(0.05, 0.35, dot(u.paper.rgb, float3(0.299, 0.587, 0.114)));
        float glow = (u.active > 0.5 && in.d > 0.0) ? 0.13 * dark * sin(phi) : 0.0;
        c = c * shade + glow;
        if (u.fade > 0.0 && in.fromSpine < 0.0) { c = mix(c, u.desk.rgb, u.fade); }
        return float4(c, 1.0);
    }

    vertex QuadVertex quadVertex(uint id [[vertex_id]], constant QuadUniforms &u [[buffer(1)]]) {
        float2 corner = float2(float(id & 1), float(id >> 1));
        QuadVertex out;
        out.stagePoint = u.rect.xy + corner * u.rect.zw;
        out.uv = corner;
        out.position = toClip(out.stagePoint, u.stage, 0.9);
        return out;
    }

    fragment float4 quadFragment(QuadVertex in [[stage_in]],
                                 constant QuadUniforms &u [[buffer(1)]],
                                 texture2d<float> page [[texture(0)]]) {
        float3 c = page.sample(pageSampler, in.uv).rgb;
        if (u.shadow > 0.0) {
            float2 q = float2((in.stagePoint.x - u.origin.x) * u.dir, in.stagePoint.y - u.origin.y);
            float s = dot(q - u.axis, u.n);
            // 少算 1.5 點：折邊剛好壓在一個像素中間時，底下露出來的部分也要有影子
            if (s > u.r - 1.5) {
                c *= 1.0 - u.shadow * (1.0 - smoothstep(u.r, u.r + u.shadowWidth, s));
            }
        }
        if (u.edge > 0.0) {
            float2 q = float2((in.stagePoint.x - u.origin.x) * u.dir, in.stagePoint.y - u.origin.y);
            float s = dot(q - u.axis, u.n);
            c *= u.desk > 0.5 ? deskShade(q, s, u.n, u.size, u.r, u.edge) : edgeShade(q, s, u.n, u.size, u.r, u.edge);
        }
        return float4(c, 1.0);
    }
    """
}
