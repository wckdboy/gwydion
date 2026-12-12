// Composes the Gwydion app icon from the owner-supplied mark (assets/icon-mark.png, transparent,
// 1600 px: the owner's 2026-12-12 glass mark, downscaled from 2000 px to stay under the repo's 2 MB file limit) on the graphite gradient of the owner's mockup, as a full-bleed opaque square
// (iOS applies its own corner mask). Usage:
//   swift scripts/compose_icon.swift assets/icon-mark.png <out.png> <size>
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let args = CommandLine.arguments
guard args.count == 4, let size = Int(args[3]) else { fatalError("usage: compose_icon.swift <mark.png> <out.png> <size>") }
let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: args[1]) as CFURL, nil)!
let mark = CGImageSourceCreateImageAtIndex(source, 0, nil)!

let space = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                    space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
let s = CGFloat(size)
func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CGColor { CGColor(colorSpace: space, components: [r / 255, g / 255, b / 255, 1])! }

// Graphite gradient sampled from the mockup: light top edge to near-black bottom (CG y is up).
let gradient = CGGradient(colorsSpace: space,
                          colors: [rgb(12, 11, 15), rgb(23, 25, 28), rgb(46, 48, 53)] as CFArray,
                          locations: [0, 0.55, 1])!
ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: 0), end: CGPoint(x: 0, y: s), options: [])

// The mark's visible extent is ~61.5% of its canvas; draw at 112% so it fills ~69% like the mockup.
let drawn = s * 1.12
let rect = CGRect(x: (s - drawn) / 2, y: (s - drawn) / 2, width: drawn, height: drawn)
ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.012), blur: s * 0.03, color: CGColor(colorSpace: space, components: [0, 0, 0, 0.55])!)
ctx.interpolationQuality = .high
ctx.draw(mark, in: rect)

let image = ctx.makeImage()!
let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: args[2]) as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(dest, image, nil)
guard CGImageDestinationFinalize(dest) else { fatalError("PNG write failed") }
print("wrote \(args[2]) (\(size)x\(size))")
