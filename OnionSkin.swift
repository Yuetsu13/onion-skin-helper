import Cocoa

let supported: Set<String> = ["jpg", "jpeg", "png", "tif", "tiff", "heic", "bmp"]
func latestImage(_ folder: URL) -> URL? {
    let keys: [URLResourceKey] = [.contentModificationDateKey, .isRegularFileKey]
    let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
    return files.filter { supported.contains($0.pathExtension.lowercased()) && ((try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true) }.sorted {
        let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        return a == b ? $0.lastPathComponent > $1.lastPathComponent : a > b
    }.first
}
func fingerprint(_ url: URL) -> String {
    let a = try? FileManager.default.attributesOfItem(atPath: url.path)
    return "\(url.path)|\(a?[.size] ?? 0)|\(a?[.modificationDate] ?? "")"
}
func decodedImage(_ url: URL) -> NSImage? {
    guard let data = try? Data(contentsOf: url), let rep = NSBitmapImageRep(data: data), rep.pixelsWide > 0 else { return nil }
    let image = NSImage(size: NSSize(width: rep.pixelsWide, height: rep.pixelsHigh))
    image.addRepresentation(rep)
    return image
}
final class App: NSObject, NSApplicationDelegate {
    var controls: NSWindow!
    var preview: NSWindow!
    let picture = NSImageView()
    let status = NSTextField(wrappingLabelWithString: "请选择 EOS Utility 保存照片的文件夹。")
    let folderLabel = NSTextField(wrappingLabelWithString: "尚未选择文件夹")
    let percentage = NSTextField(labelWithString: "50%")
    var folder: URL?
    var candidate = ""
    var loaded = ""
    var automatic = true
    var timer: Timer?
    var trackingTimer: Timer?
    let detector = PhotoDetector()
    var following = UserDefaults.standard.bool(forKey: "following")
    var calibration: [Double]? = UserDefaults.standard.array(forKey: "calibration") as? [Double]
    let trackingStatus = NSTextField(wrappingLabelWithString: "照片长宽比自动锁定。开启跟随可对齐 EOS 实时取景。")
    let permissionStatus = NSTextField(wrappingLabelWithString: "正在检查权限…")
    let captureButton = NSButton(title: "允许读取 EOS 画面…", target: nil, action: nil)
    let followButton = NSButton(checkboxWithTitle: "自动对齐并跟随 EOS 实时取景", target: nil, action: nil)
    func applicationDidFinishLaunching(_ notification: Notification) {
        if let url = Bundle.main.url(forResource: "OnionIcon", withExtension: "png"), let icon = NSImage(contentsOf: url) {
            NSApp.applicationIconImage = icon
        }
        let menu = NSMenu()
        let root = NSMenuItem(); menu.addItem(root)
        let appMenu = NSMenu(); root.submenu = appMenu
        appMenu.addItem(withTitle: "退出洋葱皮助手", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        NSApp.mainMenu = menu
        controls = NSWindow(contentRect: NSRect(x: 80, y: 120, width: 430, height: 590), styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        controls.title = "洋葱皮助手 · 控制台"
        controls.isReleasedWhenClosed = false
        let stack = NSStackView(); stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        controls.contentView!.addSubview(stack)
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: controls.contentView!.leadingAnchor, constant: 20), stack.trailingAnchor.constraint(equalTo: controls.contentView!.trailingAnchor, constant: -20), stack.topAnchor.constraint(equalTo: controls.contentView!.topAnchor, constant: 20)])
        func button(_ title: String, _ selector: Selector) -> NSButton { let b = NSButton(title: title, target: self, action: selector); return b }
        stack.addArrangedSubview(button("选择照片文件夹…", #selector(choose)))
        folderLabel.lineBreakMode = .byTruncatingMiddle; stack.addArrangedSubview(folderLabel)
        let row = NSStackView(); row.spacing = 10
        row.addArrangedSubview(NSTextField(labelWithString: "图片透明度"))
        let slider = NSSlider(value: 0.5, minValue: 0.05, maxValue: 1, target: self, action: #selector(opacity(_:)))
        slider.widthAnchor.constraint(equalToConstant: 210).isActive = true
        row.addArrangedSubview(slider); row.addArrangedSubview(percentage); stack.addArrangedSubview(row)
        for (title, action, on) in [("自动刷新（每秒检查）", #selector(autoChanged(_:)), true), ("参考图始终置顶", #selector(topChanged(_:)), true), ("鼠标穿透参考图（可操作下方 EOS 窗口）", #selector(passChanged(_:)), false)] {
            let b = NSButton(checkboxWithTitle: title, target: self, action: action); b.state = on ? .on : .off; stack.addArrangedSubview(b)
        }
        let actions = NSStackView(); actions.spacing = 10
        actions.addArrangedSubview(button("立即刷新", #selector(refresh)))
        actions.addArrangedSubview(button("显示参考图", #selector(showPreview)))
        stack.addArrangedSubview(actions)
        followButton.state = following ? .on : .off; followButton.target = self; followButton.action = #selector(followChanged(_:)); stack.addArrangedSubview(followButton)
        let calibrationRow = NSStackView(); calibrationRow.spacing = 10
        calibrationRow.addArrangedSubview(button("保存当前位置为校准", #selector(calibrate)))
        calibrationRow.addArrangedSubview(button("恢复自动识别", #selector(resetCalibration)))
        stack.addArrangedSubview(calibrationRow)
        captureButton.target = self; captureButton.action = #selector(allowCapture)
        stack.addArrangedSubview(captureButton)
        permissionStatus.font = .systemFont(ofSize: 12)
        stack.addArrangedSubview(permissionStatus)
        trackingStatus.font = .systemFont(ofSize: 12); stack.addArrangedSubview(trackingStatus)
        status.font = .systemFont(ofSize: 12); stack.addArrangedSubview(status)
        let hint = NSTextField(wrappingLabelWithString: "拖动参考图窗口标题栏来移动；拖动窗口边缘来缩放。\n可覆盖在 EOS 实时取景上，也可放在旁边对照。")
        hint.font = .systemFont(ofSize: 11); hint.textColor = .secondaryLabelColor; stack.addArrangedSubview(hint)
        preview = NSWindow(contentRect: NSRect(x: 540, y: 180, width: 720, height: 480), styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        preview.title = "上一帧参考 · 请先选择文件夹"
        preview.isReleasedWhenClosed = false; preview.isOpaque = false; preview.backgroundColor = .clear; preview.hasShadow = false; preview.level = .floating
        preview.contentMinSize = NSSize(width: 60, height: 60)
        preview.contentAspectRatio = NSSize(width: 3, height: 2)
        picture.imageScaling = .scaleProportionallyUpOrDown; picture.alphaValue = 0.5
        preview.contentView = picture
        controls.makeKeyAndOrderFront(nil); preview.orderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in if self?.automatic == true { self?.scan() } }
        trackingTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { [weak self] _ in self?.updatePermissionStatus(); self?.trackEOS() }
        if let path = UserDefaults.standard.string(forKey: "folder") { setFolder(URL(fileURLWithPath: path)) }
    }
    @objc func choose() {
        let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false; p.allowsMultipleSelection = false; p.prompt = "选择此文件夹"
        if p.runModal() == .OK, let url = p.url { setFolder(url) }
    }
    func setFolder(_ url: URL) { folder = url; folderLabel.stringValue = url.path; candidate = ""; loaded = ""; picture.image = nil; UserDefaults.standard.set(url.path, forKey: "folder"); scan(force: true) }
    func scan(force: Bool = false) {
        guard let folder else { return }
        guard FileManager.default.isReadableFile(atPath: folder.path) else { status.stringValue = "无法读取文件夹，请重新选择或检查访问权限。"; return }
        guard let url = latestImage(folder) else { status.stringValue = "文件夹中尚无支持的图片；等待 JPG、PNG、TIFF、HEIC 或 BMP。"; return }
        let stamp = fingerprint(url)
        if !force && stamp == loaded { return }
        if !force && stamp != candidate { candidate = stamp; status.stringValue = "检测到新照片，等待写入完成…"; return }
        guard let image = decodedImage(url), fingerprint(url) == stamp else { status.stringValue = "照片尚未写完或无法解码，将继续重试。"; return }
        picture.image = image; loaded = stamp; candidate = stamp
        detector.reset(); lockAspect(); trackEOS()
        preview.title = "上一帧参考 · \(url.lastPathComponent)"
        status.stringValue = "已显示：\(url.lastPathComponent)\n按文件修改时间选择最新图片（不含子文件夹）。"
    }
    @objc func opacity(_ sender: NSSlider) { picture.alphaValue = sender.doubleValue; percentage.stringValue = "\(Int(sender.doubleValue * 100))%" }
    @objc func autoChanged(_ sender: NSButton) { automatic = sender.state == .on; if automatic { scan() } }
    @objc func topChanged(_ sender: NSButton) { preview.level = sender.state == .on ? .floating : .normal }
    @objc func passChanged(_ sender: NSButton) { preview.ignoresMouseEvents = sender.state == .on }
    @objc func refresh() { scan(force: true) }
    @objc func showPreview() { preview.orderFront(nil) }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
import Cocoa
import ApplicationServices

func fitRect(_ region: CGRect, ratio: CGFloat) -> CGRect {
    let w = min(region.width, region.height * ratio)
    let h = w / ratio
    return CGRect(x: region.midX-w/2, y: region.midY-h/2, width:w, height:h)
}
func axValue(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success ? value : nil
}
func axRect(_ element: AXUIElement) -> CGRect? {
    guard let p = axValue(element,kAXPositionAttribute), let s = axValue(element,kAXSizeAttribute), CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
    var point = CGPoint.zero; var size = CGSize.zero
    guard AXValueGetValue(p as! AXValue,.cgPoint,&point), AXValueGetValue(s as! AXValue,.cgSize,&size) else { return nil }
    return CGRect(origin:point,size:size)
}
struct EOSTarget {
    var window: CGRect
    var image: CGRect?
}
func eosTarget() -> EOSTarget? {
    guard let running = NSRunningApplication.runningApplications(withBundleIdentifier:"com.canon.EOS-Utility-3").first else { return nil }
    let root = AXUIElementCreateApplication(running.processIdentifier)
    AXUIElementSetMessagingTimeout(root, 0.2)
    guard let windows = axValue(root,kAXWindowsAttribute) as? [AXUIElement] else { return nil }
    for window in windows {
        let title = axValue(window,kAXTitleAttribute) as? String ?? ""
        guard title.contains("ライブビュー") || title.lowercased().contains("live view") else { continue }
        if (axValue(window,kAXMinimizedAttribute) as? Bool) == true { continue }
        guard let frame = axRect(window) else { continue }
        var images: [CGRect] = []
        var count = 0
        func visit(_ element: AXUIElement, depth: Int) {
            count += 1
            guard count < 300, depth < 10 else { return }
            let role = axValue(element,kAXRoleAttribute) as? String ?? ""
            if role == kAXImageRole, let rect = axRect(element), rect.width > 180, rect.height > 180, frame.contains(rect) { images.append(rect) }
            for child in axValue(element,kAXChildrenAttribute) as? [AXUIElement] ?? [] { visit(child,depth:depth+1) }
        }
        visit(window,depth:0)
        return EOSTarget(window:frame,image:images.max { $0.width*$0.height < $1.width*$1.height })
    }
    return nil
}
func cocoaRect(_ rect: CGRect) -> CGRect {
    let top = NSScreen.screens.first?.frame.maxY ?? 0
    return CGRect(x:rect.minX,y:top-rect.maxY,width:rect.width,height:rect.height)
}
extension App {
    func updatePermissionStatus() {
        let ax = AXIsProcessTrusted(), capture = CGPreflightScreenCaptureAccess()
        permissionStatus.stringValue = "辅助功能：" + (ax ? "已授权" : "未授权") + " · 屏幕读取：" + (capture ? "已授权" : "未授权")
        captureButton.title = capture ? "屏幕读取已授权" : "允许读取 EOS 画面…"
        captureButton.isEnabled = !capture
    }
    @objc func followChanged(_ sender: NSButton) {
        following = sender.state == .on
        UserDefaults.standard.set(following, forKey: "following")
        detector.reset()
        if following && !AXIsProcessTrusted() {
            trackingStatus.stringValue = "请在系统设置 → 隐私与安全性 → 辅助功能，允许洋葱皮助手。授权后会自动开始跟随。"
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String:true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        }
        if !following { trackingStatus.stringValue = "已暂停跟随，可拖动参考图调整位置及大小。" }
        trackEOS()
    }
    @objc func calibrate() {
        guard AXIsProcessTrusted(), let target = eosTarget() else { trackingStatus.stringValue = "请先允许辅助功能，并打开 EOS 实时取景窗口。"; return }
        let content = preview.contentRect(forFrameRect:preview.frame)
        let rect = cocoaRect(content)
        guard target.window.contains(rect), rect.width > 50, rect.height > 50 else { trackingStatus.stringValue = "请先将参考图的图片区域放在 EOS 窗口内，再保存校准。"; return }
        calibration = [rect.minX-target.window.minX, rect.minY-target.window.minY, target.window.maxX-rect.maxX, target.window.maxY-rect.maxY]
        UserDefaults.standard.set(calibration,forKey:"calibration")
        following = true; followButton.state = .on; trackEOS()
    }
    @objc func allowCapture() {
        if !CGPreflightScreenCaptureAccess() { _ = CGRequestScreenCaptureAccess() }
        detector.reset(); trackEOS()
    }
    @objc func resetCalibration() { detector.reset(); calibration = nil; UserDefaults.standard.removeObject(forKey:"calibration"); trackEOS() }
    func lockAspect() {
        guard let size = picture.image?.size, size.width > 0, size.height > 0 else { return }
        preview.contentAspectRatio = size
        let old = preview.contentRect(forFrameRect:preview.frame)
        let new = fitRect(old,ratio:size.width/size.height)
        preview.setFrame(preview.frameRect(forContentRect:new),display:true)
    }
    func trackEOS() {
        guard following else { return }
        guard AXIsProcessTrusted() else { trackingStatus.stringValue = "等待辅助功能权限；可先手动对齐，照片比例已锁定。"; return }
        guard let target = eosTarget() else { detector.reset(); trackingStatus.stringValue = "等待 EOS 实时取景窗口（请确保没有最小化）。"; preview.orderOut(nil); return }
        guard let size = picture.image?.size else { trackingStatus.stringValue = "已找到 EOS，请先选择照片文件夹。"; return }
        let region: CGRect
        let method: String
        if let c = calibration, c.count == 4 {
            region = CGRect(x:target.window.minX+c[0],y:target.window.minY+c[1],width:target.window.width-c[0]-c[2],height:target.window.height-c[1]-c[3])
            method = "按已保存的校准跟随"
        } else {
            detector.update(target:target,ratio:size.width/size.height)
            guard let match=detector.match, abs(match.windowSize.width-target.window.width)<2, abs(match.windowSize.height-target.window.height)<2 else {
                trackingStatus.stringValue=detector.message
                return
            }
            region=match.local.offsetBy(dx:target.window.minX,dy:target.window.minY)
            method=detector.message
        }
        guard region.width > 50, region.height > 50 else { trackingStatus.stringValue = "EOS 窗口太小，请放大窗口或重新校准。"; return }
        let fitted = fitRect(region,ratio:size.width/size.height)
        let frame = preview.frameRect(forContentRect:cocoaRect(fitted))
        if !NSEqualRects(frame,preview.frame) { preview.setFrame(frame,display:true) }
        preview.orderFront(nil)
        trackingStatus.stringValue = "\(method)\n识别尺寸：\(Int(fitted.width)) × \(Int(fitted.height))；连续两次确认后更新。"
    }
}

import Cocoa
import ScreenCaptureKit

// Detect a large rectangular photo surrounded by the neutral gray EOS canvas.
// Ambiguous scenes are deliberately rejected rather than guessed.
func detectPhoto(_ rgba: [UInt8], width w: Int, height h: Int, ratio: Double) -> CGRect? {
    guard w > 100, h > 100, rgba.count == w*h*4, ratio > 0 else { return nil }
    var histogram = [Int](repeating:0,count:256)
    for y in stride(from:h/20,to:h*9/10,by:3) {
        for x in stride(from:w/50,to:w*4/5,by:3) {
            let i = (y*w+x)*4; let r=Int(rgba[i]),g=Int(rgba[i+1]),b=Int(rgba[i+2])
            if max(r,g,b)-min(r,g,b) <= 3 && r > 45 && r < 220 { histogram[r] += 1 }
        }
    }
    guard let gray = histogram.indices.max(by:{histogram[$0]<histogram[$1]}), histogram[gray] > w*h/500 else { return nil }
    func isGray(_ x: Int,_ y: Int) -> Bool {
        let i=(y*w+x)*4
        return abs(Int(rgba[i])-gray)<=7 && abs(Int(rgba[i+1])-gray)<=7 && abs(Int(rgba[i+2])-gray)<=7
    }
    var visited = [Bool](repeating:false,count:w*h)
    var candidates:[CGRect] = []
    for sy in 2..<(h-2) { for sx in 2..<(w-2) {
        let start=sy*w+sx
        if visited[start] || isGray(sx,sy) { continue }
        var queue=[start]; visited[start]=true; var head=0
        var x0=sx,x1=sx,y0=sy,y1=sy
        while head < queue.count {
            let pos=queue[head]; head+=1; let x=pos%w,y=pos/w
            x0=min(x0,x); x1=max(x1,x); y0=min(y0,y); y1=max(y1,y)
            for (nx,ny) in [(x-1,y),(x+1,y),(x,y-1),(x,y+1)] where nx>=1 && nx<w-1 && ny>=1 && ny<h-1 {
                let next=ny*w+nx
                if !visited[next] && !isGray(nx,ny) { visited[next]=true; queue.append(next) }
            }
        }
        let rw=x1-x0+1,rh=y1-y0+1
        guard rw>80,rh>80,rw*rh>w*h/20,x0>3,y0>3,x1<w-4,y1<h-4,
              abs(log((Double(rw)/Double(rh))/ratio))<0.035,
              Double(queue.count)/Double(rw*rh)>0.65 else { continue }
        var grayBorder=0,total=0
        for x in x0...x1 { for y in [y0-2,y1+2] { total+=1;if isGray(x,y) {grayBorder+=1} } }
        for y in y0...y1 { for x in [x0-2,x1+2] { total+=1;if isGray(x,y) {grayBorder+=1} } }
        if Double(grayBorder)/Double(total)>0.88 { candidates.append(CGRect(x:x0,y:y0,width:rw,height:rh)) }
    } }
    guard candidates.count == 1 else { return nil }
    return candidates[0]
}
func detectPhoto(_ image: CGImage, ratio: Double) -> CGRect? {
    let w=image.width,h=image.height
    var bytes=[UInt8](repeating:0,count:w*h*4)
    let okay=bytes.withUnsafeMutableBytes { data -> Bool in
        guard let ctx=CGContext(data:data.baseAddress,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
        ctx.draw(image,in:CGRect(x:0,y:0,width:w,height:h)); return true
    }
    return okay ? detectPhoto(bytes,width:w,height:h,ratio:ratio) : nil
}
struct PhotoMatch { let local: CGRect; let windowID: CGWindowID; let windowSize: CGSize }
final class PhotoDetector {
    var busy=false
    var lastAttempt=Date.distantPast
    var match: PhotoMatch?
    var message="等待识别真实画面边界。"
    var pending: CGRect?
    var generation=0
    func reset() { match=nil;pending=nil;generation+=1;lastAttempt = .distantPast }
    func update(target: EOSTarget, ratio: Double) {
        guard !busy, Date().timeIntervalSince(lastAttempt)>1 else { return }
        guard CGPreflightScreenCaptureAccess() else { message="请允许屏幕录制，再开启自动跟随。"; return }
        busy=true;lastAttempt=Date();let token=generation
        Task { @MainActor in
            defer { self.busy=false }
            do {
                let content=try await SCShareableContent.excludingDesktopWindows(true,onScreenWindowsOnly:true)
                guard let window=content.windows.first(where:{ $0.owningApplication?.bundleIdentifier == "com.canon.EOS-Utility-3" && ($0.title?.contains("ライブビュー") == true || $0.title?.lowercased().contains("live view") == true) && abs($0.frame.width-target.window.width)<3 && abs($0.frame.height-target.window.height)<3 }) else { self.message="找不到可读取的 EOS 实时取景窗口。"; return }
                let filter=SCContentFilter(desktopIndependentWindow:window)
                let config=SCStreamConfiguration()
                config.width=Int(window.frame.width.rounded());config.height=Int(window.frame.height.rounded())
                config.showsCursor=false;config.ignoreShadowsSingleWindow=true
                let image=try await SCScreenshotManager.captureImage(contentFilter:filter,configuration:config)
                let rect=await Task.detached { detectPhoto(image,ratio:ratio) }.value
                guard token == self.generation else {return}
                guard let rect else { self.pending=nil;self.message="边界不够清晰，保持上次位置；请使用无放大模式。";return }
                let local=CGRect(x:rect.minX*window.frame.width/CGFloat(image.width),y:rect.minY*window.frame.height/CGFloat(image.height),width:rect.width*window.frame.width/CGFloat(image.width),height:rect.height*window.frame.height/CGFloat(image.height))
                if let p=self.pending, abs(p.minX-local.minX)<2,abs(p.minY-local.minY)<2,abs(p.width-local.width)<2,abs(p.height-local.height)<2 {
                    self.match=PhotoMatch(local:local,windowID:window.windowID,windowSize:window.frame.size)
                    self.message="已识别真实画面边界 · 比例锁定"
                } else { self.message="正在复核画面边界…" }
                self.pending=local
            } catch { self.message="无法读取 EOS 画面，请检查屏幕录制权限；必要时退出重开。" }
        }
    }
}
func testVision() {
    func sample(_ rects:[CGRect]) -> [UInt8] {
        var b=[UInt8](repeating:255,count:600*500*4)
        for y in 0..<500 {for x in 0..<600 {
            let photo=rects.contains {$0.contains(CGPoint(x:x,y:y))}
            let i=(y*600+x)*4
            b[i]=photo ? 210:140;b[i+1]=photo ? 180:140;b[i+2]=photo ? 100:140
        }};return b
    }
    let p=CGRect(x:100,y:70,width:200,height:300)
    assert(detectPhoto(sample([p]),width:600,height:500,ratio:2.0/3.0)==p)
    let pixels=sample([p])
    let provider=CGDataProvider(data:Data(pixels) as CFData)!
    let cg=CGImage(width:600,height:500,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:600*4,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),provider:provider,decode:nil,shouldInterpolate:false,intent:.defaultIntent)!
    assert(detectPhoto(cg,ratio:2.0/3.0)==p)
    let l=CGRect(x:50,y:80,width:450,height:300)
    assert(detectPhoto(sample([l]),width:600,height:500,ratio:1.5)==l)
    assert(detectPhoto(sample([]),width:600,height:500,ratio:1.5)==nil)
    assert(detectPhoto(sample([p]),width:600,height:500,ratio:1.5)==nil)
    let p2=CGRect(x:350,y:70,width:200,height:300)
    assert(detectPhoto(sample([p,p2]),width:600,height:500,ratio:2.0/3.0)==nil)
    print("PASS: portrait/landscape exact boundary, gray-only rejection, wrong aspect rejection, ambiguous rectangles rejected")
}

if CommandLine.arguments.contains("--self-test") {
    testVision()
    let portrait = fitRect(CGRect(x: 100, y: 200, width: 800, height: 600), ratio: 2.0/3.0)
    assert(portrait.width == 400 && portrait.height == 600 && portrait.minX == 300)
    let landscape = fitRect(CGRect(x: 0, y: 0, width: 300, height: 500), ratio: 1.5)
    assert(landscape.width == 300 && landscape.height == 200 && landscape.minY == 150)
    print("PASS: portrait/landscape aspect lock and centered fitting")
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    assert(latestImage(directory) == nil)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 16, pixelsHigh: 12, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let data = rep.representation(using: .png, properties: [:])!
    let first = directory.appendingPathComponent("first.png")
    let second = directory.appendingPathComponent("second.PNG")
    try data.write(to: first)
    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: first.path)
    assert(latestImage(directory)?.lastPathComponent == first.lastPathComponent)
    try data.write(to: second)
    assert(latestImage(directory)?.lastPathComponent == second.lastPathComponent)
    assert(decodedImage(second) != nil)
    let old = fingerprint(second)
    try Data("broken".utf8).write(to: second)
    assert(fingerprint(second) != old)
    assert(decodedImage(second) == nil)
    try Data().write(to: directory.appendingPathComponent("ignored.CR2"))
    assert(latestImage(directory)?.lastPathComponent == second.lastPathComponent)
    print("PASS: empty folder, latest selection, uppercase extension, image decode, overwrite detection, incomplete image, RAW exclusion")
} else {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    let delegate = App(); app.delegate = delegate
    if CommandLine.arguments.contains("--ui-test") {
        Timer.scheduledTimer(withTimeInterval: 1, repeats: false) { _ in
            assert(delegate.controls.isVisible)
            assert(delegate.preview.isVisible)
            assert(delegate.picture.alphaValue == 0.5)
            let slider = NSSlider(value: 0.3, minValue: 0.05, maxValue: 1, target: nil, action: nil)
            delegate.opacity(slider)
            assert(abs(delegate.picture.alphaValue - 0.3) < 0.001)
            let check = NSButton(checkboxWithTitle: "", target: nil, action: nil); check.state = .on
            delegate.passChanged(check); assert(delegate.preview.ignoresMouseEvents)
            check.state = .off; delegate.passChanged(check)
            print("PASS: application launch, windows visible, opacity control, mouse passthrough")
            NSApp.terminate(nil)
        }
    }
    app.run()
}
