import AppKit
let size = 1024
let img = NSImage(size: NSSize(width: size, height: size))
img.lockFocus()
let r = NSRect(x: 0, y: 0, width: size, height: size)
NSColor.clear.set(); r.fill()
let bg = NSBezierPath(roundedRect: r.insetBy(dx: 40, dy: 40), xRadius: 200, yRadius: 200)
// brand yellow (edit these two values to match the exact brand colour)
let brandTop = NSColor(srgbRed: 1.00, green: 0.82, blue: 0.20, alpha: 1)     // #FFD133
let brandBottom = NSColor(srgbRed: 0.98, green: 0.70, blue: 0.05, alpha: 1)  // #FAB20D
NSGradient(colors: [brandTop, brandBottom])!.draw(in: bg, angle: -90)
// folder
let folder = NSBezierPath()
folder.move(to: NSPoint(x: 200, y: 330)); folder.line(to: NSPoint(x: 200, y: 700)); folder.line(to: NSPoint(x: 430, y: 700)); folder.line(to: NSPoint(x: 490, y: 640))
folder.line(to: NSPoint(x: 824, y: 640)); folder.line(to: NSPoint(x: 824, y: 330)); folder.close()
NSColor(calibratedWhite: 1, alpha: 0.96).setFill(); folder.fill()
// monogram
let para = NSMutableParagraphStyle(); para.alignment = .center
("FO" as NSString).draw(in: NSRect(x: 200, y: 330, width: 624, height: 250), withAttributes: [.font: NSFont.systemFont(ofSize: 210, weight: .heavy), .foregroundColor: NSColor(srgbRed: 0.13, green: 0.12, blue: 0.10, alpha: 1), .paragraphStyle: para])
img.unlockFocus()
let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
