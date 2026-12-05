// Feasibility probe for chapter films drawn on the Mac itself (no server):
// can the system WebKit draw the sample film's looks, how fast, and does it
// still draw when its window is off screen? Not app code.
//
// swiftc -O probe.swift -o probe
// ./probe <page.html> <outdir> <style:fps:from:to[:mp4]> ...
// OFFSCREEN=1 puts the window far off screen (what an app would do).
import AppKit
import AVFoundation
import CoreVideo
import WebKit

let args = CommandLine.arguments
guard args.count >= 4 else {
    print("usage: probe <page.html> <outdir> <style:fps:from:to[:mp4]> ...")
    exit(2)
}
let pageURL = URL(fileURLWithPath: args[1]).standardizedFileURL
let outDir = URL(fileURLWithPath: args[2]).standardizedFileURL
let specs = Array(args.dropFirst(3))
let W = 1920, H = 1080

func now() -> Double { CFAbsoluteTimeGetCurrent() }

/// Draws any snapshot into exactly W×H pixels (a 2× screen gives 3840 wide).
func fit(_ img: CGImage) -> CGImage {
    if img.width == W && img.height == H { return img }
    let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
    ctx.interpolationQuality = .high
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: W, height: H))
    return ctx.makeImage()!
}

func writePNG(_ img: CGImage, _ url: URL) {
    let rep = NSBitmapImageRep(cgImage: img)
    try? rep.representation(using: .png, properties: [:])?.write(to: url)
}

@MainActor final class Encoder {
    let writer: AVAssetWriter
    let input: AVAssetWriterInput
    let adaptor: AVAssetWriterInputPixelBufferAdaptor
    let fps: Int32
    var n: Int64 = 0

    init(url: URL, fps: Int) throws {
        try? FileManager.default.removeItem(at: url)
        writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: W,
            AVVideoHeightKey: H,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 10_000_000],
        ])
        input.expectsMediaDataInRealTime = false
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: W,
            kCVPixelBufferHeightKey as String: H,
        ])
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        self.fps = Int32(fps)
    }

    func append(_ img: CGImage) async {
        while !input.isReadyForMoreMediaData { try? await Task.sleep(nanoseconds: 2_000_000) }
        var pb: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pb)
        let buf = pb!
        CVPixelBufferLockBaseAddress(buf, [])
        let ctx = CGContext(data: CVPixelBufferGetBaseAddress(buf), width: W, height: H, bitsPerComponent: 8,
                            bytesPerRow: CVPixelBufferGetBytesPerRow(buf),
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: W, height: H))
        CVPixelBufferUnlockBaseAddress(buf, [])
        adaptor.append(buf, withPresentationTime: CMTime(value: n, timescale: fps))
        n += 1
    }

    func finish() async {
        input.markAsFinished()
        await writer.finishWriting()
    }
}

@MainActor final class Runner: NSObject, NSApplicationDelegate, WKNavigationDelegate {
    var window: NSWindow!
    var web: WKWebView!
    var loadCont: CheckedContinuation<Void, Error>?

    func applicationDidFinishLaunching(_ note: Notification) {
        Task { @MainActor in
            do { try await self.run() } catch {
                print("ERROR \(error)")
                exit(1)
            }
            exit(0)
        }
    }

