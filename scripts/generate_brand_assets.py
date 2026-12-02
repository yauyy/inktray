#!/usr/bin/env python3
"""Render the selected S3 brand from Resources/BrandIcon.json on macOS.

Uses native CoreGraphics vectors, writes the size variants and AppIcon.icns,
and creates an offline Canvas preview from the same source. No dependencies.
"""
from pathlib import Path
import json
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "Resources/BrandIcon.json"
OUTPUT = ROOT / "design/app-icon/brand"
SIZES = (16, 24, 32, 64, 128, 256, 512, 1024)

SWIFT = r'''
import AppKit
import CoreGraphics
import Foundation

struct Brand: Decodable {
    struct Segment: Decodable { let d: String; let fill: Bool }
    let viewBox: CGFloat
    let color: String
    let strokeWidth: CGFloat
    let paths: [Segment]
}

func color(_ hex: String, alpha: CGFloat = 1) -> CGColor {
    let value = UInt32(hex.dropFirst(), radix: 16)!
    return CGColor(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, components: [
        CGFloat((value >> 16) & 255) / 255, CGFloat((value >> 8) & 255) / 255,
        CGFloat(value & 255) / 255, alpha
    ])!
}

func path(_ source: String) -> CGPath {
    let expression = try! NSRegularExpression(pattern: "[MLCQZ]|-?[0-9]+(?:\\.[0-9]+)?")
    let string = source as NSString
    let tokens = expression.matches(in: source, range: NSRange(location: 0, length: string.length))
        .map { string.substring(with: $0.range) }
    let result = CGMutablePath()
    var index = 0
    func number() -> CGFloat { defer { index += 1 }; return CGFloat(Double(tokens[index])!) }
    func point() -> CGPoint { CGPoint(x: number(), y: number()) }
    while index < tokens.count {
        let command = tokens[index]; index += 1
        switch command {
        case "M": result.move(to: point())
        case "L": result.addLine(to: point())
        case "C":
            let a = point(), b = point(), end = point()
            result.addCurve(to: end, control1: a, control2: b)
        case "Q":
            let control = point(), end = point()
            result.addQuadCurve(to: end, control: control)
        case "Z": result.closeSubpath()
        default: fatalError("Unsupported brand path command: \(command)")
        }
    }
    return result
}

let source = URL(fileURLWithPath: CommandLine.arguments[1])
let output = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
let brand = try JSONDecoder().decode(Brand.self, from: Data(contentsOf: source))
precondition(brand.viewBox == 1024 && brand.strokeWidth > 0)
let segments = brand.paths.map { (path($0.d), $0.fill) }
for edge in [16, 24, 32, 64, 128, 256, 512, 1024] {
    let scale = CGFloat(edge) / brand.viewBox
    let context = CGContext(data: nil, width: edge, height: edge, bitsPerComponent: 8,
        bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.translateBy(x: 0, y: CGFloat(edge))
    context.scaleBy(x: scale, y: -scale)
    context.setAllowsAntialiasing(true)
    context.setShouldAntialias(true)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -10 * scale), blur: 20 * scale,
                      color: color("#1D2B44", alpha: 0.12))
    context.setFillColor(color("#FBFCFE"))
    context.addPath(CGPath(roundedRect: CGRect(x: 96, y: 96, width: 832, height: 832),
                           cornerWidth: 184, cornerHeight: 184, transform: nil))
    context.fillPath()
    context.restoreGState()
    context.setStrokeColor(color("#E5E9EF")); context.setLineWidth(2)
    context.addPath(CGPath(roundedRect: CGRect(x: 98, y: 98, width: 828, height: 828),
                           cornerWidth: 182, cornerHeight: 182, transform: nil))
    context.strokePath()
    context.setStrokeColor(color(brand.color)); context.setFillColor(color(brand.color))
    context.setLineWidth(brand.strokeWidth); context.setLineCap(.round); context.setLineJoin(.round)
    for (segment, filled) in segments {
        context.addPath(segment)
        if filled { context.fillPath() } else { context.strokePath() }
    }
    let bitmap = NSBitmapImageRep(cgImage: context.makeImage()!)
    try bitmap.representation(using: .png, properties: [:])!.write(
        to: output.appendingPathComponent("inktray-\(edge).png"))
}
'''

