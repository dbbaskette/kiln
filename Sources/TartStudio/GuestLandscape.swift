import SwiftUI

enum GuestArtwork: String, CaseIterable, Identifiable {
    case bridge = "Golden Gate"
    case coast = "Pacific Coast"
    case alpine = "Midnight Lake"
    case desert = "Red Rocks"
    case aurora = "Northern Lights"
    case fuji = "Mount Fuji"
    case harbor = "City Lights"
    case balloons = "Balloon Valley"
    case lighthouse = "Cape Light"
    case orbit = "Saturn"
    case islands = "Coral Bay"
    case meadow = "Wind Country"
    var id: Self { self }

    static func resolve(name: String, os: String?, preferences: VMPreferences?) -> Self {
        if let saved = preferences?.artwork, let choice = Self(rawValue: saved) { return choice }
        if preferences?.cloneSource != nil { return .alpine }
        if os == "linux" { return .desert }
        if os == "windows" { return .aurora }
        if os == "other pc" { return .orbit }
        if name.localizedCaseInsensitiveContains("golden") { return .bridge }
        return .coast
    }
}

// Vector postcards share a 360 × 150 drawing space. Keep the horizon fixed
// and scale the sun, moon and architectural details without stretching them.
struct GuestLandscape: View {
    let artwork: GuestArtwork

    var body: some View {
        Canvas { ctx, size in
            guard size.width > 0, size.height > 0 else { return }
            let scale = max(size.width / 360, size.height / 150)
            ctx.translateBy(x: (size.width - 360 * scale) / 2, y: (size.height - 150 * scale) / 2)
            ctx.scaleBy(x: scale, y: scale)
            let scene = Postcard(context: ctx)
            switch artwork {
            case .bridge: scene.bridge()
            case .coast: scene.coast()
            case .alpine: scene.alpine()
            case .desert: scene.desert()
            case .aurora: scene.aurora()
            case .fuji: scene.fuji()
            case .harbor: scene.harbor()
            case .balloons: scene.balloons()
            case .lighthouse: scene.lighthouse()
            case .orbit: scene.orbit()
            case .islands: scene.islands()
            case .meadow: scene.meadow()
            }
        }
        .clipped().accessibilityHidden(true)
    }
}

private struct Postcard {
    let context: GraphicsContext

    func color(_ hex: Int) -> Color {
        Color(red: Double(hex >> 16) / 255, green: Double((hex >> 8) & 255) / 255, blue: Double(hex & 255) / 255)
    }

    func sky(_ colors: [Int], to y: CGFloat = 115, from start: CGFloat = 0) {
        context.fill(Path(CGRect(x: 0, y: start, width: 360, height: 150 - start)),
                     with: .linearGradient(Gradient(colors: colors.map(color)),
                                           startPoint: CGPoint(x: 0, y: start), endPoint: CGPoint(x: 0, y: y)))
    }

    func circle(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ hex: Int, opacity: Double = 1) {
        context.fill(Path(ellipseIn: CGRect(x: x-r, y: y-r, width: 2*r, height: 2*r)),
                     with: .color(color(hex).opacity(opacity)))
    }

    func line(_ x: CGFloat, _ y: CGFloat, _ endX: CGFloat, _ endY: CGFloat,
              _ hex: Int, _ width: CGFloat = 1, opacity: Double = 1) {
        var path = Path()
        path.move(to: CGPoint(x: x, y: y))
        path.addLine(to: CGPoint(x: endX, y: endY))
        context.stroke(path, with: .color(color(hex).opacity(opacity)), lineWidth: width)
    }

    func land(_ hex: Int, _ points: [(CGFloat, CGFloat)]) {
        var path = Path()
        path.addLines(points.map { CGPoint(x: $0.0, y: $0.1) })
        path.closeSubpath()
        context.fill(path, with: .color(color(hex)))
    }

    func glints(_ x: CGFloat, _ y: CGFloat, _ hex: Int) {
        for i in 0..<24 {
            let center = x + CGFloat(i * 23 % 31 - 15)
            let length = CGFloat(i * 13 % 25 + 3)
            let height = y + CGFloat(i) * 1.9
            line(center - length, height, center + length, height, hex, 1.1, opacity: 0.65 - Double(i) / 47)
        }
    }