    func makeWeb(offscreen: Bool) async throws {
        let cfg = WKWebViewConfiguration()
        cfg.preferences.setValue(true, forKey: "allowFileAccessFromFileURLs")
        let wv = WKWebView(frame: NSRect(x: 0, y: 0, width: W, height: H), configuration: cfg)
        wv.navigationDelegate = self
        let origin = offscreen ? NSPoint(x: -30000, y: -30000) : NSPoint(x: 0, y: 0)
        let win = NSWindow(contentRect: NSRect(origin: origin, size: NSSize(width: W, height: H)),
                           styleMask: [.borderless], backing: .buffered, defer: false)
        win.contentView = wv
        win.orderFrontRegardless()
        if offscreen { win.setFrameOrigin(origin) }
        window = win
        web = wv
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            loadCont = c
            // The page's fonts sit one folder up (../fonts).
            wv.loadFileURL(pageURL, allowingReadAccessTo: pageURL.deletingLastPathComponent().deletingLastPathComponent())
        }
    }

    nonisolated func webView(_ w: WKWebView, didFinish n: WKNavigation!) {
        MainActor.assumeIsolated { loadCont?.resume(); loadCont = nil }
    }

    nonisolated func webView(_ w: WKWebView, didFail n: WKNavigation!, withError e: Error) {
        MainActor.assumeIsolated { loadCont?.resume(throwing: e); loadCont = nil }
    }

    nonisolated func webView(_ w: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) {
        MainActor.assumeIsolated { loadCont?.resume(throwing: e); loadCont = nil }
    }

    func js(_ body: String, _ a: [String: Any] = [:]) async throws -> Any? {
        try await web.callAsyncJavaScript(body, arguments: a, in: nil, contentWorld: .page)
    }

    func snap() async throws -> CGImage {
        let c = WKSnapshotConfiguration()
        c.afterScreenUpdates = true
        c.rect = CGRect(x: 0, y: 0, width: W, height: H)
        c.snapshotWidth = NSNumber(value: W)
        let img = try await web.takeSnapshot(configuration: c)
        var r = CGRect(x: 0, y: 0, width: W, height: H)
        guard let cg = img.cgImage(forProposedRect: &r, context: nil, hints: nil) else {
            throw NSError(domain: "probe", code: 1, userInfo: [NSLocalizedDescriptionKey: "snapshot had no bitmap"])
        }
        return fit(cg)
    }

    func run() async throws {
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let offscreen = ProcessInfo.processInfo.environment["OFFSCREEN"] == "1"
        let t0 = now()
        try await makeWeb(offscreen: offscreen)
        let loadSec = now() - t0
        let fontOK = try await js("return await warmFonts();")
        let dur = try await js("return FILM_DUR;")
        let vis = try await js("return document.visibilityState;")
        let styles = try await js("return Object.keys(STYLES).join(',');")
        var info: [String: Any] = [
            "offscreen": offscreen,
            "backingScale": window.backingScaleFactor,
            "screen": NSScreen.main.map { "\($0.frame.width)x\($0.frame.height)@\($0.backingScaleFactor)" } ?? "none",
            "visibility": "\(vis ?? "")",
            "fontOK": "\(fontOK ?? "")",
            "filmDur": "\(dur ?? "")",
            "styles": "\(styles ?? "")",
            "loadSec": loadSec,
            "macOS": ProcessInfo.processInfo.operatingSystemVersionString,
            "cpus": ProcessInfo.processInfo.activeProcessorCount,
        ]
        print("INFO \(info)")
        var runs: [[String: Any]] = []
        for spec in specs {
            let p = spec.split(separator: ":").map(String.init)
            let style = p[0], fps = Int(p[1])!, from = Double(p[2])!, to = Double(p[3])!
            let wantMP4 = p.count > 4 && p[4] == "mp4"
            let enc = wantMP4 ? try Encoder(url: outDir.appendingPathComponent("\(style).mp4"), fps: fps) : nil
            let k0 = Int((from * Double(fps)).rounded())
            let k1 = Int((to * Double(fps)).rounded())
            var tJS = 0.0, tSnap = 0.0, tEnc = 0.0, frames = 0
            var prevHash = 0, sameAsPrev = 0
            let keys: Set<Int> = [k0, (k0 + k1) / 2, k1 - 1]
            let s0 = now()
            for k in k0..<k1 {
                let t = Double(k) / Double(fps)
                let a = now()
                _ = try await js("renderAt(t, s);", ["t": t, "s": style])
                let b = now()
                let img = try await snap()
                let c = now()
                if let enc { await enc.append(img) }
                let d = now()
                tJS += b - a; tSnap += c - b; tEnc += d - c; frames += 1
                // A frame identical to the one before means the snapshot did not see the new drawing.
                let h = img.dataProvider.flatMap { $0.data }.map { data -> Int in
                    let n = CFDataGetLength(data), ptr = CFDataGetBytePtr(data)!
                    var hasher = Hasher()
                    var i = 0
                    while i < n { hasher.combine(ptr[i]); i += 4099 }
                    return hasher.finalize()
                } ?? 0
                if k > k0 && h == prevHash { sameAsPrev += 1 }
                prevHash = h
                if keys.contains(k) {
                    writePNG(img, outDir.appendingPathComponent(String(format: "%@-%06.2f.png", style, t)))
                }
            }
            await enc?.finish()
            let total = now() - s0
            let r: [String: Any] = [
                "style": style, "fps": fps, "from": from, "to": to, "frames": frames,
                "totalSec": total, "msPerFrame": total / Double(max(frames, 1)) * 1000,
                "jsMs": tJS / Double(max(frames, 1)) * 1000,
                "snapMs": tSnap / Double(max(frames, 1)) * 1000,
                "encMs": tEnc / Double(max(frames, 1)) * 1000,
                "framesSameAsPrevious": sameAsPrev,
            ]
            print("RUN \(r)")
            runs.append(r)
        }
        info["runs"] = runs
        let json = try JSONSerialization.data(withJSONObject: info, options: [.prettyPrinted, .sortedKeys])
        try json.write(to: outDir.appendingPathComponent("report.json"))
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let runner = Runner()
app.delegate = runner
app.run()
