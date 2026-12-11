import SwiftUI
import SceneKit
import AVFoundation
import Metal
import AppKit

// MARK: - Materials

private enum Mat {
    static func wood(_ settings: WoodSurface) -> SCNMaterial {
        let m = make(NSColor(calibratedRed: 0.28, green: 0.17, blue: 0.09, alpha: 1), rough: CGFloat(settings.roughness))
        let dir = Bundle.main.resourceURL?.appendingPathComponent("Materials/" + settings.finish.folder)
        for (name, property) in [("color", m.diffuse), ("normal", m.normal), ("roughness", m.roughness)] {
            if let url = dir?.appendingPathComponent(name + ".jpg"), let image = NSImage(contentsOf: url) {
                property.contents = image
                property.wrapS = .repeat; property.wrapT = .repeat
                property.contentsTransform = SCNMatrix4MakeScale(CGFloat(settings.repeatScale), CGFloat(settings.repeatScale), 1)
            }
        }
        m.roughness.intensity = CGFloat(settings.roughness)
        return m
    }

    static func make(_ color: NSColor, metal: Bool = false, rough: CGFloat = 0.6) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = color
        m.metalness.contents = metal ? 0.9 : 0.05
        m.roughness.contents = rough
        return m
    }
    static let black = make(NSColor(white: 0.05, alpha: 1), metal: true, rough: 0.45)
    static let darkGray = make(NSColor(white: 0.12, alpha: 1), rough: 0.8)
    static let aluminum = make(NSColor(white: 0.82, alpha: 1), metal: true, rough: 0.22)
    static let stageTop = make(NSColor(calibratedRed: 0.24, green: 0.24, blue: 0.25, alpha: 1), rough: 0.4)   // black-grey stage deck, a little glossy
    static let chrome = make(NSColor(white: 0.85, alpha: 1), metal: true, rough: 0.2)
    static let person = make(NSColor(white: 0.25, alpha: 1), rough: 0.9)

    static func beam() -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.diffuse.contents = NSColor.white
        m.blendMode = .add
        m.writesToDepthBuffer = false
        m.isDoubleSided = true
        m.transparency = 0
        return m
    }
    static func lens() -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.diffuse.contents = NSColor(white: 0.15, alpha: 1)
        return m
    }
}

// MARK: - Models