HTML = r'''<!doctype html>
<html lang="zh-CN"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; img-src data:; connect-src 'none'; base-uri 'none'; form-action 'none'">
<title>InkTray · S3 品牌图标</title><style>
*{box-sizing:border-box}body{margin:0;padding:48px 24px;background:#f4f5f7;color:#25282f;font:14px/1.6 -apple-system,BlinkMacSystemFont,"PingFang SC",sans-serif}main{max-width:900px;margin:auto}h1{font-size:25px;margin:0 0 8px}p{color:#777e89;margin:0 0 28px}.grid{display:grid;grid-template-columns:1fr 1.3fr;gap:22px}.card{background:white;border:1px solid #e5e8ee;border-radius:20px;padding:24px}h2{font-size:15px;margin:0 0 22px;font-weight:600}.app{display:flex;justify-content:center;align-items:center;min-height:220px}.menu{height:54px;border-radius:12px;display:flex;align-items:center;gap:28px;padding:0 20px;margin:18px 0;background:#e9ebef}.menu.dark{background:#383a41;color:white}.label{font-size:12px;color:#868d98;flex:1}.dark .label{color:#bec2ca}canvas{display:block;flex:none}.sizes{display:flex;justify-content:center;align-items:center;gap:18px;margin-top:20px}.foot{font-size:12px;margin-top:24px;color:#8a909a}@media(max-width:650px){.grid{grid-template-columns:1fr}body{padding:24px 16px}}
</style></head><body><main><h1>InkTray · 统一品牌图标</h1><p>S3 框选文字 · 两个圆润取景角与两行文字，菜单栏采用实体圆角底板与镂空品牌图形。</p><div class="grid"><section class="card"><h2>应用图标</h2><div class="app" id="app"></div><div class="sizes" id="sizes"></div></section><section class="card"><h2>菜单栏 · 实体模板</h2><div class="menu"><span class="label">浅色 · 实际尺寸 18 pt</span><span id="light"></span></div><div class="menu dark"><span class="label">深色 · 实际尺寸 18 pt</span><span id="dark"></span></div><div class="menu"><span class="label">细节放大</span><span id="detail"></span></div></section></div><p class="foot">Resources/BrandIcon.json · macOS 自动适配菜单栏明暗 · 此页仅离线预览，不请求网络。</p></main>
<script id="brand-data" type="application/json">__BRAND__</script><script>
(()=>{'use strict';const b=JSON.parse(document.getElementById('brand-data').textContent),paths=b.paths.map(p=>[new Path2D(p.d),p.fill]);
function glyph(c,color){c.lineWidth=b.strokeWidth;c.lineCap='round';c.lineJoin='round';c.strokeStyle=c.fillStyle=color;for(const[p,fill]of paths){if(fill)c.fill(p);else c.stroke(p)}}
function canvas(size){const dpr=window.devicePixelRatio||1,el=document.createElement('canvas');el.width=el.height=Math.round(size*dpr);el.style.width=el.style.height=size+'px';el.setAttribute('role','img');const c=el.getContext('2d');c.scale(dpr,dpr);return[el,c]}
function app(size){const[el,c]=canvas(size);el.setAttribute('aria-label','InkTray 应用图标');c.scale(size/b.viewBox,size/b.viewBox);c.save();c.shadowColor='rgba(29,43,68,.12)';c.shadowBlur=20*size/b.viewBox*(window.devicePixelRatio||1);c.shadowOffsetY=10*size/b.viewBox*(window.devicePixelRatio||1);c.beginPath();c.roundRect(96,96,832,832,184);c.fillStyle='#FBFCFE';c.fill();c.restore();c.beginPath();c.roundRect(98,98,828,828,182);c.lineWidth=2;c.strokeStyle='#E5E9EF';c.stroke();glyph(c,b.color);return el}
function menu(size,color){const[el,c]=canvas(size);el.setAttribute('aria-label','InkTray 实体菜单栏标志');const unit=size/24;c.beginPath();c.roundRect(2*unit,2*unit,20*unit,20*unit,4.5*unit);c.fillStyle=color;c.fill();c.globalCompositeOperation='destination-out';c.translate(size/2,size/2);const scale=unit*1.8/b.strokeWidth;c.scale(scale,scale);c.translate(-b.viewBox/2,-b.viewBox/2);glyph(c,color);return el}
document.getElementById('app').append(app(220));for(const size of[24,32,64])document.getElementById('sizes').append(app(size));document.getElementById('light').append(menu(18,'#25282f'));document.getElementById('dark').append(menu(18,'#ffffff'));document.getElementById('detail').append(menu(40,'#25282f'));
})();</script></body></html>
'''


def main():
    brand = json.loads(SOURCE.read_text())
    if brand["viewBox"] != 1024 or not brand["paths"] or brand["strokeWidth"] <= 0:
        raise SystemExit("Invalid brand source")
    png = OUTPUT / "png"
    png.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="inktray-brand-") as temporary:
        temp = Path(temporary)
        script = temp / "render.swift"
        script.write_text(SWIFT)
        subprocess.run(["swift", str(script), str(SOURCE), str(png)], check=True)
        iconset = temp / "Inktray.iconset"
        iconset.mkdir()
        for points in (16, 32, 128, 256, 512):
            for factor, suffix in ((1, ""), (2, "@2x")):
                shutil.copy2(png / f"inktray-{points * factor}.png",
                             iconset / f"icon_{points}x{points}{suffix}.png")
        staged = temp / "AppIcon.icns"
        subprocess.run(["iconutil", "-c", "icns", str(iconset), "-o", str(staged)], check=True)
        shutil.copy2(staged, ROOT / "Resources/AppIcon.icns")
    data = json.dumps(brand, ensure_ascii=False).replace("<", "\\u003c")
    (OUTPUT / "index.html").write_text(HTML.replace("__BRAND__", data))
    print(f"Generated {len(SIZES)} PNG sizes, Resources/AppIcon.icns and {OUTPUT / 'index.html'}")


if __name__ == "__main__":
    main()
