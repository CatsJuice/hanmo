// 翰墨 App 图标渲染器：斜上方看下去的白瓷砚台，对高度场做光线步进再逐像素打光。
//
// 场景（单位是 1024 画布的像素，z 朝上）：
//   桌上铺宣纸（z=0）→ 砚台：外缘圆倒角、平的瓷沿、向内凹下去的内壁
//   → 墨池是一汪平的液面，涟漪是真的波（改变法线，扭曲反射）
//   → 瓷沿和内壁上的墨膜来自 inkmask，是一层薄而亮的墨，边缘会吃光
// 光：左上方一盏主光（软阴影）+ 天光环境（环境光遮蔽）+ 一扇窗的反射
// 相机：从前上方约 36° 俯视，看得到瓷沿的厚度、外侧壁、内壁和墨池的深度
// 坐标：x 向右，y 向前（朝观者），z 向上；x/y 与 1024 画布坐标一致，纸纹和墨迹图层按它取样
//
// 两种器形：round（圆砚，斜俯视）和 square（方形墨盘铺满整个图标，正俯视）。
//
// 用法：swiftc -O render.swift -o render && ./render paper.png inkmask.png out.png [尺寸] [round|square]

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

typealias V3 = SIMD3<Float>

@inline(__always) func dot(_ a: V3, _ b: V3) -> Float { (a * b).sum() }
@inline(__always) func norm(_ a: V3) -> V3 { a / sqrt(dot(a, a)) }
@inline(__always) func mix(_ a: V3, _ b: V3, _ t: Float) -> V3 { a + (b - a) * t }
@inline(__always) func clamp01(_ x: Float) -> Float { min(1, max(0, x)) }
@inline(__always) func smooth(_ e0: Float, _ e1: Float, _ x: Float) -> Float {
    let t = clamp01((x - e0) / (e1 - e0)); return t * t * (3 - 2 * t)
}
@inline(__always) func cross(_ a: V3, _ b: V3) -> V3 {
    V3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
}
@inline(__always) func reflect(_ i: V3, _ n: V3) -> V3 { i - 2 * dot(i, n) * n }
func hex(_ s: String) -> V3 {
    let v = UInt32(s.dropFirst(), radix: 16)!
    return V3(Float((v >> 16) & 255), Float((v >> 8) & 255), Float(v & 255)) / 255
}

// ---- 图像读写 ----------------------------------------------------------------

struct Image {
    let n: Int
    var rgba: [Float]
    init(path: String, size n: Int) {
        let url = URL(fileURLWithPath: path) as CFURL
        let src = CGImageSourceCreateWithURL(url, nil)!
        let img = CGImageSourceCreateImageAtIndex(src, 0, nil)!
        var bytes = [UInt8](repeating: 0, count: n * n * 4)
        let ctx = CGContext(data: &bytes, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: n, height: n))
        self.n = n
        rgba = bytes.map { Float($0) / 255 }
    }
    // 双线性采样，坐标是 1024 画布坐标
    func sample(_ x: Float, _ y: Float, _ c: Int, mirror: Bool = false) -> Float {
        var x = x, y = y
        if mirror {
            func m(_ v: Float) -> Float { let t = v.truncatingRemainder(dividingBy: 2048); let u = t < 0 ? t + 2048 : t; return u < 1024 ? u : 2048 - u }
            x = m(x); y = m(y)
        }
        let s = Float(n) / 1024
        let fx = min(max(x * s - 0.5, 0), Float(n - 2)), fy = min(max(y * s - 0.5, 0), Float(n - 2))
        let ix = Int(fx), iy = Int(fy), tx = fx - Float(ix), ty = fy - Float(iy)
        func at(_ i: Int, _ j: Int) -> Float { rgba[(j * n + i) * 4 + c] }
        let a = at(ix, iy) + (at(ix + 1, iy) - at(ix, iy)) * tx
        let b = at(ix, iy + 1) + (at(ix + 1, iy + 1) - at(ix, iy + 1)) * tx
        return a + (b - a) * ty
    }
}

