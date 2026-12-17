import AppKit
let path = CommandLine.arguments[1]
func point(_ x:Double,_ y:Double) -> CGPoint { CGPoint(x:x,y:y) }
func draw(_ n:Int,_ file:String) throws {
    let bmp = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:n,pixelsHigh:n,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    let c = NSGraphicsContext(bitmapImageRep:bmp)!
    NSGraphicsContext.current = c
    c.cgContext.scaleBy(x:Double(n)/1024,y:Double(n)/1024)
    let plate = NSBezierPath(roundedRect:NSRect(x:94,y:94,width:836,height:836),xRadius:185,yRadius:185)
    // The plate, glyph and highlights all use tones of yellow.
    let gold = NSColor(srgbRed:1,green:0.81,blue:0.0,alpha:1)
    let lemon = NSColor(srgbRed:1,green:0.96,blue:0.12,alpha:1)
    let deepGold = NSColor(srgbRed:0.56,green:0.425,blue:0,alpha:1)
    let brightYellow = NSColor(srgbRed:1,green:0.965,blue:0.25,alpha:1)
    let gradient = NSGradient(starting:gold,ending:lemon)!
    gradient.draw(in:plate,angle:65)
    brightYellow.withAlphaComponent(0.8).setStroke()
    plate.lineWidth = 6
    plate.stroke()
    deepGold.setFill()
    let cloud = NSBezierPath()
    cloud.move(to:point(340,392))
    cloud.curve(to:point(355,634),controlPoint1:point(185,392),controlPoint2:point(175,609))
    cloud.curve(to:point(689,597),controlPoint1:point(408,824),controlPoint2:point(666,794))
    cloud.curve(to:point(690,392),controlPoint1:point(830,580),controlPoint2:point(835,392))
    cloud.close()
    NSGradient(starting:deepGold,ending:NSColor(srgbRed:0.7,green:0.54,blue:0,alpha:1))!.draw(in:cloud,angle:90)
    let tray = NSBezierPath()
    tray.move(to:point(238,354)); tray.line(to:point(265,282)); tray.curve(to:point(326,248),controlPoint1:point(276,264),controlPoint2:point(296,248))
    tray.line(to:point(698,248)); tray.curve(to:point(759,282),controlPoint1:point(731,248),controlPoint2:point(746,262))
    tray.line(to:point(786,354))
    tray.lineCapStyle = .round; tray.lineWidth = 52
    deepGold.setStroke(); tray.stroke()
    let arrow = NSBezierPath()
    arrow.move(to:point(512,626)); arrow.line(to:point(512,472))
    arrow.move(to:point(435,547)); arrow.line(to:point(512,470)); arrow.line(to:point(589,547))
    arrow.lineJoinStyle = .round; arrow.lineWidth = 47; arrow.lineCapStyle = .round
    brightYellow.setStroke(); arrow.stroke()
    try bmp.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:path+"/"+file))
}
for n in [16,32,128,256,512] {
    try draw(n,"icon_\(n)x\(n).png")
    try draw(n*2,"icon_\(n)x\(n)@2x.png")
}
