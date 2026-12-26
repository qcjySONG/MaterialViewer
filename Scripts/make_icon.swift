// 把一张满幅方图处理成 macOS 风格应用图标。
// 步骤：中心裁切 → 超椭圆遮罩 → 内置高光描边 → 输出 1024 PNG。
// 用法：swiftc -O Scripts/make_icon.swift -o /tmp/make_icon && /tmp/make_icon <输入.png> <输出.png>

import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

let args = CommandLine.arguments
let inputPath = args.count > 1 ? args[1] : "Resources/icon-src/icon-art.png"
let outputPath = args.count > 2 ? args[2] : "Resources/icon-src/AppIcon-1024.png"

func fail(_ message: String) -> Never {
    FileHandle.standardError.write((message + "\n").data(using: .utf8)!)
    exit(1)
}

guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: inputPath) as CFURL, nil),
      let art = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
    fail("无法读取输入图片: \(inputPath)")
}

let canvas: CGFloat = 1024
let inset: CGFloat = 100          // 系统安全边距
let side: CGFloat = canvas - inset * 2
let center = CGPoint(x: canvas / 2, y: canvas / 2)

// 超椭圆路径（n = 5），接近 Apple 连续圆角。
func squirclePath(center: CGPoint, half: CGFloat, n: CGFloat = 5, samples: Int = 1440) -> CGPath {
    let path = CGMutablePath()
    for i in 0...samples {
        let t = 2 * CGFloat.pi * CGFloat(i) / CGFloat(samples)
        let ct = cos(t), st = sin(t)
        let x = center.x + half * (ct < 0 ? -1 : 1) * pow(abs(ct), 2 / n)
        let y = center.y + half * (st < 0 ? -1 : 1) * pow(abs(st), 2 / n)
        if i == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
    }
    path.closeSubpath()
    return path
}

let space = CGColorSpace(name: CGColorSpace.sRGB)!
guard let ctx = CGContext(
    data: nil,
    width: Int(canvas),
    height: Int(canvas),
    bitsPerComponent: 8,
    bytesPerRow: 0,
    space: space,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
) else { fail("无法创建绘图上下文") }

let shape = squirclePath(center: center, half: side / 2)

// 1. 图形下方投影
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28,
              color: CGColor(colorSpace: space, components: [0, 0, 0, 0.45])!)
ctx.setFillColor(CGColor(colorSpace: space, components: [0.08, 0.1, 0.14, 1])!)
ctx.addPath(shape)
ctx.fillPath()
ctx.restoreGState()

// 2. 裁切并对齐绘制
ctx.saveGState()
ctx.addPath(shape)
ctx.clip()

// 原图中心略微上移，让画面主体居中。
let cropSide = CGFloat(min(art.width, art.height))
let zoom: CGFloat = 1.06
let crop = cropSide / zoom
let cropOriginX = (CGFloat(art.width) - crop) / 2
let cropOriginY = (CGFloat(art.height) - crop) / 2 + crop * 0.03
let cropRect = CGRect(x: cropOriginX, y: cropOriginY, width: crop, height: crop)
guard let cropped = art.cropping(to: cropRect) else { fail("裁切失败") }
ctx.interpolationQuality = .high
ctx.draw(cropped, in: CGRect(x: inset, y: inset, width: side, height: side))

// 3. 内置高光描边（仅保留裁切内的半边）
ctx.addPath(shape)
ctx.setStrokeColor(CGColor(colorSpace: space, components: [1, 1, 1, 0.14])!)
ctx.setLineWidth(3)
ctx.strokePath()
ctx.restoreGState()

guard let out = ctx.makeImage() else { fail("生成图像失败") }
guard let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: outputPath) as CFURL,
                                                 UTType.png.identifier as CFString, 1, nil) else {
    fail("无法写入输出文件: \(outputPath)")
}
CGImageDestinationAddImage(dest, out, nil)
guard CGImageDestinationFinalize(dest) else { fail("写出 PNG 失败") }
print("icon written: \(outputPath) \(out.width)x\(out.height)")