enum Build {
    /// The pattern an RGB LED throws on a surface: three soft discs — red, green, blue — each nudged a little toward
    /// its emitter's side. Where all three overlap (most of the pool) they add to white, so the light shows its mixed
    /// colour; only the rim splits into the component colours, like a real LED bar on a ceiling. Made once, shared.
    static let ledFringeGobo: NSImage = {
        let n = 256
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return NSImage() }
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: n, height: n))
        ctx.setBlendMode(.plusLighter)
        let c = CGFloat(n) / 2, r = CGFloat(n) * 0.40, off = CGFloat(n) * 0.035
        let chans: [(CGFloat, CGFloat, CGFloat)] = [(1, 0, 0), (0, 1, 0), (0, 0, 1)]
        for (k, ch) in chans.enumerated() {
            let ang = CGFloat(k) * 2 * .pi / 3 + .pi / 2
            let cx = c + cos(ang) * off, cy = c + sin(ang) * off
            // soft edge: full inside 80% of the radius, fading to nothing at the rim
            let cols = [CGColor(red: ch.0, green: ch.1, blue: ch.2, alpha: 1), CGColor(red: ch.0, green: ch.1, blue: ch.2, alpha: 1),
                        CGColor(red: 0, green: 0, blue: 0, alpha: 0)] as CFArray
            guard let g = CGGradient(colorsSpace: cs, colors: cols, locations: [0, 0.8, 1]) else { continue }
            ctx.drawRadialGradient(g, startCenter: CGPoint(x: cx, y: cy), startRadius: 0,
                                   endCenter: CGPoint(x: cx, y: cy), endRadius: r, options: [])
        }
        guard let img = ctx.makeImage() else { return NSImage() }
        return NSImage(cgImage: img, size: NSSize(width: n, height: n))
    }()
    static func cyl(_ r: CGFloat, _ h: CGFloat, _ m: SCNMaterial) -> SCNNode {
        let g = SCNCylinder(radius: r, height: h); g.materials = [m]; return SCNNode(geometry: g)
    }
    static func box(_ w: CGFloat, _ h: CGFloat, _ d: CGFloat, _ m: SCNMaterial, chamfer: CGFloat = 0) -> SCNNode {
        let g = SCNBox(width: w, height: h, length: d, chamferRadius: chamfer); g.materials = [m]; return SCNNode(geometry: g)
    }
    /// A pipe between two points.
    static func pipe(from a: SCNVector3, to b: SCNVector3, r: CGFloat, _ m: SCNMaterial) -> SCNNode {
        let dx = b.x - a.x, dy = b.y - a.y, dz = b.z - a.z
        let len = sqrt(dx * dx + dy * dy + dz * dz)
        let n = cyl(r, len, m)
        n.position = SCNVector3((a.x + b.x) / 2, (a.y + b.y) / 2, (a.z + b.z) / 2)
        n.look(at: b, up: SCNVector3(0, 1, 0), localFront: SCNVector3(0, 1, 0))
        return n
    }

    /// Square box truss (0.29 m) along +X, `length` meters, centered.
    static func truss(length: CGFloat) -> SCNNode {
        let root = SCNNode()
        let s: CGFloat = 0.12, r: CGFloat = 0.024
        let half = max(0.05,length / 2)
        let alloy = Mat.make(NSColor(white:0.76,alpha:1),metal:true,rough:0.28)
        let weld = Mat.make(NSColor(white:0.66,alpha:1),metal:true,rough:0.46)
        let corners: [(CGFloat,CGFloat)] = [(s,s),(s,-s),(-s,-s),(-s,s)]
        func tube(_ x: CGFloat,_ y: CGFloat,_ z: CGFloat,_ xx: CGFloat,_ yy: CGFloat,_ zz: CGFloat,_ radius: CGFloat,_ material: SCNMaterial) {
            root.addChildNode(pipe(from:SCNVector3(x,y,z),to:SCNVector3(xx,yy,zz),r:radius,material))
        }
        for (y,z) in corners {
            tube(-half,y,z,half,y,z,r,alloy)
            for end in [-half,half] {
                let collar = cyl(r+0.004,0.036,weld)
                collar.eulerAngles.z = .pi/2
                collar.position = SCNVector3(end,y,z); root.addChildNode(collar)
                let pin = cyl(0.006,0.057,Mat.chrome)
                pin.position = SCNVector3(end,y,z); root.addChildNode(pin)
            }
        }
        let bays = max(1,Int(ceil(2*half/0.38)))
        for bay in 0...bays {
            let x = -half + 2*half*CGFloat(bay)/CGFloat(bays)
            for side in 0..<4 {
                let (y,z) = corners[side], (yy,zz) = corners[(side+1)%4]
                if bay == 0 || bay == bays || bay % 2 == 0 {
                    tube(x,y,z,x,yy,zz,0.010,alloy)
                }
                if bay < bays {
                    let nx = -half + 2*half*CGFloat(bay+1)/CGFloat(bays)
                    let flip = (bay+side)%2 == 0
                    tube(x,flip ? y : yy,flip ? z : zz,nx,flip ? yy : y,flip ? zz : z,0.010,alloy)
                    if side % 2 == 0 {
                        tube(x,flip ? yy : y,flip ? zz : z,nx,flip ? y : yy,flip ? z : zz,0.008,alloy)
                    }
                }
            }
        }
        return root
    }

    /// SHEHDS LED Beam 8x12W: black bar, end brackets and a tilting head with 8 lenses.
    /// Returns the root and the tilting head node; each lens has a beam named "beam".
    /// SHEHDS LED Beam 8x12W RGBW, from its spec sheet and photos: 107 × 13 × 8 cm overall.
    /// Rounded end caps, a fixed lower housing with the rear panel (powerCON in/out, DMX in/out,
    /// power switch, fuse, red display + 4 buttons), and a tilting lens bar with 8 lenses.
    /// What the LED backdrop shows: the artist's name big, the song under it, on a dark wall with faint
    /// LED pixels (dark when nothing is playing, so the beams carry the color).
    static func backdropImage(artist: String, title: String, content: ScreenContent = .name, projected: Bool = false) -> NSImage {
        let size = NSSize(width: 1600, height: 900)
        let img = NSImage(size: size)
        img.lockFocus()
        // a projector on a white screen: the name in dark letters on white light
        if projected && content == .name {
            NSColor(white: 0.92, alpha: 1).setFill(); NSRect(origin: .zero, size: size).fill()
            let para = NSMutableParagraphStyle(); para.alignment = .center
            let name = artist.uppercased()
            var fontSize: CGFloat = 190
            var attrs: [NSAttributedString.Key: Any] = [:]
            repeat {
                attrs = [.font: NSFont.systemFont(ofSize: fontSize, weight: .black), .foregroundColor: NSColor(white: 0.08, alpha: 1),
                         .paragraphStyle: para, .kern: fontSize * 0.04]
                fontSize -= 10
            } while (name as NSString).size(withAttributes: attrs).width > size.width * 0.9 && fontSize > 50
            let h = (name as NSString).size(withAttributes: attrs).height
            (name as NSString).draw(in: NSRect(x: 0, y: size.height / 2 - h / 2, width: size.width, height: h), withAttributes: attrs)
            img.unlockFocus(); return img
        }
        NSColor(white: 0.03, alpha: 1).setFill(); NSRect(origin: .zero, size: size).fill()
        // show visuals: soft light rays bursting from the middle (tinted live by the lights' colors,
        // like the content on a real LED wall), dark at the edges
        let center = NSPoint(x: size.width / 2, y: size.height / 2)
        if content == .off { img.unlockFocus(); return img }
        if content == .glow, let g = NSGradient(colors: [NSColor(white: 0.5, alpha: 1), NSColor(white: 0.12, alpha: 1), NSColor(white: 0.03, alpha: 1)]) {
            g.draw(fromCenter: center, radius: 0, toCenter: center, radius: size.width * 0.65, options: [])
        }
        if false, let g = NSGradient(colors: [NSColor(white: 0.55, alpha: 1), NSColor(white: 0.12, alpha: 1), NSColor(white: 0.03, alpha: 1)]) {
            g.draw(fromCenter: center, radius: 0, toCenter: center, radius: size.width * 0.6, options: [])
        }
        for k in 0..<0 {
            let a = Double(k) / 64 * 2 * .pi + (k % 2 == 0 ? 0.03 : 0)
            let len = size.width * (0.35 + 0.3 * Double((k * 37) % 11) / 10)
            let p = NSBezierPath()
            p.move(to: NSPoint(x: center.x + cos(a) * 40, y: center.y + sin(a) * 40))
            p.curve(to: NSPoint(x: center.x + cos(a + 0.25) * len, y: center.y + sin(a + 0.25) * len),
                    controlPoint1: NSPoint(x: center.x + cos(a) * len * 0.4, y: center.y + sin(a) * len * 0.4),
                    controlPoint2: NSPoint(x: center.x + cos(a + 0.15) * len * 0.75, y: center.y + sin(a + 0.15) * len * 0.75))
            p.lineWidth = CGFloat(3 + (k % 4) * 2)
            p.lineCapStyle = .round
            NSColor(white: 0.55 + 0.4 * Double(k % 3) / 2, alpha: 0.55).setStroke()
            p.stroke()
        }
        // LED panel grid
        NSColor(white: 0.07, alpha: 1).setFill()
        for x in stride(from: 0, to: size.width, by: 200) { NSRect(x: x, y: 0, width: 2, height: size.height).fill() }
        for y in stride(from: 0, to: size.height, by: 225) { NSRect(x: 0, y: y, width: size.width, height: 2).fill() }
        if !artist.isEmpty {
            let para = NSMutableParagraphStyle(); para.alignment = .center
            let glow = NSShadow(); glow.shadowColor = NSColor(calibratedRed: 1, green: 0.25, blue: 0.45, alpha: 0.9); glow.shadowBlurRadius = 28
            let name = artist.uppercased()
            if name.isEmpty { img.unlockFocus(); return img }
            var fontSize: CGFloat = 190
            var attrs: [NSAttributedString.Key: Any] = [:]
            repeat {
                attrs = [.font: NSFont.systemFont(ofSize: fontSize, weight: .black), .foregroundColor: NSColor.white,
                         .paragraphStyle: para, .shadow: glow, .kern: fontSize * 0.04]
                fontSize -= 10
            } while (name as NSString).size(withAttributes: attrs).width > size.width * 0.9 && fontSize > 50
            let h = (name as NSString).size(withAttributes: attrs).height
            (name as NSString).draw(in: NSRect(x: 0, y: size.height / 2 - h / 2 + 40, width: size.width, height: h), withAttributes: attrs)
            if false, !artist.isEmpty && !title.isEmpty {   // the backdrop shows the artist only, not the track name
                let sub: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 64, weight: .semibold),
                                                          .foregroundColor: NSColor(white: 0.8, alpha: 1), .paragraphStyle: para]
                (title as NSString).draw(in: NSRect(x: 40, y: size.height / 2 - h / 2 - 70, width: size.width - 80, height: 90), withAttributes: sub)
            }
        }
        img.unlockFocus()
        return img
    }

    /// A soft warm glow that always faces the camera (lamps, sconces): light without an extra light source
    static func warmHalo(_ size: CGFloat, at p: SCNVector3) -> SCNNode {
        let g = SCNPlane(width: size, height: size)
        let m = SCNMaterial(); m.lightingModel = .constant; m.blendMode = .add; m.writesToDepthBuffer = false
        m.diffuse.contents = Stage3DView.Coordinator.wallGlowImage(NSColor(calibratedRed: 1, green: 0.62, blue: 0.3, alpha: 1))
        g.materials = [m]
        let n = SCNNode(geometry: g); n.position = p
        n.constraints = [SCNBillboardConstraint()]
        return n
    }

    /// The wall behind the band. Screens named "backdropscreen…" get the artist's name drawn on them.
    static func backdrop(_ style: BackdropStyle, size: Double, panels: [Int]? = nil) -> SCNNode {
        let s = CGFloat(size)
        let root = SCNNode()
        func screen(_ w: CGFloat, _ h: CGFloat, glow: Bool) -> SCNNode {
            let g = SCNPlane(width: w, height: h)
            let m = SCNMaterial()
            // an LED wall / projection gives off its own light; a banner is only seen when lights hit it
            m.lightingModel = glow ? .constant : .physicallyBased
            if !glow { m.roughness.contents = 0.95; m.metalness.contents = 0.0 }
            m.diffuse.contents = backdropImage(artist: "", title: "")
            g.materials = [m]
            let n = SCNNode(geometry: g); n.name = "backdropscreen"
            return n
        }
        switch style {
        case .ledWall:
            // LED wall on the stage behind the band: 16:9, 5.3 m × 3 m, or built from 50 cm panels (columns × rows)
            let w: CGFloat = panels.map { CGFloat($0[0]) * 0.5 } ?? 5.3 * s
            let h: CGFloat = panels.map { CGFloat($0[1]) * 0.5 } ?? 3.0 * s
            let frame = box(w + 0.12, h + 0.12, 0.12, Mat.black); frame.position = SCNVector3(0, h / 2 + 0.05, 0); root.addChildNode(frame)
            let sc = screen(w, h, glow: true); sc.position = SCNVector3(0, h / 2 + 0.05, 0.062); root.addChildNode(sc)
        case .projection:
            // a white screen flown above the performer (bottom edge ~2.4 m up), so heads don't block it
            let w: CGFloat = 4.2 * s, h: CGFloat = w * 9 / 16, bottom: CGFloat = 2.4
            let border = box(w + 0.16, h + 0.16, 0.03, Mat.black); border.position = SCNVector3(0, bottom + h / 2, 0); root.addChildNode(border)
            let sc = screen(w, h, glow: true); sc.position = SCNVector3(0, bottom + h / 2, 0.017)
            sc.opacity = 0.8   // projected light is softer than an LED panel
            root.addChildNode(sc)
            // cables / pipe it hangs from
            for x in [-w / 2 + 0.2, w / 2 - 0.2] {
                root.addChildNode(pipe(from: SCNVector3(x, bottom + h + 0.08, 0), to: SCNVector3(x, bottom + h + 0.9, 0), r: 0.006, Mat.darkGray))
            }
            root.addChildNode(pipe(from: SCNVector3(-w / 2 - 0.2, bottom + h + 0.9, 0), to: SCNVector3(w / 2 + 0.2, bottom + h + 0.9, 0), r: 0.025, Mat.aluminum))
            // black drape behind, down to the stage
            let drape = box(w + 1.2, bottom + h + 0.9, 0.02, Mat.black); drape.position = SCNVector3(0, (bottom + h + 0.9) / 2, -0.25); root.addChildNode(drape)
        case .wallProjection:
            // a big projection right on the back wall (club / lounge): 16:9, from just above the stage up
            let w: CGFloat = 6.4 * s, h: CGFloat = w * 9 / 16, bottom: CGFloat = 0.45
            let sc = screen(w, h, glow: true); sc.position = SCNVector3(0, bottom + h / 2, 0.01)
            sc.opacity = 0.85
            root.addChildNode(sc)
        case .banner:
            // a printed fabric banner hung from a pipe, with grommets; lit only by the stage lights
            let w: CGFloat = 4.6 * s, h: CGFloat = 1.6 * s, top: CGFloat = 3.6
            let sc = screen(w, h, glow: false); sc.position = SCNVector3(0, top - h / 2, 0.01); root.addChildNode(sc)
            root.addChildNode(pipe(from: SCNVector3(-w / 2 - 0.15, top + 0.03, 0), to: SCNVector3(w / 2 + 0.15, top + 0.03, 0), r: 0.02, Mat.aluminum))
            for k in 0..<7 {
                let x = -w / 2 + 0.15 + CGFloat(k) * (w - 0.3) / 6
                let gr = cyl(0.015, 0.01, Mat.aluminum); gr.eulerAngles.x = .pi / 2; gr.position = SCNVector3(x, top - 0.06, 0.015); root.addChildNode(gr)
            }
            let drape = box(w + 1.2, top + 0.2, 0.02, Mat.black); drape.position = SCNVector3(0, (top + 0.2) / 2, -0.25); root.addChildNode(drape)
        case .blank:
            // a plain black drape with soft folds
            let w: CGFloat = 5.8 * s, h: CGFloat = 3.8
            let back = box(w, h, 0.02, Mat.black); back.position = SCNVector3(0, h / 2, -0.05); root.addChildNode(back)
            var x = -w / 2 + 0.15
            while x < w / 2 {
                let fold = cyl(0.06, h, Mat.black); fold.position = SCNVector3(x, h / 2, 0); root.addChildNode(fold)
                x += 0.3
            }
        }
        return root
    }

    static func shehdsBar() -> (SCNNode, SCNNode, [SCNNode]) {
        let root = SCNNode()
        let len: CGFloat = 1.07, height: CGFloat = 0.13, depth: CGFloat = 0.08
        let capW: CGFloat = 0.065
        let inner = len - 2 * capW                       // 0.94 m between the end caps

        // End caps: flat bottom, rounded top ("D" shape), full height and depth
        for side in [-1.0, 1.0] {
            let x = CGFloat(side) * (len / 2 - capW / 2)
            let lower = box(capW, height - depth / 2, depth, Mat.black, chamfer: 0.004)
            lower.position = SCNVector3(x, (height - depth / 2) / 2, 0); root.addChildNode(lower)
            let top = cyl(depth / 2, capW, Mat.black)
            top.eulerAngles.z = .pi / 2
            top.position = SCNVector3(x, height - depth / 2, 0); root.addChildNode(top)
            // mounting holes on the outer face
            for (hy, hz) in [(0.03, -0.022), (0.03, 0.022), (0.085, -0.022), (0.085, 0.022)] {
                let hole = cyl(0.005, 0.004, Mat.darkGray); hole.eulerAngles.z = .pi / 2
                hole.position = SCNVector3(x + CGFloat(side) * (capW / 2 + 0.001), CGFloat(hy), CGFloat(hz)); root.addChildNode(hole)
            }
        }

        // Lower housing with the rear panel (ports, display) on the back, facing upstage (-z), away from the audience
        let baseH: CGFloat = 0.06
        let base = box(inner, baseH, depth - 0.006, Mat.black, chamfer: 0.003)
        base.position = SCNVector3(0, baseH / 2, 0); root.addChildNode(base)
        let face = -(depth / 2 - 0.002)
        func onPanel(_ n: SCNNode, x: CGFloat, y: CGFloat) {
            n.position = SCNVector3(-x, y, face); root.addChildNode(n)   // mirrored: reads left-to-right from behind
        }
        func round(_ r: CGFloat, _ m: SCNMaterial) -> SCNNode { let c = cyl(r, 0.006, m); c.eulerAngles.x = .pi / 2; return c }
        let blue = Mat.make(NSColor(calibratedRed: 0.1, green: 0.35, blue: 0.85, alpha: 1), rough: 0.5)
        let white = Mat.make(NSColor(white: 0.85, alpha: 1), rough: 0.5)
        let x0 = -inner / 2
        onPanel(round(0.012, blue), x: x0 + 0.06, y: 0.032)        // POWER IN (blue powerCON)
        onPanel(round(0.012, white), x: x0 + 0.095, y: 0.032)      // POWER OUT (white powerCON)
        onPanel(round(0.011, Mat.darkGray), x: x0 + 0.15, y: 0.032)   // DMX IN
        onPanel(round(0.011, Mat.darkGray), x: x0 + 0.185, y: 0.032)  // DMX OUT
        onPanel(box(0.012, 0.02, 0.006, Mat.darkGray), x: x0 + 0.23, y: 0.032)   // ON/OFF switch
        onPanel(round(0.008, Mat.black), x: x0 + 0.26, y: 0.032)                // fuse
        let red = SCNMaterial(); red.lightingModel = .constant; red.diffuse.contents = NSColor(calibratedRed: 0.9, green: 0.1, blue: 0.1, alpha: 1)
        onPanel(box(0.04, 0.02, 0.003, red), x: x0 + 0.33, y: 0.04)            // display
        for k in 0..<4 { onPanel(round(0.003, Mat.darkGray), x: x0 + 0.312 + CGFloat(k) * 0.012, y: 0.019) }   // MENU UP DOWN ENTER
        // rubber feet
        for x in [-0.4, 0.4] { let f = cyl(0.012, 0.008, Mat.darkGray); f.position = SCNVector3(x, -0.004, 0); root.addChildNode(f) }

        // Tilting lens bar: pivots between the end caps, lenses face up (+y) at rest
        let head = SCNNode()
        head.position = SCNVector3(0, height - depth / 2, 0)      // same axis as the rounded cap tops
        let headBody = box(inner - 0.004, 0.06, depth - 0.012, Mat.black, chamfer: 0.006)
        head.addChildNode(headBody)
        // heat-sink fins on the back of the bar
        for k in 0..<5 {
            let fin = box(inner - 0.03, 0.003, 0.012, Mat.darkGray)
            fin.position = SCNVector3(0, -0.024 + CGFloat(k) * 0.012, -(depth - 0.012) / 2 - 0.005); head.addChildNode(fin)
        }
        var lenses: [SCNNode] = []
        let pitch: CGFloat = 0.106
        for i in 0..<8 {
            let lensNode = SCNNode()
            lensNode.position = SCNVector3(-3.5 * pitch + CGFloat(i) * pitch, 0.03, 0)
            let ring = cyl(0.03, 0.01, Mat.darkGray); ring.position = SCNVector3(0, 0.002, 0)
            let glass = cyl(0.024, 0.012, Mat.lens()); glass.name = "lens"; glass.position = SCNVector3(0, 0.004, 0)
            lensNode.addChildNode(ring); lensNode.addChildNode(glass)
            lensNode.addChildNode(beamNode(spreadDeg: 8, length: 9))
            head.addChildNode(lensNode)
            lenses.append(lensNode)
        }
        root.addChildNode(head)
        return (root, head, lenses)
    }

    /// Chauvet LED Followspot 75ST, modeled from its product photos:
    /// octagonal black body, front lens, rear control panel, top tilt handle with ball knob,
    /// U-yoke with side knobs, carry handle — on its tripod stand or on its own.
    /// Returns root, the aimable head (the light itself), and the lens.
    static func followspot(onStand: Bool) -> (SCNNode, SCNNode, SCNNode) {
        let root = SCNNode()
        let pivotHeight: CGFloat = onStand ? 1.72 : 0.15

        if onStand {
            // Tripod: three legs from the hub, braces to the pole, rubber feet
            let hubY: CGFloat = 0.55
            for a in [90.0, 210.0, 330.0] {
                let rad = a * .pi / 180
                let foot = SCNVector3(cos(rad) * 0.62, 0.02, sin(rad) * 0.62)
                root.addChildNode(pipe(from: SCNVector3(0, hubY, 0), to: foot, r: 0.016, Mat.black))
                root.addChildNode(pipe(from: SCNVector3(cos(rad) * 0.38, 0.22, sin(rad) * 0.38), to: SCNVector3(0, 0.3, 0), r: 0.008, Mat.black))
                let pad = cyl(0.025, 0.04, Mat.darkGray); pad.position = foot; root.addChildNode(pad)
            }
            let hub = cyl(0.05, 0.08, Mat.black); hub.position = SCNVector3(0, hubY, 0); root.addChildNode(hub)
            // Telescoping pole: thicker lower section, thinner upper section, locking knobs
            root.addChildNode(pipe(from: SCNVector3(0, 0.25, 0), to: SCNVector3(0, 1.05, 0), r: 0.022, Mat.black))
            root.addChildNode(pipe(from: SCNVector3(0, 1.05, 0), to: SCNVector3(0, pivotHeight - 0.16, 0), r: 0.016, Mat.black))
            for y in [CGFloat(0.66), CGFloat(1.05), pivotHeight - 0.2] {
                let collar = cyl(0.03, 0.05, Mat.black); collar.position = SCNVector3(0, y, 0); root.addChildNode(collar)
                let knob = cyl(0.025, 0.03, Mat.darkGray); knob.eulerAngles.z = .pi / 2; knob.position = SCNVector3(0.05, y, 0)
                root.addChildNode(knob)
            }
        } else {
            // On its own: the yoke's flat foot
            let foot = box(0.3, 0.015, 0.22, Mat.black, chamfer: 0.004); foot.position = SCNVector3(0, 0.008, 0); root.addChildNode(foot)
        }

        // U-yoke (fixed): bottom bar + two arms up to the pivot knobs
        let yokeBottom = pivotHeight - 0.13
        let yb = box(0.23, 0.015, 0.04, Mat.black); yb.position = SCNVector3(0, yokeBottom, 0); root.addChildNode(yb)
        for x in [CGFloat(-0.112), CGFloat(0.112)] {
            let arm = box(0.01, 0.14, 0.04, Mat.black); arm.position = SCNVector3(x, yokeBottom + 0.07, 0); root.addChildNode(arm)
            let knob = cyl(0.03, 0.026, Mat.darkGray); knob.eulerAngles.z = .pi / 2
            knob.position = SCNVector3(x + (x > 0 ? 0.019 : -0.019), pivotHeight, 0); root.addChildNode(knob)   // 27.4 cm across the knobs
        }

        // The light (tilts inside the yoke)
        let head = SCNNode()
        head.position = SCNVector3(0, pivotHeight, 0)
        // Official size: 55.8 cm long × 27.4 cm wide (with knobs) × 29.2 cm tall (with handle)
        let body = SCNCylinder(radius: 0.1, height: 0.5)
        body.radialSegmentCount = 8                       // octagonal housing
        body.materials = [Mat.black]
        let bodyNode = SCNNode(geometry: body)
        bodyNode.eulerAngles = SCNVector3(Double.pi / 2, 0, Double.pi / 8)   // lie along Z, flat sides square
        head.addChildNode(bodyNode)
        // vents along the top
        for k in 0..<6 {
            let v = box(0.1, 0.004, 0.012, Mat.darkGray); v.position = SCNVector3(0, 0.098, -0.05 + Double(k) * 0.03); head.addChildNode(v)
        }
        // Front bezel plate
        let bezel = SCNCylinder(radius: 0.108, height: 0.03); bezel.radialSegmentCount = 8; bezel.materials = [Mat.black]
        let bezelNode = SCNNode(geometry: bezel); bezelNode.eulerAngles = SCNVector3(Double.pi / 2, 0, Double.pi / 8)
        bezelNode.position = SCNVector3(0, 0, -0.263); head.addChildNode(bezelNode)
        // Rear control panel with the red LED display and buttons
        let panel = box(0.17, 0.15, 0.01, Mat.darkGray); panel.position = SCNVector3(0, 0, 0.255); head.addChildNode(panel)
        let display = box(0.045, 0.02, 0.004, { let m = SCNMaterial(); m.lightingModel = .constant; m.diffuse.contents = NSColor.red; return m }())
        display.position = SCNVector3(0.045, 0.035, 0.262); head.addChildNode(display)
        for r in 0..<2 { for c in 0..<4 {
            let btn = box(0.018, 0.018, 0.006, Mat.black)
            btn.position = SCNVector3(-0.065 + Double(c) * 0.026, -0.01 - Double(r) * 0.026, 0.262); head.addChildNode(btn)
        } }
        let power = box(0.022, 0.03, 0.008, { let m = SCNMaterial(); m.lightingModel = .constant; m.diffuse.contents = NSColor(calibratedRed: 0.9, green: 0.05, blue: 0.05, alpha: 1); return m }())
        power.position = SCNVector3(0.06, -0.035, 0.262); head.addChildNode(power)
        // Top tilt handle: dome cover + stalk + ball knob
        let dome = SCNCylinder(radius: 0.05, height: 0.1); dome.materials = [Mat.black]
        let domeNode = SCNNode(geometry: dome); domeNode.eulerAngles.z = .pi / 2; domeNode.position = SCNVector3(0, 0.1, 0.1)
        head.addChildNode(domeNode)
        head.addChildNode(pipe(from: SCNVector3(0, 0.145, 0.1), to: SCNVector3(0, 0.172, 0.1), r: 0.005, Mat.aluminum))
        let ball = SCNNode(geometry: { let g = SCNSphere(radius: 0.02); g.materials = [Mat.black]; return g }())
        ball.position = SCNVector3(0, 0.19, 0.1); head.addChildNode(ball)
        // Carry handle under the back
        head.addChildNode(pipe(from: SCNVector3(-0.07, -0.08, 0.275), to: SCNVector3(0.07, -0.08, 0.275), r: 0.011, Mat.darkGray))
        // Focus knobs on the side
        for z in [CGFloat(-0.05), CGFloat(0.05)] {
            let fk = cyl(0.016, 0.03, Mat.darkGray); fk.eulerAngles.z = .pi / 2; fk.position = SCNVector3(0.105, -0.03, z); head.addChildNode(fk)
        }
        // Lens (beam leaves toward -Z)
        let lensNode = SCNNode()
        lensNode.position = SCNVector3(0, 0, -0.262)
        lensNode.eulerAngles.x = -.pi / 2
        let glass = cyl(0.07, 0.01, Mat.lens()); glass.name = "lens"
        lensNode.addChildNode(glass)
        lensNode.addChildNode(beamNode(spreadDeg: 10, length: 12))
        head.addChildNode(lensNode)
        root.addChildNode(head)
        return (root, head, lensNode)
    }

    /// Generic par / other light: a small can pointing up.
    static func genericLight() -> (SCNNode, SCNNode, SCNNode) {
        let root = SCNNode()
        let head = SCNNode(); head.position = SCNVector3(0, 0.15, 0)
        head.addChildNode(cyl(0.12, 0.25, Mat.black))
        let lensNode = SCNNode(); lensNode.position = SCNVector3(0, 0.13, 0)
        let glass = cyl(0.1, 0.01, Mat.lens()); glass.name = "lens"
        lensNode.addChildNode(glass)
        lensNode.addChildNode(beamNode(spreadDeg: 25, length: 6))
        head.addChildNode(lensNode)
        root.addChildNode(head)
        return (root, head, lensNode)
    }

    /// A light beam along +Y, made of fading cone segments.
    static func beamNode(spreadDeg: Double, length: Double) -> SCNNode {
        let beam = SCNNode(); beam.name = "beam"
        let segs = 4
        let tanH = tan(spreadDeg / 2 * .pi / 180)
        // Open tapered shells instead of closed cone sections: no bright horizontal caps.
        // A soft radial falloff reduces the hard rectangular edges of overlapping beams.
        for i in 0..<segs {
            let d0 = length * Double(i) / Double(segs), d1 = length * Double(i + 1) / Double(segs)
            let r0 = CGFloat(0.02 + d0 * tanH * 0.46)
            let r1 = CGFloat(0.02 + d1 * tanH * 0.46)
            let sides = 20
            var vertices: [SCNVector3] = []
            var normals: [SCNVector3] = []
            var indices: [Int32] = []
            for k in 0...sides {
                let a = CGFloat(k) * 2 * .pi / CGFloat(sides)
                let x = cos(a), z = sin(a)
                vertices.append(SCNVector3(x*r0, CGFloat(d0), z*r0))
                vertices.append(SCNVector3(x*r1, CGFloat(d1), z*r1))
                normals.append(SCNVector3(x,0,z)); normals.append(SCNVector3(x,0,z))
                if k < sides {
                    let j = Int32(k*2)
                    indices += [j,j+1,j+2,j+1,j+3,j+2]
                }
            }
            let element = SCNGeometryElement(indices: indices, primitiveType: .triangles)
            let g = SCNGeometry(sources: [SCNGeometrySource(vertices: vertices),SCNGeometrySource(normals: normals)], elements: [element])
            let material = Mat.beam()
            g.materials = [material]
            let n = SCNNode(geometry: g)
            n.name = "seg\(i)"
            n.castsShadow = false
            beam.addChildNode(n)
        }
        return beam
    }

    // Stylized articulated stage avatar; all geometry remains lit by the actual stage lights.
    private static var avatarCache: [URL: SCNNode] = [:]
    private static let avatarCacheLock = NSLock()

    private static func avatarTemplate(_ url: URL) -> SCNNode? {
        avatarCacheLock.lock()
        defer { avatarCacheLock.unlock() }
        if let cached = avatarCache[url] { return cached }
        guard let scene = try? SCNScene(url: url, options: nil) else { return nil }
        let node = SCNNode()
        for child in scene.rootNode.childNodes { node.addChildNode(child.clone()) }
        if avatarCache.count >= 24 { avatarCache.removeAll() }
        avatarCache[url] = node
        return node
    }

    // Original procedural micro-weave, periodic in UV space. Keep the authored
    // garment albedo, seams and existing normal maps intact.
    private static let garmentWeave: NSImage = {
        let size = 128
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
            bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: size * 3, bitsPerPixel: 24)!
        if let bytes = bitmap.bitmapData {
            for y in 0..<size {
                for x in 0..<size {
                    let u = Double(x) * 2 * Double.pi / 8
                    let v = Double(y) * 2 * Double.pi / 8
                    let dx = 0.14 * cos(u + v) + 0.07 * cos(u)
                    let dy = 0.14 * cos(u + v) + 0.07 * cos(v)
                    let z = sqrt(max(0, 1 - dx*dx - dy*dy))
                    let i = y * bitmap.bytesPerRow + x * 3
                    bytes[i] = UInt8((dx * 0.5 + 0.5) * 255)
                    bytes[i+1] = UInt8((dy * 0.5 + 0.5) * 255)
                    bytes[i+2] = UInt8((z * 0.5 + 0.5) * 255)
                }
            }
        }
        let image = NSImage(size: NSSize(width: size, height: size))
        image.addRepresentation(bitmap)
        return image
    }()

    private static func refineGarments(_ root: SCNNode) {
        root.enumerateChildNodes { node, _ in
            guard let geometry = node.geometry, geometry.sources(for: .texcoord).count > 0 else { return }
            let nodeName = (node.name ?? "").lowercased()
            let materials = geometry.materials
            var changed = false
            let refined = materials.map { original -> SCNMaterial in
                let name = nodeName + " " + (original.name ?? "").lowercased()
                // Never modify skin, hair, eyes or mixed body surfaces.
                let excluded = ["skin", "body", "face", "hair", "eye", "teeth", "mouth"]
                guard !excluded.contains(where: { name.contains($0) }),
                      ["denim", "jeans", "jacket", "trousers", "shirt", "outfit", "cloth", "pants", "top_"].contains(where: { name.contains($0) }),
                      let material = original.copy() as? SCNMaterial else { return original }
                changed = true
                material.lightingModel = .physicallyBased
                if material.metalness.contents == nil || material.metalness.contents is NSNumber { material.metalness.contents = 0.0 }
                if material.roughness.contents == nil || material.roughness.contents is NSNumber { material.roughness.contents = name.contains("leather") ? 0.48 : 0.78 }
                if (material.normal.contents == nil || material.normal.contents is NSNumber || material.normal.contents is NSColor) && !name.contains("leather") {
                    material.normal.contents = garmentWeave
                    material.normal.wrapS = .repeat
                    material.normal.wrapT = .repeat
                    material.normal.contentsTransform = SCNMatrix4MakeScale(12, 12, 1)
                    material.normal.intensity = 0.28
                }
                return material
            }
            // Cloned nodes share geometry; isolate edits from cached avatar templates.
            if changed, let copy = geometry.copy() as? SCNGeometry {
                copy.materials = refined
                node.geometry = copy
            }
        }
    }

    // Approximate regional soft-tissue changes for static avatars. Deform the
    // clothing and body in the same normalized coordinate space to reduce clipping.
    // Rigged or morphed geometry is deliberately excluded.
    private static func regionalBuild(_ root: SCNNode, bounds: (min: SCNVector3, max: SCNVector3), amount: CGFloat, height: CGFloat, zUp: Bool) {
        let h = bounds.max.y - bounds.min.y
        guard h > 0.001, height > 0 else { return }
        let headScale = min(1.15, max(0.85, 1.75 / height))
        guard abs(amount) > 0.001 || abs(headScale - 1) > 0.001 else { return }
        let cx = (bounds.min.x + bounds.max.x) / 2
        let cz = (bounds.min.z + bounds.max.z) / 2
        root.enumerateChildNodes { node, _ in
            guard node.skinner == nil, node.morpher == nil, let g = node.geometry,
                  let source = g.sources(for: .vertex).first,
                  source.usesFloatComponents, source.bytesPerComponent == 4,
                  source.componentsPerVector == 3 else { return }
            let name = (node.name ?? "").lowercased()
            let protected = ["hair", "eye", "teeth", "shoe", "hand", "face"].contains(where: { name.contains($0) })
            var vertices: [SCNVector3] = []
            source.data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                for i in 0..<source.vectorCount {
                    let offset = source.dataOffset + i * source.dataStride
                    guard offset + 12 <= raw.count else { break }
                    func component(_ offset: Int) -> CGFloat {
                        var value: Float = 0
                        withUnsafeMutableBytes(of: &value) { dest in
                            dest.copyBytes(from: UnsafeRawBufferPointer(rebasing: raw[offset..<(offset+4)]))
                        }
                        return CGFloat(value)
                    }
                    let p = SCNVector3(component(offset), component(offset+4), component(offset+8))
                    let local = node.convertPosition(p, to: root)
                    var q = zUp ? SCNVector3(local.x, local.z, -local.y) : local
                    let y = (q.y - bounds.min.y) / h
                    func region(_ center: CGFloat, _ spread: CGFloat) -> CGFloat {
                        let d = (y-center)/spread
                        return exp(-d*d)
                    }
                    let torso = region(0.58, 0.09)
                    let hips = region(0.47, 0.065)
                    let thighs = region(0.35, 0.09)
                    let chest = region(0.72, 0.06)
                    let lateral = abs(q.x-cx)/h
                    let central = max(0, min(1, (0.24-lateral)/0.12))
                    let regionalWeight: CGFloat = 0.30 * torso + 0.22 * hips + 0.15 * thighs + 0.12 * chest
                    let weight: CGFloat = protected ? 0 : regionalWeight * central
                    q.x = cx + (q.x-cx)*(1+amount*weight)
                    q.z = cz + (q.z-cz)*(1+amount*weight*1.6)
                    // Preserve head size relative to adult height, blending through the neck.
                    let t = max(0, min(1, (y-0.80)/0.08))
                    let blend = t*t*(3-2*t)
                    let headFactor = 1 + (headScale-1)*blend
                    q.x = cx + (q.x-cx)*headFactor
                    q.z = cz + (q.z-cz)*headFactor
                    q.y = bounds.max.y + (q.y-bounds.max.y)*headFactor
                    let restored = zUp ? SCNVector3(q.x, -q.z, q.y) : q
                    vertices.append(node.convertPosition(restored, from: root))
                }
            }
            guard vertices.count == source.vectorCount else { return }
            var sources = [SCNGeometrySource(vertices: vertices)]
            for semantic in [SCNGeometrySource.Semantic.normal, .texcoord, .color, .tangent] {
                sources.append(contentsOf: g.sources(for: semantic))
            }
            let elements = (0..<g.elementCount).map { g.element(at: $0) }
            let copy = SCNGeometry(sources: sources, elements: elements)
            copy.materials = g.materials
            node.geometry = copy
        }
    }

    // Apply only to identifiable material slots; never tint a mixed baked atlas.
    // Copy geometry and materials so changes cannot leak into another performer.
    private static func applyImportedColors(_ root: SCNNode, _ a: PerformerAppearance) {
        let skin: [NSColor] = [
            NSColor(calibratedRed: 1, green: 0.95, blue: 0.90, alpha: 1),
            NSColor(calibratedRed: 0.92, green: 0.83, blue: 0.73, alpha: 1),
            NSColor(calibratedRed: 0.80, green: 0.65, blue: 0.51, alpha: 1),
            NSColor(calibratedRed: 0.65, green: 0.48, blue: 0.36, alpha: 1),
            NSColor(calibratedRed: 0.48, green: 0.32, blue: 0.23, alpha: 1),
            NSColor(calibratedRed: 0.34, green: 0.22, blue: 0.16, alpha: 1)]
        let outfits: [NSColor] = [NSColor(white: 0.22, alpha: 1),
                                   NSColor(calibratedRed: 0.95, green: 0.22, blue: 0.22, alpha: 1),
                                   NSColor(calibratedRed: 0.25, green: 0.40, blue: 0.95, alpha: 1),
                                   NSColor(white: 1, alpha: 1),
                                   NSColor(calibratedRed: 0.62, green: 0.30, blue: 0.90, alpha: 1),
                                   NSColor(calibratedRed: 0.25, green: 0.78, blue: 0.35, alpha: 1)]
        let hairs: [NSColor] = [.darkGray, .brown, .systemYellow, .systemRed, .systemBlue, .lightGray]
        func pick(_ colors: [NSColor], _ index: Int) -> NSColor {
            colors[min(max(index, 0), colors.count - 1)]
        }
        root.enumerateChildNodes { node, _ in
            guard let geometry = node.geometry else { return }
            var changed = false
            let materials = geometry.materials.map { original -> SCNMaterial in
                let name = ((original.name ?? "") + " " + (node.name ?? "")).lowercased()
                let tint: NSColor
                if ["eye", "teeth", "mouth", "lash", "brow", "hair_module"].contains(where: { name.contains($0) }) { return original }
                if name.contains("hair") { tint = pick(hairs, a.hairColor) }
                else if ["outfit_formal", "top_", "shirt", "jacket", "dress", "garment"].contains(where: { name.contains($0) }) && !name.contains("skin") {
                    tint = pick(outfits, a.outfit)
                } else if name.contains("skin") || name.contains("_head") || name.contains("_body") {
                    // The textures are already one skin tone (lighter or darker model), so tint relative to it:
                    // the model's own tone stays as authored, other tones shift from there.
                    let base = pick(skin, 1), want = pick(skin, a.skin)
                    func ratio(_ w: CGFloat, _ b: CGFloat) -> CGFloat { min(1, w / max(b, 0.01)) }
                    tint = NSColor(calibratedRed: ratio(want.redComponent, base.redComponent),
                                   green: ratio(want.greenComponent, base.greenComponent),
                                   blue: ratio(want.blueComponent, base.blueComponent), alpha: 1)
                }
                else { return original }
                guard let material = original.copy() as? SCNMaterial else { return original }
                material.multiply.contents = tint
                changed = true
                return material
            }
            if changed, let copy = geometry.copy() as? SCNGeometry {
                copy.materials = materials
                node.geometry = copy
            }
        }
    }

    /// Crown of a built body (or hair module) in `space` coordinates: highest point, and the centre
    /// and width of everything within `band` below it. Hidden nodes are ignored.
    /// Bundled bodies carry every outfit variant (tee, shirt, formal, original). Show one set:
    /// Casual/Punk = tee, Rock Jacket/Glam/Fantasy = shirt, Formal = formal suit. Older converted
    /// files without the variants are left untouched.
    private static func selectOutfit(_ root: SCNNode, _ style: String?) {
        let sets: [String: Set<String>] = [
            "tee": ["top_tee", "skin_tee", "trousers", "shoes"],
            "shirt": ["top_shirt", "skin_shirt", "trousers", "shoes"],
            "formal": ["outfit_formal", "skin_formal", "shoes"],
            "original": ["outfit_original", "skin_original"]]
        let all = sets.values.reduce(Set<String>()) { $0.union($1) }
        func variant(_ node: SCNNode) -> String? {
            var c: SCNNode? = node
            while let cur = c, cur !== root {
                var name = (cur.name ?? "").lowercased()
                if name.hasPrefix("stage_") { name.removeFirst(6) }
                if all.contains(name) { return name }
                c = cur.parent
            }
            return nil
        }
        var found = Set<String>()
        var nodes: [(SCNNode, String)] = []
        root.enumerateChildNodes { n, _ in
            if n.geometry != nil, let v = variant(n) { found.insert(v); nodes.append((n, v)) }
        }
        guard found.contains("top_tee") || found.contains("top_shirt") || found.contains("outfit_formal") else { return }
        var pick: String
        switch style ?? "Casual" {
        case "Formal": pick = "formal"
        case "Rock Jacket", "Glam", "Fantasy": pick = "shirt"
        default: pick = "tee"
        }
        if !sets[pick]!.isSubset(of: found) { pick = sets["tee"]!.isSubset(of: found) ? "tee" : "original" }
        let keep = sets[pick]!
        for (n, v) in nodes { n.isHidden = !keep.contains(v) }
    }

    static func headFrame(_ body: SCNNode, in space: SCNNode, band: CGFloat) -> (top: CGFloat, x: CGFloat, z: CGFloat, width: CGFloat, depth: CGFloat)? {
        var points: [SIMD3<Float>] = []
        func visible(_ n: SCNNode) -> Bool {
            var c: SCNNode? = n
            while let cur = c { if cur.isHidden { return false }; if cur === body { break }; c = cur.parent }
            return true
        }
        var nodes: [SCNNode] = [body]
        body.enumerateChildNodes { n, _ in nodes.append(n) }
        for node in nodes {
            guard visible(node), let g = node.geometry,
                  let source = g.sources(for: .vertex).first,
                  source.usesFloatComponents, source.bytesPerComponent == 4, source.componentsPerVector >= 3 else { continue }
            let t = node.convertTransform(SCNMatrix4Identity, to: space)
            let m = simd_float4x4(t)
            source.data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                for i in 0..<source.vectorCount {
                    let o = source.dataOffset + i * source.dataStride
                    guard o + 12 <= raw.count else { break }
                    var v = SIMD3<Float>(0, 0, 0)
                    withUnsafeMutableBytes(of: &v.x) { $0.copyBytes(from: UnsafeRawBufferPointer(rebasing: raw[o..<(o+4)])) }
                    withUnsafeMutableBytes(of: &v.y) { $0.copyBytes(from: UnsafeRawBufferPointer(rebasing: raw[(o+4)..<(o+8)])) }
                    withUnsafeMutableBytes(of: &v.z) { $0.copyBytes(from: UnsafeRawBufferPointer(rebasing: raw[(o+8)..<(o+12)])) }
                    let w = m * SIMD4<Float>(v.x, v.y, v.z, 1)
                    points.append(SIMD3<Float>(w.x, w.y, w.z))
                }
            }
        }
        guard let top = points.map({ $0.y }).max() else { return nil }
        let crown = points.filter { $0.y >= top - Float(band) }
        guard let minX = crown.map({ $0.x }).min(), let maxX = crown.map({ $0.x }).max(),
              let minZ = crown.map({ $0.z }).min(), let maxZ = crown.map({ $0.z }).max() else { return nil }
        return (CGFloat(top), CGFloat((minX + maxX) / 2), CGFloat((minZ + maxZ) / 2), CGFloat(maxX - minX), CGFloat(maxZ - minZ))
    }

    /// Independent hat geometry placed from the measured head (and hair) of any body.
    static func addTopHat(root: SCNNode, body mesh: SCNNode, _ a: PerformerAppearance) {
        guard a.accessory == "Top Hat" else { return }
        let hat = SCNNode()
        let felt = Mat.make(NSColor(white: 0.045, alpha: 1), rough: 0.85)
        // Use a hollow brim and crown so the scalp can sit inside the hat.
        // Scale with stature rather than torso build.
        let headScale = CGFloat(a.height) / 1.75
        let brim = SCNTube(innerRadius: 0.091 * headScale, outerRadius: 0.145 * headScale, height: 0.012 * headScale)
        brim.materials = [felt]
        hat.addChildNode(SCNNode(geometry: brim))
        let crown = SCNTube(innerRadius: 0.091 * headScale, outerRadius: 0.098 * headScale, height: 0.13 * headScale)
        crown.materials = [felt]
        let crownNode = SCNNode(geometry: crown)
        crownNode.position.y = 0.065 * headScale
        hat.addChildNode(crownNode)
        let cap = SCNCylinder(radius: 0.098 * headScale, height: 0.008 * headScale)
        cap.materials = [felt]
        let capNode = SCNNode(geometry: cap)
        capNode.position.y = 0.13 * headScale
        hat.addChildNode(capNode)
        if let head = headFrame(mesh, in: root, band: 0.085 * CGFloat(a.height)) {
            let nominalDiameter = 0.182 * headScale
            hat.scale.x = min(max(head.width * 1.08 / nominalDiameter, 0.8), 1.6)
            hat.scale.z = min(max(head.depth * 1.08 / nominalDiameter, 0.8), 1.6)
            hat.position = SCNVector3(head.x, head.top - 0.035 * headScale, head.z)
            if let hair = root.childNode(withName: "hair_module", recursively: false),
               let crown = headFrame(hair, in: root, band: 0.055 * CGFloat(a.height)) {
                hat.position.y = max(hat.position.y, crown.top - 0.055 * headScale)
            }
        } else {
            hat.position.y = CGFloat(a.height) - 0.065 * headScale
        }
        root.addChildNode(hat)
    }

    /// Light category for lights that should only reach performers (front-of-house wash).
    static let performerLightCategory = 2

    static func performer(_ a: PerformerAppearance) -> SCNNode {
        let root = SCNNode()
        // MakeHuman characters (bundled character pack); the older scanned bodies remain only as a
        // fallback when the pack is missing. Custom imported models keep their own path.
        if a.modelPath == nil, let character = MHCharacter.build(a) {
            // The top hat is built by MHCharacter from the measured hat line and rides on the head bone.
            character.categoryBitMask |= performerLightCategory
            character.enumerateChildNodes { n, _ in n.categoryBitMask |= performerLightCategory }
            return character
        }
        // Imported self-contained USDZ assets retain their authored meshes and materials.
        // Use a distinct textured starting point for the neutral presentation.
        // This is an interim preset, not a topology-compatible facial morph.
        let avatarNeutral = a.bodyStyle == "Androgynous"
        let avatarFeminine = a.bodyStyle == "Feminine" || avatarNeutral
        // One model per body style: skin tone and clothing recolor it, they never swap in another person.
        let builtInName = avatarFeminine ? "emma_casual" : "andre_casual"
        let bundled = Bundle.main.url(forResource: builtInName, withExtension: "usdz", subdirectory: "Characters")
        let candidates = [a.modelPath.map { URL(fileURLWithPath: $0) }, bundled].compactMap { $0 }
        for url in candidates {
            guard let template = avatarTemplate(url) else { continue }
            let mesh = SCNNode()
            let imported = template.clone()
            if url == bundled { refineGarments(imported) }
            if url == bundled { selectOutfit(imported, a.clothingStyle) }
            // Some exported avatars retain Blender's Z-up coordinates. Normalize
            // the dominant vertical axis before measuring height or grounding.
            let raw = imported.boundingBox
            let rawY = raw.max.y - raw.min.y
            let rawZ = raw.max.z - raw.min.z
            let orientation = SCNNode()
            let rawX = raw.max.x - raw.min.x
            // Prefer the authored Y-up axis for ambiguous silhouettes. A clearly
            // dominant horizontal height axis indicates an imported side-lying body.
            let zUp = rawZ > rawY * 1.25 && rawZ >= rawX
            let xUp = rawX > rawY * 1.35 && rawX > rawZ * 1.25
            if zUp { orientation.eulerAngles.x = -.pi / 2 }
            else if xUp { orientation.eulerAngles.z = .pi / 2 }
            orientation.addChildNode(imported)
            mesh.addChildNode(orientation)
            // Transform the original bounds explicitly; do not depend on SceneKit
            // recomputing a nested node's cached bounds after a rotation.
            let bounds = zUp
                ? (min: SCNVector3(raw.min.x, raw.min.z, -raw.max.y),
                   max: SCNVector3(raw.max.x, raw.max.z, -raw.min.y))
                : (xUp ? (min: SCNVector3(-raw.max.y, raw.min.x, raw.min.z),
                          max: SCNVector3(-raw.min.y, raw.max.x, raw.max.z)) : raw)
            let h = bounds.max.y - bounds.min.y
            if h.isFinite && h > 0.001 {
                let scale = CGFloat(a.height) / h
                // Preserve authored textures while allowing independent body width/depth.
                let build = CGFloat(min(max(a.build, 0.7), 1.4))
                // Keep custom imported assets unchanged; neutral presets use a
                // slightly straighter silhouette while retaining authored textures.
                let neutralWidth: CGFloat = avatarNeutral && a.modelPath == nil ? 1.08 : 1
                let neutralDepth: CGFloat = avatarNeutral && a.modelPath == nil ? 0.94 : 1
                // Static scanned avatars have no anatomical morph targets. Keep the
                // silhouette close to the authored proportions until rigged bodies
                // are available; do not stretch the entire head and clothing by 40%.
                let restrainedBuild: CGFloat = 1
                // regionalBuild rebuilt every mesh in a way SceneKit then failed to draw (only the shadow
                // showed) whenever height or build left the default. Keep the authored meshes intact;
                // height still scales the whole body below.
                _ = build
                let width = scale * restrainedBuild * neutralWidth
                let depth = scale * sqrt(restrainedBuild) * neutralDepth
                mesh.scale = SCNVector3(width, scale, depth)
                mesh.position = SCNVector3(-(bounds.min.x+bounds.max.x)*width/2, -bounds.min.y*scale, -(bounds.min.z+bounds.max.z)*depth/2)
                mesh.name = "character_body_for_framing"
                root.addChildNode(mesh)
                // Hairstyle: swap in a bundled hair module (Characters/Hair/hair-<style>-<m|f>.usdz,
                // Y-up, front +Z, crown top at the origin) fitted to this body's measured head.
                if a.modelPath == nil {
                    // The authored hair is a node named Hair / Stage_Hair; after USD import the mesh itself
                    // usually sits one level below it (e.g. Stage_Hair > Mesh_002), so match on the node
                    // or any ancestor up to the template root.
                    func isHairName(_ n: String?) -> Bool {
                        let name = (n ?? "").lowercased()
                        return name == "hair" || name == "stage_hair" || name.hasPrefix("hair_") || name.hasPrefix("stage_hair_")
                            || name.hasSuffix("_hair") || name.contains("hair_mesh")
                    }
                    var originalHair: [SCNNode] = []
                    imported.enumerateChildNodes { node, _ in
                        guard node.geometry != nil else { return }
                        var c: SCNNode? = node
                        while let cur = c, cur !== imported {
                            if isHairName(cur.name) { originalHair.append(node); break }
                            c = cur.parent
                        }
                        // Material-name fallback (f001_opacity is the hair-card material on these bodies).
                        if !originalHair.contains(where: { $0 === node }),
                           node.geometry?.materials.contains(where: { m in let n = (m.name ?? "").lowercased(); return n.contains("hair") || n.hasSuffix("_opacity") }) == true {
                            originalHair.append(node)
                        }
                    }
                    // The authored hair is replaced in every case, so the selected style is what shows.
                    originalHair.forEach { $0.isHidden = true }
                    // Shaved = a close buzz cut in the hair color; Bald = a smooth skin-toned scalp that
                    // covers hair painted into these heads. Both use the closest-fitting short module.
                    let closeCrop = a.hair == .shaved || a.hair == .bald
                    let moduleStyle = closeCrop ? "short" : a.hair.rawValue.lowercased()
                    if let head = headFrame(mesh, in: root, band: 0.055 * CGFloat(a.height)),
                       let hairURL = Bundle.main.url(forResource: "hair-" + moduleStyle + (avatarFeminine ? "-f" : "-m"),
                                                      withExtension: "usdz", subdirectory: "Characters/Hair")
                            ?? Bundle.main.url(forResource: "hair-" + moduleStyle + (avatarFeminine ? "-m" : "-f"),
                                               withExtension: "usdz", subdirectory: "Characters/Hair"),
                       let hairTemplate = avatarTemplate(hairURL) {
                        let module = hairTemplate.clone()
                        module.name = "hair_module"
                        // Deep, natural shades: the preview and stage lights are bright, so light values read as white.
                        let hairColors: [NSColor] = [
                            NSColor(calibratedRed: 0.025, green: 0.022, blue: 0.02, alpha: 1),   // black
                            NSColor(calibratedRed: 0.15, green: 0.075, blue: 0.035, alpha: 1),   // brown
                            NSColor(calibratedRed: 0.50, green: 0.34, blue: 0.13, alpha: 1),     // blonde
                            NSColor(calibratedRed: 0.36, green: 0.07, blue: 0.025, alpha: 1),    // red
                            NSColor(calibratedRed: 0.05, green: 0.11, blue: 0.42, alpha: 1),     // blue
                            NSColor(calibratedRed: 0.40, green: 0.40, blue: 0.42, alpha: 1)]     // silver
                        let skinTones: [NSColor] = [
                            NSColor(calibratedRed: 0.86, green: 0.70, blue: 0.60, alpha: 1),
                            NSColor(calibratedRed: 0.78, green: 0.60, blue: 0.48, alpha: 1),
                            NSColor(calibratedRed: 0.64, green: 0.46, blue: 0.34, alpha: 1),
                            NSColor(calibratedRed: 0.50, green: 0.34, blue: 0.24, alpha: 1),
                            NSColor(calibratedRed: 0.36, green: 0.23, blue: 0.16, alpha: 1),
                            NSColor(calibratedRed: 0.24, green: 0.15, blue: 0.10, alpha: 1)]
                        let tone = a.hair == .bald
                            ? skinTones[min(max(a.skin, 0), skinTones.count - 1)]
                            : hairColors[min(max(a.hairColor, 0), hairColors.count - 1)]
                        module.enumerateChildNodes { node, _ in
                            guard let g = node.geometry?.copy() as? SCNGeometry else { return }
                            let m = SCNMaterial()
                            m.name = "hair_module_material"
                            m.lightingModel = .physicallyBased
                            m.diffuse.contents = tone
                            m.roughness.contents = a.hair == .bald ? 0.5 : 0.72
                            m.metalness.contents = 0.0
                            m.isDoubleSided = true
                            g.materials = [m]
                            node.geometry = g
                        }
                        // Size the module's crown to the head's crown, then sit it on the head.
                        let crown = headFrame(module, in: module, band: 0.096)
                        let crownWidth = crown?.width ?? 0.19
                        let f = (crownWidth > 0.01 ? min(max(head.width * 1.04 / crownWidth, 0.7), 1.5) : 1) * (closeCrop ? 0.985 : 1)
                        let crownDepth = crown?.depth ?? 0.19
                        let depthFit = crownDepth > 0.01 && head.depth > 0.01
                            ? min(max(head.depth * 1.04 / crownDepth, 0.7), 1.5) : f
                        // Fit scalp width and depth without stretching long hair vertically.
                        let verticalFit: CGFloat = closeCrop ? f : 1
                        module.scale = SCNVector3(f, verticalFit, depthFit)
                        module.position = SCNVector3(head.x - (crown?.x ?? 0) * f,
                                                     head.top + 0.004 - (crown?.top ?? 0) * verticalFit,
                                                     head.z - (crown?.z ?? 0) * depthFit)
                        root.addChildNode(module)
                    } else if a.hair != .bald && a.hair != .shaved {
                        originalHair.forEach { $0.isHidden = false }
                    }
                }
                // Independent accessory geometry leaves imported skin/clothing textures untouched.
                // A hat is placed using the normalized avatar bounds, not a guessed bone name.
                if a.modelPath == nil { addTopHat(root: root, body: mesh, a) }
                if url == bundled { applyImportedColors(root, a) }
                return root
            }
        }
        let skinColors: [NSColor] = [
            NSColor(calibratedRed:0.96,green:0.78,blue:0.66,alpha:1),
            NSColor(calibratedRed:0.83,green:0.62,blue:0.46,alpha:1),
            NSColor(calibratedRed:0.66,green:0.42,blue:0.27,alpha:1),
            NSColor(calibratedRed:0.49,green:0.29,blue:0.19,alpha:1),
            NSColor(calibratedRed:0.32,green:0.18,blue:0.12,alpha:1),
            NSColor(calibratedRed:0.20,green:0.11,blue:0.08,alpha:1)]
        let outfits: [NSColor] = [.black,.systemRed,.systemBlue,.white,.systemPurple,.systemGreen]
        let hairs: [NSColor] = [.black,.brown,NSColor(calibratedRed:0.74,green:0.55,blue:0.28,alpha:1),.systemRed,.systemBlue,.lightGray]
        func pick(_ cs: [NSColor], _ i: Int) -> NSColor { cs[min(max(i,0),cs.count-1)] }
        let skin = Mat.make(pick(skinColors,a.skin),rough:0.72)
        let cloth = Mat.make(pick(outfits,a.outfit),rough:0.82)
        let hair = Mat.make(pick(hairs,a.hairColor),rough:0.68)
        let pants = Mat.make(NSColor(white:0.13,alpha:1),rough:0.9)
        func place(_ n: SCNNode,_ x: CGFloat,_ y: CGFloat,_ z: CGFloat) {
            n.position = SCNVector3(x,y,z); root.addChildNode(n)
        }
        func oval(_ x: CGFloat,_ y: CGFloat,_ z: CGFloat,_ rx: CGFloat,_ ry: CGFloat,_ rz: CGFloat,_ mat: SCNMaterial) {
            let g = SCNSphere(radius:1); g.segmentCount = 24; g.materials = [mat]
            let n = SCNNode(geometry:g); n.scale = SCNVector3(rx,ry,rz); place(n,x,y,z)
        }
        func limb(_ from: SCNVector3,_ to: SCNVector3,_ r: CGFloat,_ mat: SCNMaterial) {
            let dx = to.x-from.x, dy = to.y-from.y, dz = to.z-from.z
            let length = sqrt(dx*dx+dy*dy+dz*dz)
            let g = SCNCapsule(capRadius:r,height:length+2*r); g.materials = [mat]
            let n = SCNNode(geometry:g)
            n.position = SCNVector3((from.x+to.x)/2,(from.y+to.y)/2,(from.z+to.z)/2)
            n.look(at:to,up:SCNVector3(0,0,1),localFront:SCNVector3(0,1,0))
            root.addChildNode(n)
        }
        let seated = a.role == .drummer
        let hip: CGFloat = seated ? 0.59 : 0.91
        let shoulder = hip+0.43
        let headY = shoulder+0.23
        let feminine = a.bodyStyle == "Feminine"
        let neutral = a.bodyStyle == "Androgynous"
        let shoulderWidth: CGFloat = feminine ? 0.155 : (neutral ? 0.17 : 0.19)
        let hipWidth: CGFloat = feminine ? 0.185 : 0.16
        let fashion = a.clothingStyle ?? "Casual"
        let wide: CGFloat = a.pose == "Wide" ? 1.65 : (a.pose == "Performance" ? 1.35 : 1)
        // Smooth tapered torso surface with anatomically shaped cross sections.
        func torso(_ sections: [(CGFloat,CGFloat,CGFloat)], _ mat: SCNMaterial) {
            let sides = 32
            var vertices: [SCNVector3] = []
            var indices: [Int32] = []
            for (y,rx,rz) in sections {
                for j in 0..<sides {
                    let q = CGFloat(j)*2 * .pi/CGFloat(sides)
                    vertices.append(SCNVector3(cos(q)*rx,y,sin(q)*rz))
                }
            }
            for row in 0..<(sections.count-1) {
                for j in 0..<sides {
                    let p = Int32(row*sides+j), q = Int32(row*sides+(j+1)%sides)
                    let v = p+Int32(sides), w = q+Int32(sides)
                    indices += [p,v,q,q,v,w]
                }
            }
            let data = indices.withUnsafeBufferPointer { Data(buffer:$0) }
            let geo = SCNGeometry(sources:[SCNGeometrySource(vertices:vertices)],elements:[SCNGeometryElement(data:data,primitiveType:.triangles,primitiveCount:indices.count/3,bytesPerIndex:4)])
            geo.materials = [mat]
            let node = SCNNode(geometry:geo); root.addChildNode(node)
        }
        let waist: CGFloat = feminine ? 0.105 : 0.145
        torso([(hip-0.05,hipWidth,0.10),(hip+0.07,hipWidth,0.11),(hip+0.17,waist,0.09),(hip+0.31,shoulderWidth,0.12),(shoulder,shoulderWidth,0.09),(shoulder+0.07,0.055,0.055)],cloth)
        oval(0,hip,0,hipWidth,0.11,0.105,pants)
        if fashion == "Rock Jacket" || fashion == "Formal" {
            for side in [CGFloat(-1),CGFloat(1)] {
                let lapel = box(0.045,0.23,0.018,Mat.darkGray,chamfer:0.007)
                lapel.eulerAngles.z = side*0.24
                place(lapel,side*0.065,hip+0.30,0.115)
            }
            for j in 0..<4 { oval(0,hip+0.12+CGFloat(j)*0.055,0.12,0.008,0.008,0.004,Mat.aluminum) }
        }
        if fashion == "Punk" || fashion == "Glam" || fashion == "Fantasy" {
            place(cyl(hipWidth+0.008,0.035,Mat.black),0,hip+0.015,0)
            for j in 0..<9 { oval(-0.12+CGFloat(j)*0.03,hip+0.015,0.107,0.008,0.008,0.005,Mat.aluminum) }
        }
        place(cyl(0.052,0.11,skin),0,shoulder+0.095,0)
        oval(0,headY,0,0.102,0.135,0.103,skin)
        for side in [CGFloat(-1),CGFloat(1)] {
            oval(side*0.102,headY-0.005,0,0.018,0.035,0.025,skin)
            oval(side*0.040,headY+0.016,0.094,0.018,0.011,0.009,Mat.make(.white))
            oval(side*0.040,headY+0.016,0.103,0.008,0.009,0.004,Mat.darkGray)
            oval(side*0.040,headY+0.038,0.092,0.022,0.004,0.005,hair)
            let knee = SCNVector3(side*0.13*wide,seated ? 0.48 : 0.49,seated ? 0.32 : 0.04)
            let ankle = SCNVector3(side*0.15*wide,0.10,seated ? 0.44 : 0.03)
            limb(SCNVector3(side*0.10,hip,0),knee,0.073,pants)
            limb(knee,ankle,0.052,pants)
            oval(side*0.15*wide,0.055,seated ? 0.49 : 0.08,0.068,0.055,0.13,Mat.black)
            let playing = a.role == .guitarist || a.role == .bassist || a.role == .keyboardist || seated
            let elbow = SCNVector3(side*0.27,shoulder-0.19,playing ? 0.12 : 0)
            let hand = SCNVector3(side*(playing ? 0.20 : 0.27),shoulder-(playing ? 0.32 : 0.47),playing ? 0.28 : 0.02)
            limb(SCNVector3(side*shoulderWidth,shoulder,0),elbow,0.058,cloth)
            limb(elbow,hand,0.038,skin)
            oval(hand.x,hand.y,hand.z,0.041,0.06,0.033,skin)
        }
        oval(0,headY-0.005,0.105,0.018,0.026,0.025,skin)
        oval(0,headY-0.052,0.091,0.032,0.006,0.009,Mat.darkGray)
        if a.hair != .shaved && a.hair != .bald {
            oval(0,headY+0.075,-0.017,0.111,0.082,0.108,hair)
            if a.hair == .long { oval(0,headY-0.075,-0.085,0.12,0.21,0.06,hair) }
            if a.hair == .swept { oval(0.04,headY+0.10,0.01,0.10,0.055,0.10,hair) }
            if a.hair == .ponytail { oval(0,headY-0.07,-0.13,0.055,0.18,0.055,hair) }
            if a.hair == .curly {
                for j in 0..<12 {
                    let q = CGFloat(j)*2 * .pi/12
                    oval(cos(q)*0.09,headY+0.065,sin(q)*0.09,0.045,0.055,0.045,hair)
                }
            }
            if a.hair == .spiked {
                for j in 0..<7 {
                    let q = CGFloat(j)*2 * .pi/7
                    let g = SCNCone(topRadius:0,bottomRadius:0.035,height:0.13); g.materials = [hair]
                    let n = SCNNode(geometry:g); n.eulerAngles.z = cos(q)*0.5
                    place(n,cos(q)*0.07,headY+0.16,sin(q)*0.07)
                }
            }
        }
        switch a.accessory ?? "None" {
        case "Top Hat":
            place(cyl(0.145,0.015,Mat.black),0,headY+0.115,0)
            place(cyl(0.098,0.15,Mat.black),0,headY+0.19,0)
        case "Glasses":
            for side in [CGFloat(-1),CGFloat(1)] { oval(side*0.044,headY+0.016,0.11,0.040,0.027,0.009,Mat.black) }
            place(box(0.03,0.008,0.012,Mat.black),0,headY+0.016,0.11)
        case "Choker", "Tattoo Choker", "Lace Choker", "Layered Chokers":
            place(cyl(0.057,0.025,Mat.black),0,shoulder+0.095,0)
        case "Wings":
            for side in [CGFloat(-1),CGFloat(1)] {
                let g = SCNSphere(radius:1); g.materials = [cloth]
                let n = SCNNode(geometry:g); n.scale = SCNVector3(0.21,0.36,0.025); n.eulerAngles.z = -side*0.65
                place(n,side*0.25,hip+0.35,-0.14)
            }
        default: break
        }
        if a.role == .guitarist || a.role == .bassist {
            let guitar = SCNNode()
            let g = SCNSphere(radius:1); g.materials = [cloth]
            let body = SCNNode(geometry:g); body.scale = SCNVector3(0.16,0.22,0.043); guitar.addChildNode(body)
            let neck = box(0.065,a.role == .bassist ? 0.66 : 0.51,0.028,Mat.darkGray)
            neck.position = SCNVector3(0,0.39,0); guitar.addChildNode(neck)
            let peg = box(0.10,0.15,0.03,Mat.aluminum,chamfer:0.008); peg.position = SCNVector3(0,0.72,0); guitar.addChildNode(peg)
            guitar.eulerAngles.z = -.pi/2.8; place(guitar,-0.13,hip+0.13,0.22)
        } else if a.role == .keyboardist {
            let keys = box(0.88,0.08,0.30,Mat.black,chamfer:0.01); place(keys,0,hip+0.15,0.42)
            for i in 0..<24 { placeKey(root,i,hip+0.20) }
            for side in [CGFloat(-1),CGFloat(1)] { limb(SCNVector3(side*0.31,0.04,0.42),SCNVector3(-side*0.31,hip+0.10,0.42),0.018,Mat.black) }
        } else if seated {
            place(cyl(0.16,0.07,Mat.black),0,0.49,-0.10)
            place(cyl(0.024,0.46,Mat.chrome),0,0.23,-0.10)
        }
        let height = CGFloat(min(max(a.height,1.4),2.1)/1.75)
        let width = CGFloat(min(max(a.build,0.7),1.4))
        root.scale = SCNVector3(width*height,height,height)
        return root
    }
    private static func placeKey(_ root: SCNNode,_ i: Int,_ y: CGFloat) {
        let n = box(0.029,0.012,0.17,Mat.make(.white))
        n.position = SCNVector3(-0.35+CGFloat(i)*0.03,y,0.48); root.addChildNode(n)
    }

    static func prop(_ kind: PropKind, size: Double, woodSurface: WoodSurface? = nil) -> SCNNode {
        let s = CGFloat(size)
        switch kind {
        case .stage:
            let root = SCNNode()
            let width = 6 * s
            let skirt = Mat.make(NSColor(white: 0.025, alpha: 1), rough: 0.96)
            let deck = woodSurface.map { Mat.wood($0) } ?? Mat.make(NSColor(white: 0.07, alpha: 1), rough: 0.82)
            let trim = Mat.make(NSColor(white: 0.13, alpha: 1), metal: true, rough: 0.68)
            let base = box(width, 0.56, 4, skirt, chamfer: 0.012)
            base.position = SCNVector3(0, 0.28, 0); root.addChildNode(base)
            // Modular black touring deck panels, with small seams visible at normal zoom.
            let cols = max(1, Int(ceil(width / 1.5)))
            for i in 0..<cols { for j in 0..<2 {
                let dx = width / CGFloat(cols)
                let panel = box(dx - 0.008, 0.04, 1.992, deck, chamfer: 0.002)
                panel.position = SCNVector3(-width/2 + dx*(CGFloat(i)+0.5), 0.58, -1 + CGFloat(j)*2)
                root.addChildNode(panel)
            } }
            for z in [CGFloat(-1.995),1.995] {
                let rim = box(width, 0.045, 0.015, trim)
                rim.position = SCNVector3(0, 0.56, z); root.addChildNode(rim)
            }
            for x in [-width/2,width/2] {
                let rim = box(0.015, 0.045, 4, trim)
                rim.position = SCNVector3(x, 0.56, 0); root.addChildNode(rim)
            }
            // Black fabric skirt with restrained vertical folds.
            let folds = max(2, Int(ceil(width / 0.17)))
            for i in 0..<folds {
                let n = box(0.028, 0.50, 0.014, skirt, chamfer: 0.005)
                n.position = SCNVector3(-width/2 + width*(CGFloat(i)+0.5)/CGFloat(folds), 0.27, 2.002)
                root.addChildNode(n)
            }
            return root
        case .truss:
            return truss(length: s)
        case .trussTower:
            let t = truss(length: s); t.eulerAngles.z = .pi / 2; t.position = SCNVector3(0, s / 2, 0)
            let root = SCNNode(); root.addChildNode(t)
            let plate = box(0.6, 0.02, 0.6, Mat.aluminum); plate.position = SCNVector3(0, 0.01, 0); root.addChildNode(plate)
            return root
        case .circleTruss:
            let root = SCNNode()
            let r: CGFloat = 1.3 * s
            for z in [CGFloat(-0.12), CGFloat(0.12)] {
                let t = SCNTorus(ringRadius: r, pipeRadius: 0.025); t.materials = [Mat.aluminum]
                let n = SCNNode(geometry: t); n.eulerAngles.x = .pi / 2; n.position = SCNVector3(0, r + 0.3, z); root.addChildNode(n)
                let t2 = SCNTorus(ringRadius: r - 0.22, pipeRadius: 0.02); t2.materials = [Mat.aluminum]
                let n2 = SCNNode(geometry: t2); n2.eulerAngles.x = .pi / 2; n2.position = SCNVector3(0, r + 0.3, z); root.addChildNode(n2)
            }
            for k in 0..<16 {
                let a = Double(k) / 16 * 2 * .pi
                let p1 = SCNVector3(cos(a) * Double(r - 0.22), Double(r) + 0.3 + sin(a) * Double(r - 0.22), 0)
                let p2 = SCNVector3(cos(a) * Double(r), Double(r) + 0.3 + sin(a) * Double(r), 0)
                root.addChildNode(pipe(from: p1, to: p2, r: 0.012, Mat.aluminum))
            }
            root.addChildNode(pipe(from: SCNVector3(0, 0, 0), to: SCNVector3(0, 0.35, 0), r: 0.05, Mat.aluminum))
            return root
        case .lightStand:
            let root = SCNNode()
            for a in [0.0, 120.0, 240.0] {
                let rad = a * .pi / 180
                root.addChildNode(pipe(from: SCNVector3(0, 0.6, 0), to: SCNVector3(cos(rad) * 0.7, 0, sin(rad) * 0.7), r: 0.018, Mat.black))
            }
            root.addChildNode(pipe(from: SCNVector3(0, 0.5, 0), to: SCNVector3(0, s, 0), r: 0.022, Mat.black))
            root.addChildNode(pipe(from: SCNVector3(-0.7, s, 0), to: SCNVector3(0.7, s, 0), r: 0.02, Mat.black))
            return root
        case .micStand:
            let root = SCNNode()
            let castIron = Mat.make(NSColor(white: 0.075, alpha: 1), metal: true, rough: 0.82)
            let shaft = Mat.make(NSColor(white: 0.045, alpha: 1), metal: true, rough: 0.32)
            func place(_ n: SCNNode, _ y: CGFloat, _ z: CGFloat = 0) {
                n.position = SCNVector3(0,y,z); root.addChildNode(n)
            }
            // Weighted cast-iron round base with a domed shoulder and concentric relief.
            place(cyl(0.155,0.018,Mat.darkGray),0.009)
            let base = SCNCone(topRadius:0.112,bottomRadius:0.155,height:0.045)
            base.radialSegmentCount = 64; base.materials = [castIron]
            place(SCNNode(geometry:base),0.038)
            for radius in [CGFloat(0.044),0.068,0.092] {
                let g = SCNTorus(ringRadius:radius,pipeRadius:0.002)
                g.materials = [Mat.darkGray]; place(SCNNode(geometry:g),0.061)
            }
            place(cyl(0.027,0.017,shaft),0.069)
            place(cyl(0.012,0.87,shaft),0.51)
            place(cyl(0.009,0.52,shaft),1.19)
            // Knurled telescopic height adjustment collar.
            place(cyl(0.019,0.065,Mat.darkGray),0.96)
            for i in 0..<16 {
                let q = CGFloat(i)*2 * .pi/16
                let rib = cyl(0.0017,0.050,shaft)
                rib.position = SCNVector3(cos(q)*0.019,0.96,sin(q)*0.019)
                root.addChildNode(rib)
            }
            place(cyl(0.012,0.018,shaft),1.45)
            place(cyl(0.008,0.014,Mat.aluminum),1.465)
            // Short angled vocal microphone clip and handheld dynamic mic.
            let clip = SCNNode(); clip.position = SCNVector3(0,1.49,0)
            clip.eulerAngles.x = -.pi/3
            let holder = cyl(0.018,0.045,Mat.darkGray); clip.addChildNode(holder)
            let handle = cyl(0.012,0.14,shaft); handle.position = SCNVector3(0,0.025,0); clip.addChildNode(handle)
            let mesh = SCNSphere(radius:0.023); mesh.segmentCount = 24; mesh.materials = [Mat.aluminum]
            let grille = SCNNode(geometry:mesh); grille.position = SCNVector3(0,0.102,0); clip.addChildNode(grille)
            let band = cyl(0.023,0.005,Mat.darkGray); band.position = SCNVector3(0,0.102,0); clip.addChildNode(band)
            root.addChildNode(clip)
            return root
        case .speaker:
            let root = SCNNode()
            let cab = box(0.6, 1.0, 0.5, Mat.black, chamfer: 0.02); cab.position = SCNVector3(0, 0.5, 0); root.addChildNode(cab)
            for (y, r) in [(0.35, 0.2), (0.8, 0.07)] {
                let c = cyl(CGFloat(r), 0.02, Mat.darkGray); c.eulerAngles.x = .pi / 2; c.position = SCNVector3(0, y, 0.25); root.addChildNode(c)
            }
            return root
        case .djBooth:
            let root = SCNNode()
            let t = box(1.8, 1.0, 0.75, Mat.black, chamfer: 0.02); t.position = SCNVector3(0, 0.5, 0); root.addChildNode(t)
            let face = box(1.6, 0.6, 0.01, { let m = SCNMaterial(); m.lightingModel = .constant; m.diffuse.contents = NSColor(calibratedRed: 0.5, green: 0.02, blue: 0.12, alpha: 1); return m }())
            face.position = SCNVector3(0, 0.55, 0.38); root.addChildNode(face)
            return root
        case .trussFrame:
            // Box frame: four towers + a square of truss on top (size = scale; 6 m × 4 m × 3.5 m)
            let root = SCNNode()
            let w = 6.5 * s, d = 4.5 * s, h: CGFloat = 3.6
            for (x, z) in [(-w / 2, -d / 2), (w / 2, -d / 2), (-w / 2, d / 2), (w / 2, d / 2)] {
                let t = truss(length: h); t.eulerAngles.z = .pi / 2; t.position = SCNVector3(x, h / 2, z); root.addChildNode(t)
            }
            for z in [-d / 2, d / 2] { let t = truss(length: w); t.position = SCNVector3(0, h + 0.15, z); root.addChildNode(t) }
            for x in [-w / 2, w / 2] { let t = truss(length: d); t.eulerAngles.y = .pi / 2; t.position = SCNVector3(x, h + 0.15, 0); root.addChildNode(t) }
            return root
        case .backdrop:
            return backdrop(.ledWall, size: size)
        case .lineArray:
            let root = SCNNode()
            let towerH: CGFloat = 5.2 * s
            let t = truss(length:towerH); t.eulerAngles.z = .pi/2
            t.position = SCNVector3(0,towerH/2,-0.55); root.addChildNode(t)
            let base = box(0.9,0.03,0.9,Mat.aluminum); base.position = SCNVector3(0,0.015,-0.55); root.addChildNode(base)
            let arm = truss(length:0.9); arm.eulerAngles.y = .pi/2; arm.position = SCNVector3(0,towerH-0.1,-0.1); root.addChildNode(arm)
            // Reusable perforated metal grille texture, backed by recessed driver silhouettes.
            let img = NSImage(size:NSSize(width:256,height:128))
            img.lockFocus()
            NSColor(white:0.10,alpha:1).setFill(); NSRect(x:0,y:0,width:256,height:128).fill()
            NSColor(white:0.025,alpha:1).setFill()
            for row in 0..<24 { for col in 0..<48 {
                NSBezierPath(ovalIn:NSRect(x:CGFloat(col)*5.4+CGFloat(row%2)*2.7,y:CGFloat(row)*5.4,width:3.1,height:3.1)).fill()
            } }
            img.unlockFocus()
            let grilleMat = Mat.make(NSColor(white:0.10,alpha:1),metal:true,rough:0.68)
            grilleMat.diffuse.contents = img
            func put(_ n: SCNNode,_ p: SCNNode,_ x: CGFloat,_ y: CGFloat,_ z: CGFloat) {
                n.position = SCNVector3(x,y,z); p.addChildNode(n)
            }
            func cabinet(_ w: CGFloat,_ h: CGFloat,_ d: CGFloat,_ sub: Bool) -> SCNNode {
                let n = SCNNode()
                put(box(w,h,d,Mat.black,chamfer:0.018),n,0,0,0)
                put(box(w-0.065,h-0.055,0.014,grilleMat,chamfer:0.006),n,0,0,d/2+0.008)
                for side in [CGFloat(-1),CGFloat(1)] {
                    put(box(0.035,h-0.025,0.025,Mat.darkGray),n,side*(w/2-0.022),0,d/2+0.014)
                    put(box(0.014,h*0.34,d*0.34,Mat.darkGray,chamfer:0.008),n,side*(w/2+0.002),0,-d*0.12)
                    for yy in [-h*0.32,h*0.32] {
                        let bolt = cyl(0.009,0.012,Mat.aluminum); bolt.eulerAngles.z = .pi/2
                        put(bolt,n,side*(w/2+0.01),yy,-d*0.27)
                    }
                }
                if sub {
                    for xx in [-w*0.31,w*0.31] { put(box(0.18,0.035,d*0.75,Mat.darkGray),n,xx,-h/2-0.012,0) }
                } else {
                    put(box(0.08,0.028,0.009,Mat.darkGray),n,0,-h*0.39,d/2+0.019)
                }
                return n
            }
            for k in 0..<2 { put(cabinet(1.1,0.60,0.85,true),root,0,0.32+CGFloat(k)*0.64,0) }
            let hang = SCNNode(); put(hang,root,0,towerH-0.35,0.05)
            put(box(1.15,0.065,0.62,Mat.darkGray),hang,0,0,0)
            var yy: CGFloat = -0.22, zz: CGFloat = 0, angle: CGFloat = 0
            for k in 0..<5 {
                angle += k == 0 ? 0 : 0.035+CGFloat(k)*0.025
                let cab = cabinet(1.06,0.32,0.55,false)
                cab.eulerAngles.x = -angle
                put(cab,hang,0,yy,zz)
                for side in [CGFloat(-1),CGFloat(1)] {
                    put(box(0.016,0.22,0.045,Mat.darkGray),cab,side*0.54,-0.13,-0.18)
                }
                yy -= 0.33*cos(angle); zz -= 0.33*sin(angle)
            }
            for xx in [CGFloat(-0.4),CGFloat(0.4)] {
                root.addChildNode(pipe(from:SCNVector3(xx,towerH-0.10,0.05),to:SCNVector3(xx,towerH-0.33,0.05),r:0.009,Mat.darkGray))
            }
            return root
        case .curtain:
            // red velvet drape with deep folds, floor to ceiling (size = width in meters)
            let root = SCNNode()
            let w = CGFloat(size), h: CGFloat = 4.6
            let velvet = Mat.make(NSColor(calibratedRed: 0.55, green: 0.02, blue: 0.04, alpha: 1), rough: 0.85)
            let back = box(w, h, 0.02, velvet); back.position = SCNVector3(0, h / 2, -0.06); root.addChildNode(back)
            var x = -w / 2 + 0.1
            while x < w / 2 {
                let fold = cyl(0.085, h, velvet); fold.position = SCNVector3(x, h / 2, 0); root.addChildNode(fold)
                x += 0.22
            }
            return root
        case .discoBall:
            // a mirror ball on a short rod (hangs from the ceiling at its height)
            let root = SCNNode()
            let ball = SCNNode(geometry: { let g = SCNSphere(radius: 0.28); g.segmentCount = 24
                let m = SCNMaterial(); m.lightingModel = .physicallyBased; m.metalness.contents = 1.0; m.roughness.contents = 0.15
                m.diffuse.contents = NSColor(white: 0.85, alpha: 1); g.materials = [m]; return g }())
            ball.name = "discoball"
            root.addChildNode(ball)
            root.addChildNode(pipe(from: SCNVector3(0, 0.28, 0), to: SCNVector3(0, 1.2, 0), r: 0.008, Mat.darkGray))
            let spin = CABasicAnimation(keyPath: "eulerAngles.y"); spin.fromValue = 0; spin.toValue = Double.pi * 2
            spin.duration = 12; spin.repeatCount = .infinity
            ball.addAnimation(spin, forKey: "spin")
            return root
        case .cabaretTable:
            // a small round cocktail table with a candle and three bentwood chairs
            let root = SCNNode()
            let wood = Mat.wood(woodSurface ?? WoodSurface())
            let top = cyl(0.32, 0.03, wood); top.position = SCNVector3(0, 0.74, 0); root.addChildNode(top)
            root.addChildNode(pipe(from: SCNVector3(0, 0, 0), to: SCNVector3(0, 0.74, 0), r: 0.025, Mat.black))
            let base = cyl(0.2, 0.02, Mat.black); base.position = SCNVector3(0, 0.01, 0); root.addChildNode(base)
            // a small table lamp: glowing shade with a soft warm halo around it
            let shade = SCNNode(geometry: { let g = SCNCone(topRadius: 0.05, bottomRadius: 0.09, height: 0.12)
                let m = SCNMaterial(); m.lightingModel = .constant; m.diffuse.contents = NSColor(calibratedRed: 0.75, green: 0.5, blue: 0.27, alpha: 1); g.materials = [m]; return g }())
            shade.position = SCNVector3(0, 0.93, 0); root.addChildNode(shade)
            root.addChildNode(pipe(from: SCNVector3(0, 0.76, 0), to: SCNVector3(0, 0.87, 0), r: 0.01, Mat.aluminum))
            root.addChildNode(warmHalo(0.9, at: SCNVector3(0, 0.92, 0)))
            for a in [0.0, 2.1, 4.2] {
                let cx = CGFloat(cos(a)) * 0.55, cz = CGFloat(sin(a)) * 0.55
                let seat = cyl(0.19, 0.03, wood); seat.position = SCNVector3(cx, 0.46, cz); root.addChildNode(seat)
                for (dx, dz) in [(-0.13, -0.13), (0.13, -0.13), (-0.13, 0.13), (0.13, 0.13)] {
                    root.addChildNode(pipe(from: SCNVector3(cx + CGFloat(dx), 0, cz + CGFloat(dz)), to: SCNVector3(cx + CGFloat(dx) * 0.8, 0.46, cz + CGFloat(dz) * 0.8), r: 0.012, wood))
                }
                // back, on the side away from the table
                let bx = cx + CGFloat(cos(a)) * 0.17, bz = cz + CGFloat(sin(a)) * 0.17
                let backRest = cyl(0.17, 0.02, wood); backRest.eulerAngles.x = .pi / 2
                backRest.eulerAngles.y = CGFloat(-a) + .pi / 2
                backRest.position = SCNVector3(bx, 0.82, bz); root.addChildNode(backRest)
            }
            return root
        case .parCan:
            // a small LED PAR (blue in this venue), seen as a bright dot
            let root = SCNNode()
            let can = cyl(0.09, 0.16, Mat.black); can.position = SCNVector3(0, -0.08, 0); root.addChildNode(can)
            let lens = SCNNode(geometry: { let g = SCNCylinder(radius: 0.07, height: 0.01)
                let m = SCNMaterial(); m.lightingModel = .constant; m.diffuse.contents = NSColor(calibratedRed: 0.15, green: 0.35, blue: 1, alpha: 1); g.materials = [m]; return g }())
            lens.position = SCNVector3(0, -0.165, 0); root.addChildNode(lens)
            return root
        case .monitorWedge:
            let root = SCNNode()
            let w: CGFloat = 0.60, d: CGFloat = 0.50
            let cabinet = Mat.make(NSColor(white:0.065,alpha:1),rough:0.86)
            let edge = Mat.make(NSColor(white:0.12,alpha:1),metal:true,rough:0.55)
            // Side profile: the grille faces upward and toward the performer (+z).
            let path = NSBezierPath()
            path.move(to:NSPoint(x:0,y:0)); path.line(to:NSPoint(x:d,y:0))
            path.line(to:NSPoint(x:d,y:0.12)); path.line(to:NSPoint(x:0.08,y:0.34))
            path.line(to:NSPoint(x:0,y:0.28)); path.close()
            let shape = SCNShape(path:path,extrusionDepth:w); shape.chamferRadius = 0.008
            shape.materials = [cabinet]
            let body = SCNNode(geometry:shape); body.eulerAngles.y = -.pi/2
            body.position = SCNVector3(0,0,-d/2); root.addChildNode(body)
            // Perforated steel grille with a dark backing and fine staggered holes.
            let img = NSImage(size:NSSize(width:256,height:256))
            img.lockFocus()
            NSColor(white:0.18,alpha:1).setFill(); NSRect(x:0,y:0,width:256,height:256).fill()
            NSColor(white:0.025,alpha:1).setFill()
            for row in 0..<48 { for col in 0..<48 {
                NSBezierPath(ovalIn:NSRect(x:CGFloat(col)*5.4+CGFloat(row%2)*2.7,y:CGFloat(row)*5.4,width:3.3,height:3.3)).fill()
            } }
            img.unlockFocus()
            let mesh = Mat.make(NSColor(white:0.18,alpha:1),metal:true,rough:0.62)
            mesh.diffuse.contents = img
            let face = SCNNode()
            face.position = SCNVector3(0,0.236,0.042); face.eulerAngles.x = -.pi/2+atan2(CGFloat(0.22),CGFloat(0.42))
            root.addChildNode(face)
            let frame = box(w-0.035,0.44,0.018,edge,chamfer:0.005); face.addChildNode(frame)
            let grille = SCNNode(geometry:SCNPlane(width:w-0.065,height:0.408))
            grille.geometry?.materials = [mesh]; grille.position.z = 0.010; face.addChildNode(grille)
            for x in [CGFloat(-0.265),0.265] { for y in [CGFloat(-0.20),0,0.20] {
                let screw = cyl(0.004,0.003,Mat.aluminum); screw.eulerAngles.x = .pi/2
                screw.position = SCNVector3(x,y,0.012); face.addChildNode(screw)
            } }
            // Recessed side-handle silhouettes and rubber feet.
            for side in [CGFloat(-1),1] {
                let handle = box(0.008,0.065,0.13,edge,chamfer:0.004)
                handle.position = SCNVector3(side*(w/2+0.001),0.13,-0.03); root.addChildNode(handle)
                let inset = box(0.009,0.040,0.10,Mat.black,chamfer:0.003)
                inset.position = SCNVector3(side*(w/2+0.005),0.13,-0.03); root.addChildNode(inset)
                for z in [CGFloat(-0.17),0.17] {
                    let foot = cyl(0.025,0.012,Mat.darkGray)
                    foot.position = SCNVector3(side*0.23,0.006,z); root.addChildNode(foot)
                }
            }
            root.scale = SCNVector3(s,s,s)
            return root
        case .ledWall:
            // 1.5 m × 2.5 m video panel on a frame (shown dark so the light beams carry the color)
            let root = SCNNode()
            let frame = box(1.6 * s, 2.6 * s, 0.1, Mat.black); frame.position = SCNVector3(0, 1.3 * s, 0); root.addChildNode(frame)
            let screen = SCNNode(geometry: { let g = SCNPlane(width: 1.5 * s, height: 2.5 * s)
                let m = SCNMaterial(); m.lightingModel = .constant; m.diffuse.contents = NSColor(white: 0.05, alpha: 1); g.materials = [m]; return g }())
            screen.name = "ledscreen"
            screen.position = SCNVector3(0, 1.3 * s, 0.052); root.addChildNode(screen)
            return root
        case .drumKit:
            let root = SCNNode()
            let shell = Mat.make(NSColor(calibratedRed: 0.35, green: 0.035, blue: 0.07, alpha: 1), metal: true, rough: 0.28)
            let skin = Mat.make(NSColor(white: 0.85, alpha: 1), rough: 0.65)
            let bronze = Mat.make(NSColor(calibratedRed: 0.76, green: 0.52, blue: 0.20, alpha: 1), metal: true, rough: 0.3)
            func add(_ n: SCNNode, _ parent: SCNNode, _ x: CGFloat, _ y: CGFloat, _ z: CGFloat) {
                n.position = SCNVector3(x,y,z); parent.addChildNode(n)
            }
            func ring(_ r: CGFloat, _ p: CGFloat, _ mat: SCNMaterial) -> SCNNode {
                let g = SCNTorus(ringRadius: r, pipeRadius: p)
                g.ringSegmentCount = 48; g.pipeSegmentCount = 8; g.materials = [mat]
                return SCNNode(geometry: g)
            }
            func drum(_ r: CGFloat, _ d: CGFloat, _ mat: SCNMaterial, _ count: Int) -> SCNNode {
                let n = SCNNode()
                add(cyl(r,d,mat),n,0,0,0)
                for side in [CGFloat(-1),CGFloat(1)] {
                    add(cyl(r-0.008,0.008,skin),n,0,side*(d/2+0.004),0)
                    add(ring(r+0.002,0.006,Mat.chrome),n,0,side*(d/2+0.006),0)
                    for i in 0..<count {
                        let q = CGFloat(i)*2 * .pi / CGFloat(count)
                        let x = cos(q)*(r+0.008), z = sin(q)*(r+0.008)
                        add(box(0.016,0.035,0.016,Mat.chrome,chamfer:0.003),n,x,side*(d/2-0.034),z)
                        add(cyl(0.003,0.035,Mat.chrome),n,x,side*(d/2-0.012),z)
                    }
                }
                return n
            }
            func stand(_ x: CGFloat,_ z: CGFloat,_ h: CGFloat,_ spread: CGFloat = 0.18) {
                add(cyl(0.012,h*0.68,Mat.chrome),root,x,h*0.34,z)
                add(cyl(0.008,h*0.48,Mat.chrome),root,x,h*0.76,z)
                add(cyl(0.021,0.045,Mat.chrome),root,x,h*0.58,z)
                for i in 0..<3 {
                    let q = CGFloat(i)*2 * .pi/3
                    let fx = x+cos(q)*spread, fz = z+sin(q)*spread
                    root.addChildNode(pipe(from: SCNVector3(x,0.16,z),to: SCNVector3(fx,0.025,fz),r:0.009,Mat.chrome))
                    add(box(0.035,0.025,0.035,Mat.darkGray,chamfer:0.005),root,fx,0.014,fz)
                }
            }
            func cymbal(_ x: CGFloat,_ y: CGFloat,_ z: CGFloat,_ r: CGFloat,_ tilt: CGFloat,_ hat: Bool = false) {
                stand(x,z,y)
                let n = SCNNode()
                let g = SCNCone(topRadius:r*0.23,bottomRadius:r,height:0.027)
                g.radialSegmentCount = 64; g.materials = [bronze]
                add(SCNNode(geometry:g),n,0,0.008,0)
                for i in 1...5 {
                    let rr = r*(0.30+CGFloat(i)*0.11)
                    add(ring(rr,0.0008,bronze),n,0,0.022-0.027*(rr/r-0.23)/0.77,0)
                }
                let bell = SCNNode(geometry:SCNSphere(radius:r*0.21))
                bell.geometry?.materials = [bronze]; bell.scale = SCNVector3(1,0.36,1)
                add(bell,n,0,0.02,0)
                if hat { add(cyl(r,0.006,bronze),n,0,-0.026,0) }
                add(cyl(0.013,0.018,Mat.darkGray),n,0,0.043,0)
                add(cyl(0.006,0.025,Mat.chrome),n,0,0.058,0)
                n.eulerAngles.z = tilt; add(n,root,x,y,z)
            }
            let kick = drum(0.28,0.43,shell,10); kick.eulerAngles.x = .pi/2
            add(kick,root,0,0.30,0.10)
            for side in [CGFloat(-1),CGFloat(1)] {
                root.addChildNode(pipe(from:SCNVector3(side*0.22,0.23,0.17),to:SCNVector3(side*0.34,0.025,0.31),r:0.012,Mat.chrome))
            }
            for (x,r,d) in [(CGFloat(-0.17),CGFloat(0.13),CGFloat(0.20)),(0.16,0.15,0.23)] {
                let tom = drum(r,d,shell,6); tom.eulerAngles.x = -0.20
                add(tom,root,x,0.73,0.01)
                root.addChildNode(pipe(from:SCNVector3(0,0.52,0.06),to:SCNVector3(x,0.68,0.01),r:0.012,Mat.chrome))
            }
            add(drum(0.20,0.36,shell,8),root,-0.49,0.43,-0.20)
            for i in 0..<3 {
                let q = CGFloat(i)*2 * .pi/3
                let x = -0.49+cos(q)*0.19, z = -0.20+sin(q)*0.19
                root.addChildNode(pipe(from:SCNVector3(x,0.39,z),to:SCNVector3(x+cos(q)*0.045,0.025,z+sin(q)*0.045),r:0.008,Mat.chrome))
            }
            stand(0.32,-0.29,0.55,0.13)
            add(drum(0.18,0.14,Mat.chrome,8),root,0.32,0.63,-0.29)
            cymbal(0.65,0.92,-0.28,0.18,0.02,true)
            cymbal(0.57,1.23,0.14,0.23,-0.15)
            cymbal(-0.60,1.13,-0.08,0.27,0.16)
            cymbal(-0.38,1.30,0.27,0.21,0.12)
            stand(0,-0.78,0.48,0.20)
            add(cyl(0.17,0.075,Mat.darkGray),root,0,0.53,-0.78)
            let pedal = box(0.075,0.025,0.23,Mat.aluminum,chamfer:0.006)
            pedal.eulerAngles.x = -0.12; add(pedal,root,0,0.035,-0.27)
            return root
        case .performer:
            return performer(PerformerAppearance())
        }
    }
}

