import AppKit
let source=NSImage(contentsOfFile:"Artwork/Owlid.png")!
let fm=FileManager.default
try fm.createDirectory(atPath:".build/AppIcon.iconset",withIntermediateDirectories:true)
for px in [16,32,128,256,512] {
 for multiple in [1,2] {
   let n=px*multiple
   let bitmap=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:n,pixelsHigh:n,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
   NSGraphicsContext.saveGraphicsState()
   let gc=NSGraphicsContext(bitmapImageRep:bitmap)!
   NSGraphicsContext.current=gc
   gc.imageInterpolation = .high
   let scale=CGFloat(n)/1024
   gc.cgContext.scaleBy(x:scale,y:scale)
   let slot=CGRect(x:0,y:0,width:1024,height:1024)
   NSBezierPath(roundedRect:slot,xRadius:230,yRadius:230).addClip()
   source.draw(in:slot,from:NSRect(x:0,y:0,width:source.size.width,height:source.size.height),operation:.copy,fraction:1)
   NSGraphicsContext.restoreGraphicsState()
   let file=".build/AppIcon.iconset/icon_\(px)x\(px)"+(multiple==2 ? "@2x":"")+".png"
   try bitmap.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:file))
 }
}
