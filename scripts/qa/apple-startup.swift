// A running process can still be showing the blank iOS launch storyboard.
import AppKit

let url = URL(fileURLWithPath: CommandLine.arguments[1])
let data = try Data(contentsOf: url)
guard let bitmap = NSBitmapImageRep(data: data) else { exit(1) }

// Ignore the status bar, camera cutout and home indicator. Sample the interior
// on a fixed grid so the check works at different simulator resolutions.
var shades = [Int: Int]()
for row in 4..<28 {
    for column in 2..<30 {
        let x = bitmap.pixelsWide * column / 32
        let y = bitmap.pixelsHigh * row / 32
        guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { exit(1) }
        let brightness = (color.redComponent + color.greenComponent + color.blueComponent) / 3
        shades[Int(brightness * 15), default: 0] += 1
    }
}
// Disregard isolated pixels and compression noise.
let levels = shades.values.filter { $0 >= 4 }.count
print("Interior brightness levels: \(levels)")
if levels < 4 { exit(1) }
