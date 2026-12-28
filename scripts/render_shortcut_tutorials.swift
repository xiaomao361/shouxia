// Render silent, annotated walkthroughs offscreen on macOS. See docs/SHORTCUT_TUTORIALS.md.
import AppKit

typealias F = CGFloat
precondition(CommandLine.arguments.count >= 2 && ["sms","notice"].contains(CommandLine.arguments[1]),
             "Expected sms or notice, optionally followed by sample times (seconds)")
let isSMS = CommandLine.arguments[1] == "sms"
let duration: F = isSMS ? 30 : 36
let fps = 25
let w = 720, h = 1280
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue |
                    CGBitmapInfo.byteOrder32Little.rawValue)!
ctx.translateBy(x: 0, y: F(h))
ctx.scaleBy(x: 1, y: -1)
let graphics = NSGraphicsContext(cgContext: ctx, flipped: true)
let icon = NSImage(contentsOfFile: "Shouxia/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png")!
let ink = 0x172F38, grey = 0x526571, mint = 0xADE3D1, teal = 0x126759
let pale = 0xE2F5EF, blue = 0x006BCC, ice = 0xE8F3FF, orange = 0xC45421
let white = 0xFFFFFF, line = 0xDBE3E7, muted = 0xF1F2F7
func color(_ rgb: Int, _ alpha: F = 1) -> NSColor {
    NSColor(srgbRed: F(rgb >> 16) / 255, green: F((rgb >> 8) & 255) / 255,
            blue: F(rgb & 255) / 255, alpha: alpha)
}
func smooth(_ x: F) -> F {
    let a = min(max(x, 0), 1)
    return a * a * (3 - 2 * a)
}
func layer(_ opacity: F = 1, dy: F = 0, scale: F = 1, draw: () -> Void) {
    guard opacity > 0 else { return }
    ctx.saveGState()
    ctx.translateBy(x: 360, y: 600 + dy)
    ctx.scaleBy(x: scale, y: scale)
    ctx.translateBy(x: -360, y: -600)
    if opacity < 1 { ctx.setAlpha(opacity); ctx.beginTransparencyLayer(auxiliaryInfo: nil) }
    draw()
    if opacity < 1 { ctx.endTransparencyLayer() }
    ctx.restoreGState()
}
func rect(_ x: F, _ y: F, _ width: F, _ height: F, _ r: F,
          _ fill: Int, _ alpha: F = 1, edge: Int? = nil, weight: F = 2) {
    let path = CGPath(roundedRect: CGRect(x: x, y: y, width: width, height: height),
                      cornerWidth: r, cornerHeight: r, transform: nil)
    ctx.addPath(path); ctx.setFillColor(color(fill, alpha).cgColor); ctx.fillPath()
    if let edge {
        ctx.addPath(path); ctx.setLineWidth(weight); ctx.setStrokeColor(color(edge).cgColor); ctx.strokePath()
    }
}
func stroke(_ pts: [(F, F)], _ rgb: Int, _ width: F = 4) {
    ctx.setStrokeColor(color(rgb).cgColor); ctx.setLineWidth(width)
    ctx.setLineJoin(.round); ctx.setLineCap(.round)
    ctx.addLines(between: pts.map { CGPoint(x: $0.0, y: $0.1) }); ctx.strokePath()
}
func shadow(_ draw: () -> Void) {
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -11), blur: 28, color: color(0x183D4C, 0.12).cgColor)
    draw()
    ctx.restoreGState()
}
// Text positions use the centre of the line. Keep type large even in the compact player.
func txt(_ value: String, _ x: F, _ y: F, _ size: F, _ rgb: Int = ink,
         _ weight: NSFont.Weight = .medium, center: Bool = false, maxWidth: F? = nil) {
    func string(_ pt: F) -> NSAttributedString {
        NSAttributedString(string: value, attributes: [
            .font: NSFont.systemFont(ofSize: pt, weight: weight), .foregroundColor: color(rgb)
        ])
    }
    var s = string(size)
    if let limit = maxWidth, s.size().width > limit { s = string(size * limit / s.size().width) }
    let bounds = s.size()
    let left = (x - (center ? bounds.width / 2 : 0)).rounded()
    precondition(left >= 0 && left + bounds.width <= 721, "Text overflow: \(value)")
    s.draw(at: CGPoint(x: left, y: (y - bounds.height / 2).rounded()))
}
func mid(_ s: String, _ x: F, _ y: F, _ size: F = 30, _ c: Int = ink, maxWidth: F = 530) {
    txt(s, x, y, size, c, .semibold, center: true, maxWidth: maxWidth)
}
func mark(_ x: F, _ y: F, _ size: F) {
    let frame = NSRect(x: x, y: y, width: size, height: size)
    ctx.saveGState()
    NSBezierPath(roundedRect: frame, xRadius: size * 0.23, yRadius: size * 0.23).addClip()
    icon.draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    ctx.restoreGState()
}
func check(_ x: F, _ y: F, _ c: Int = white) {
    stroke([(x-10, y), (x-3, y+7), (x+11, y-8)], c, 4)
}
func arrow(_ x: F, _ y: F, _ open: Bool = false) {
    rect(x-21, y-21, 42, 42, 21, white, edge: blue, weight: 3)
    if open { stroke([(x-9,y-4),(x,y+5),(x+9,y-4)], blue) }
    else { stroke([(x-4,y-9),(x+5,y),(x-4,y+9)], blue) }
}
func tap(_ x: F, _ y: F, _ t: F, hold: F = 0) {
    guard t >= -0.82 && t < 0.45 + hold else { return }
    let p = smooth((t + 0.82) / 0.6)
    let q = smooth((t - hold) / 0.45)
    let r = 52 - 16 * p + 20 * q
    layer(smooth((t + 0.82) / 0.2) * (1 - q)) {
        rect(x-r,y-r,r*2,r*2,r,0xFFB070,0.08,edge:white,weight:9)
        rect(x-r,y-r,r*2,r*2,r,orange,0,edge:orange,weight:5)
    }
}
func toggle(_ y: F, _ on: F) {
    rect(502, y-25, 88, 50, 25, 0xC8CFD6)
    rect(502, y-25, 88, 50, 25, 0x28B765, on)
    rect(506 + on*38, y-21, 42, 42, 21, white)
}
func panel(_ title: String, _ y: F = 315, _ height: F = 560, _ fill: Int = muted) {
    shadow { rect(46, y, 628, height, 44, fill) }
    rect(46, y, 628, height, 44, fill, 0, edge: white, weight: 3)
    mid(title, 360, y + 60, 32)
}
func button(_ label: String, _ y: F, system: Bool = false) {
    rect(99,y-45,522,90,45,system ? blue : mint)
    mid(label,360,y,34,system ? white : ink)
}
func demoLink(_ y: F) {
    rect(462,y-18,36,36,18,teal)
    stroke([(476,y-7),(476,y+7),(486,y),(476,y-7)],white,3)
    txt("视频演示",509,y,27,teal,.semibold)
}
func chip(_ name: String, _ x: F, _ y: F, _ width: F) {
    rect(x,y-26,width,52,15,ice)
    mid(name,x+width/2,y,31,blue)
}
func parcel(_ x: F, _ y: F, _ c: Int) {
    stroke([(x-20,y-10),(x,y-21),(x+20,y-10),(x+20,y+12),(x,y+23),(x-20,y+12),(x-20,y-10),
            (x,y+1),(x+20,y-10)], c, 3.5)
    stroke([(x,y+1),(x,y+23)], c, 3.5)
    stroke([(x-10,y-15),(x+10,y-5),(x+10,y+4)], c, 3.5)
}
func tile(_ sms: Bool, _ y: F) {
    rect(100,y,520,184,30,0x0B887A)
    parcel(151,y+51,white)
    stroke([(568,y+33),(568,y+65),(594,y+49),(568,y+33)],white)
    txt(sms ? "收下短信自动收码（多关键词）" : "取件提醒",135,y+131,34,white,.bold,maxWidth:450)
}
func highlight(_ x: F, _ y: F, _ width: F, _ height: F, _ t: F) {
    layer(smooth(t/0.32)) {
        rect(x,y,width,height,18,orange,0.035,edge:orange,weight:3)
    }
}
func caption(_ a: String, _ b: String) {
    rect(49,981,8,43,4,orange)
    txt(a,78,1002,39,ink,.bold,maxWidth:601)
    txt(b,49,1083,31,grey,.medium,maxWidth:626)
}
func scene(_ t: F, _ start: F, _ end: F, _ title: String, _ draw: (F) -> Void) {
    guard t >= start && t < end+0.2 else { return }
    let p = start == 0 ? 1 : smooth((t-start)/0.2)
    let q = end == duration ? 0 : smooth((t-end)/0.2)
    layer(p*(1-q),dy: 20*(1-p)-12*q) {
        txt(title,46,187,53,ink,.bold,maxWidth:630)
        draw(t-start)
    }
}
func background(_ t: F) {
    let gradient = CGGradient(colorsSpace: space, colors: [
        color(0xE1F5F2).cgColor, color(0xF6FAF9).cgColor, color(0xFFF6EB).cgColor
    ] as CFArray, locations: [0,0.54,1])!
    ctx.drawLinearGradient(gradient,start:.zero,end:CGPoint(x:120,y:h),options:[.drawsAfterEndLocation])
    mark(46,47,56)
    txt(isSMS ? "收下  /  短信自动收码" : "收下  /  通知自动收码",120,75,28,teal,.semibold)
    rect(461,50,213,50,25,white,0.85)
    mid("iOS 27 · 操作示意",567,75,23,teal)
    let breaks: [F] = isSMS ? [0,5.8,12.5,21.5,26.8,30] : [0,8.2,12.6,18.4,26.5,32,36]
    let count = breaks.count - 1
    let step = 640 / F(count)
    for i in 0..<count {
        let x = 46 + F(i)*step, length = step-12
        let fraction = min(max(0,(t-breaks[i])/(breaks[i+1]-breaks[i])),1)
        rect(x,252,length,8,4,0xCADFDE)
        if fraction > 0 { rect(x,252,max(8,length*fraction),8,4,teal) }
    }
    let labels = isSMS ? ["添加模板","选择关键词","启用条件","锁屏运行","核对结果"] :
        ["添加指令","编辑指令","添加来源","启用条件","锁屏运行","核对结果"]
    let idx = breaks.filter { t >= $0 }.count-1
    rect(46,1170,628,2,1,0xE8DDD0)
    txt(String(format:"%02d  /  %02d",idx+1,count),46,1213,24,teal,.bold)
    txt(labels[idx],180,1213,25,teal,.semibold)
    rect(478,1204,19,19,9.5,orange,0.1,edge:orange,weight:3)
    txt("跟着橙圈点按",510,1213,24,grey)
}