/// Independent character studio: no DMX output, no stage geometry, orbit camera and neutral lighting.
/// On-screen camera buttons for the character preview (press and hold to keep moving): up / down the body,
/// turn left / right, tilt, zoom, reset. Easier than modifier-drags with a mouse.
struct CharacterPreviewNavPad: View {
    static let note = Notification.Name("CharacterPreviewNav")
    @State private var timer: Timer?
    private func send(_ kind: String, _ v: CGFloat) {
        NotificationCenter.default.post(name: Self.note, object: nil, userInfo: ["kind": kind, "v": v])
    }
    private func key(_ symbol: String, _ help: String, _ kind: String, _ v: CGFloat) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 13, weight: .semibold))
            .frame(width: 28, height: 26)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(0.55)))
            .foregroundColor(.white)
            .contentShape(Rectangle())
            .help(help)
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    guard timer == nil else { return }
                    send(kind, v)
                    timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { _ in send(kind, v * 0.35) }
                }
                .onEnded { _ in timer?.invalidate(); timer = nil })
    }
    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 4) {
                key("arrow.up.to.line", "Move up the body (toward the head)", "pan", -12)
                key("rotate.3d", "Tilt: look from higher", "tilt", 10)
                key("plus.magnifyingglass", "Zoom in", "zoom", 25)
            }
            HStack(spacing: 4) {
                key("arrow.counterclockwise", "Turn left", "turn", -14)
                Image(systemName: "scope").font(.system(size: 13, weight: .semibold)).frame(width: 28, height: 26)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(0.55))).foregroundColor(.white)
                    .contentShape(Rectangle()).help("Reset the view").onTapGesture { send("reset", 0) }
                key("arrow.clockwise", "Turn right", "turn", 14)
            }
            HStack(spacing: 4) {
                key("arrow.down.to.line", "Move down the body (toward the feet)", "pan", 12)
                key("rotate.3d.fill", "Tilt: look from lower", "tilt", -10)
                key("minus.magnifyingglass", "Zoom out", "zoom", -25)
            }
            Label("Spin", systemImage: "arrow.triangle.2.circlepath")
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 92, height: 22)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(0.55)))
                .foregroundColor(.white)
                .contentShape(Rectangle())
                .help("Turn all the way round the character, slowly (click again to stop)")
                .onTapGesture { send("spin", 0) }
        }
        .padding(6)
        .onDisappear { timer?.invalidate(); timer = nil }
    }
}