func savePNG(_ px: [UInt8], _ n: Int, _ path: String) {
    var px = px
    let ctx = CGContext(data: &px, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    let img = ctx.makeImage()!
    let dst = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dst, img, nil)
    CGImageDestinationFinalize(dst)
}

// ---- 噪声 --------------------------------------------------------------------

@inline(__always) func hash(_ x: Int32, _ y: Int32) -> Float {
    var h = UInt32(bitPattern: x &* 374761393 &+ y &* 668265263)
    h = (h ^ (h >> 13)) &* 1274126177
    return Float((h ^ (h >> 16)) & 0xffff) / 65535
}
func vnoise(_ x: Float, _ y: Float) -> Float {
    let ix = Int32(floor(x)), iy = Int32(floor(y))
    var fx = x - floor(x), fy = y - floor(y)
    fx = fx * fx * (3 - 2 * fx); fy = fy * fy * (3 - 2 * fy)
    let a = hash(ix, iy), b = hash(ix + 1, iy), c = hash(ix, iy + 1), d = hash(ix + 1, iy + 1)
    return (a + (b - a) * fx) + ((c + (d - c) * fx) - (a + (b - a) * fx)) * fy
}
func fbm(_ x: Float, _ y: Float, _ oct: Int = 4) -> Float {
    var s: Float = 0, a: Float = 0.5, f: Float = 1, nrm: Float = 0
    for _ in 0..<oct { s += a * vnoise(x * f, y * f); nrm += a; a *= 0.5; f *= 2.03 }
    return s / nrm
}

// ---- 场景 --------------------------------------------------------------------

