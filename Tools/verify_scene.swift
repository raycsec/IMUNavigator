import Foundation
import CoreGraphics
import ImageIO

func visible(_ file: String) -> Bool {
    let url = URL(fileURLWithPath:file)
    guard let image = CGImageSourceCreateWithURL(url as CFURL,nil),
          let frame = CGImageSourceCreateImageAtIndex(image,0,nil) else { return false }
    let w = frame.width, h = frame.height
    let format = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
    guard let context = CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,
                                  space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:format),
          let address = context.data else { return false }
    context.draw(frame,in:CGRect(x:0,y:0,width:w,height:h))
    let pixels = address.assumingMemoryBound(to:UInt8.self)
    var columns = Set<Int>()
    for y in (h*37/100)..<(h*63/100) {
        for x in 0..<w {
            let offset = (y*w+x)*4
            if max(pixels[offset+1],pixels[offset+2])>150 { columns.insert(x) }
        }
    }
    print("3D route visible columns",columns.count,"of",w)
    return columns.count>w/4
}

if !visible(CommandLine.arguments[1]) { exit(1) }
print("PASS 3D trajectory is visible in simulator screenshot")
