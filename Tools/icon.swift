import AppKit

// Run from the repository root: swift Tools/icon.swift output.iconset Brand/StatusTemplate.pdf
let output = URL(fileURLWithPath: CommandLine.arguments[1])
let template = URL(fileURLWithPath: CommandLine.arguments[2])
guard let portrait = NSImage(contentsOfFile: "Brand/Portrait.jpg") else {
    fatalError("找不到头像插画")
}
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    for density in [1, 2] {
        let size = base * density
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        let context = NSGraphicsContext.current!.cgContext
        context.scaleBy(x: CGFloat(size)/1024, y: CGFloat(size)/1024)
        context.interpolationQuality = .high
        let tile = CGRect(x: 60, y: 60, width: 904, height: 904)
        NSBezierPath(roundedRect: tile, xRadius: 204, yRadius: 204).addClip()
        portrait.draw(in: tile)
        NSGraphicsContext.restoreGraphicsState()
        let suffix = density == 2 ? "@2x" : ""
        let url = output.appendingPathComponent("icon_\(base)x\(base)\(suffix).png")
        try rep.representation(using: .png, properties: [:])!.write(to: url)
    }
}

// A separate, open line drawing keeps the expression readable at 18 points.
// The face is unfilled so both menu bar appearances use the same template.
var box = CGRect(x: 0, y: 0, width: 18, height: 18)
guard let c = CGContext(template as CFURL, mediaBox: &box, nil) else {fatalError("无法生成菜单栏图标")}
c.beginPDFPage(nil)
c.translateBy(x: 0, y: 18)
c.scaleBy(x: 1, y: -1)
c.setStrokeColor(gray: 0, alpha: 1)
c.setLineCap(.round)
c.setLineJoin(.round)
func move(_ x: CGFloat, _ y: CGFloat) { c.move(to: CGPoint(x:x,y:y)) }
func line(_ x: CGFloat, _ y: CGFloat) { c.addLine(to: CGPoint(x:x,y:y)) }
func curve(_ x1: CGFloat,_ y1: CGFloat,_ x2: CGFloat,_ y2: CGFloat,_ x: CGFloat,_ y: CGFloat) {
    c.addCurve(to: CGPoint(x:x,y:y),control1: CGPoint(x:x1,y:y1),control2: CGPoint(x:x2,y:y2))
}
c.setLineWidth(1.15)
move(4.4,14.0);line(2.1,15.4)
curve(2.6,12.8,1.5,10.4,1.9,7.6)
curve(2.2,3.8,5.1,1.5,8.9,1.5)
curve(13.0,1.3,16.2,4.1,16.2,8.1)
curve(16.4,10.7,15.3,13.4,15.9,15.4)
line(13.6,14.0)
c.strokePath()
move(4.0,9.7);curve(5.7,9.2,7.4,7.6,8.5,6.1)
move(7.4,9.3);curve(9.4,8.6,11.3,6.7,12.0,5.0)
curve(12.4,6.6,13.2,7.8,14.1,8.8)
c.strokePath()
move(4.2,11.5);curve(4.6,14.3,6.6,15.6,9.0,16.2)
curve(11.4,15.6,13.4,14.2,13.8,11.5)
c.strokePath()
c.setLineWidth(0.95)
move(3.8,6.3);line(5.0,5.0)
move(5.7,11.4);curve(6.2,10.8,6.8,10.8,7.3,11.2)
move(10.7,11.2);curve(11.2,10.8,11.8,10.8,12.3,11.4)
move(8.0,13.6);curve(8.5,14.0,9.5,14.0,10.0,13.6)
c.strokePath()
c.endPDFPage()
c.closePDF()
