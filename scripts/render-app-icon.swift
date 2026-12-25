#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

guard CommandLine.arguments.count == 3 else {
    FileHandle.standardError.write(Data("usage: render-app-icon.swift <source-image> <output.iconset>\n".utf8))
    exit(2)
}

let sourceURL = URL(fileURLWithPath: CommandLine.arguments[1])
let iconsetURL = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)

guard let sourceImage = NSImage(contentsOf: sourceURL),
      let cgSource = sourceImage.cgImage(forProposedRect: nil, context: nil, hints: nil)
else {
    FileHandle.standardError.write(Data("error: cannot load source image at \(sourceURL.path)\n".utf8))
    exit(1)
}

let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

func makeContext(size: Int) -> CGContext {
    guard let context = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        fatalError("cannot create \(size)px bitmap context")
    }
    context.interpolationQuality = .high
    return context
}

func writePNG(_ image: CGImage, to url: URL) throws {
    let rep = NSBitmapImageRep(cgImage: image)
    guard let data = rep.representation(using: .png, properties: [:]) else {
        fatalError("PNG encoding failed for \(url.lastPathComponent)")
    }
    try data.write(to: url)
}

// 1. Compose the 1024px master: an 824x824 rounded tile with the standard
//    macOS icon margin, a soft drop shadow and a glassy inner rim highlight.
let masterSize = 1024
let context = makeContext(size: masterSize)

let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
let cornerRadius: CGFloat = 186
let tilePath = CGPath(
    roundedRect: tile,
    cornerWidth: cornerRadius,
    cornerHeight: cornerRadius,
    transform: nil
)

// Drop shadow layer under the tile.
context.saveGState()
context.setShadow(
    offset: CGSize(width: 0, height: -10),
    blur: 26,
    color: CGColor(colorSpace: colorSpace, components: [0, 0, 0, 0.42])!
)
context.addPath(tilePath)
context.setFillColor(CGColor(colorSpace: colorSpace, components: [0.02, 0.03, 0.08, 1])!)
context.fillPath()
context.restoreGState()

// Artwork clipped to the tile and zoomed slightly so the devices fill the icon.
context.saveGState()
context.addPath(tilePath)
context.clip()
let zoom: CGFloat = 1.07
let drawWidth = tile.width * zoom
let drawHeight = tile.height * zoom
let drawRect = CGRect(
    x: tile.midX - drawWidth / 2,
    y: tile.midY - drawHeight / 2,
    width: drawWidth,
    height: drawHeight
)
context.draw(cgSource, in: drawRect)
context.restoreGState()

// Inner rim highlight for a glassy edge.
context.saveGState()
let rimPath = CGPath(
    roundedRect: tile.insetBy(dx: 1.5, dy: 1.5),
    cornerWidth: cornerRadius - 1.5,
    cornerHeight: cornerRadius - 1.5,
    transform: nil
)
context.addPath(rimPath)
context.setStrokeColor(CGColor(colorSpace: colorSpace, components: [1, 1, 1, 0.16])!)
context.setLineWidth(3)
context.strokePath()
context.restoreGState()

guard let master = context.makeImage() else {
    fatalError("cannot render master icon")
}

// 2. Emit the standard macOS iconset sizes by downscaling the master.
let entries: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]
try FileManager.default.createDirectory(at: iconsetURL, withIntermediateDirectories: true)
for (name, size) in entries {
    let scaled: CGImage
    if size == masterSize {
        scaled = master
    } else {
        let scaledContext = makeContext(size: size)
        scaledContext.draw(master, in: CGRect(x: 0, y: 0, width: size, height: size))
        guard let image = scaledContext.makeImage() else {
            fatalError("cannot render \(name)")
        }
        scaled = image
    }
    try writePNG(scaled, to: iconsetURL.appendingPathComponent(name))
}