struct CharacterModelPreview: NSViewRepresentable {
    var appearance: PerformerAppearance
    var faceCloseup: Bool = false
    var rotation: Double = 0

    final class Coordinator {
        var appearance: PerformerAppearance?
        // Mouse orbit: drag circles the character (yaw) and tilts (pitch); scroll / pinch zooms;
        // lift moves the view up / down the body (head ↔ feet).
        var yaw: CGFloat = 0, pitch: CGFloat = 0, zoom: CGFloat = 1, lift: CGFloat = 0, liftRange: CGFloat = 1
        var lastRotation: Double?
        var navObserver: NSObjectProtocol?
        var guardObserver: NSObjectProtocol?
        var frameObserver: NSObjectProtocol?
        /// Spin: the camera circles the character slowly, all the way round (to see a hairstyle or outfit from every side)
        var spinTimer: Timer?
        deinit {
            spinTimer?.invalidate()
            if let navObserver { NotificationCenter.default.removeObserver(navObserver) }
            if let guardObserver { NotificationCenter.default.removeObserver(guardObserver) }
            if let frameObserver { NotificationCenter.default.removeObserver(frameObserver) }
        }
        var target = SCNVector3(0, 1, 0), baseDistance: CGFloat = 3
        func placeCamera() {
            guard let cam = camera else { return }
            let d = baseDistance * zoom
            let target = SCNVector3(self.target.x, self.target.y + lift, self.target.z)
            cam.position = SCNVector3(target.x + d * sin(yaw) * cos(pitch), target.y + d * sin(pitch), target.z + d * cos(yaw) * cos(pitch))
            // Up pinned to world vertical on every move: the short look(at:) keeps the camera's current up, so each
            // drag added a little roll until the view was sideways or upside down.
            cam.look(at: target, up: SCNVector3(0, 1, 0), localFront: SCNVector3(0, 0, -1))
        }
        var closeup: Bool?
        var framedHeight: Double?
        var framedAspect: CGFloat?
        var character: SCNNode?
        var camera: SCNNode?
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> SCNView {
        let view = CharacterPreviewSCNView(frame: .zero)
        let scene = SCNScene()
        view.scene = scene
        view.backgroundColor = NSColor(white: 0.12, alpha: 1)
        // Our own turntable orbit (SceneKit's built-in control was reset by every refresh): drag anywhere to
        // circle the character and tilt, scroll or pinch to zoom, double-click to reset.
        view.allowsCameraControl = false
        let co = context.coordinator
        view.onOrbit = { dx, dy in
            co.yaw -= dx * 0.012
            // tilt as easily as turning, from below the knees to nearly overhead
            co.pitch = min(1.35, max(-0.7, co.pitch + dy * 0.012))
            co.placeCamera()
        }
        view.onPan = { dy in
            // up / down the body; faster when zoomed out
            co.lift = min(co.liftRange, max(-co.liftRange, co.lift + dy * co.baseDistance * co.zoom * 0.0025))
            co.placeCamera()
        }
        view.onZoom = { amount in
            co.zoom = min(2.5, max(0.25, co.zoom * exp(-amount * 0.01)))
            co.placeCamera()
        }
        view.onReset = { co.yaw = 0; co.pitch = 0; co.zoom = 1; co.lift = 0; co.placeCamera() }
        // on-screen camera buttons
        co.navObserver = NotificationCenter.default.addObserver(forName: CharacterPreviewNavPad.note, object: nil, queue: .main) { [weak view, weak co] n in
            guard let view, let co, view.window != nil, let kind = n.userInfo?["kind"] as? String, let v = n.userInfo?["v"] as? CGFloat else { return }
            switch kind {
            case "pan": view.onPan?(v)
            case "turn": view.onOrbit?(v, 0)
            case "tilt": view.onOrbit?(0, v)
            case "zoom": view.onZoom?(v)
            case "spin":
                if let t = co.spinTimer { t.invalidate(); co.spinTimer = nil }
                else {
                    co.spinTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak co] _ in
                        guard let co else { return }
                        co.yaw += .pi * 2 / (60 * 10)           // one full turn every ten seconds
                        co.placeCamera()
                    }
                }
            default: co.spinTimer?.invalidate(); co.spinTimer = nil; view.onReset?()
            }
        }
        view.antialiasingMode = .multisampling2X
        let camera = SCNNode(); camera.camera = SCNCamera()
        camera.camera?.fieldOfView = 37
        camera.camera?.zNear = 0.02   // default is 1 m, which clipped the whole face view away
        camera.camera?.zFar = 60
        camera.camera?.wantsHDR = true
        camera.camera?.wantsExposureAdaptation = false
        camera.camera?.exposureOffset = -0.6     // faces were overexposed: keep skin shading and highlights
        camera.camera?.screenSpaceAmbientOcclusionIntensity = 0.45
        camera.camera?.screenSpaceAmbientOcclusionRadius = 0.04
        scene.lightingEnvironment.contents = Stage3DView.Coordinator.studioEnvironment
        // Softer than before: the MakeHuman skin, hair and fabric textures are bright and read white under
        // strong reflections in HDR.
        scene.lightingEnvironment.intensity = 0.12
        scene.rootNode.addChildNode(camera); view.pointOfView = camera
        context.coordinator.camera = camera
        // adaptive protection: the preview follows the frame-rate cap, smoothing and shading the Mac can afford
        let fitToMac = { [weak view, weak camera] in
            guard let view else { return }
            let g = GraphicsSettingsStore.shared.effective
            view.preferredFramesPerSecond = g.maxFPS == 0 ? 60 : min(60, g.maxFPS)
            view.antialiasingMode = g.antialiasing == .off ? .none : .multisampling2X
            camera?.camera?.screenSpaceAmbientOcclusionIntensity = g.ambientOcclusion ? 0.45 : 0
            camera?.camera?.wantsHDR = g.hdrBloom
        }
        fitToMac()
        context.coordinator.guardObserver = NotificationCenter.default.addObserver(forName: .graphicsSettingsChanged, object: nil, queue: .main) { _ in fitToMac() }
        let ambient = SCNNode(); ambient.light = SCNLight()
        ambient.light?.type = .ambient; ambient.light?.intensity = 45
        scene.rootNode.addChildNode(ambient)
        for (x,y,z,intensity) in [(CGFloat(2),CGFloat(3),CGFloat(4),CGFloat(135)),(-3,2,2,70),(1,3,-3,95)] {
            let light = SCNNode(); light.light = SCNLight(); light.light?.type = .omni
            light.light?.intensity = intensity; light.position = SCNVector3(x,y,z)
            if x == 2 {
                light.light?.type = .spot
                light.light?.spotInnerAngle = 55       // wide and soft: no bright ring on the floor
                light.light?.spotOuterAngle = 110
                light.light?.castsShadow = true
                light.light?.shadowMapSize = CGSize(width: 1024, height: 1024)
                light.light?.shadowRadius = 8
                light.light?.shadowSampleCount = 8
                light.light?.shadowColor = NSColor(white: 0, alpha: 0.4)
                light.look(at: SCNVector3(0, 0.9, 0))
            }
            scene.rootNode.addChildNode(light)
        }
        // Seamless studio backdrop: one even tone behind and under the character; the floor only shows the
        // character's soft shadow (a lit floor against a dark background read as a hard bright split + hot spot).
        view.backgroundColor = NSColor(white: 0.17, alpha: 1)
        let floor = SCNFloor(); floor.reflectivity = 0
        let floorMaterial = SCNMaterial(); floorMaterial.lightingModel = .shadowOnly; floorMaterial.diffuse.contents = NSColor.white
        floor.materials = [floorMaterial]
        scene.rootNode.addChildNode(SCNNode(geometry: floor))
        // Frame again once the view has its real size, and whenever it's resized: framed at zero size (before layout)
        // the character opened tiny and far away (Joseph: "character creator starts like this too far away").
        view.postsFrameChangedNotifications = true
        let fc = context.coordinator
        fc.frameObserver = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: view, queue: .main) { [weak view, weak fc] _ in
            guard let view, let co = fc else { return }
            // the current look, view and turn (this closure was made when the preview opened): frame only, never rebuild
            var current = self
            if let a = co.appearance { current.appearance = a }
            if let f = co.closeup { current.faceCloseup = f }
            if let r = co.lastRotation { current.rotation = r }
            current.updateNSView(view, context: context)
        }
        updateNSView(view, context: context)
        return view
    }
    func updateNSView(_ view: SCNView, context: Context) {
        let c = context.coordinator
        let modelChanged = c.appearance != appearance
        if modelChanged {
            c.character?.removeFromParentNode()
            let node = Build.performer(appearance)
            view.scene?.rootNode.addChildNode(node); c.character = node
            c.appearance = appearance
        }
        c.character?.eulerAngles.y = CGFloat(rotation * .pi / 180)
        if c.lastRotation != rotation {
            // Front / Left / Right / Back / Reset also straighten the camera (never stuck tilted).
            if c.lastRotation != nil { c.yaw = 0; c.pitch = 0; c.zoom = 1; c.lift = 0; c.placeCamera() }
            c.lastRotation = rotation
        }
        // not laid out yet: wait for the real size (the frame-change observer frames it then)
        guard view.bounds.width > 20, view.bounds.height > 20 else { return }
        let aspect = max(0.25, view.bounds.width / max(1, view.bounds.height))
        if modelChanged || c.closeup != faceCloseup || c.framedHeight != appearance.height || c.framedAspect != aspect {
            let height = CGFloat(appearance.height)
            var low = SCNVector3(0, 0, 0)
            var high = SCNVector3(0, height, 0)
            func worldBounds(_ node: SCNNode) -> (SCNVector3, SCNVector3)? {
                let bounds = node.boundingBox
                let corners = [bounds.min.x, bounds.max.x].flatMap { x in
                    [bounds.min.y, bounds.max.y].flatMap { y in
                        [bounds.min.z, bounds.max.z].map { z in
                            node.convertPosition(SCNVector3(x, y, z), to: nil)
                        }
                    }
                }
                guard let first = corners.first,
                      corners.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }) else { return nil }
                var lo = first, hi = first
                for p in corners {
                    lo = SCNVector3(min(lo.x,p.x), min(lo.y,p.y), min(lo.z,p.z))
                    hi = SCNVector3(max(hi.x,p.x), max(hi.y,p.y), max(hi.z,p.z))
                }
                guard hi.y - lo.y > 0.001 else { return nil }
                return (lo, hi)
            }
            var exactHead = false
            // MakeHuman characters: frame on the bare body only, so clothes, wings, hair or a hat never change the
            // zoom; the same body size always gets the same framing.
            let skin = c.character?.childNode(withName: "mh_body", recursively: true)
            if let node = c.character {
                let body = skin ?? node.childNode(withName: "character_body_for_framing", recursively: false) ?? node
                if let bounds = worldBounds(body) { (low, high) = bounds }
                if faceCloseup {
                    let bodySpan = high.y - low.y
                    var heads: [(SCNVector3, SCNVector3)] = []
                    body.enumerateChildNodes { part, _ in
                        let name = (part.name ?? "").lowercased()
                        guard part.geometry != nil, !part.isHidden,
                              name == "head" || name == "face" || name.hasPrefix("head_") || name.hasPrefix("face_"),
                              let bounds = worldBounds(part),
                              bounds.0.y > low.y + bodySpan * 0.65,
                              bounds.1.y - bounds.0.y < bodySpan * 0.40 else { return }
                        heads.append(bounds)
                    }
                    // Measured crown of the visible head (and hair): frames any body, named parts or not.
                    if heads.isEmpty, let scene = view.scene,
                       let crown = Build.headFrame(skin ?? node, in: scene.rootNode, band: 0.13 * bodySpan) {
                        let h = bodySpan / 1.75
                        low = SCNVector3(crown.x - 0.13 * h, crown.top - 0.30 * h, crown.z - 0.13 * h)
                        high = SCNVector3(crown.x + 0.13 * h, crown.top + 0.02 * h, crown.z + 0.13 * h)
                        exactHead = true
                    }
                    if let first = heads.first {
                        low = first.0; high = first.1
                        for (lo, hi) in heads {
                            low = SCNVector3(min(low.x,lo.x), min(low.y,lo.y), min(low.z,lo.z))
                            high = SCNVector3(max(high.x,hi.x), max(high.y,hi.y), max(high.z,hi.z))
                        }
                        exactHead = true
                    }
                }
            }
            if !faceCloseup, skin != nil {
                // Full body: frame on the character's real height (feet on the floor), not on mesh bounds that can
                // include hidden helper geometry and made the character tiny.
                let meters = CGFloat(appearance.body.map { $0.heightCm / 100 } ?? appearance.height)
                low.y = 0; high.y = meters
            }
            let span = max(0.01, high.y - low.y)
            let x = (low.x + high.x) / 2
            let y = low.y + span * (faceCloseup && !exactHead ? 0.91 : 0.50)
            let z = (low.z + high.z) / 2
            let halfAngle = CGFloat(37.0 * Double.pi / 360)
            let vertical = span * (faceCloseup && !exactHead ? 0.16 : (skin != nil && !faceCloseup ? 0.56 : 0.65))
            let horizontal = faceCloseup && !exactHead ? span * 0.13 : (skin != nil && !faceCloseup ? span * 0.22 : (high.x - low.x) * 0.65)
            let distance = max(vertical / tan(halfAngle), horizontal / (tan(halfAngle) * aspect)) + (high.z - low.z) / 2
            let target = SCNVector3(x,y,z)
            if c.closeup != faceCloseup { c.zoom = 1; c.pitch = 0; c.lift = 0 }   // switching full body / face starts framed
            c.target = target; c.baseDistance = distance
            c.liftRange = max(0.05, span * 0.6)
            c.placeCamera()
            view.pointOfView = c.camera
            c.framedHeight = appearance.height
            c.framedAspect = aspect
            c.closeup = faceCloseup
        }
    }
}