let args = CommandLine.arguments
let N = args.count > 4 ? Int(args[4])! : 2048
let SQUARE = args.count > 5 && args[5] == "square"
func toLinear(_ c: Float) -> Float { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
// 纸纹是 sRGB 的，转成线性再参与打光
let paper: Image = {
    var p = Image(path: args[1], size: N)
    for i in 0..<p.rgba.count where i % 4 != 3 { p.rgba[i] = toLinear(p.rgba[i]) }
    return p
}()
let mask = Image(path: args[2], size: N)

let CX: Float = 512, CY: Float = 512
let R: Float = 340                // 外径
let BEVEL: Float = 16             // 外缘圆角半径
let SIDE: Float = 5               // 外侧壁（近乎竖直）的水平宽度
let RIM: Float = 70               // 瓷沿高度
let R_IN: Float = 0.74 * R        // 瓷沿与内壁交线
let R_BOT: Float = 0.40 * R       // 内壁到底
let R_POOL: Float = 0.56 * R      // 液面与内壁交线
let WALL_BOTTOM: Float = 4

func wallH(_ r: Float) -> Float {
    // 余弦形的凹面：两头切线都是平的，瓷沿到内壁是圆滑过渡
    let t = clamp01((r - R_BOT) / (R_IN - R_BOT))
    return WALL_BOTTOM + (RIM - WALL_BOTTOM) * (0.5 - 0.5 * cos(Float.pi * t))
}
let LIQ = wallH(R_POOL)

// 瓷的高度（不含液面）；砚台外是 0
func porcelainH(_ r: Float) -> Float {
    if r >= R + SIDE { return 0 }
    if r > R {
        // 外侧壁：几乎竖直，底部收一点圆
        let u = (r - R) / SIDE
        return (RIM - BEVEL) * (1 - u * u)
    }
    if r > R - BEVEL {
        // 瓷沿外缘四分之一圆角
        let u = r - (R - BEVEL)
        return RIM - BEVEL + sqrt(max(0, BEVEL * BEVEL - u * u))
    }
    if r > R_IN {
        // 瓷沿的截面是微微拱起的，光在上面才有过渡；内缘留一道清楚的棱
        let rc = (R_IN + R - BEVEL) / 2, hw = (R - BEVEL - R_IN) / 2
        let q = (r - rc) / hw
        return RIM + 5 - 5 * q * q
    }
    return wallH(r)
}
// ---- 方形墨盘 ----------------------------------------------------------------
// 外形是圆角方，比图标的圆角蒙版略大，裁掉后只看得到盘子本身。
// 用「离外缘往里有多远」s 来描述截面：外缘圆角 → 宽而平的盘沿 → 陡的内壁 → 墨面
let SQ_A: Float = 540          // 外形半边长（比画布略大）
let SQ_RC: Float = 250         // 外形圆角
let SQ_BEV: Float = 22         // 外缘圆角
let SQ_IN: Float = 124         // 盘沿内缘离外缘的距离
let SQ_WALL: Float = 40        // 内壁的水平宽度（越小越陡）
let SQ_DEPTH: Float = 78       // 最深处（墨池底）的深度
let SQ_RIM: Float = 70         // 盘沿高度

func sqS(_ x: Float, _ y: Float) -> Float {
    let px = abs(x - CX) - (SQ_A - SQ_RC), py = abs(y - CY) - (SQ_A - SQ_RC)
    return -(hypot(max(px, 0), max(py, 0)) + min(max(px, py), 0) - SQ_RC)
}
// 盘沿和内壁（只和离外缘的距离 s 有关）
func sqWall(_ s: Float) -> Float {
    if s <= 0 { return 0 }
    if s < SQ_BEV {
        let u = SQ_BEV - s
        return SQ_RIM - SQ_BEV + sqrt(max(0, SQ_BEV * SQ_BEV - u * u))
    }
    if s < SQ_IN {
        // 盘沿微微拱起
        let q = (s - (SQ_BEV + SQ_IN) / 2) / ((SQ_IN - SQ_BEV) / 2)
        return SQ_RIM + 3 - 3 * q * q
    }
    let t = clamp01((s - SQ_IN) / SQ_WALL)
    // 内缘收一个小圆角，往下是陡壁，底部再圆一下
    let k = t < 0.2 ? 2.5 * t * t : (t < 0.8 ? 0.1 + (t - 0.2) * 1.333 : 1 - 2.5 * (1 - t) * (1 - t))
    return SQ_RIM - SQ_DEPTH * k
}
// 砚底：上方是深的墨池（月池），往下抬成浅浅的砚堂；池边线中间往下弯
func sqFloor(_ x: Float, _ y: Float) -> Float {
    let half = SQ_A - SQ_IN
    var v = (y - (CY - half)) / (2 * half)
    let xx = (x - CX) / half
    v -= 0.20 * (1 - xx * xx)
    let deep = 1 - smooth(0.26, 0.66, v)
    // 砚堂本身也是一个很浅的凹面
    let dish = 4 * (1 - xx * xx) * smooth(0.5, 0.9, v) * (1 - smooth(0.9, 1.1, v))
    return SQ_RIM - SQ_SHALLOW - (SQ_DEPTH - SQ_SHALLOW) * deep - dish
}
@inline(__always) func smax(_ a: Float, _ b: Float, _ k: Float) -> Float {
    let h = clamp01(0.5 + 0.5 * (a - b) / k)
    return b + (a - b) * h + k * h * (1 - h)
}
func sqH(_ x: Float, _ y: Float) -> Float {
    let s = sqS(x, y)
    if s < SQ_IN { return sqWall(s) }
    return smax(sqWall(s), sqFloor(x, y), 7)
}
let SQ_SHALLOW: Float = 13     // 砚堂比盘沿低多少
let SQ_LIQ = SQ_RIM - 50
// 砚堂（不上釉的研墨面）占多少
func sqBiscuit(_ x: Float, _ y: Float) -> Float {
    smooth(SQ_IN + SQ_WALL * 0.55, SQ_IN + SQ_WALL * 1.1, sqS(x, y))
}

// 各区域的判断，两种器形共用一套着色
func inPool(_ x: Float, _ y: Float) -> Bool {
    SQUARE ? (sqS(x, y) > SQ_IN && sqH(x, y) < SQ_LIQ) : hypot(x - CX, y - CY) < R_POOL
}
func onGround(_ x: Float, _ y: Float) -> Bool {
    SQUARE ? sqS(x, y) <= 0 : hypot(x - CX, y - CY) >= R + SIDE
}
func onOuterSide(_ x: Float, _ y: Float) -> Bool {
    SQUARE ? sqS(x, y) < SQ_BEV * 0.5 : hypot(x - CX, y - CY) > R
}
func inkAllowed(_ x: Float, _ y: Float) -> Bool {
    SQUARE ? (sqS(x, y) > SQ_BEV * 0.6 && sqS(x, y) < SQ_IN + 2) : hypot(x - CX, y - CY) < R - BEVEL * 0.5
}
// 内壁下段釉积得厚的程度
func glazePool(_ x: Float, _ y: Float) -> Float {
    SQUARE ? smooth(SQ_IN + 2, SQ_IN + SQ_WALL, sqS(x, y)) * (1 - sqBiscuit(x, y)) : smooth(R_IN - 4, R_POOL + 2, hypot(x - CX, y - CY))
}
// 到池边的距离（弯月面用）
func poolEdgeDist(_ x: Float, _ y: Float) -> Float {
    SQUARE ? (SQ_LIQ - sqH(x, y)) * 2.5 : R_POOL - hypot(x - CX, y - CY)
}
let LIQ_LEVEL: Float = SQUARE ? SQ_LIQ : LIQ
let TOP_H: Float = SQUARE ? SQ_RIM + 3 : RIM + 5

// 用来算遮挡的表面：墨池处是平液面
func occH(_ x: Float, _ y: Float) -> Float {
    if SQUARE { return inPool(x, y) ? SQ_LIQ : sqH(x, y) }
    let r = hypot(x - CX, y - CY)
    return r < R_POOL ? LIQ : porcelainH(r)
}

// 墨膜：薄薄一层，取 mask 的 alpha；求法线时用稍微模糊过的值
func inkFilm(_ x: Float, _ y: Float) -> Float { mask.sample(x, y, 3) }
// 墨里顺着笔势的细丝纹：沿圆周方向拉长的噪声，让刮出来的墨不是一块平的漆
func inkStreak(_ x: Float, _ y: Float) -> Float {
    if SQUARE { return fbm(x * 0.55, y * 0.02, 3) }   // 方盘：墨沿右侧盘沿竖着刮
    let r = hypot(x - CX, y - CY), a = atan2(y - CY, x - CX)
    return fbm(r * 0.55, a * 6, 3)
}
func inkH(_ x: Float, _ y: Float) -> Float {
    var s: Float = 0
    let o: Float = 1.6
    s += inkFilm(x, y) * 2
    s += inkFilm(x + o, y) + inkFilm(x - o, y) + inkFilm(x, y + o) + inkFilm(x, y - o)
    let m = s / 6
    return m * (2.0 + 0.9 * inkStreak(x, y))
}

// 涟漪：几组从某处荡开的波包，叠一点细碎的水纹
struct Wave { let cx: Float, cy: Float, amp: Float, front: Float, width: Float, len: Float }
let pr = R_POOL
let waves: [Wave] = SQUARE ? [
    // 笔刚在右边盘沿上刮过，墨顺着右壁流下来，从右侧荡开
    Wave(cx: 860, cy: 250, amp: 0.24, front: 105, width: 58, len: 24),
    Wave(cx: 640, cy: 380, amp: 0.05, front: 170, width: 45, len: 34),
] : [
    // 细流淌进墨池的地方（右上），一圈圈荡开
    Wave(cx: CX + pr * cos(-0.66), cy: CY + pr * sin(-0.66), amp: 0.22, front: 80, width: 46, len: 24),
    // 笔刚在右边刮过，靠右的一组更宽的波
    Wave(cx: CX + pr * 1.02, cy: CY + 18, amp: 0.14, front: 135, width: 40, len: 34),
]
func liquidH(_ x: Float, _ y: Float) -> Float {
    var h = LIQ_LEVEL
    for w in waves {
        let d = hypot(x - w.cx, y - w.cy)
        let env = exp(-pow((d - w.front) / w.width, 2)) * (w.front / max(d, 20)).squareRoot()
        h += w.amp * env * sin(2 * Float.pi * (d - w.front) / w.len)
    }
    h += 0.025 * (fbm(x * 0.03, y * 0.03, 3) - 0.5)
    // 液面贴着瓷壁处往上爬一点（弯月面）
    h += 2.2 * exp(-poolEdgeDist(x, y) / 4.5)
    return h
}

func surfaceH(_ x: Float, _ y: Float) -> Float {
    if SQUARE {
        if inPool(x, y) { return liquidH(x, y) }
        return sqH(x, y) + (inkAllowed(x, y) ? inkH(x, y) : 0)
    }
    let r = hypot(x - CX, y - CY)
    if r < R_POOL { return liquidH(x, y) }
    return porcelainH(r) + (r < R - BEVEL * 0.5 ? inkH(x, y) : 0)
}

func normalAt(_ x: Float, _ y: Float, _ e: Float = 0.6) -> V3 {
    let hx = surfaceH(x + e, y) - surfaceH(x - e, y)
    let hy = surfaceH(x, y + e) - surfaceH(x, y - e)
    // 画布 y 朝下；世界里 y 也朝下，z 朝上，法线 = (-dh/dx, -dh/dy, 1)
    return norm(V3(-hx / (2 * e), -hy / (2 * e), 1))
}

// ---- 光 ----------------------------------------------------------------------

// 主光从左上（左后上方）；方盘正俯视时压得更低，让上、左两面内壁落进阴影、盘沿在墨面上投下影子
let L = SQUARE ? norm(V3(-0.62, -0.72, 0.78)) : norm(V3(-0.60, -0.78, 0.80))
let lightCol = V3(1.00, 0.965, 0.91) * 1.05     // 暖
let skyCol = V3(0.80, 0.84, 0.90)               // 天光偏冷
let TILT: Float = SQUARE ? 0 : 36 * Float.pi / 180
// 方盘用近一点的相机：透视让四面内壁都露出一点
let CAM_D: Float = SQUARE ? 1900 : 4200
let target = SQUARE ? V3(CX, CY, SQ_RIM) : V3(CX, CY + 10, 20)
let cam = target + V3(0, sin(TILT), cos(TILT)) * CAM_D
let fwd = norm(target - cam)
let right = SQUARE ? V3(1, 0, 0) : norm(cross(V3(0, 0, 1), fwd))
let screenUp = SQUARE ? V3(0, -1, 0) : cross(fwd, right)
let HALF: Float = (SQUARE ? 512 : 480) / CAM_D
// 窗在观者对面的上方：平静液面的倒影落在墨池靠后的位置，涟漪会把它打碎
let windowDir = SQUARE ? norm(V3(-0.13, -0.12, 1)) : norm(V3(0.10, -0.60, 0.80))

func env(_ d: V3) -> V3 {
    // 天顶暗、往四周亮（四周是白瓷和明亮的屋子），加一扇窗
    let c = d.z
    var e: V3
    if SQUARE {
        // 正俯视：天顶暗，往四周亮；左上亮右下暗的一层柔光
        e = mix(V3(0.85, 0.83, 0.80), V3(0.035, 0.037, 0.04), smooth(0.82, 0.996, c))
        let g = clamp01(0.5 - (d.x * 0.8 + d.y * 0.9) * 4.5)
        e += V3(0.30, 0.30, 0.31) * g * g * smooth(0.90, 1.0, c)
    } else {
        // 屋子整体偏暗，越近地平线越亮（远处的白墙、桌面）
        e = mix(V3(0.80, 0.78, 0.75), V3(0.035, 0.037, 0.04), smooth(0.12, 0.55, c))
        // 左边亮、右边暗的一层柔光，涟漪稍一倾斜就能映出明暗
        let g = clamp01(0.5 - d.x * 2.2)
        e += V3(0.26, 0.26, 0.27) * g * g * smooth(0.35, 0.8, c)
    }
    // 窗周围的漫射光晕
    let wd = acos(min(1, dot(d, windowDir)))
    e += V3(1.1, 1.08, 1.0) * exp(-pow(wd / 0.05, 2))
    let w = dot(d, windowDir)
    // 窗框是方的：用两个方向的角距离做一个圆角矩形
    let side = norm(V3(1, 0, 0)), up = SQUARE ? norm(V3(0, 1, 0.075)) : norm(V3(0, 0.80, 0.60))
    let a = abs(dot(d - windowDir * w, side)), b = abs(dot(d - windowDir * w, up))
    let win = SQUARE ? (1 - smooth(0.012, 0.027, a)) * (1 - smooth(0.026, 0.050, b)) * 0.40
                     : (1 - smooth(0.012, 0.0145, a)) * (1 - smooth(0.017, 0.0195, b))
    // 窗棂：一横一竖
    let bar: Float = SQUARE ? 1 : 1 - 0.85 * max(1 - smooth(0.0012, 0.0026, abs(dot(d - windowDir * w, side))),
                                                 1 - smooth(0.0012, 0.0026, abs(dot(d - windowDir * w, up))))
    e += V3(14, 14, 13.4) * win * bar * smooth(0.98, 1.0, w)
    return e
}

func softShadow(_ p: V3, k: Float) -> Float {
    var res: Float = 1
    var t: Float = 3
    for _ in 0..<56 {
        let q = p + L * t
        let h = occH(q.x, q.y)
        let dz = q.z - h
        if dz < 0 { return 0 }
        res = min(res, k * dz / t)
        t += 4 + t * 0.035
        if q.z > TOP_H + 1 { break }
    }
    return clamp01(res)
}

func ao(_ p: V3, _ n: V3) -> Float {
    // 相对切平面算遮挡：凸面（外缘倒角）不会把自己当成遮挡物
    var occ: Float = 0
    for i in 0..<10 {
        let a = Float(i) / 10 * 2 * Float.pi + 0.3
        for rad in [Float(7), 20, 48] {
            let dx = cos(a) * rad, dy = sin(a) * rad
            let plane = p.z - (n.x * dx + n.y * dy) / max(n.z, 0.2)
            let h = occH(p.x + dx, p.y + dy)
            occ += max(0, (h - max(plane, p.z - rad * 0.3)) / rad) / (1 + rad * 0.02)
        }
    }
    return clamp01(1 - occ / 30 * 1.6)
}

@inline(__always) func fresnel(_ cosT: Float, _ f0: Float) -> Float { f0 + (1 - f0) * pow(1 - cosT, 5) }

// ---- 着色 --------------------------------------------------------------------

let porcelainAlb = hex("#ece8e1")
let inkAlb = V3(0.010, 0.009, 0.009)

func shade(_ x: Float, _ y: Float) -> V3 {
    let h = surfaceH(x, y)
    let p = V3(x, y, h)
    let n = normalAt(x, y)
    let v = norm(cam - p)
    let ndl = max(0, dot(n, L))
    let ndv = max(0.001, dot(n, v))
    let refl = reflect(-v, n)
    let hv = norm(L + v)

    if onGround(x, y) {
        // 宣纸：受砚台的投影，近处有接触暗
        let sh = softShadow(p + V3(0, 0, 0.5), k: 1.3)
        // 接触暗是渐变的，不要一道死黑的线
        let a = 0.45 + 0.55 * ao(p, n)
        let tex = V3(paper.sample(x, y, 0, mirror: true), paper.sample(x, y, 1, mirror: true), paper.sample(x, y, 2, mirror: true))
        let lit = 0.50 * a * skyCol / skyCol.max() + 0.52 * sh * lightCol * ndl / L.z
        return tex * lit / 0.86   // 纸不吃曝光压暗，保持原来的纸色
    }

    let sh = softShadow(p + n * 2.5, k: 9)
    // 外侧壁朝外，环境光基本只被桌面挡一点
    let a = onOuterSide(x, y) ? max(ao(p, n), 0.62) : ao(p, n)
    // 桌面（宣纸）反上来的光，照亮朝外、朝下的坡面
    let bounce = V3(0.95, 0.92, 0.86) * 0.22 * clamp01(1 - n.z) * (0.6 + 0.4 * clamp01(-dot(V3(n.x, n.y, 0), V3(L.x, L.y, 0)) * 3))

    if inPool(x, y) {
        // 墨池：几乎全靠反射。液面被瓷沿遮住的一侧，反射里看到的是背光的内壁，所以更暗
        let F = fresnel(ndv, 0.045)
        let e = env(refl)
        let rim = smooth(26, 0, poolEdgeDist(x, y))     // 靠边处能映出一圈亮的瓷壁
        var c = inkAlb * (0.35 * a + 0.8 * ndl * sh)
        c += e * F * (0.45 + 0.55 * sh) * a
        c += V3(0.62, 0.60, 0.57) * rim * 0.035 * (0.3 + 0.7 * sh)
        c += lightCol * pow(max(0, dot(n, hv)), 900) * 2.2 * sh
        return c
    }

    // 瓷：釉下有极淡的斑驳
    var alb = porcelainAlb * (1 - 0.035 * (fbm(x * 0.018, y * 0.018) - 0.5) - 0.02 * (fbm(x * 0.2, y * 0.2, 2) - 0.5))
    // 釉在内壁下半段积得厚，透出一点青白
    alb = mix(alb, hex("#d3e3dc"), glazePool(x, y) * 0.55)

    let F = fresnel(ndv, 0.04)
    var c = alb * (0.42 * a * skyCol + 0.74 * ndl * sh * lightCol + bounce)
    let envClamped = pointwiseMin(env(refl), V3(repeating: 0.9))
    c += envClamped * (F * 0.55 * a)
    c += lightCol * pow(max(0, dot(n, hv)), 140) * 0.30 * sh
    c += lightCol * pow(max(0, dot(n, hv)), 16) * 0.10 * sh       // 大面积的柔和釉光
    c += lightCol * pow(max(0, dot(n, hv)), 70) * 0.35 * sh       // 拱起的瓷沿上一条亮带

    // 砚堂：不上釉，哑光、有颗粒，被墨染得发灰；靠近墨池边还是湿的
    var wet: Float = 0
    if SQUARE {
        let bis = sqBiscuit(x, y)
        if bis > 0 {
            let grain = fbm(x * 0.35, y * 0.35, 3)
            let stainN = fbm(x * 0.009 + 7, y * 0.014, 5)
            let above = sqH(x, y) - SQ_LIQ
            // 研墨留下的墨渍：离墨池越远越淡，带一点打圈的纹理
            let ring = 0.5 + 0.5 * sin(hypot(x - 520, y - 690) * 0.07 + 9 * fbm(x * 0.008, y * 0.008))
            let swirl = smooth(300, 120, hypot((x - 520) * 0.85, y - 690))   // 研墨打圈的地方墨渍最重
            let stain = clamp01((0.85 - above / 40) * 0.8 + 0.35 * swirl + 0.55 * (stainN - 0.5) + 0.07 * (ring - 0.5) * swirl) * bis
            var balb = mix(hex("#ddd7cc") * (0.92 + 0.12 * grain), hex("#3a3633"), stain * 0.75)
            balb = mix(alb, balb, bis)
            var cb = balb * (0.42 * a * skyCol + 0.74 * ndl * sh * lightCol + bounce)
            cb += lightCol * pow(max(0, dot(n, hv)), 8) * 0.03 * sh
            c = mix(c, cb, bis)
            wet = clamp01(1.2 - above / 4 + 0.6 * (stainN - 0.5)) * bis
        }
    }
    if wet > 0.01 {
        let Fi = fresnel(ndv, 0.05)
        var ci = inkAlb * (0.4 * a + 0.8 * ndl * sh)
        ci += env(refl) * Fi * 0.6 * a
        ci += lightCol * pow(max(0, dot(n, hv)), 500) * 2.5 * sh
        c = mix(c, ci, wet)
    }

    // 墨膜：黑、亮，边缘的坡面会吃光
    let m = inkFilm(x, y)
    if m > 0.002 {
        let Fi = fresnel(ndv, 0.05)
        var ci = inkAlb * (0.4 * a + 0.8 * ndl * sh)
        ci += env(refl) * Fi * 0.30 * a
        ci += lightCol * pow(max(0, dot(n, hv)), 600) * 3.0 * sh
        ci += lightCol * pow(max(0, dot(n, hv)), 60) * 0.10 * sh
        c = mix(c, ci, min(1, m * 1.05))
    }
    return c
}

// ---- 渲染 --------------------------------------------------------------------

func tonemap(_ c: Float) -> Float {
    let x = max(0, c) * 0.86
    let t = x < 0.82 ? x : 0.82 + 0.18 * tanh((x - 0.82) / 0.18)
    // 线性 → sRGB
    return t <= 0.0031308 ? 12.92 * t : 1.055 * pow(t, 1 / 2.4) - 0.055
}
// 沿视线步进，找到第一次落到高度场下面的位置，再二分细化
func trace(_ dir: V3) -> V3 {
    let top = TOP_H + 12
    var t = (cam.z - top) / -dir.z
    var prev = t
    let tMax = cam.z / -dir.z + 1
    while t < tMax {
        let p = cam + dir * t
        let dz = p.z - surfaceH(p.x, p.y)
        if dz < 0 { break }
        prev = t
        t += max(0.35, min(dz * 0.45, 12))
    }
    var lo = prev, hi = min(t, tMax)
    for _ in 0..<14 {
        let m = (lo + hi) / 2
        let p = cam + dir * m
        if p.z - surfaceH(p.x, p.y) < 0 { hi = m } else { lo = m }
    }
    return cam + dir * hi
}

let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: N * N * 4)
buf.initialize(repeating: 255, count: N * N * 4)
nonisolated(unsafe) let outPtr = buf
DispatchQueue.concurrentPerform(iterations: N) { j in
    for i in 0..<N {
        let u = (Float(i) + 0.5) / Float(N) * 2 - 1
        let v = 1 - (Float(j) + 0.5) / Float(N) * 2
        let dir = norm(fwd + right * (u * HALF) + screenUp * (v * HALF))
        let hit = trace(dir)
        let c = shade(hit.x, hit.y)
        let k = (j * N + i) * 4
        outPtr[k] = UInt8(clamp01(tonemap(c.x)) * 255 + 0.5)
        outPtr[k + 1] = UInt8(clamp01(tonemap(c.y)) * 255 + 0.5)
        outPtr[k + 2] = UInt8(clamp01(tonemap(c.z)) * 255 + 0.5)
    }
}
savePNG(Array(UnsafeBufferPointer(start: buf, count: N * N * 4)), N, args[3])
print("ok \(N)")
