// Run from the project root with swift Artwork/Icon.swift <temporary .iconset directory>.
import AppKit

func colour(_ n:Int, _ alpha:CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(n >> 16)/255, green: CGFloat(n >> 8 & 255)/255,
            blue: CGFloat(n & 255)/255, alpha: alpha)
}

func draw(_ size:Int, _ small:Bool) -> Data {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes:nil, pixelsWide:size, pixelsHigh:size,
        bitsPerSample:8, samplesPerPixel:4, hasAlpha:true, isPlanar:false,
        colorSpaceName:.deviceRGB, bytesPerRow:0, bitsPerPixel:0)!
    let context = NSGraphicsContext(bitmapImageRep:bitmap)!
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = context
    let g = context.cgContext, scale = CGFloat(size)/1024
    g.translateBy(x:0,y:CGFloat(size))
    g.scaleBy(x:scale,y:-scale)
    func box(_ x:CGFloat,_ y:CGFloat,_ w:CGFloat,_ h:CGFloat,_ r:CGFloat,
             _ top:Int,_ bottom:Int,_ depth:CGFloat) {
        let path = NSBezierPath(roundedRect:CGRect(x:x,y:y,width:w,height:h),xRadius:r,yRadius:r)
        g.saveGState()
        g.setShadow(offset:CGSize(width:0,height:-depth*scale),blur:depth*scale*1.65,
                    color:colour(0x041f20,0.34).cgColor)
        colour(bottom).setFill()
        path.fill()
        g.restoreGState()
        NSGradient(starting:colour(top),ending:colour(bottom))!.draw(in:path,angle:76)
        g.saveGState()
        path.addClip()
        path.lineWidth = 9
        colour(0xffffff,0.3).setStroke()
        path.stroke()
        g.restoreGState()
    }
    func line(_ points:[CGPoint], _ width:CGFloat, _ ink:Int) {
        let path = NSBezierPath()
        path.move(to:points[0])
        for p in points.dropFirst() { path.line(to:p) }
        path.lineJoinStyle = .round
        path.lineCapStyle = .round
        path.lineWidth = width
        colour(ink).setStroke()
        path.stroke()
    }
    func disc(_ x:CGFloat,_ y:CGFloat,_ r:CGFloat,_ ink:Int) {
        colour(ink).setFill()
        NSBezierPath(ovalIn:CGRect(x:x-r,y:y-r,width:2*r,height:2*r)).fill()
    }
    box(100,100,824,824,188,0x49927c,0x103f3a,18)
    let ink = 0x174e44
    box(204,209,616,303,66,0xfffef2,0xf6e6c6,13)
    box(204,554,287,257,60,0xbff2cf,0x81c6a5,12)
    box(533,554,287,257,60,0xffdb82,0xf4a041,12)
    line([.init(x:280,y:397),.init(x:388,y:397),.init(x:482,y:302),
          .init(x:566,y:386),.init(x:704,y:295)],small ? 59:44,ink)
    disc(710,292,small ? 49:44,0xe97535)
    for (x,h) in [(275,47),(347,101),(419,152)] {
        line([.init(x:x,y:757),.init(x:x,y:757-h)],small ? 49:43,ink)
    }
    line([.init(x:603,y:684),.init(x:658,y:736),.init(x:754,y:627)],small ? 59:46,ink)
    context.flushGraphics()
    return bitmap.representation(using:.png,properties:[:])!
}

let folder = URL(fileURLWithPath:CommandLine.arguments[1])
try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
for side in [16,32,128,256,512] {
    for factor in [1,2] {
        let name = "icon_\(side)x\(side)" + (factor == 2 ? "@2x" : "") + ".png"
        try draw(side*factor,side <= 32).write(to:folder.appendingPathComponent(name))
    }
}