/// Character Studio preview: drag to circle and tilt; right-drag, Shift-drag or Option-drag (or two fingers
/// up / down on a trackpad, or the ↑ ↓ keys) to move up and down the body; mouse wheel or pinch to zoom;
/// double-click to reset.
final class CharacterPreviewSCNView: SCNView {
    var onOrbit: ((CGFloat, CGFloat) -> Void)?
    var onZoom: ((CGFloat) -> Void)?
    var onPan: ((CGFloat) -> Void)?
    var onReset: (() -> Void)?
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if event.clickCount == 2 { onReset?() }
    }
    override func mouseDragged(with event: NSEvent) {
        if !event.modifierFlags.intersection([.shift, .option]).isEmpty { onPan?(event.deltaY) }
        else { onOrbit?(event.deltaX, event.deltaY) }
    }
    override func rightMouseDragged(with event: NSEvent) { onPan?(event.deltaY) }
    override func otherMouseDragged(with event: NSEvent) { onPan?(event.deltaY) }
    override func scrollWheel(with event: NSEvent) {
        if event.hasPreciseScrollingDeltas {
            // trackpad: two fingers up / down move along the body (pinch zooms)
            onPan?(-event.scrollingDeltaY * 0.6)
        } else if event.modifierFlags.contains(.shift) {
            // Shift + wheel (macOS turns it into a sideways scroll)
            let d = event.scrollingDeltaY != 0 ? event.scrollingDeltaY : event.scrollingDeltaX
            onPan?(-d * 8)
        } else {
            onZoom?(event.scrollingDeltaY * 8)
        }
    }
    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 126: onPan?(-12)              // ↑
        case 125: onPan?(12)               // ↓
        case 123: onOrbit?(-12, 0)         // ←
        case 124: onOrbit?(12, 0)          // →
        default:
            switch event.charactersIgnoringModifiers {
            case "=", "+": onZoom?(30)
            case "-": onZoom?(-30)
            case "0": onReset?()
            default: super.keyDown(with: event)
            }
        }
    }
    override func magnify(with event: NSEvent) { onZoom?(-event.magnification * 300) }
}

