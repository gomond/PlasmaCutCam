// Draws the app icon (1024x1024 PNG). Usage: swift make_icon.swift out.png
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon.png"
let S = 1024.0
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: Int(S), height: Int(S), bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
func c(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }

// rounded square background
let inset = 100.0
let bg = CGPath(roundedRect: CGRect(x: inset, y: inset, width: S - 2 * inset, height: S - 2 * inset),
                cornerWidth: 180, cornerHeight: 180, transform: nil)
ctx.addPath(bg); ctx.clip()
let grad = CGGradient(colorsSpace: cs, colors: [c(0.16, 0.18, 0.22), c(0.07, 0.08, 0.1)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: S), end: CGPoint(x: 0, y: 0), options: [])

// steel plate
ctx.setFillColor(c(0.55, 0.58, 0.62))
ctx.fill(CGRect(x: 190, y: 230, width: 644, height: 360))
// cut part outline (gear-like) in glowing orange
let center = CGPoint(x: 512, y: 410)
let path = CGMutablePath()
let teeth = 10
for k in 0...(teeth * 2) {
    let r = k % 2 == 0 ? 150.0 : 118.0
    let a = Double(k) * .pi / Double(teeth)
    let p = CGPoint(x: center.x + r * cos(a), y: center.y + r * sin(a))
    if k == 0 { path.move(to: p) } else { path.addLine(to: p) }
}
path.closeSubpath()
path.addEllipse(in: CGRect(x: center.x - 45, y: center.y - 45, width: 90, height: 90))
ctx.setFillColor(c(0.2, 0.22, 0.25))
ctx.addPath(path); ctx.fillPath(using: .evenOdd)
ctx.setStrokeColor(c(1.0, 0.55, 0.1))
ctx.setLineWidth(14)
ctx.setShadow(offset: .zero, blur: 30, color: c(1, 0.5, 0.0, 1))
ctx.addPath(path); ctx.strokePath()

// torch
ctx.setShadow(offset: .zero, blur: 0, color: nil)
let tx = center.x + 150, ty = center.y
ctx.setFillColor(c(0.85, 0.87, 0.9))
ctx.fill(CGRect(x: tx - 34, y: ty + 90, width: 68, height: 300))
ctx.move(to: CGPoint(x: tx - 34, y: ty + 90)); ctx.addLine(to: CGPoint(x: tx + 34, y: ty + 90)); ctx.addLine(to: CGPoint(x: tx, y: ty + 20))
ctx.closePath(); ctx.fillPath()
// arc spark
ctx.setShadow(offset: .zero, blur: 40, color: c(0.6, 0.85, 1, 1))
ctx.setFillColor(c(0.85, 0.95, 1))
ctx.fillEllipse(in: CGRect(x: tx - 22, y: ty - 22, width: 44, height: 44))

let img = ctx.makeImage()!
let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: out) as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(dest, img, nil)
CGImageDestinationFinalize(dest)