    func pines(x: CGFloat, y: CGFloat, height: CGFloat, hex: Int) {
        for i in 0..<3 {
            let r = height * (0.09 + CGFloat(i) * 0.035)
            let top = y - height + CGFloat(i) * height * 0.22
            let bottom = top + height * 0.52
            land(hex, [(x,top), (x+r,bottom), (x-r,bottom)])
        }
        line(x,y-height*0.3,x,y,hex,height*0.04)
    }

    func bridge() {
        sky([0x514A9A, 0xE77987, 0xFFC77C, 0xFFDF9B])
        circle(241, 64, 32, 0xFFD985, opacity: 0.3)
        circle(241, 64, 25, 0xFFF0B3)
        land(0xBD6880, [(0,56),(54,72),(106,64),(166,89),(197,86),(225,93),(285,71),(360,58),(360,120),(0,120)])
        land(0x795286, [(0,65),(44,74),(100,93),(161,102),(205,94),(224,98),(294,83),(331,88),(360,72),(360,120),(0,120)])
        sky([0xED9E8A, 0x88568C, 0x353F79], to: 150, from: 103)
        glints(242, 105, 0xFFD998)
        let red = 0xA02F41
        for x in [CGFloat(94), 275] {
            for side in [-1.0, 1.0] {
                let offset = CGFloat(side) * 6
                line(x+offset,31,x+offset,111,red,4.5)
                line(x+offset+1.6,31,x+offset+1.6,111,0xF45C42,1.4)
            }
            for y in [CGFloat(35), 47, 61, 76, 88] { line(x-6,y,x+6,y,red,3) }
            line(x-11,111,x+11,111,0x512F53,5)
        }
        for start in [CGFloat(-87),94,275] {
            var cable = Path()
            cable.move(to: CGPoint(x: start, y: 33))
            cable.addQuadCurve(to: CGPoint(x: start+181,y:33), control: CGPoint(x:start+90.5,y:124))
            context.stroke(cable, with: .color(color(red)), lineWidth: 2)
            for i in 1..<18 {
                let t = CGFloat(i)/18
                let x = start+181*t
                line(x,33+182*t*(1-t),x,90,red,0.75)
            }
        }
        line(0,91,360,91,0x632D4D,5)
        line(0,89,360,89,0xF66946,1.6)
        land(0x352E60, [(0,76),(34,90),(82,103),(124,133),(167,150),(0,150)])
        land(0x22254C, [(0,100),(78,124),(105,150),(0,150)])
        land(0x2C295C, [(360,85),(335,96),(305,116),(286,120),(263,150),(360,150)])
    }

    func coast() {
        sky([0x145B9B,0x47AECE,0xBFEBD9])
        circle(242,53,21,0xFFF2C5)
        land(0x57ABC0, [(0,80),(80,76),(140,56),(171,60),(190,80),(228,93),(360,92),(360,120),(0,120)])
        sky([0x7AE4DA,0x228FA8,0x235383], to: 150, from: 90)
        glints(242,92,0xFFFFCC)
        land(0x207692, [(0,60),(40,45),(85,61),(129,62),(162,93),(200,103),(0,106)])
        land(0x105B77, [(0,67),(65,58),(115,85),(154,100),(172,118),(102,116),(0,146)])
        land(0x103D58, [(0,76),(42,83),(75,89),(89,119),(128,128),(158,150),(0,150)])
        land(0x102D4E, [(360,64),(331,79),(304,128),(276,139),(268,150),(360,150)])
        for i in 0..<16 {
            let x = CGFloat(i * 6)
            pines(x: x, y: 95+x*0.25, height: CGFloat(22+i*47%37), hex: 0x103D58)
        }
        for i in 0..<8 {
            pines(x: 303+CGFloat(i)*9,y:133-CGFloat(i)*4,height:CGFloat(38+i*17%44),hex:0x102D4E)
        }
        for (x,y) in [(205,45),(188,54),(217,57)] {
            line(CGFloat(x)-5,CGFloat(y)-2,CGFloat(x),CGFloat(y)+1,0x165178,1.3)
            line(CGFloat(x),CGFloat(y)+1,CGFloat(x)+4,CGFloat(y)-3,0x165178,1.3)
        }
    }