// MARK: - The SceneKit view (orbit camera + click/drag editing)

final class StageSCNView: SCNView {
    var onSelect: ((UUID?) -> Void)?
    var onDrag: ((UUID, Double, Double) -> Void)?
    var editing = false
    private var draggingID: UUID?
    private var dragOffset = CGPoint.zero
    private var dragHeight: CGFloat = 0

    private func itemID(at p: CGPoint) -> UUID? {
        for hit in hitTest(p, options: [SCNHitTestOption.searchMode: SCNHitTestSearchMode.all.rawValue]) {
            var n: SCNNode? = hit.node
            while let cur = n {
                if let name = cur.name, name.hasPrefix("item:"), let id = UUID(uuidString: String(name.dropFirst(5))) { return id }
                n = cur.parent
            }
        }
        return nil
    }

    /// Where the mouse ray crosses the horizontal plane at `height` (0 = the room floor).
    /// Dragging uses the grabbed item's own height, so something standing on the 0.6 m deck
    /// follows the cursor instead of sliding off to wherever the ray reaches the floor.
    private func floorPoint(_ p: CGPoint, height: CGFloat = 0) -> (Double, Double)? {
        let a = unprojectPoint(SCNVector3(p.x, p.y, 0))
        let b = unprojectPoint(SCNVector3(p.x, p.y, 1))
        let dy = b.y - a.y
        guard abs(dy) > 1e-6 else { return nil }
        let t = (height - a.y) / dy
        guard t > 0 else { return nil }
        return (Double(a.x + (b.x - a.x) * t), Double(a.z + (b.z - a.z) * t))
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if editing, let id = itemID(at: p) {
            onSelect?(id)
            draggingID = id
            // Remember where on the item it was grabbed, so a click (or the start of a drag)
            // never makes it jump.
            let node = scene?.rootNode.childNode(withName: "item:\(id.uuidString)", recursively: false)
            dragHeight = node?.position.y ?? 0
            if let node, let (x, z) = floorPoint(p, height: dragHeight) {
                dragOffset = CGPoint(x: Double(node.position.x) - x, y: Double(node.position.z) - z)
            } else {
                dragOffset = .zero
            }
            return
        }
        draggingID = nil
        if editing { onSelect?(nil) }
        super.mouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        if let id = draggingID {
            let p = convert(event.locationInWindow, from: nil)
            if let (x, z) = floorPoint(p, height: dragHeight) { onDrag?(id, x + Double(dragOffset.x), z + Double(dragOffset.y)) }
            return
        }
        super.mouseDragged(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        if draggingID != nil { draggingID = nil; return }
        super.mouseUp(with: event)
    }
}

struct Stage3DView: NSViewRepresentable {
    @ObservedObject private var graphics = GraphicsSettingsStore.shared   // Settings changes re-apply quality
    @ObservedObject var model: AppModel

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeNSView(context: Context) -> StageSCNView {
        // Draw on the built-in, low-power graphics chip when the Mac has two (2016-2019 MacBook Pros).
        // The separate AMD chip in those models can restart the whole Mac under sustained 3D load.
        var opts: [String: Any] = [:]
        if let low = MTLCopyAllDevices().first(where: { $0.isLowPower }) {
            opts[SCNView.Option.preferredDevice.rawValue] = low
        }
        opts[SCNView.Option.preferLowPowerDevice.rawValue] = true
        let v = StageSCNView(frame: .zero, options: opts)
        v.scene = context.coordinator.scene
        v.backgroundColor = .black
        v.allowsCameraControl = true
        context.coordinator.applyQuality(model.stageHighQuality, playing: model.playingSongID != nil, to: v)
        v.pointOfView = context.coordinator.camera
        v.onSelect = { [weak model] id in model?.selectedStageItem = id }
        v.onDrag = { [weak model] id, x, z in
            model?.updateStageItem(id) { $0.x = (x * 10).rounded() / 10; $0.z = (z * 10).rounded() / 10 }
        }
        context.coordinator.view = v
        context.coordinator.setCamera("Overview")   // sets up the turntable orbit (no flipping upside down)
        context.coordinator.start()
        return v
    }

    func updateNSView(_ v: StageSCNView, context: Context) {
        v.editing = model.stageEditing
        guard model.stagePageVisible else { v.isPlaying = false; return }
        // Keep live audio responsive: expensive postprocessing is restored
        // when playback ends, without changing the saved quality preference.
        context.coordinator.applyQuality(model.stageHighQuality, playing: model.playingSongID != nil, to: v)
        v.isPlaying = true
        // Geometry edits are deferred during playback; the timer continues live lighting.
        if model.playingSongID == nil { context.coordinator.sync() }
    }

    static func dismantleNSView(_ v: StageSCNView, coordinator: Coordinator) { coordinator.stop() }

    final class Coordinator {
        let model: AppModel
        let scene = SCNScene()
        let camera = SCNNode()
        weak var view: StageSCNView?
        private var itemNodes: [UUID: SCNNode] = [:]
        private var itemSnapshot: [UUID: StageItem] = [:]
        private var fixtureParts: [UUID: (head: SCNNode, lenses: [SCNNode], light: SCNNode?)] = [:]
        /// Beam bars: a light per group of heads (left four, right four), each coloured by its own heads, so a rainbow
        /// chase lights a performer blue on one side and red on the other instead of one averaged colour
        /// (performer lighting brief: never average fixture colours into a uniform tint)
        private var barGroupLights: [UUID: [(light: SCNNode, heads: Range<Int>)]] = [:]
        private var spotTargets: [UUID: SCNNode] = [:]
        /// Performers and props outside the camera's view (Joseph: "if I'm not looking at the back of the venue, then the
        /// back of the venue shouldn't be using CPU power"): paused — no animations, idle or hair motion — until they come
        /// back into view. DMX fixtures are never paused (the light show always renders); DMX output is never affected.
        private var offscreen: Set<UUID> = []
        private var lastCull: CFTimeInterval = 0
        func cullOffscreen(_ v: SCNView) {
            let t = CACurrentMediaTime()
            guard t - lastCull > 0.25, let pov = v.pointOfView else { return }
            lastCull = t
            for (id, n) in itemNodes {
                // DMX fixtures are the show: always updated and drawn, even off camera (a beam can cross the frame
                // from a fixture outside it). Only performers and props pause.
                if fixtureParts[id] != nil { continue }
                let vis = v.isNode(n, insideFrustumOf: pov)
                if vis {
                    if offscreen.remove(id) != nil { n.isPaused = false }
                } else if !offscreen.contains(id) {
                    offscreen.insert(id); n.isPaused = true
                }
            }
        }
        private var timer: Timer?
        private var selection: SCNNode?
        private var lastCameraRequest: UUID?

        init(model: AppModel) {
            self.model = model
            buildRoom()
            camera.camera = SCNCamera()
            camera.camera?.zFar = 200
            camera.camera?.fieldOfView = 38   // a normal lens: 50 on a wide window shrank the stage to the middle
            camera.camera?.wantsHDR = true
            camera.camera?.wantsExposureAdaptation = false   // keep the venue dark, like a real show
            camera.camera?.exposureOffset = 0
            camera.camera?.bloomIntensity = 0.5
            camera.camera?.bloomThreshold = 0.8
            setCamera("Overview")
            scene.rootNode.addChildNode(camera)
        }

        func start() {
            timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.animate() }
            RunLoop.main.add(timer!, forMode: .common)
            // Allow navigation to render before assembling the detailed venue.
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.timer != nil, self.model.playingSongID == nil else { return }
                self.sync()
            }
        }

        func stop() { timer?.invalidate(); timer = nil; view?.isPlaying = false; view?.scene = nil; screenVideo?.pause() }

