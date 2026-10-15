import AppKit
import CoreText
import Foundation

// Reproducible vector source: SVG and raster exports share the paths below.
// Writes only inside the supplied output folder. No network, app, or Keychain access.
let root = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : FileManager.default.currentDirectoryPath, isDirectory: true)
let fm = FileManager.default
for folder in ["svg", "png", "Layrune.iconset", "proofs"] { try fm.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true) }
let primary = "#6558E8", secondary = "#A3A1F7", ink = "#242137", paper = "#FAF9F6", tile = "#F4F2FF"
func color(_ hex: String) -> NSColor {
    let n = UInt32(hex.dropFirst(), radix: 16)!
    return NSColor(srgbRed: CGFloat((n >> 16) & 255)/255, green: CGFloat((n >> 8) & 255)/255, blue: CGFloat(n & 255)/255, alpha: 1)
}
enum Segment {
    case m(CGFloat, CGFloat), l(CGFloat, CGFloat), c(CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat), z
}
// Rounded folded L, separated by a deliberately open diagonal seam.
let upright: [Segment] = [.m(28,32), .c(28,22,36,17,44,21), .l(96,48), .c(103,52,106,57,106,66), .l(106,154), .c(106,160,104,164,99,168), .l(29,226), .c(28,223,28,220,28,216), .z]
let base: [Segment] = [.m(42,235), .l(115,174), .c(118,172,121,171,126,171), .l(214,171), .c(224,171,230,177,230,187), .l(230,232), .c(230,242,224,248,214,248), .l(69,248), .c(61,248,56,246,51,242), .z]
let page: [Segment] = [.m(126,18), .c(126,7,134,3,143,8), .l(199,37), .c(208,42,212,48,212,57), .l(212,147), .c(212,158,205,162,196,157), .l(138,128), .c(130,124,126,119,126,111), .z]
func num(_ n: CGFloat) -> String { String(format: "%.3f", Double(n)).replacingOccurrences(of: #"\.?0+$"#, with: "", options: .regularExpression) }
func svgPath(_ segments: [Segment]) -> String {
    segments.map { s in switch s {
    case let .m(x,y): return "M\(num(x)) \(num(y))"
    case let .l(x,y): return "L\(num(x)) \(num(y))"
    case let .c(a,b,c,d,x,y): return "C\(num(a)) \(num(b)) \(num(c)) \(num(d)) \(num(x)) \(num(y))"
    case .z: return "Z"
    }}.joined(separator: " ")
}
func path(_ segments: [Segment]) -> NSBezierPath {
    let p = NSBezierPath()
    for s in segments { switch s {
    case let .m(x,y): p.move(to: .init(x:x,y:y))
    case let .l(x,y): p.line(to: .init(x:x,y:y))
    case let .c(a,b,c,d,x,y): p.curve(to: .init(x:x,y:y), controlPoint1:.init(x:a,y:b), controlPoint2:.init(x:c,y:d))
    case .z: p.close()
    }}
    return p
}
func markSVG(main: String = primary, accent: String = secondary) -> String {
    "<path fill=\"\(main)\" d=\"\(svgPath(upright))\"/><path fill=\"\(main)\" d=\"\(svgPath(base))\"/><path fill=\"\(accent)\" d=\"\(svgPath(page))\"/>"
}
func svg(_ body: String, width: Int = 256, height: Int = 256, title: String = "Layrune") -> String {
    """
    <?xml version="1.0" encoding="UTF-8"?>
    <svg xmlns="http://www.w3.org/2000/svg" width="\(width)" height="\(height)" viewBox="0 0 \(width) \(height)" role="img" aria-label="\(title)">
    <title>\(title)</title>
    \(body)
    </svg>
    """
}
func save(_ text: String, _ name: String) throws { try text.write(to: root.appendingPathComponent(name), atomically: true, encoding:.utf8) }
try save(svg(markSVG()), "svg/layrune-mark.svg")
try save(svg(markSVG(main:ink, accent:ink)), "svg/layrune-mark-mono.svg")
try save(svg(markSVG(main:"#FFFFFF", accent:"#FFFFFF")), "svg/layrune-mark-reverse.svg")
try save(svg(markSVG(main:primary, accent:primary)), "svg/layrune-favicon.svg")
try save(svg(markSVG(main:primary, accent:"#8278DE")), "svg/layrune-mark-small.svg")

// Use the local system font to create portable outlines. Font binaries are not distributed.
let fontName = "AvenirNext-DemiBold"
let font = NSFont(name:fontName, size:146)!
let attributed = NSAttributedString(string:"Layrune", attributes:[.font:font])
let line = CTLineCreateWithAttributedString(attributed)
let wordWidth = CTLineGetTypographicBounds(line, nil, nil, nil)
let lockupWidth = Int(ceil(wordWidth + 328))
func cgPathSVG(_ p: CGPath) -> String {
    var d = ""
    p.applyWithBlock { ptr in
        let el = ptr.pointee, v = el.points
        switch el.type {
        case .moveToPoint: d += "M\(num(v[0].x)) \(num(v[0].y)) "
        case .addLineToPoint: d += "L\(num(v[0].x)) \(num(v[0].y)) "
        case .addQuadCurveToPoint: d += "Q\(num(v[0].x)) \(num(v[0].y)) \(num(v[1].x)) \(num(v[1].y)) "
        case .addCurveToPoint: d += "C\(num(v[0].x)) \(num(v[0].y)) \(num(v[1].x)) \(num(v[1].y)) \(num(v[2].x)) \(num(v[2].y)) "
        case .closeSubpath: d += "Z "
        @unknown default: break
        }
    }
    return d
}
var wordPaths = ""
for run in CTLineGetGlyphRuns(line) as! [CTRun] {
    let count = CTRunGetGlyphCount(run)
    var glyphs = Array(repeating: CGGlyph(), count:count), positions = Array(repeating: CGPoint.zero, count:count)
    CTRunGetGlyphs(run, CFRange(location:0,length:0), &glyphs); CTRunGetPositions(run, CFRange(location:0,length:0), &positions)
    let attributes = CTRunGetAttributes(run) as NSDictionary
    let runFont = attributes[kCTFontAttributeName] as! CTFont
    for i in 0..<count {
        if let p = CTFontCreatePathForGlyph(runFont, glyphs[i], nil) {
            wordPaths += "<path transform=\"translate(\(num(positions[i].x)) \(num(positions[i].y)))\" d=\"\(cgPathSVG(p))\"/>"
        }
    }
}
for (name,main,accent,text) in [("layrune-lockup",primary,secondary,ink),("layrune-lockup-mono",ink,ink,ink),("layrune-lockup-reverse","#FFFFFF","#FFFFFF","#FFFFFF")] {
    let body = markSVG(main:main,accent:accent) + "<g fill=\"\(text)\" transform=\"translate(300 181) scale(1 -1)\">\(wordPaths)</g>"
    try save(svg(body,width:lockupWidth,height:256), "svg/\(name).svg")
}
try save(svg(markSVG() + "<text x=\"300\" y=\"181\" fill=\"\(ink)\" font-family=\"Avenir Next, Avenir, sans-serif\" font-size=\"146\" font-weight=\"600\">Layrune</text>",width:lockupWidth,height:256),"svg/layrune-lockup-editable.svg")
let tileSVG = "<rect x=\"64\" y=\"64\" width=\"896\" height=\"896\" rx=\"208\" fill=\"\(tile)\" stroke=\"#DDD8F4\" stroke-width=\"4\"/>"
let appSVG = tileSVG + "<g transform=\"translate(162 145) scale(2.734375)\">\(markSVG())</g>"
try save(svg(appSVG,width:1024,height:1024,title:"Layrune macOS app icon"),"svg/layrune-app-icon.svg")

func drawMark(_ rect: CGRect, main: String = primary, accent: String = secondary) {
    NSGraphicsContext.saveGraphicsState()
    let t=NSAffineTransform(); t.translateX(by:rect.minX,yBy:rect.minY); t.scale(by:rect.width/256); t.concat()
    color(main).setFill(); path(upright).fill(); path(base).fill(); color(accent).setFill(); path(page).fill()
    NSGraphicsContext.restoreGraphicsState()
}
func drawIcon(size: CGFloat) {
    NSGraphicsContext.saveGraphicsState()
    let t=NSAffineTransform(); t.scale(by:size/1024); t.concat()
    let p=NSBezierPath(roundedRect:.init(x:64,y:64,width:896,height:896),xRadius:208,yRadius:208)
    color(tile).setFill(); p.fill(); color("#DDD8F4").setStroke(); p.lineWidth=4; p.stroke()
    if size <= 32 {
        drawMark(.init(x:132,y:120,width:760,height:760),accent:"#8278DE")
    } else {
        drawMark(.init(x:162,y:145,width:700,height:700))
    }
    NSGraphicsContext.restoreGraphicsState()
}
func png(_ width:Int,_ height:Int,_ draw:()->Void) -> Data {
    let rep=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:width,pixelsHigh:height,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
    NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current=NSGraphicsContext(bitmapImageRep:rep)
    NSGraphicsContext.current?.imageInterpolation = .high
    let t=NSAffineTransform(); t.translateX(by:0,yBy:CGFloat(height)); t.scaleX(by:1,yBy:-1); t.concat()
    draw(); NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using:.png,properties:[:])!
}
for size in [16,24,32,64,128,256,512,1024] {
    let data=png(size,size) { drawIcon(size:CGFloat(size)) }
    try data.write(to:root.appendingPathComponent("png/layrune-app-icon-\(size).png"))
    let mark=png(size,size) { drawMark(.init(x:0,y:0,width:size,height:size),accent:size <= 32 ? "#8278DE":secondary) }
    try mark.write(to:root.appendingPathComponent("png/layrune-mark-\(size).png"))
}
for (name,size) in [("icon_16x16",16),("icon_16x16@2x",32),("icon_32x32",32),("icon_32x32@2x",64),("icon_128x128",128),("icon_128x128@2x",256),("icon_256x256",256),("icon_256x256@2x",512),("icon_512x512",512),("icon_512x512@2x",1024)] {
    let data=try Data(contentsOf:root.appendingPathComponent("png/layrune-app-icon-\(size).png"))
    try data.write(to:root.appendingPathComponent("Layrune.iconset/\(name).png"))
}
func be(_ n: Int)->Data { var v=UInt32(n).bigEndian; return withUnsafeBytes(of:&v){Data($0)} }
var elements=Data()
for (type,name) in [("icp4","icon_16x16"),("ic11","icon_16x16@2x"),("icp5","icon_32x32"),("ic12","icon_32x32@2x"),("ic07","icon_128x128"),("ic13","icon_128x128@2x"),("ic08","icon_256x256"),("ic14","icon_256x256@2x"),("ic09","icon_512x512"),("ic10","icon_512x512@2x")] {
    let data=try Data(contentsOf:root.appendingPathComponent("Layrune.iconset/\(name).png"))
    elements.append(Data(type.utf8)); elements.append(be(data.count+8)); elements.append(data)
}
var icns=Data("icns".utf8); icns.append(be(elements.count+8)); icns.append(elements)
try icns.write(to:root.appendingPathComponent("Layrune.icns"))
func label(_ s:String,_ x:CGFloat,_ y:CGFloat,_ size:CGFloat,_ weight:NSFont.Weight = .regular,_ hex:String = ink) {
    NSGraphicsContext.saveGraphicsState()
    let t=NSAffineTransform(); t.translateX(by:x,yBy:y+size*1.2); t.scaleX(by:1,yBy:-1); t.concat()
    (s as NSString).draw(at:.zero,withAttributes:[.font:NSFont.systemFont(ofSize:size,weight:weight),.foregroundColor:color(hex)])
    NSGraphicsContext.restoreGraphicsState()
}
func drawWord(_ x:CGFloat,_ y:CGFloat,_ scale:CGFloat=1,_ hex:String=ink) {
    NSGraphicsContext.saveGraphicsState()
    let t=NSAffineTransform(); t.translateX(by:x,yBy:y); t.scaleX(by:scale,yBy:-scale); t.concat()
    let a=NSAttributedString(string:"Layrune",attributes:[.font:font,.foregroundColor:color(hex)])
    let context = NSGraphicsContext.current!.cgContext
    context.textMatrix = .identity; context.textPosition = .zero
    CTLineDraw(CTLineCreateWithAttributedString(a),context)
    NSGraphicsContext.restoreGraphicsState()
}
let board=png(1600,1050) {
    color(paper).setFill(); CGRect(x:0,y:0,width:1600,height:1050).fill()
    label("LAYRUNE  /  FINAL VECTOR IDENTITY",70,48,16,.medium,"#706B83")
    drawMark(.init(x:80,y:185,width:290,height:290)); drawWord(418,391,1.12)
    label("Design in order. Ready to build.",426,436,27,.regular,"#666177")
    NSGraphicsContext.saveGraphicsState(); let t=NSAffineTransform();t.translateX(by:1190,yBy:220);t.concat();drawIcon(size:280);NSGraphicsContext.restoreGraphicsState()
    color("#DED9E8").setFill(); CGRect(x:70,y:584,width:1460,height:1).fill()
    label("SMALL SIZES · OPTICALLY ADJUSTED",72,622,13,.semibold,"#706B83")
    for (index,size) in [16,24,32,64,128].enumerated() {
        let x=CGFloat(90+index*138)
        NSGraphicsContext.saveGraphicsState();let t=NSAffineTransform();t.translateX(by:x,yBy:690+CGFloat(128-size)/2);t.concat();drawIcon(size:CGFloat(size));NSGraphicsContext.restoreGraphicsState()
        label("\(size) px",x,838,12,.medium,"#706B83")
    }
    drawMark(.init(x:844,y:690,width:128,height:128),main:ink,accent:ink)
    color(ink).setFill();NSBezierPath(roundedRect:.init(x:1022,y:669,width:174,height:174),xRadius:30,yRadius:30).fill()
    drawMark(.init(x:1045,y:691,width:128,height:128),main:"#FFFFFF",accent:"#FFFFFF")
    for (index,hex) in [primary,secondary,ink,paper].enumerated() {
        let x=CGFloat(1260+(index%2)*130), y=CGFloat(662+(index/2)*105)
        color(hex).setFill(); NSBezierPath(roundedRect:.init(x:x,y:y,width:100,height:55),xRadius:10,yRadius:10).fill();label(hex,x,y+61,12,.medium,"#706B83")
    }
    label("Folded L + independent page  /  One mark across app, web, exports and video",72,944,17,.regular,"#706B83")
}
try board.write(to:root.appendingPathComponent("proofs/brand-board.png"))

// Machine-readable geometry and a native SwiftUI adapter generated from the same source.
func commands(_ segments:[Segment]) -> [[String:Any]] {
    segments.map { s in switch s {
    case let .m(x,y): return ["command":"M","values":[x,y]]
    case let .l(x,y): return ["command":"L","values":[x,y]]
    case let .c(a,b,c,d,x,y): return ["command":"C","values":[a,b,c,d,x,y]]
    case .z: return ["command":"Z","values":[]]
    }}
}
let geometry:[String:Any] = ["viewBox":[0,0,256,256],"primary":primary,"secondary":secondary,"smallSecondary":"#8278DE","smallSizeMax":32,"paths":["upright":commands(upright),"base":commands(base),"page":commands(page)]]
try JSONSerialization.data(withJSONObject:geometry,options:[.prettyPrinted,.sortedKeys]).write(to:root.appendingPathComponent("layrune-geometry.json"))
func swiftCommands(_ segments:[Segment]) -> String {
    segments.map { s in switch s {
    case let .m(x,y): return "p.move(to: CGPoint(x: \(num(x)), y: \(num(y))))"
    case let .l(x,y): return "p.addLine(to: CGPoint(x: \(num(x)), y: \(num(y))))"
    case let .c(a,b,c,d,x,y): return "p.addCurve(to: CGPoint(x: \(num(x)), y: \(num(y))), control1: CGPoint(x: \(num(a)), y: \(num(b))), control2: CGPoint(x: \(num(c)), y: \(num(d))))"
    case .z: return "p.closeSubpath()"
    }}.joined(separator:"\n            ")
}
let native = """
// Generated by LayruneBrand/build-brand.swift. No font or image dependency.
import SwiftUI

struct LayruneBrandMark: View {
    var size: CGFloat = 32
    var monochrome = false
    var foreground: Color = Color(red: 36/255, green: 33/255, blue: 55/255)
    private var main: Color { monochrome ? foreground : Color(red: 101/255, green: 88/255, blue: 232/255) }
    private var accent: Color {
        monochrome ? foreground : (size <= 32 ? Color(red: 130/255, green: 120/255, blue: 222/255) : Color(red: 163/255, green: 161/255, blue: 247/255))
    }
    var body: some View {
        ZStack {
            LayruneBrandShape(piece: .upright).fill(main)
            LayruneBrandShape(piece: .base).fill(main)
            LayruneBrandShape(piece: .page).fill(accent)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

private struct LayruneBrandShape: Shape {
    enum Piece { case upright, base, page }
    var piece: Piece
    func path(in rect: CGRect) -> Path {
        var p = Path()
        switch piece {
        case .upright:
            \(swiftCommands(upright))
        case .base:
            \(swiftCommands(base))
        case .page:
            \(swiftCommands(page))
        }
        let scale = min(rect.width, rect.height) / 256
        return p.applying(CGAffineTransform(a: scale, b: 0, c: 0, d: scale,
            tx: rect.minX + (rect.width - scale * 256) / 2,
            ty: rect.minY + (rect.height - scale * 256) / 2))
    }
}
"""
try save(native, "LayruneBrandMark.swift")
print("Built Layrune vectors, PNGs, iconset, ICNS and proof board in \(root.path)")
print("Wordmark font: \(font.fontName), outlined width: \(lockupWidth)")