    func alpine() {
        sky([0x141748,0x504BB0,0xC080C4,0xFFAA99])
        for i in 0..<66 {
            circle(CGFloat((i*89)%359),CGFloat((i*i*19+17)%73),i%7 == 0 ? 1.15 : 0.55,0xFFF5D9,opacity:0.78)
        }
        circle(226,40,13,0xFFF4D6)
        land(0x675CBB, [(0,80),(60,66),(103,83),(153,51),(196,77),(212,69),(250,88),(292,54),(360,79),(360,108),(0,108)])
        land(0x3F3C8E, [(0,75),(56,78),(109,39),(136,64),(146,61),(189,97),(216,81),(258,94),(316,60),(360,72),(360,120),(0,120)])
        land(0xECC4EC, [(67,70),(109,39),(134,63),(113,53),(113,58),(102,54),(84,68),(88,60)])
        sky([0xDB91CC,0x625DB4,0x22265F],to:150,from:102)
        glints(226,104,0xFFEACA)
        land(0x23255F, [(0,69),(86,94),(132,101),(213,112),(0,118)])
        land(0x101B44, [(360,76),(284,110),(266,138),(209,150),(360,150)])
        for i in 0..<24 {
            let x = CGFloat(i*6)
            pines(x:x,y:125-x*0.06,height:CGFloat(31+i*19%35)*(1-x/162),hex:0x141B49)
        }
        for i in 0..<12 {
            pines(x:277+CGFloat(i)*9,y:139-CGFloat(i)*4,height:CGFloat(23+i*7%35),hex:0x101B44)
        }
        land(0x101B44, [(0,104),(132,118),(183,150),(0,150)])
    }

    func desert() {
        sky([0xBB425B,0xFF9058,0xFFCF76])
        circle(228,64,38,0xFFCA72,opacity:0.45)
        circle(228,64,30,0xFFF0A8)
        land(0xDE5C45, [(0,85),(111,68),(158,88),(196,81),(283,95),(360,71),(360,135),(0,135)])
        land(0xAC3743, [(0,100),(57,89),(86,74),(95,48),(138,48),(143,72),(175,91),(210,104),(297,89),(360,95),(360,150),(0,150)])
        land(0xF87943, [(138,48),(143,72),(175,91),(139,82),(130,66)])
        land(0x792945, [(360,61),(310,61),(297,81),(287,81),(282,63),(265,63),(252,97),(187,119),(0,100),(0,150),(360,150)])
        land(0xF39652, [(265,63),(252,97),(221,108),(259,102),(270,81)])
        land(0x421D40, [(0,88),(72,104),(137,130),(176,150),(0,150)])
        land(0x391B40, [(360,100),(307,117),(250,150),(360,150)])
        for (x,y,h) in [(67,111,33),(97,124,19),(302,131,26)] {
            let x = CGFloat(x), y = CGFloat(y), h = CGFloat(h)
            line(x,y-h,x,y,0x421D40,4)
            for side in [CGFloat(-1),1] {
                let arm = y-h*(0.42+side*0.09)
                line(x,arm,x+side*6,arm,0x421D40,3)
                line(x+side*6,arm+1,x+side*6,arm-8,0x421D40,3)
            }
        }
    }
}

private extension Postcard {
    func stars() {
        for i in 1...103 {
            circle(CGFloat(i*97%360), CGFloat((i*i*7+i*31)%126),
                   i%9 == 0 ? 1 : 0.5, 0xFFFFEF, opacity: 0.35 + Double(i%5)*0.12)
        }
    }