        private var qualitySig: String?
        /// Rendering quality from Settings ▸ Graphics & Performance (per computer). The toolbar's HQ switch off, or
        /// a playing song with "lighter rendering during a show", gives light mode: no glow/HDR, no smoothing, fewer
        /// real light sources. None of this touches DMX output, audio or timing.
        func applyQuality(_ hq: Bool, playing: Bool, to v: SCNView) {
            PerformanceGuard.shared.showRunning = playing        // stricter protection during a show
            let g = GraphicsSettingsStore.shared.effective
            let light = !hq || (playing && g.liveReducesGraphics)
            let sig = "\(light)|\(g.maxFPS)|\(g.antialiasing)|\(g.hdrBloom)|\(g.ambientOcclusion)|\(g.environmentReflections)|\(g.lightPools)|\(g.showStatistics)"
            guard qualitySig != sig else { return }
            qualitySig = sig
            v.showsStatistics = g.showStatistics
            v.antialiasingMode = light ? .none : g.antialiasing.scn
            let fps = g.maxFPS == 0 ? 120 : g.maxFPS
            v.preferredFramesPerSecond = light ? min(30, fps) : fps
            let hdr = !light && g.hdrBloom
            camera.camera?.wantsHDR = hdr
            camera.camera?.bloomIntensity = hdr ? 0.5 : 0
            lightPools = !light && g.lightPools
            scene.lightingEnvironment.contents = (!light && g.environmentReflections) ? Self.studioEnvironment : nil
            // Kept low: the reflection map lights every surface in neutral grey, which washed out the fixture colors.
            scene.lightingEnvironment.intensity = 0.28
            camera.camera?.screenSpaceAmbientOcclusionIntensity = (!light && g.ambientOcclusion) ? 0.65 : 0
            camera.camera?.screenSpaceAmbientOcclusionRadius = 0.35
        }

        // Neutral studio reflection map: broad softboxes define metallic truss and hardware
        // without adding extra real lights or changing the programmed DMX colors.
        static let studioEnvironment: NSImage = {
            let image = NSImage(size: NSSize(width: 512, height: 256))
            image.lockFocus()
            NSColor(white: 0.10, alpha: 1).setFill()
            NSRect(x: 0, y: 0, width: 512, height: 256).fill()
            for (x, y, w, h, brightness) in [(24.0, 145.0, 92.0, 62.0, 0.85), (235.0, 160.0, 115.0, 42.0, 0.65), (420.0, 100.0, 65.0, 96.0, 0.42)] {
                let rect = NSRect(x: x, y: y, width: w, height: h)
                NSGradient(starting: NSColor(white: brightness, alpha: 1), ending: NSColor(white: 0.10, alpha: 1))?.draw(in: rect, relativeCenterPosition: .zero)
            }
            image.unlockFocus()
            return image
        }()
        private var lightPools = true
        /// The venue's own lights and their normal (show-off) levels. They dim while the stage is lit,
        /// like house lights going down, so the fixtures' colors carry the room.
        private var houseLights: [(light: SCNLight, base: CGFloat)] = []
        private var houseDim: Double = 0
        private func houseLight(_ l: SCNLight?, _ base: CGFloat) {
            guard let l = l else { return }
            l.intensity = base; houseLights.append((l, base))
        }

        /// What the camera orbits around (dragging turns around this point, like a turntable)
        private var orbitTarget = SCNVector3(0, 1.4, -1.8)

        /// Put the camera somewhere, upright, looking at a point; dragging then orbits around that point
        private func place(at p: SCNVector3, lookAt target: SCNVector3, up: SCNVector3 = SCNVector3(0, 1, 0)) {
            camera.eulerAngles = SCNVector3Zero
            camera.position = p
            camera.look(at: target, up: up, localFront: SCNVector3(0, 0, -1))
            orbitTarget = target
            view?.pointOfView = camera
            if let c = view?.defaultCameraController {
                c.pointOfView = camera
                c.target = target
                c.worldUp = SCNVector3(0, 1, 0)
                c.interactionMode = .orbitTurntable    // can't roll or flip upside down
                c.maximumVerticalAngle = 88
                c.minimumVerticalAngle = -10
                c.inertiaEnabled = false
            }
        }

        func setCamera(_ name: String) {
            switch name {
            case "Zoom In", "Zoom Out":
                // move toward / away from what you're looking at, but never through it (that flipped the view)
                let pov = view?.pointOfView ?? camera
                let tgt = view?.defaultCameraController.target ?? orbitTarget
                let d = SCNVector3(tgt.x - pov.position.x, tgt.y - pov.position.y, tgt.z - pov.position.z)
                let dist = sqrt(d.x * d.x + d.y * d.y + d.z * d.z)
                guard dist > 0.01 else { return }
                let newDist = name == "Zoom In" ? max(1.5, dist * 0.78) : min(40, dist / 0.78)
                let k = 1 - newDist / dist
                pov.position = SCNVector3(pov.position.x + d.x * k, pov.position.y + d.y * k, pov.position.z + d.z * k)
                return
            case "Close-up":
                // in front of the lights, slightly below them, so you see each one tilt and its beams move
                let pts = itemNodes.compactMap { id, n -> SCNVector3? in
                    itemSnapshot[id]?.fixtureID != nil ? n.worldPosition : nil
                }
                guard !pts.isEmpty else { setCamera("Audience"); return }
                let c = SCNVector3(pts.map { $0.x }.reduce(0, +) / CGFloat(pts.count),
                                   pts.map { $0.y }.reduce(0, +) / CGFloat(pts.count),
                                   pts.map { $0.z }.reduce(0, +) / CGFloat(pts.count))
                let spread = pts.map { abs($0.x - c.x) }.max() ?? 1
                let d = max(3.2, spread * 1.6 + 2)
                place(at: SCNVector3(c.x + d * 0.75, c.y + 1.3, c.z + d * 0.75), lookAt: SCNVector3(c.x, c.y + 0.9, c.z))
            case "Top":
                // straight down needs its own "up" (toward the back of the stage), or the view spins
                place(at: SCNVector3(0, 16, 1.5), lookAt: SCNVector3(0, 0, -1), up: SCNVector3(0, 0, -1))
            case "Side": place(at: SCNVector3(12, 3, -1), lookAt: SCNVector3(0, 1.8, -1.5))
            case "Audience": place(at: SCNVector3(0, 2.3, 8.2), lookAt: SCNVector3(0, 2.2, -2))
            // Overview (the starting view): the stage centered and filling the frame; zoom out / in from here
            default: place(at: SCNVector3(-2.6, 3.0, 3.9), lookAt: SCNVector3(-0.55, 1.35, -1.7))
            }
        }

        private func buildRoom() {
            // a venue, not a void: a polished concrete floor that catches a little of the beams, dark walls you
            // can still make out, house lights down low, and a soft front wash on the stage like real venues have
            let floor = SCNFloor()
            floor.reflectivity = 0.12
            floor.reflectionFalloffEnd = 6
            floor.materials = [Mat.make(NSColor(white: 0.13, alpha: 1), rough: 0.55)]   // dark enough for colored pools to show
            scene.rootNode.addChildNode(SCNNode(geometry: floor))
            let wallMat = Mat.make(NSColor(calibratedRed: 0.09, green: 0.085, blue: 0.095, alpha: 1), rough: 0.9)
            let wall = SCNNode(geometry: { let g = SCNPlane(width: 40, height: 14); g.materials = [wallMat]; return g }())
            wall.position = SCNVector3(0, 7, -6)
            scene.rootNode.addChildNode(wall)
            // Architectural depth behind the stage: acoustic panels with alternating recessed
            // seams, rather than a featureless background plane.
            let panel = Mat.make(NSColor(white: 0.075, alpha: 1), rough: 0.92)
            let rib = Mat.make(NSColor(white: 0.14, alpha: 1), rough: 0.70)
            for i in -9...9 {
                let x = CGFloat(i) * 1.35
                let n = Build.box(1.29, 5.8, 0.10, panel, chamfer: 0.015)
                n.position = SCNVector3(x, 3.0, -5.91)
                scene.rootNode.addChildNode(n)
                let seam = Build.box(0.035, 5.8, 0.12, rib)
                seam.position = SCNVector3(x + 0.67, 3.0, -5.87)
                scene.rootNode.addChildNode(seam)
            }
            for x in [-14.0, 14.0] {
                let side = SCNNode(geometry: { let g = SCNPlane(width: 30, height: 14); g.materials = [wallMat]; return g }())
                side.position = SCNVector3(x, 7, 6); side.eulerAngles.y = x < 0 ? .pi / 2 : -.pi / 2
                scene.rootNode.addChildNode(side)
            }
            // house lights at a low level
            houseLights = []
            let amb = SCNNode(); amb.light = SCNLight(); amb.light?.type = .ambient; houseLight(amb.light, 115)   // every venue has some light in the room
            amb.light?.color = NSColor(calibratedRed: 0.85, green: 0.88, blue: 1.0, alpha: 1)
            scene.rootNode.addChildNode(amb)
            let key = SCNNode(); key.light = SCNLight(); key.light?.type = .directional; houseLight(key.light, 70)
            key.light?.color = NSColor(calibratedRed: 0.9, green: 0.92, blue: 1.0, alpha: 1)
            key.eulerAngles = SCNVector3(-0.9, 0.35, 0)
            scene.rootNode.addChildNode(key)
            // front-of-house wash: two soft warm spots from out front onto the performers only
            // (light category 2), so they never paint a hotspot on the back wall or the floor.
            for x in [-3.5, 3.5] {
                let fw = SCNNode(); fw.light = SCNLight(); fw.light?.type = .spot
                fw.light?.categoryBitMask = Build.performerLightCategory
                houseLight(fw.light, 150)
                fw.light?.spotInnerAngle = 25; fw.light?.spotOuterAngle = 55
                fw.light?.attenuationStartDistance = 6; fw.light?.attenuationEndDistance = 22
                fw.light?.color = NSColor(calibratedRed: 1.0, green: 0.86, blue: 0.7, alpha: 1)
                fw.position = SCNVector3(x, 6.5, 9)
                fw.look(at: SCNVector3(0, 1.2, -2))
                scene.rootNode.addChildNode(fw)
            }
            // house lights, dimmed: a broad soft fill from the ceiling over the audience
            let house = SCNNode(); house.light = SCNLight(); house.light?.type = .omni
            house.light?.color = NSColor(calibratedRed: 1.0, green: 0.9, blue: 0.8, alpha: 1); self.houseLight(house.light, 95)
            house.light?.attenuationStartDistance = 3; house.light?.attenuationEndDistance = 18
            house.position = SCNVector3(0, 7, 5); scene.rootNode.addChildNode(house)
            // warm pendant lamps hanging over the audience
            for (x, z) in [(-4.5, 3.0), (0.0, 4.0), (4.5, 3.0), (-3.0, 7.5), (3.0, 7.5)] {
                let p = SCNVector3(CGFloat(x), 4.6, CGFloat(z))
                scene.rootNode.addChildNode(Build.pipe(from: SCNVector3(p.x, 7.5, p.z), to: SCNVector3(p.x, p.y + 0.12, p.z), r: 0.006, Mat.darkGray))
                let bulb = SCNNode(geometry: { let g = SCNCone(topRadius: 0.06, bottomRadius: 0.2, height: 0.22)
                    let m = SCNMaterial(); m.lightingModel = .constant; m.diffuse.contents = NSColor(calibratedRed: 0.7, green: 0.48, blue: 0.26, alpha: 1); g.materials = [m]; return g }())
                bulb.position = p; scene.rootNode.addChildNode(bulb)
                scene.rootNode.addChildNode(Build.warmHalo(1.6, at: SCNVector3(p.x, p.y - 0.05, p.z)))
            }
            let pendants = SCNNode(); pendants.light = SCNLight(); pendants.light?.type = .omni
            pendants.light?.color = NSColor(calibratedRed: 1, green: 0.7, blue: 0.42, alpha: 1); houseLight(pendants.light, 80)
            pendants.light?.attenuationStartDistance = 1; pendants.light?.attenuationEndDistance = 9
            pendants.position = SCNVector3(0, 4.3, 5); scene.rootNode.addChildNode(pendants)
            // the room's own light, on even when the stage is dark: a bar at the back with a warm under-glow and
            // lit shelves, warm wall sconces, faint blue uplights on the walls and green exit signs
            func glow(_ c: NSColor) -> SCNMaterial { let m = SCNMaterial(); m.lightingModel = .constant; m.diffuse.contents = c; return m }
            let warm = NSColor(calibratedRed: 0.72, green: 0.44, blue: 0.2, alpha: 1)   // dimmed, not full
            let barZ: CGFloat = 11.5
            let counter = SCNNode(geometry: SCNBox(width: 9, height: 1.1, length: 0.7, chamferRadius: 0.03))
            counter.geometry?.materials = [Mat.make(NSColor(calibratedRed: 0.07, green: 0.045, blue: 0.035, alpha: 1), rough: 0.35)]
            counter.position = SCNVector3(0, 0.55, barZ); scene.rootNode.addChildNode(counter)
            let strip = SCNNode(geometry: SCNBox(width: 9, height: 0.03, length: 0.02, chamferRadius: 0))
            strip.geometry?.materials = [glow(NSColor(calibratedRed: 0.55, green: 0.65, blue: 0.8, alpha: 1))]   // cool under-counter LED
            strip.position = SCNVector3(0, 0.08, barZ - 0.36); scene.rootNode.addChildNode(strip)
            for y in [1.6, 2.1, 2.6] {   // backlit shelves behind the bar
                let shelf = SCNNode(geometry: SCNBox(width: 7, height: 0.04, length: 0.3, chamferRadius: 0))
                shelf.geometry?.materials = [glow(NSColor(calibratedRed: 0.9, green: 0.55, blue: 0.25, alpha: 1))]
                shelf.position = SCNVector3(0, CGFloat(y), barZ + 1.3); scene.rootNode.addChildNode(shelf)
            }
            // Edison-bulb pendants over the bar: clear glass, a glowing amber filament, hung at different heights
            let glass: SCNMaterial = { let m = SCNMaterial(); m.lightingModel = .physicallyBased
                m.diffuse.contents = NSColor(calibratedRed: 0.9, green: 0.8, blue: 0.6, alpha: 1); m.transparency = 0.22
                m.roughness.contents = 0.05; m.metalness.contents = 0.0; m.isDoubleSided = true; return m }()
            let filament = glow(NSColor(calibratedRed: 1.0, green: 0.66, blue: 0.28, alpha: 1))
            for (k, x) in stride(from: -3.6, through: 3.6, by: 1.2).enumerated() {
                let y = CGFloat(2.75 + [0.0, 0.35, 0.12, 0.45, 0.05, 0.3, 0.18][k % 7])
                let p = SCNVector3(CGFloat(x), y, barZ)
                scene.rootNode.addChildNode(Build.pipe(from: SCNVector3(p.x, 4.6, p.z), to: SCNVector3(p.x, y + 0.22, p.z), r: 0.004, Mat.black))
                let cap = SCNNode(geometry: SCNCylinder(radius: 0.025, height: 0.05)); cap.geometry?.materials = [Mat.aluminum]
                cap.position = SCNVector3(p.x, y + 0.2, p.z); scene.rootNode.addChildNode(cap)
                // the glass: a tall diamond / teardrop shape (two cones)
                let top = SCNNode(geometry: SCNCone(topRadius: 0.02, bottomRadius: 0.075, height: 0.12)); top.geometry?.materials = [glass]
                top.position = SCNVector3(p.x, y + 0.11, p.z); scene.rootNode.addChildNode(top)
                let bottom = SCNNode(geometry: SCNCone(topRadius: 0.075, bottomRadius: 0.012, height: 0.2)); bottom.geometry?.materials = [glass]
                bottom.position = SCNVector3(p.x, y - 0.05, p.z); scene.rootNode.addChildNode(bottom)
                // the spiral filament (a glowing coil)
                let coil = SCNNode(geometry: SCNCylinder(radius: 0.012, height: 0.22)); coil.geometry?.materials = [filament]
                coil.position = SCNVector3(p.x, y + 0.02, p.z); scene.rootNode.addChildNode(coil)
                scene.rootNode.addChildNode(Build.warmHalo(0.55, at: SCNVector3(p.x, y + 0.02, p.z)))
            }
            let barLight = SCNNode(); barLight.light = SCNLight(); barLight.light?.type = .omni
            barLight.light?.color = warm; houseLight(barLight.light, 150)
            barLight.light?.attenuationStartDistance = 0.5; barLight.light?.attenuationEndDistance = 6
            barLight.position = SCNVector3(0, 2.4, barZ + 0.4); scene.rootNode.addChildNode(barLight)
            // sconces: small glowing shades on the side walls (glow only, no extra light sources)
            for x in [-13.9, 13.9] {
                for z in stride(from: -2.0, through: 12.0, by: 3.5) {
                    let sconce = SCNNode(geometry: SCNCylinder(radius: 0.12, height: 0.22)); sconce.geometry?.materials = [glow(warm)]
                    sconce.position = SCNVector3(CGFloat(x), 2.4, CGFloat(z)); scene.rootNode.addChildNode(sconce)
                    let wash = SCNNode(geometry: SCNPlane(width: 1.1, height: 1.6))
                    wash.geometry?.materials = [{ let m = glow(warm.withAlphaComponent(1)); m.diffuse.contents = Self.wallGlowImage(warm); m.blendMode = .add; m.writesToDepthBuffer = false; return m }()]
                    wash.position = SCNVector3(CGFloat(x) + (x < 0 ? 0.02 : -0.02), 2.6, CGFloat(z)); wash.eulerAngles.y = x < 0 ? .pi / 2 : -.pi / 2
                    scene.rootNode.addChildNode(wash)
                }
                // faint blue house uplight on each side wall
                let up = SCNNode(); up.light = SCNLight(); up.light?.type = .omni
                up.light?.color = NSColor(calibratedRed: 0.35, green: 0.45, blue: 1.0, alpha: 1); houseLight(up.light, 70)
                up.light?.attenuationStartDistance = 1; up.light?.attenuationEndDistance = 8
                up.position = SCNVector3(CGFloat(x) * 0.93, 0.6, 4); scene.rootNode.addChildNode(up)
            }
            // blue LED cove strips tracing the room (along the tops of the side walls and around the back wall),
            // like the accent lighting in real venues — dim, so they outline the room without lighting it up
            let cove = glow(NSColor(calibratedRed: 0.12, green: 0.28, blue: 0.85, alpha: 1))
            for x in [-13.95, 13.95] {
                for y in [4.6, 1.0] {
                    let s = SCNNode(geometry: SCNBox(width: 0.04, height: 0.035, length: 18, chamferRadius: 0)); s.geometry?.materials = [cove]
                    s.position = SCNVector3(CGFloat(x), CGFloat(y), 4); scene.rootNode.addChildNode(s)
                }
            }
            let backCove = SCNNode(geometry: SCNBox(width: 27.8, height: 0.035, length: 0.04, chamferRadius: 0)); backCove.geometry?.materials = [cove]
            backCove.position = SCNVector3(0, 4.6, 13.45); scene.rootNode.addChildNode(backCove)
            let frontCove = SCNNode(geometry: SCNBox(width: 39, height: 0.035, length: 0.04, chamferRadius: 0)); frontCove.geometry?.materials = [cove]
            frontCove.position = SCNVector3(0, 6.2, -5.95); scene.rootNode.addChildNode(frontCove)
            // exit signs in the back corners
            for x in [-12.5, 12.5] {
                let sign = SCNNode(geometry: SCNPlane(width: 0.5, height: 0.2)); sign.geometry?.materials = [glow(NSColor(calibratedRed: 0.1, green: 0.95, blue: 0.35, alpha: 1))]
                sign.position = SCNVector3(CGFloat(x), 3.2, 13.4); sign.eulerAngles.y = .pi; scene.rootNode.addChildNode(sign)
            }
            let backWall = SCNNode(geometry: { let g = SCNPlane(width: 30, height: 14); g.materials = [wallMat]; return g }())
            backWall.position = SCNVector3(0, 7, 13.5); backWall.eulerAngles.y = .pi; scene.rootNode.addChildNode(backWall)

            // (no light aimed at the back wall: up close it made a hard hotspot)
        }