func message(_ word: String, _ y: F, expanded: Bool = false, active: Bool = false) {
    rect(76,y,568,176,26,white)
    rect(105,y+39,34,27,13,0x2DBD6D)
    stroke([(115,y+61),(110,y+69),(122,y+62)],0x2DBD6D,3)
    txt("我收到符合以下条件的信息时",155,y+52,28,ink,.semibold,maxWidth:384)
    arrow(580,y+52,expanded)
    rect(98,y+95,522,2,1,line)
    chip("信息",103,y+135,87)
    txt("包含",204,y+135,30)
    chip(word,278,y+135,91)
    if active { mid("已开启",555,y+135,25,teal) }
}
func trigger(_ second: Bool, open: Bool = false) {
    rect(76,436,568,288,30,white)
    rect(100,458,520,53,19,muted)
    txt("自动化已关闭",124,484,26,grey)
    txt("我收到来自",105,565,32,ink,.semibold)
    chip("京东",276,565,95)
    if second { chip("拼多多",381,565,124) }
    let x: F = second ? 543 : 410
    rect(x-26,539,52,52,18,ice)
    stroke([(x-13,565),(x+13,565)],blue,4)
    stroke([(x,552),(x,578)],blue,4)
    txt("的通知时",105,653,32,ink,.semibold)
    arrow(273,653,open)
}
func options(_ t: F, word: String? = nil, quick: Bool = false) {
    let first: F = quick ? 0.75 : 1.5, second: F = quick ? 1.96 : 3.55
    let enabled = smooth((t-first)/0.28)
    panel(word == nil ? "取件提醒" : "收下短信自动收码（多关键词）")
    rect(76,427,568,401,32,white)
    if let word {
        chip("信息",105,495,89)
        txt("包含",209,495,31)
        chip(word,285,495,97)
    } else {
        chip("京东",105,495,97)
        chip("拼多多",212,495,120)
        txt("的通知时",347,495,31)
    }
    arrow(579,495,true)
    for y in [560,686] { rect(105,F(y),509,2,1,line) }
    txt("自动化",114,623,35)
    toggle(623,enabled)
    txt("运行前确认",114,752,35)
    toggle(752,1-smooth((t-second)/0.28))
    if !quick || t < 1.13 { tap(546,623,t-first) }
    if !quick || t >= 1.13 { tap(546,752,t-second) }
    if quick { caption("也可以同时启用多个词","对「包裹」重复这两步，按需开启即可。") }
    else if t < 2.35 { caption("打开「自动化」","添加后看到「自动化已关闭」，就在这里开启。") }
    else { caption("如有「运行前确认」，请关闭","这样收到消息时就不用再手动确认。") }
}
func privacy(_ t: F) {
    if t < 1.65 {
        panel("快捷指令编辑器",340,506)
        rect(81,457,558,176,30,white)
        txt("自动化",119,545,34)
        toggle(545,1)
        rect(80,694,560,113,56,white)
        // Draw the info button and the adjacent toolbar controls without system image assets.
        stroke([(165,735),(146,750),(165,765)],grey)
        stroke([(149,750),(186,750)],grey)
        rect(334,724,52,52,26,white,edge:ink,weight:4)
        mid("i",360,750,36)
        stroke([(537,734),(537,766),(562,750),(537,734)],ink)
        tap(360,750,t-1.18)
        caption("点编辑器底部的 ⓘ","如果希望锁屏时也能收码，再做这一步。")
    } else {
        let u = t - 1.65
        layer(smooth(u/0.19),dy:65*(1-smooth(u/0.3))) {
            panel("快捷指令设置",355,484)
            rect(88,480,544,90,30,0xE0E3EA)
            let chosen = smooth((u-1)/0.26)
            rect(95+173*chosen,487,181,76,24,white)
            for (i,s) in ["详细信息","隐私","设置"].enumerated() {
                mid(s,185+F(i)*175,525,29)
            }
            tap(360,525,u-1)
            layer(chosen,dy:12*(1-chosen)) {
                rect(88,627,544,144,30,white)
                txt("锁定时允许运行",120,700,33)
                toggle(700,smooth((u-2.5)/0.3))
                tap(546,700,u-2.5)
            }
        }
        caption("选「隐私」，允许锁屏运行","打开「锁定时允许运行」，然后返回。")
    }
}
func results(_ t: F) {
    panel("收码示例",332,533,0xF0F9F6)
    let rows = isSMS ? [("短信","取件码  26-3015")] :
        [("京东","取件码  26-3015"),("拼多多","取件码  18-4072")]
    for (i,row) in rows.enumerated() {
        let p = smooth((t-0.16-F(i)*0.97)/0.42)
        let y: F = isSMS ? 468 : 449+F(i)*153
        layer(p,dy:35*(1-p)) {
            rect(81,y,558,128,26,white)
            txt(row.0,108,y+64,31,teal,.semibold)
            txt(row.1,243,y+64,32,ink,.bold)
            rect(563,y+43,42,42,21,teal)
            check(584,y+64)
        }
    }
    let y: F = isSMS ? 715 : 797
    mark(146,y-30,60)
    txt("在收下的待取列表核对",223,y,30,ink,.semibold)
    if isSMS { caption("等下一条取件短信","短信要含已开启的关键词和明确的取件码。") }
    else { caption("等两个 App 分别发来取件码","请允许两个 App 发送通知，并检查待取列表。") }
}