    func aurora() {
        sky([0x071330, 0x153863, 0x198091, 0x91EDBF])
        stars()
        for band in 0...1 {
            for i in 0..<180 {
                let x = CGFloat(i*2)
                let y = 56 + 22 * sin(x/44 + CGFloat(band)*2) + 10 * sin(x/28)
                let length = 31 + 9 * sin(x/13) + CGFloat(i*17%12)
                var beam = Path()
                beam.move(to: CGPoint(x: x, y: y))
                beam.addLine(to: CGPoint(x: x+23, y: y-length))
                let tint = color(band == 0 ? 0x65FFC2 : 0x76E8FF)
                context.stroke(beam, with: .linearGradient(Gradient(colors: [
                    tint.opacity(band == 0 ? 0.7 : 0.35), tint.opacity(0.0)
                ]), startPoint: CGPoint(x: x, y: y), endPoint: CGPoint(x: x+23, y: y-length)), lineWidth: 2.2)
            }
        }
        land(0x295170, [(0,74),(68,98),(98,73),(122,88),(167,69),(211,96),(248,72),(292,89),(360,58),(360,150),(0,150)])
        land(0x9CCED5, [(132,84),(167,69),(197,87),(167,77),(159,82),(161,76)])
        land(0x0E2C49, [(0,67),(78,105),(162,125),(235,99),(305,106),(360,82),(360,150),(0,150)])
        for i in 0..<38 {
            let x = CGFloat(i*10)
            let h = CGFloat(i*13%28) + abs(x-180)*0.23
            pines(x: x, y: 151, height: h, hex: 0x061C35)
        }
    }

    func fuji() {
        sky([0xE696AB,0xFFCCBC,0xFFEBCB])
        circle(242,48,28,0xEC5D64)
        land(0xBB8099, [(0,81),(54,64),(89,81),(136,72),(196,86),(246,76),(311,62),(360,76),(360,150),(0,150)])
        land(0x475484, [(0,111),(117,70),(144,55),(168,29),(191,29),(221,60),(260,78),(360,111),(360,150),(0,150)])
        land(0x6C70A0, [(191,29),(221,60),(260,78),(320,101),(203,79),(181,58)])
        land(0xFFF1DF, [(128,64),(144,55),(168,29),(191,29),(221,60),(202,49),(207,58),(186,43),(178,54),(176,47),(151,66),(161,48)])
        sky([0xEBADC0,0x6779AB], to:150, from:99)
        glints(243,100,0xFFF0C1)
        land(0x3D315C, [(0,78),(71,89),(146,107),(0,120)])
        land(0x272449, [(360,66),(308,102),(204,122),(268,134),(287,150),(360,150)])
        for x in [CGFloat(86),118] { line(x,77,x,128,0x8D283E,4) }
        line(77,79,127,79,0xBD323D,5)
        line(80,88,124,88,0xBD323D,3)
        line(75,75,129,75,0x492342,3)
        line(69,73,76,75,0x492342,3)
        line(128,75,135,73,0x492342,3)
        land(0x282046, [(0,111),(74,125),(198,150),(0,150)])
        for i in 0..<37 {
            circle(CGFloat(280+i*37%90), CGFloat(76+i*17%23)-CGFloat(i*37%90)*0.42,
                   CGFloat(4+i%7), i%2 == 0 ? 0xAF426D : 0xE87592)
        }
    }

    func harbor() {
        sky([0x191550,0x7752BC,0xEE79A6,0xFFAD71])
        stars()
        circle(253,56,23,0xFFCA9A)
        for layer in 0...1 {
            for i in 0...22 {
                let x = CGFloat(i*17+layer*6)
                let y = CGFloat(47+layer*21+(i*37+layer*11)%37)
                let width = CGFloat(14+i%5)
                let shade = layer == 0 ? 0x443878 : 0x151F4E
                land(shade, [(x,y),(x+width,y),(x+width,116),(x,116)])
                for n in 0..<18 {
                    let row = y+5+CGFloat(n/3)*6
                    let column = x+3+CGFloat(n%3)*4
                    if (n+i*7)%5 < 2 { line(column,row,column+2,row, i%2 == 0 ? 0xFFBE80 : 0x71C5DF,2) }
                }
            }
        }
        for (x,h) in [(134,26),(196,36)] {
            let x = CGFloat(x), y = CGFloat(h)
            line(x,y-12,x,y,0x242354,2)
            line(x,y,x,115,0x1D2158,16)
            line(x+7,y,x+7,112,0xED6593,2)
            for i in 0..<12 { line(x-5,y+CGFloat(i*6+3),x+4,y+CGFloat(i*6+3),0x86CCEB,1) }
        }
        sky([0x8555A4,0x24286C,0x111D48],to:150,from:113)
        for i in 0..<40 {
            let x = CGFloat(i*9)
            let y = CGFloat(i*7%16+115)
            line(x,114,x,y, i%3 == 0 ? 0xFEAC74 : 0xBE7FE7,4,opacity:0.5)
        }
        glints(250,114,0xFFB47A)
    }