        /// Rebuild items that were added, removed or changed.
        func sync() {
            if let req = model.stageCameraRequest, req.id != lastCameraRequest {
                lastCameraRequest = req.id
                setCamera(req.name)
            }
            let items = model.stage.items
            let ids = Set(items.map(\.id))
            for (id, n) in itemNodes where !ids.contains(id) {
                n.removeFromParentNode(); itemNodes[id] = nil; itemSnapshot[id] = nil; fixtureParts[id] = nil; barGroupLights[id] = nil
            }
            var built = 0
            // Synchronize performers first so character edits are never deferred behind props.
            let orderedItems = items.filter { $0.prop == .performer } + items.filter { $0.prop != .performer }
            for item in orderedItems {
                if let old = itemSnapshot[item.id], let node = itemNodes[item.id] {
                    if old.prop == item.prop && old.size == item.size && old.fixtureID == item.fixtureID && old.onStand == item.onStand && old.backdropStyle == item.backdropStyle && old.panels == item.panels && old.performerAppearance == item.performerAppearance && old.woodSurface == item.woodSurface {
                        if old != item { place(node, item) }
                        itemSnapshot[item.id] = item
                        continue
                    }
                    if built >= 2 && item.prop != .performer { continue }
                    node.removeFromParentNode()
                }
                if built >= 2 && item.prop != .performer { continue }
                built += 1
                let node = makeNode(item)
                place(node, item)
                scene.rootNode.addChildNode(node)
                itemNodes[item.id] = node
                itemSnapshot[item.id] = item
            }
            // Clothes give way to a mic stand standing in them (a full skirt in front of the stand went straight
            // through its pole): re-fitted only when a performer or stand moves
            let stands = items.filter { $0.prop == .micStand }.compactMap { itemNodes[$0.id] }
                .map { (foot: $0.simdWorldPosition, profile: ClothCollision.micStand) }
            for item in items where item.prop == .performer {
                guard let n = itemNodes[item.id] else { continue }
                let p = n.simdWorldPosition
                ClothCollision.fit(n, poles: stands.filter { simd_length(SIMD2($0.foot.x - p.x, $0.foot.z - p.z)) < 1.2 })
            }
            // Selection ring
            selection?.removeFromParentNode(); selection = nil
            if model.stageEditing, let sid = model.selectedStageItem, let n = itemNodes[sid] {
                let ring = SCNNode(geometry: { let t = SCNTorus(ringRadius: 0.75, pipeRadius: 0.02)
                    let m = SCNMaterial(); m.lightingModel = .constant; m.diffuse.contents = NSColor(calibratedRed: 0.95, green: 0.16, blue: 0.36, alpha: 1)
                    t.materials = [m]; return t }())
                ring.position = SCNVector3(n.position.x, 0.02, n.position.z)
                scene.rootNode.addChildNode(ring)
                selection = ring
            }
        }

        private func place(_ node: SCNNode, _ item: StageItem) {
            node.position = SCNVector3(item.x, item.y, item.z)
            // Performers must never inherit fixture mounting rotations or offsets.
            if item.prop == .performer {
                node.eulerAngles = SCNVector3(0, -item.rotation * .pi / 180, 0)
                return
            }
            if item.upright == true {
                // bar stands on its end: its length goes up, lenses face the audience, and the 180° tilt
                // (around the bar) sweeps the beams side to side. SceneKit applies z first, then y.
                node.eulerAngles = SCNVector3(0, .pi / 2 - item.rotation * .pi / 180, .pi / 2)
                node.position.y += 0.48
            } else {
                node.eulerAngles = SCNVector3(0, -item.rotation * .pi / 180, item.hanging ? .pi : 0)
                if item.hanging { node.position.y += 0.35 }   // clamp sits below the truss
            }
        }

        private func makeNode(_ item: StageItem) -> SCNNode {
            let root = SCNNode()
            root.name = "item:\(item.id.uuidString)"
            if let kind = item.prop {
                root.addChildNode(kind == .backdrop ? Build.backdrop(item.backdropStyle ?? .ledWall, size: item.size, panels: item.panels)
                                                    : (kind == .performer ? Build.performer(item.performerAppearance ?? PerformerAppearance()) : Build.prop(kind, size: item.size, woodSurface: item.woodSurface)))
                return root
            }
            guard let fid = item.fixtureID, let fx = model.fixtures.first(where: { $0.id == fid }) else { return root }
            let light = SCNNode()
            light.light = SCNLight()
            light.light?.type = .spot
            // Followspot: crisp hard-edged circle (like the real 75ST). Beam bars: softer.
            light.light?.spotOuterAngle = fx.colorWheel != nil ? 11 : 40
            light.light?.spotInnerAngle = fx.colorWheel != nil ? 10 : 4
            light.light?.intensity = 0
            // Light falls off with distance (Joseph: a beam right next to the singer lights her much more than one across
            // the stage): full at the lens, nothing at the end distance, squared in between — close to a real fixture's
            // inverse-square falloff over a stage's distances. Followspots throw from far back, so they reach further.
            light.light?.attenuationStartDistance = 0
            light.light?.attenuationEndDistance = fx.colorWheel != nil ? 30 : 14
            light.light?.attenuationFalloffExponent = 2
            light.light?.shadowMapSize = CGSize(width: 512, height: 512)
            light.light?.shadowRadius = 3
            // LED fixtures mix red, green and blue emitters that sit side by side: in the beam they read as one colour,
            // but where the light lands the emitters' slightly different angles show as red, green and blue fringes at
            // the pool's edge (Joseph: "look at the ceiling you could see… 3 colors"). The pattern is projected by the
            // light, so it only changes what the pool looks like — no extra lights, no effect on timing.
            if fx.colorWheel == nil { light.light?.gobo?.contents = Build.ledFringeGobo; light.light?.gobo?.intensity = 1 }
            if fx.profileName.hasPrefix("SHEHDS") || fx.headCount == 8 {
                let (bar, head, lenses) = Build.shehdsBar()
                root.addChildNode(bar)
                light.eulerAngles.x = .pi / 2        // a spot shines along its -Z: turned +90° it points along +Y, the way the lenses face
                head.addChildNode(light)
                fixtureParts[item.id] = (head, lenses, light)
                // a second light for the other half of the bar; each sits at the middle of its own heads
                let half = max(1, lenses.count / 2)
                let light2 = light.clone()
                light2.light = light.light?.copy() as? SCNLight
                light2.light?.gobo?.contents = Build.ledFringeGobo; light2.light?.gobo?.intensity = 1
                head.addChildNode(light2)
                func centre(_ r: Range<Int>) -> SCNVector3 {
                    let ps = r.filter { $0 < lenses.count }.map { lenses[$0].position }
                    guard !ps.isEmpty else { return SCNVector3Zero }
                    let k = CGFloat(ps.count)
                    return SCNVector3(ps.map(\.x).reduce(0, +) / k, ps.map(\.y).reduce(0, +) / k, ps.map(\.z).reduce(0, +) / k)
                }
                light.position = centre(0..<half); light2.position = centre(half..<lenses.count)
                barGroupLights[item.id] = [(light, 0..<half), (light2, half..<lenses.count)]
            } else if fx.colorWheel != nil {
                let (spot, head, lens) = Build.followspot(onStand: item.onStand ?? true)
                root.addChildNode(spot)
                lens.addChildNode(light)
                light.eulerAngles.x = -.pi / 2
                fixtureParts[item.id] = (head, [lens], light)
            } else {
                let (can, head, lens) = Build.genericLight()
                root.addChildNode(can)
                lens.addChildNode(light)
                light.eulerAngles.x = -.pi / 2
                fixtureParts[item.id] = (head, [lens], light)
            }
            return root
        }

        /// A soft glow on a wall around a sconce
        static func wallGlowImage(_ c: NSColor) -> NSImage {
            let size = 128
            let img = NSImage(size: NSSize(width: size, height: size))
            img.lockFocus()
            if let ctx = NSGraphicsContext.current?.cgContext,
               let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                  colors: [c.withAlphaComponent(0.32).cgColor, c.withAlphaComponent(0.07).cgColor, c.withAlphaComponent(0).cgColor] as CFArray,
                                  locations: [0, 0.4, 1]) {
                let center = CGPoint(x: size / 2, y: size / 2)
                ctx.drawRadialGradient(g, startCenter: center, startRadius: 0, endCenter: center, endRadius: CGFloat(size / 2), options: [])
            }
            img.unlockFocus()
            return img
        }

        private static let haloImage: NSImage = {
            let size = 128
            let img = NSImage(size: NSSize(width: size, height: size))
            img.lockFocus()
            if let ctx = NSGraphicsContext.current?.cgContext,
               let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                  colors: [CGColor(gray: 1, alpha: 1), CGColor(gray: 1, alpha: 0.35), CGColor(gray: 1, alpha: 0)] as CFArray,
                                  locations: [0, 0.25, 1]) {
                let c = CGPoint(x: size / 2, y: size / 2)
                ctx.drawRadialGradient(g, startCenter: c, startRadius: 0, endCenter: c, endRadius: CGFloat(size / 2), options: [])
            }
            img.unlockFocus()
            return img
        }()

        /// A soft glow that always faces the camera, added once per lens.
        static func makeHalo(on lens: SCNNode, big: Bool) -> SCNNode {
            let plane = SCNPlane(width: big ? 0.7 : 0.32, height: big ? 0.7 : 0.32)
            let m = SCNMaterial()
            m.lightingModel = .constant
            m.diffuse.contents = haloImage
            m.multiply.contents = NSColor.black
            m.blendMode = .add
            m.writesToDepthBuffer = false
            m.isDoubleSided = true
            plane.firstMaterial = m
            let node = SCNNode(geometry: plane)
            node.name = "halo"
            node.position = SCNVector3(0, 0.03, 0)
            node.constraints = [SCNBillboardConstraint()]
            node.castsShadow = false
            lens.addChildNode(node)
            return node
        }

        /// 30 times a second: copy what every light is doing onto its 3D model.
        private func animate() {
            // Keep preparing the retained scene while hidden, but never rebuild geometry during a song.
            if model.playingSongID == nil && (itemSnapshot != Dictionary(uniqueKeysWithValues: model.stage.items.map { ($0.id, $0) })) { sync() }
            // Only draw while the Stage view is actually on screen (not minimized, hidden or covered)
            guard model.stagePageVisible, let w = view?.window, w.isVisible, w.occlusionState.contains(.visible), !w.isMiniaturized else {
                if view?.isPlaying == true { view?.isPlaying = false }
                return
            }
            if let v = view {
                applyQuality(model.stageHighQuality, playing: model.playingSongID != nil, to: v)
                if !v.isPlaying { v.isPlaying = true }
                cullOffscreen(v)
            }

            applyFrame(model.preview, now: Date().timeIntervalSinceReferenceDate, master: model.blackout ? 0 : model.master)
            // remember the camera for "Same as my Stage view" video exports
            if let v = view, let pov = v.pointOfView, let cam = pov.camera, v.bounds.height > 10 {
                let aspect = Double(v.bounds.width / v.bounds.height)
                let vFOV = Double(cam.fieldOfView) * .pi / 180
                let h = cam.projectionDirection == .horizontal ? Double(cam.fieldOfView) : 2 * atan(tan(vFOV / 2) * aspect) * 180 / .pi
                model.stageCameraNow = (pov.worldTransform, h)
            }
        }

        /// The song the LED backdrop names (a video export sets it; otherwise the playing song)
        var backdropSong: (artist: String, title: String)? = nil
        var backdropSongID: UUID? = nil     // a video export: which song, and where in it
        var backdropTime: Double? = nil
        private var backdropKey: String? = nil
        private var backdropContents: Any? = nil
        private var screenVideo: AVQueuePlayer? = nil
        private var screenLooper: AVPlayerLooper? = nil
        private var backdropCache: [SCNNode] = []
        private var backdropCheckedAt = -1.0
        private func backdropNodes() -> [SCNNode] {
            // look for the screens about once a second (cheap), not every frame
            let now = Date().timeIntervalSinceReferenceDate
            if now - backdropCheckedAt > 1 || backdropSong != nil && backdropCache.isEmpty {
                backdropCheckedAt = now
                backdropCache = scene.rootNode.childNodes { n, _ in n.name?.hasPrefix("backdropscreen") == true }
            }
            return backdropCache
        }
        private func updateBackdrop() {
            let s: (artist: String, title: String) = backdropSong ?? model.playingSongID.flatMap { model.song($0) }.map { ($0.artist ?? "", $0.title) } ?? ("", "")
            // the show's screen cue right now (or the venue's choice)
            let cue = model.screenCue(song: backdropSongID ?? model.playingSongID, at: backdropTime ?? model.showTimeNow)
            let content = cue.content == .rays ? .name : cue.content
            let media = cue.mediaPath ?? ""
            let projected = model.stage.items.first { $0.prop == .backdrop }?.backdropStyle == .projection
            let key = s.artist + "|" + s.title + "|" + content.rawValue + "|" + media + "|\(projected)"
            if key != backdropKey {
                backdropKey = key
                screenVideo?.pause(); screenVideo = nil; screenLooper = nil
                switch content {
                case .image:
                    backdropContents = NSImage(contentsOfFile: media) ?? Build.backdropImage(artist: s.artist, title: s.title, content: .off)
                case .video where FileManager.default.fileExists(atPath: media):
                    // your video, looping silently on the screen
                    let item = AVPlayerItem(url: URL(fileURLWithPath: media))
                    let q = AVQueuePlayer(); q.isMuted = true
                    screenLooper = AVPlayerLooper(player: q, templateItem: item)
                    q.play()
                    screenVideo = q
                    backdropContents = q
                default:
                    backdropContents = Build.backdropImage(artist: s.artist, title: s.title, content: content == .video ? .off : content, projected: projected)
                }
            }
            // new screens (added or rebuilt) pick it up too
            for n in backdropNodes() where (n.name ?? "") != "backdropscreen|" + key {
                n.geometry?.firstMaterial?.diffuse.contents = backdropContents
                n.name = "backdropscreen|" + key
            }
        }

        /// Puts one moment of the show on the 3D lights (the Stage view, or a frame of an exported video).
        /// Fog machines fill the room: extra haze builds while one runs and clears slowly afterwards.
        var fogFill = 0.0, fogLast: Double?
        func applyFrame(_ preview: [RenderedFixture], now: Double, master: Double) {
            updateBackdrop()
            let fogOut = preview.map(\.fog).max() ?? 0
            let dt = min(0.5, max(0, now - (fogLast ?? now))); fogLast = now
            fogFill = fogOut > 0 ? min(0.8, fogFill + fogOut * 0.12 * dt) : max(0, fogFill - 0.012 * dt)
            let haze = min(1, model.haze + fogFill)
            let performer = model.stage.items.first { $0.prop == .performer } ?? model.stage.items.first { $0.prop == .micStand }
            let aim = performer.map { SCNVector3($0.x, $0.y + 1.3, $0.z) } ?? SCNVector3(0, 1.8, -1)

            var roomGlow = (r: 0.0, g: 0.0, b: 0.0, n: 0.0)
            SCNTransaction.begin()
            SCNTransaction.disableActions = true
            for item in model.stage.items {
                guard let fid = item.fixtureID, let parts = fixtureParts[item.id],
                      let fi = model.fixtures.firstIndex(where: { $0.id == fid }), fi < preview.count else { continue }
                let fx = model.fixtures[fi]
                let rf = preview[fi]
                var gate = 1.0
                if rf.strobe > 0 { gate = Int(now * (6 + 8 * rf.strobe) * 2) % 2 == 0 ? 1 : 0 }

                if fx.colorWheel != nil {
                    // Followspot aims at the performer
                    parts.head.look(at: aim, up: SCNVector3(0, 1, 0), localFront: SCNVector3(0, 0, -1))
                    // Iris and focus are knobs on the real light (not DMX): the user sets them to match, and the circle's
                    // size and edge follow — on the light pool and on the visible beam
                    let iris = min(1, max(0.2, item.spotIris ?? 1)), soft = min(1, max(0, item.spotFocus ?? 0))
                    let outer = 12 * iris
                    if let l = parts.light?.light {
                        l.spotOuterAngle = CGFloat(outer)
                        l.spotInnerAngle = CGFloat(outer * (0.92 - 0.6 * soft))
                    }
                    if let beam = parts.lenses.first?.childNode(withName: "beam", recursively: false) {
                        let k = CGFloat(iris)
                        if abs(beam.scale.x - k) > 0.001 { beam.scale = SCNVector3(k, 1, k) }
                    }
                } else {
                    // SHEHDS head tilts through 180°
                    parts.head.eulerAngles.x = CGFloat((rf.tilt - 0.5) * .pi)
                    if fx.channels.contains(.role(.pan, head: 0)) { parts.head.eulerAngles.y = CGFloat((rf.pan - 0.5) * .pi) }
                }

                var avg = (r: 0.0, g: 0.0, b: 0.0, i: 0.0)
                for (h, lens) in parts.lenses.enumerated() {
                    let st = h < rf.heads.count ? rf.heads[h] : (rf.heads.first ?? .off)
                    let level = st.intensity * master * gate
                    let c = NSColor(calibratedRed: st.color.r, green: st.color.g, blue: st.color.b, alpha: 1)
                    // Haze glow around each lens (light scattering in the air right in front of it)
                    let halo = lens.childNode(withName: "halo", recursively: false) ?? Self.makeHalo(on: lens, big: fx.colorWheel != nil)
                    let hk = level * haze * 0.55
                    // off means gone: the room's haze would otherwise tint the invisible beam shapes grey
                    halo.isHidden = hk < 0.004
                    halo.geometry?.firstMaterial?.multiply.contents = NSColor(calibratedRed: st.color.r * hk, green: st.color.g * hk, blue: st.color.b * hk, alpha: 1)
                    roomGlow.r += st.color.r * level; roomGlow.g += st.color.g * level; roomGlow.b += st.color.b * level; roomGlow.n += 1
                    if let glass = lens.childNode(withName: "lens", recursively: false)?.geometry?.firstMaterial {
                        glass.diffuse.contents = level > 0.02 ? (c.blended(withFraction: 0.35 * (1 - level), of: .black) ?? c) : NSColor(white: 0.12, alpha: 1)
                    }
                    if let beam = lens.childNode(withName: "beam", recursively: false) {
                        beam.isHidden = level * haze < 0.004
                        for (k, fade) in [1.0, 0.62, 0.34, 0.13].enumerated() {
                            guard let m = beam.childNode(withName: "seg\(k)", recursively: false)?.geometry?.firstMaterial else { continue }
                            // Additive glow: brightness comes from the color itself, so dim the color.
                            // A followspot's narrow shaft is see-through in haze, not a solid bar.
                            let k = level * fade * haze * (fx.colorWheel != nil ? 0.12 : 0.28)
                            m.diffuse.contents = NSColor(calibratedRed: st.color.r * k, green: st.color.g * k, blue: st.color.b * k, alpha: 1)
                            m.transparency = 0.72
                        }
                    }
                    avg.r += st.color.r * level; avg.g += st.color.g * level; avg.b += st.color.b * level; avg.i += level
                }
                // brightness set for the distance falloff: about as before a couple of metres from the fixture, brighter
                // right next to it, much dimmer across the stage
                let near: Double = 1.25
                if let groups = barGroupLights[item.id] {
                    // each group of heads lights with its own colour and level; together they give the bar's whole light
                    for g in groups {
                        guard let l = g.light.light else { continue }
                        var c = (r: 0.0, g: 0.0, b: 0.0, i: 0.0)
                        for h in g.heads {
                            let st = h < rf.heads.count ? rf.heads[h] : (rf.heads.first ?? .off)
                            let level = st.intensity * master * gate
                            c.r += st.color.r * level; c.g += st.color.g * level; c.b += st.color.b * level; c.i += level
                        }
                        let n = Double(max(1, g.heads.count))
                        let mx = max(c.r, c.g, c.b, 0.0001)
                        l.color = NSColor(calibratedRed: c.r / mx, green: c.g / mx, blue: c.b / mx, alpha: 1)
                        l.intensity = CGFloat(c.i / n * 4000 * near / Double(groups.count)) * (lightPools ? 1 : 0.65)
                        l.castsShadow = false
                    }
                } else if let l = parts.light?.light {
                    let n = Double(max(1, parts.lenses.count))
                    let mx = max(avg.r, avg.g, avg.b, 0.0001)
                    l.color = NSColor(calibratedRed: avg.r / mx, green: avg.g / mx, blue: avg.b / mx, alpha: 1)
                    // Keep direct surface illumination active during playback and low quality. Only expensive shadows are optional.
                    l.intensity = CGFloat(avg.i / n * (fx.colorWheel != nil ? 3500 : 4000 * near)) * (lightPools ? 1 : 0.65)
                    l.castsShadow = lightPools && fx.colorWheel != nil
                }
            }
            // House lights down: the brighter the stage, the darker the room, so the show's colors read
            // on the floor, walls and performer instead of being flattened by neutral venue light.
            let n = max(1, roomGlow.n)
            let stageLevel = min(1, max(roomGlow.r, roomGlow.g, roomGlow.b) / n * 2.5)
            houseDim += (stageLevel - houseDim) * 0.08    // ease, so strobes and kicks don't flicker the room
            let houseLevel = CGFloat(1 - 0.4 * houseDim)
            for h in houseLights { h.light.intensity = h.base * houseLevel }
            // Haze in the room: the air takes on a little of the lights' color and swallows distance
            let tint = (r: roomGlow.r / n, g: roomGlow.g / n, b: roomGlow.b / n)
            // the haze picks up the lights' color, so the room glows with the show instead of sitting flat black
            let base = 0.025 + 0.025 * haze
            scene.fogColor = NSColor(calibratedRed: base + tint.r * 0.10 * haze, green: base + tint.g * 0.10 * haze,
                                     blue: base + tint.b * 0.10 * haze, alpha: 1)
            // Screen content is driven only by its own programmed cue. Do not multiply
            // emissive screen pixels by fixture intensity or strobe colors: ambient
            // lighting already affects the room, frame and printed banners separately.
            scene.fogStartDistance = 2
            scene.fogEndDistance = CGFloat(55 - 35 * haze)
            scene.fogDensityExponent = 1.3
            SCNTransaction.commit()
        }
    }
}