func sms(_ t: F) {
    scene(t,0,3,"添加多关键词模板") { u in
        panel("短信自动收码",346,485,white)
        txt("1. 添加快捷指令",103,511,34,ink,.bold)
        demoLink(511)
        button("从 iCloud 添加",625)
        txt("打不开？用备用文件",107,749,29,teal)
        tap(511,625,u-2.4)
        caption("在收下点「从 iCloud 添加」","如果已能自动收码，无需重新设置。")
    }
    scene(t,3,5.8,"确认添加快捷指令") { u in
        panel("快捷指令")
        tile(true,460)
        button("添加快捷指令",757,system:true)
        tap(537,757,u-2.17)
        caption("确认名称里有「多关键词」","更换模板前，请先停用原来的短信自动化。")
    }
    scene(t,5.8,8.5,"回到收下，设置关键词") { u in
        panel("短信自动收码",349,494,white)
        txt("2. 开启关键词",105,513,36,ink,.bold)
        txt("在快捷指令里开启需要的词。",105,595,31,grey)
        rect(99,685,522,90,45,white,edge:line)
        mid("去设置关键词",360,730,34)
        tap(526,730,u-2.15)
        caption("点「去设置关键词」","模板已内置 8 个条件，无需手动新建。")
    }
    scene(t,8.5,12.5,"先找到「取件」") { u in
        panel("收下短信自动收码（多关键词）")
        message("取件",436,expanded:u>3.35)
        message("包裹",644)
        highlight(94,534,287,73,u-0.38)
        tap(580,488,u-3.35)
        caption("点条件末尾的蓝色圆圈箭头","看清下方的关键词，再展开对应的条件。")
    }
    scene(t,12.5,17.5,"开启「取件」条件") { u in options(u,word:"取件") }
    scene(t,17.5,21.5,"再选一个词，比如「包裹」") { u in
        if u < 1.52 {
            panel("收下短信自动收码（多关键词）")
            message("取件",436,active:true)
            message("包裹",644,expanded:u>1.15)
            tap(580,696,u-1.15)
            caption("展开「包裹」对应的条件","每个关键词都可以单独开启。")
        } else { options(u-1.52,word:"包裹",quick:true) }
    }
    scene(t,21.5,26.8,"锁屏时也能收码") { u in privacy(u) }
    scene(t,26.8,30,"收到短信后，核对取件码") { u in results(u) }
}