    func balloons() {
        sky([0x4586B7,0xFFB887,0xFFE499])
        circle(143,77,24,0xFFF1C5)
        land(0xD37E69, [(0,93),(65,70),(136,98),(213,85),(267,91),(360,58),(360,150),(0,150)])
        land(0xB65452, [(0,64),(77,83),(128,112),(216,99),(260,109),(330,91),(360,96),(360,150),(0,150)])
        land(0x723454, [(0,99),(63,110),(135,129),(245,114),(360,76),(360,150),(0,150)])
        land(0x3D2B51, [(0,111),(130,150),(0,150)])
        land(0x452542, [(360,108),(236,150),(360,150)])
        for (x,y,r,tint) in [(100,63,12,0xC53652),(279,78,8,0x08789A),(208,44,23,0xBF2754)] {
            let x = CGFloat(x), y = CGFloat(y), r = CGFloat(r)
            circle(x,y,r,tint)
            land(tint, [(x-r*0.9,y+r*0.42),(x+r*0.9,y+r*0.42),(x+r*0.22,y+r*1.24),(x-r*0.22,y+r*1.24)])
            for direction in [CGFloat(-1),1] {
                var stripe = Path()
                stripe.move(to: CGPoint(x:x,y:y-r))
                stripe.addCurve(to: CGPoint(x:x,y:y+1.24*r), control1: CGPoint(x:x+direction*r,y:y-r*0.6),
                                control2: CGPoint(x:x+direction*r*0.58,y:y+r))
                stripe.addQuadCurve(to: CGPoint(x:x,y:y-r),control: CGPoint(x:x+direction*r*0.38,y:y))
                context.fill(stripe, with: .color(color(0xFFE791)))
            }
            line(x,y+r*1.36,x,y+r*1.61,0x552748,r*0.34)
        }
    }

    func lighthouse() {
        sky([0x243864,0xAA678C,0xFFB491])
        circle(116,64,18,0xFFF3C6)
        land(0x5A6088, [(0,53),(51,66),(89,92),(180,96),(0,111)])
        sky([0x5589A5,0x274975,0x192F5F], to:150, from:93)
        glints(115,94,0xFFD295)
        land(0x243453, [(360,61),(273,82),(202,86),(182,112),(142,120),(120,150),(360,150)])
        land(0x15263F, [(360,94),(285,109),(235,124),(184,150),(360,150)])
        land(0xFFEFD5, [(224,42),(237,42),(243,87),(218,87)])
        land(0xC93E48, [(222,54),(239,54),(241,66),(221,66)])
        line(230,76,230,87,0x232345,6)
        line(219,44,242,44,0x25273F,4)
        line(231,30,231,43,0x282740,15)
        land(0x292841, [(218,31),(230,22),(243,31)])
        var beam = Path()
        beam.addLines([CGPoint(x:230,y:36),CGPoint(x:10,y:84),CGPoint(x:10,y:24)])
        context.fill(beam, with: .linearGradient(Gradient(colors:[.clear,color(0xFFF5AA).opacity(0.65)]),
                                                 startPoint:CGPoint(x:10,y:36),endPoint:CGPoint(x:230,y:36)))
        circle(230,37,5,0xFFF196)
        for i in 0..<9 { pines(x:278+CGFloat(i*11),y:95,height:CGFloat(27+i*13%29),hex:0x243453) }
    }

