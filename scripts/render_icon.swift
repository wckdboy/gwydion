// Renders the Gwydion app icon (GWYDION.md §5 brief: abstract geometric branching mark, monochrome,
// small-size legible). One geometry feeds both outputs:
//   swift scripts/render_icon.swift <out.png> <out.svg>
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let size: CGFloat = 1024
let canvas = (r: 0x29, g: 0x46, b: 0x3C)   // forest
let ink = (r: 0xE4, g: 0xE6, b: 0xDD)      // ivory
let stroke: CGFloat = 54
let nodeRadius: CGFloat = 46
let rootRadius: CGFloat = 62

// Binary branching, three generations; y grows downward (SVG space).
let root = CGPoint(x: 512, y: 812)
let fork = CGPoint(x: 512, y: 612)
let mid = [CGPoint(x: 334, y: 444), CGPoint(x: 690, y: 444)]
let tips = [
    CGPoint(x: 245, y: 240), CGPoint(x: 423, y: 240),
    CGPoint(x: 601, y: 240), CGPoint(x: 779, y: 240),
]
let jointRadius: CGFloat = 34   // rounds the branch joints
var segments: [(CGPoint, CGPoint)] = [(root, fork), (fork, mid[0]), (fork, mid[1])]
segments += [(mid[0], tips[0]), (mid[0], tips[1]), (mid[1], tips[2]), (mid[1], tips[3])]

func hex(_ c: (r: Int, g: Int, b: Int)) -> String { String(format: "#%02X%02X%02X", c.r, c.g, c.b) }

// SVG (rounded square for display contexts; the app asset is full-bleed, iOS applies the mask).
var svg = """
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" role="img" aria-label="Gwydion">
  <rect width="1024" height="1024" rx="224" fill="\(hex(canvas))"/>
  <g stroke="\(hex(ink))" stroke-width="\(Int(stroke))" stroke-linecap="round" fill="none">

"""
for (a, b) in segments {
    svg += "    <line x1=\"\(Int(a.x))\" y1=\"\(Int(a.y))\" x2=\"\(Int(b.x))\" y2=\"\(Int(b.y))\"/>\n"
}
svg += "  </g>\n  <g fill=\"\(hex(ink))\">\n"
svg += "    <circle cx=\"\(Int(root.x))\" cy=\"\(Int(root.y))\" r=\"\(Int(rootRadius))\"/>\n"
for t in tips { svg += "    <circle cx=\"\(Int(t.x))\" cy=\"\(Int(t.y))\" r=\"\(Int(nodeRadius))\"/>\n" }
for j in [fork] + mid { svg += "    <circle cx=\"\(Int(j.x))\" cy=\"\(Int(j.y))\" r=\"\(Int(jointRadius))\"/>\n" }
svg += "  </g>\n</svg>\n"

let args = CommandLine.arguments
guard args.count == 3 else { fatalError("usage: render_icon.swift <out.png> <out.svg>") }
try svg.write(toFile: args[2], atomically: true, encoding: .utf8)

let space = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8, bytesPerRow: 0,
                    space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
func cg(_ c: (r: Int, g: Int, b: Int)) -> CGColor {
    CGColor(colorSpace: space, components: [CGFloat(c.r) / 255, CGFloat(c.g) / 255, CGFloat(c.b) / 255, 1])!
}
ctx.translateBy(x: 0, y: size); ctx.scaleBy(x: 1, y: -1)   // SVG coordinates
ctx.setFillColor(cg(canvas)); ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
ctx.setStrokeColor(cg(ink)); ctx.setLineWidth(stroke); ctx.setLineCap(.round); ctx.setLineJoin(.round)
for (a, b) in segments { ctx.move(to: a); ctx.addLine(to: b) }
ctx.strokePath()
ctx.setFillColor(cg(ink))
ctx.fillEllipse(in: CGRect(x: root.x - rootRadius, y: root.y - rootRadius, width: rootRadius * 2, height: rootRadius * 2))
for t in tips { ctx.fillEllipse(in: CGRect(x: t.x - nodeRadius, y: t.y - nodeRadius, width: nodeRadius * 2, height: nodeRadius * 2)) }
for j in [fork] + mid { ctx.fillEllipse(in: CGRect(x: j.x - jointRadius, y: j.y - jointRadius, width: jointRadius * 2, height: jointRadius * 2)) }
let image = ctx.makeImage()!
let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: args[1]) as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(dest, image, nil)
guard CGImageDestinationFinalize(dest) else { fatalError("PNG write failed") }
print("wrote \(args[1]) and \(args[2])")