func apps(_ t: F, second: Bool) {
    let u = t - (second ? 1.47 : 1.33)
    panel(second ? "选择其他 App" : "选择通知来源",330,526)
    for (i,name) in ["京东","拼多多"].enumerated() {
        let y = 505+F(i)*114
        let selected = second && i == 0 ? 1 : (i == (second ? 1 : 0) ? smooth(u/0.2) : 0)
        rect(86,y-50,548,100,24,white)
        txt(name,122,y,34,ink,.semibold)
        rect(543,y-22,44,44,22,white,edge:line,weight:3)
        layer(selected) {
            rect(543,y-22,44,44,22,blue)
            check(565,y)
        }
    }
    tap(565,second ? 619 : 505,u)
    if second {
        mid("保留京东，再选拼多多",360,765,30,teal)
    } else {
        button("添加快捷指令",755,system:true)
        tap(524,755,t-2.82)
    }
}
func notification(_ t: F) {
    scene(t,0,4.8,"一条指令，多个 App") { u in
        if u < 1.9 {
            panel("通知自动收码",369,448,white)
            txt("取个名字，选择要接收通知的 App。",99,550,30,grey,maxWidth:530)
            rect(92,638,339,90,45,mint)
            mid("＋ 添加快捷指令",240,683,30)
            demoLink(683)
            tap(389,683,u-1.45)
            caption("在收下点「添加快捷指令」","以京东和拼多多为例，整条指令只添加一次。")
        } else {
            layer(smooth((u-1.9)/0.22),dy:75*(1-smooth((u-1.9)/0.28))) {
                panel("添加通知自动收码",337,523,white)
                txt("快捷指令名称",102,503,30)
                rect(98,549,524,102,23,muted)
                let n = min(4,max(0,Int((u-2.19)*5)))
                txt(String("取件提醒".prefix(n)),125,600,36)
                rect(128+F(n)*36,576,3,48,1,teal)
                button("继续添加",754)
                tap(506,754,u-4.22)
            }
            caption("取个名字，点「继续添加」","记住这个名字，稍后在「快捷指令」里找它。")
        }
    }
    scene(t,4.8,8.2,"先选第一个 App") { u in
        apps(u,second:false)
        caption("在系统导入页选择京东并添加","你可以换成任何常用的取件 App。")
    }
    scene(t,8.2,12.6,"编辑刚添加的指令") { u in
        panel("所有快捷指令")
        layer(1,scale:1-0.035*smooth((u-1)/0.2)+0.035*smooth((u-1.8)/0.23)) {
            tile(false,459)
        }
        tap(355,551,u-1.15,hold:0.72)
        let p = smooth((u-1.84)/0.28)
        layer(p,dy:-26*(1-p)) {
            shadow { rect(100,666,401,109,28,white) }
            txt("编辑",140,720,34,ink,.semibold)
            stroke([(424,725),(444,705),(452,713),(432,733),(421,736),(424,725)],ink,3)
            tap(260,720,u-3.76)
        }
        caption("长按「取件提醒」，点「编辑」","在系统「快捷指令」里操作。")
    }
    scene(t,12.6,18.4,"把第二个 App 加进来") { u in
        if u < 2.6 {
            panel("取件提醒")
            trigger(false)
            layer(1-smooth((u-1.18)/0.23)) { highlight(373,526,74,78,u-0.3) }
            tap(410,565,u-2.08)
            caption("点 App 名旁边的「＋」","已有指令可以直接加来源，无需再导入。")
        } else {
            layer(smooth((u-2.6)/0.22),dy:65*(1-smooth((u-2.6)/0.35))) { apps(u-2.6,second:true) }
            caption("再选拼多多，保留原来的京东","同一个 App 只需配置一次。")
        }
    }
    scene(t,18.4,21.5,"两个 App 共用一个条件") { u in
        panel("取件提醒")
        trigger(true,open:u>2.55)
        layer(1-smooth((u-1.62)/0.23)) { highlight(234,616,78,74,u-0.65) }
        tap(273,653,u-2.55)
        caption("点「通知时」旁的蓝色圆圈箭头","加好来源后，还要打开自动化。")
    }
    scene(t,21.5,26.5,"让通知自动触发收码") { u in options(u) }
    scene(t,26.5,32,"锁屏时也能收码") { u in privacy(u) }
    scene(t,32,36,"回到收下，核对两个来源") { u in results(u) }
}

let sampleTimes = CommandLine.arguments.dropFirst(2).compactMap { Double($0) }
let frames = sampleTimes.isEmpty ? (0..<Int(duration)*fps).map { F($0)/F(fps) } : sampleTimes.map { F($0) }
for time in frames {
    autoreleasepool {
        NSGraphicsContext.current = graphics
        background(time)
        if isSMS { sms(time) } else { notification(time) }
        ctx.flush()
        FileHandle.standardOutput.write(Data(bytesNoCopy:ctx.data!,count:w*h*4,deallocator:.none))
    }
}