    func orbit() {
        sky([0x060F2D,0x261C57,0x693566],to:150)
        stars()
        circle(94,54,10,0x9996E9)
        circle(90,51,10,0x393071)
        var ctx = context
        ctx.translateBy(x:209,y:72)
        ctx.rotate(by:.degrees(-17))
        func rings(front: Bool) {
            for (radius, width, hex) in [(101,2,0xC0AAED),(93,8,0xD994B6),(83,6,0xFEC98F),(75,2,0xFFD8AF)] {
                var ring = Path()
                ring.addArc(center:.zero,radius:CGFloat(radius),startAngle:.degrees(0),
                            endAngle:.degrees(front ? 180 : -180),clockwise:!front)
                let arc = ring.applying(CGAffineTransform(scaleX:1,y:0.21))
                ctx.stroke(arc, with:.color(color(hex)), lineWidth:CGFloat(width)*0.65)
            }
        }
        rings(front:false)
        let planet = Path(ellipseIn:CGRect(x:-51,y:-51,width:102,height:102))
        ctx.fill(planet,with:.linearGradient(Gradient(colors:[0xFFE3A4,0xFFAE72,0xC65D81,0x562F6D].map(color)),
                                             startPoint:CGPoint(x:-10,y:-50),endPoint:CGPoint(x:10,y:52)))
        var bands = ctx
        bands.clip(to: planet)
        for y in [-32,-26,-13,7,24,33] {
            bands.stroke(Path(CGRect(x:-51,y:y,width:102,height:2)),with:.color(.white.opacity(0.12)))
        }
        rings(front:true)
        circle(304,103,6,0xFFCA9A)
    }

    func islands() {
        sky([0x046FA3,0x32C6D2,0xFFF19D])
        circle(151,53,24,0xFFFAD6)
        land(0x418E98, [(0,65),(92,88),(154,92),(213,64),(235,71),(270,36),(316,85),(360,81),(360,110),(0,110)])
        land(0x176B78, [(163,92),(215,76),(234,81),(270,36),(255,82),(295,93)])
        sky([0x0F9FAD,0x57E7CD,0x0A8CA7],to:150,from:94)
        glints(152,96,0xFFFDE1)
        land(0xFFF0B4, [(0,102),(75,119),(142,136),(275,150),(0,150)])
        land(0x074D58, [(0,92),(84,123),(0,121)])
        for (x,y) in [(72,49),(51,68)] {
            let x = CGFloat(x), y = CGFloat(y)
            line(x-21,125,x,y,0x074352,5)
            for i in 0...7 {
                let angle = CGFloat(i)*0.76
                let tip = CGPoint(x:x+34*cos(angle),y:y+19*sin(angle)+10)
                var leaf = Path()
                leaf.move(to:CGPoint(x:x,y:y))
                leaf.addQuadCurve(to:tip,control:CGPoint(x:tip.x,y:tip.y-21))
                leaf.addQuadCurve(to:CGPoint(x:x,y:y),control:CGPoint(x:tip.x,y:tip.y-9))
                context.fill(leaf,with:.color(color(0x064A54)))
            }
        }
        line(206,85,206,114,0x16576D,1.5)
        land(0xFFFAE8, [(204,85),(188,109),(204,109)])
        land(0xFF805C, [(208,93),(208,109),(218,109)])
        land(0x16576D, [(185,112),(220,112),(214,117),(191,117)])
    }

    func meadow() {
        sky([0x428ABF,0x9EE1E0,0xFFF3C3])
        for i in 0..<9 { circle(CGFloat(72+i*11),51,CGFloat(6+i*13%9),0xFFFFFF,opacity:0.7) }
        land(0x4F9386, [(0,83),(43,63),(94,78),(146,88),(239,67),(360,82),(360,150),(0,150)])
        land(0xACCA5A, [(0,67),(75,78),(177,99),(300,83),(360,98),(360,150),(0,150)])
        for (x,y,r) in [(140,66,19),(244,45,34),(190,61,25)] {
            let x = CGFloat(x), y = CGFloat(y), r = CGFloat(r)
            land(0xFAFAEC,[(x-1,y),(x+1,y),(x+2.5,110),(x-2.5,110)])
            for i in 0..<3 {
                let a = CGFloat(i)*2*CGFloat.pi/3 + 0.21
                let dx = cos(a), dy = sin(a)
                land(0xFFFFFF,[(x,y),(x+r*0.35*dx-3*dy,y+r*0.35*dy+3*dx),(x+r*dx,y+r*dy)])
            }
            circle(x,y,2,0x247083)
        }
        land(0x429966, [(0,113),(97,87),(205,107),(291,98),(360,77),(360,150),(0,150)])
        land(0xFAD151, [(0,98),(87,108),(225,143),(360,109),(360,150),(0,150)])
        land(0x186E59, [(0,133),(135,113),(203,120),(360,148),(360,150),(0,150)])
    }
}
