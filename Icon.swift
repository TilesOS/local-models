import AppKit

func vector(_ x:CGFloat,_ y:CGFloat) -> NSPoint { NSPoint(x:x,y:y) }
func draw(_ resolution:Int, _ file:String) throws {
    let rep = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:resolution,pixelsHigh:resolution,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
    NSGraphicsContext.saveGraphicsState()
    let context = NSGraphicsContext(bitmapImageRep:rep)!
    NSGraphicsContext.current=context
    let factor = CGFloat(resolution)/1024
    context.cgContext.scaleBy(x:factor,y:factor)
    let tile=NSBezierPath(roundedRect:NSRect(x:100,y:100,width:824,height:824),xRadius:190,yRadius:190)
    NSGradient(starting:NSColor(srgbRed:0.01,green:0.24,blue:0.24,alpha:1),ending:NSColor(srgbRed:0.025,green:0.58,blue:0.47,alpha:1))!.draw(in:tile,angle:80)
    for (idx,y) in [367.0,510.0,653.0].enumerated() {
        let layer=NSBezierPath()
        layer.lineJoinStyle = .round
        layer.lineWidth=44
        layer.move(to:vector(512,y+120))
        layer.line(to:vector(747,y))
        layer.line(to:vector(512,y-120))
        layer.line(to:vector(277,y))
        layer.close()
        let color=[NSColor(srgbRed:0.44,green:0.87,blue:0.76,alpha:1),NSColor(srgbRed:0.68,green:0.96,blue:0.84,alpha:1),NSColor.white][idx]
        NSColor(srgbRed:0,green:0.3,blue:0.28,alpha:1).setStroke()
        layer.lineWidth=82
        layer.stroke()
        color.set()
        layer.lineWidth=38
        layer.fill()
        layer.stroke()
    }
    NSGraphicsContext.restoreGraphicsState()
    try rep.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:"build/AppIcon.iconset/"+file+".png"))
}

for size in [16,32,128,256,512] {
    let name="icon_\(size)x\(size)"
    try draw(size,name)
    try draw(size*2,name+"@2x")
}
