// Run from the project root. The app only needs the two pre-rendered dot sizes.
import AppKit
import ImageIO

let fm = FileManager.default
let root = URL(fileURLWithPath: fm.currentDirectoryPath)
let art = root.appendingPathComponent("Artwork/Character")
let output = URL(fileURLWithPath: CommandLine.arguments[1])
let export = CommandLine.arguments.contains("--originals")
let space = CGColorSpace(name: CGColorSpace.sRGB)!

func write(_ image: CGImage, _ url: URL) throws {
    try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let png = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(png, image, nil)
    precondition(CGImageDestinationFinalize(png), "PNG export failed: \(url)")
}

func dots(_ sprite: CGImage, grid: Int) -> CGImage {
    func bitmap(_ n: Int) -> CGContext {
        CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    }
    let sample = bitmap(grid)
    sample.interpolationQuality = .high
    sample.draw(sprite, in: CGRect(x: 0, y: 0, width: grid, height: grid))
    let rgb = sample.data!.assumingMemoryBound(to: UInt8.self)
    let pitch = 4
    let render = bitmap(grid * pitch)
    // Use premultiplied source samples. Keep the same screen pitch across the face,
    // fingers and sleeves, including the pale highlight dots in the eyes.
    for y in 0..<grid {
        for x in 0..<grid {
            let offset = (y * grid + x) * 4
            let a = CGFloat(rgb[offset + 3])
            if a < 65 { continue }
            func channel(_ index: Int) -> CGFloat { min(1, CGFloat(rgb[offset + index]) / a) }
            render.setFillColor(red: channel(0), green: channel(1), blue: channel(2), alpha: min(1, a / 230))
            render.fillEllipse(in: CGRect(x: x * pitch, y: (grid - y - 1) * pitch,
                                          width: pitch, height: pitch))
        }
    }
    return render.makeImage()!
}

func split(_ name: String, columns: Int, rows: Int, labels: [String]) throws {
    let url = art.appendingPathComponent(name + ".png")
    let source = CGImageSourceCreateWithURL(url as CFURL, nil)!
    let sheet = CGImageSourceCreateImageAtIndex(source, 0, nil)!
    precondition(labels.count == columns * rows)
    if name == "Motion" { precondition(sheet.width == 1254 && sheet.height == 1254) }
    for (i, label) in labels.enumerated() {
        let row = i / columns, col = i % columns
        func edge(_ n: Int, _ size: Int, _ count: Int) -> Int {
            Int((Double(n * size) / Double(count)).rounded())
        }
        let x = edge(col, sheet.width, columns), y = edge(row, sheet.height, rows)
        let rect = CGRect(x: x, y: y, width: edge(col + 1, sheet.width, columns) - x,
                          height: edge(row + 1, sheet.height, rows) - y)
        let cell = sheet.cropping(to: rect)!
        if export {
            try write(cell, art.appendingPathComponent("\(name)/\(label).png"))
        }
        // Both motion sheets already have aligned cuffs and uniform cells.
        let index: Int
        switch name {
        case "Wake":
            precondition(cell.width == 384 && cell.height == 384)
            index = i
        case "Rest":
            precondition(cell.width == 224 && cell.height == 224)
            index = 70 + i
        default: continue
        }
        for (size, grid) in [("compact", 68), ("regular", 112)] {
            try write(dots(cell, grid: grid), output.appendingPathComponent("\(size)-\(index).png"))
        }
    }
}
try split("Wake", columns: 10, rows: 7, labels: (0..<70).map { "wake-\($0)" })
try split("Rest", columns: 13, rows: 19, labels: (0..<247).map { "rest-\($0)" })
if export {
    try split("Motion", columns: 4, rows: 4, labels: [
        "00-idle","01-blink","02-closed","03-smile","04-lift","05-hello","06-wave","07-tilt",
        "08-curious","09-listen","10-beam","11-wink","12-drowsy","13-rest","14-inhale","15-exhale"
    ])
    try split("Breathing", columns: 4, rows: 2, labels: (0...7).map { "breath-\($0)" })
    try split("Expressions", columns: 4, rows: 2, labels: [
        "00-calm","01-smile","02-wink","03-curious","04-happy","05-drowsy","06-yawn","07-sleep"
    ])
    try split("Portraits", columns: 2, rows: 1, labels: ["Chibi","Standard"])
}
