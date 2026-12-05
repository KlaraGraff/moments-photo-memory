#if DEBUG
import Darwin
import Foundation

/// UI-test-only profiler for ScrollProbe: while running, a background thread
/// interrupts the main thread every 2 ms with a signal whose handler records
/// the main thread's return addresses. `sample` cannot read the app's stacks
/// on the CI Mac, so the app samples itself. The report lists the functions
/// seen most often anywhere on the stack (inclusive) and at its top (self).
enum MainThreadSampler {
    private static let maxSamples = 12_000
    private static let maxDepth = 96
    private static let frames = UnsafeMutablePointer<UnsafeMutableRawPointer?>.allocate(capacity: maxSamples * maxDepth)
    private static let depths = UnsafeMutablePointer<Int32>.allocate(capacity: maxSamples)
    /// When each sample was taken (uptime in ns, the clock `CACurrentMediaTime`
    /// counts), so a report can single out the samples inside one stall.
    private static let times = UnsafeMutablePointer<UInt64>.allocate(capacity: maxSamples)
    /// The counters the signal handler and the main thread both change live
    /// in raw memory, not in stored statics: a debug build checks every
    /// access to a stored static for exclusivity, and a signal landing while
    /// the main thread changes one (`stretchEnded` rewinding `count`) would
    /// be reported as a simultaneous access and stop the app. Raw memory is
    /// not checked. Allocated and zeroed once, before any signal is sent.
    private static let shared: UnsafeMutablePointer<Int> = {
        let pointer = UnsafeMutablePointer<Int>.allocate(capacity: 6)
        pointer.initialize(repeating: 0, count: 6)
        return pointer
    }()
    private static var count: Int {
        get { shared[0] }
        set { shared[0] = newValue }
    }
    private static var recording: Bool {
        get { shared[1] != 0 }
        set { shared[1] = newValue ? 1 : 0 }
    }
    private nonisolated(unsafe) static var mainThread: pthread_t?
    private nonisolated(unsafe) static var installed = false
    /// The running sampler thread's run; `start` and `stopAndReport` stop it.
    private nonisolated(unsafe) static var current: Run?
    private nonisolated(unsafe) static var interval: UInt32 = 2_000
    private nonisolated(unsafe) static var startedAt: UInt64 = 0
    /// When the buffer filled up (uptime in ns, 0 if it did not); the report
    /// says so. A plain clock read is safe inside the signal handler.
    private static var fullAt: UInt64 {
        get { UInt64(bitPattern: Int64(shared[2])) }
        set { shared[2] = Int(Int64(bitPattern: newValue)) }
    }
    /// One stack taken on request from another thread while the main thread
    /// does not answer (see `stuckStacks`), apart from the profile buffers.
    private static let stuckMaxDepth = 128
    private static let stuckFrames = UnsafeMutablePointer<UnsafeMutableRawPointer?>.allocate(capacity: stuckMaxDepth)
    private nonisolated(unsafe) static var stuckDepth: Int32 = 0
    private nonisolated(unsafe) static var stuckWanted = false
    /// With a threshold (seconds), only the samples of main-thread stretches
    /// at least that long are kept: a long phase (an import) can then be
    /// sampled densely and the buffer still holds every stall in it. The
    /// probe's run-loop observer reports each stretch (`stretchBegan`,
    /// `stretchEnded`); samples taken while the main thread slept or worked
    /// only briefly are dropped. 0 keeps every sample.
    private nonisolated(unsafe) static var keepThreshold: Double = 0
    /// Samples up to here belong to stretches that were kept.
    private static var keptCount: Int {
        get { shared[3] }
        set { shared[3] = newValue }
    }
    /// Samples the full buffer refused: in the current stretch, and in the
    /// stretches that were kept.
    private static var refusedInStretch: Int {
        get { shared[4] }
        set { shared[4] = newValue }
    }
    private static var refusedKept: Int {
        get { shared[5] }
        set { shared[5] = newValue }
    }

    /// Call on the main thread before `stuckStacks` may be used.
    static func prepareForStuckStacks() {
        mainThread = pthread_self()
        // Allocate and initialise here: the signal handler must not malloc
        // or run a lazy initialiser.
        _ = stuckFrames
        _ = shared
        stuckDepth = 0
        stuckWanted = false
        installHandlerIfNeeded()
    }

    private static func installHandlerIfNeeded() {
        guard !installed else { return }
        installed = true
        signal(SIGUSR2) { _ in MainThreadSampler.record() }
    }

    /// Call on the main thread. Every `interval` microseconds, or less often
    /// when the buffer could not hold `covering` seconds at that rate: the
    /// profile then spans the whole phase instead of only its start.
    ///
    /// With `threshold` above 0 the interval is kept as given and only the
    /// stretches of at least `threshold` seconds keep their samples (see
    /// `keepThreshold`).
    static func start(interval: UInt32 = 2_000, covering seconds: Double = 0, keepingOnlyStretchesOf threshold: Double = 0) {
        mainThread = pthread_self()
        _ = shared
        count = 0
        keptCount = 0
        refusedInStretch = 0
        refusedKept = 0
        keepThreshold = threshold
        startedAt = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        fullAt = 0
        let needed: Double = threshold > 0 ? 0 : seconds * 1_000_000 / Double(maxSamples)
        self.interval = max(interval, UInt32(min(needed.rounded(.up), 1_000_000)))
        // Allocate the buffers here: the signal handler must not malloc.
        _ = frames
        _ = depths
        _ = times
        current?.stop()
        let run = Run(interval: self.interval, target: pthread_self())
        current = run
        installHandlerIfNeeded()
        recording = true
        // TEMPORARY (Map freeze hunt): -MomentsProbeNoSampler YES sends no signals.
        let silent: Bool = UserDefaults.standard.bool(forKey: "MomentsProbeNoSampler")
        Thread.detachNewThread {
            while !run.isStopped {
                if !silent { pthread_kill(run.target, SIGUSR2) }
                usleep(run.interval)
            }
        }
    }

    /// The main run loop woke up. Call on the main thread (the probe's
    /// run-loop observer). With a threshold, what was sampled since the last
    /// kept stretch (the main thread asleep, or a short stretch) is dropped.
    static func stretchBegan() {
        guard keepThreshold > 0 else { return }
        if count > keptCount { count = keptCount }
        refusedInStretch = 0
    }

    /// The main run loop is about to sleep after `length` seconds of work
    /// (including the screen commit). Call on the main thread, after the
    /// commit. A stretch shorter than the threshold loses its samples.
    static func stretchEnded(length: Double) {
        guard keepThreshold > 0 else { return }
        if length >= keepThreshold {
            keptCount = count
            refusedKept += refusedInStretch
        } else if count > keptCount {
            count = keptCount
        }
        refusedInStretch = 0
    }

    /// One sampler thread's run. The thread reads its stop flag behind a
    /// lock. It used to read plain globals, which an optimised build may load
    /// once, before the loop: the -O probes sampled "after import" every
    /// 12-14 ms although its interval was 50 ms, which fits the import
    /// phase's 10 ms thread never stopping. The extra samples filled the
    /// buffer early, so the 50k probe lost its worst stall.
    private final class Run: @unchecked Sendable {
        let interval: UInt32
        /// The main thread, which the run signals.
        let target: pthread_t
        private let lock = NSLock()
        private var stopped = false

        init(interval: UInt32, target: pthread_t) {
            self.interval = interval
            self.target = target
        }

        var isStopped: Bool {
            lock.lock()
            defer { lock.unlock() }
            return stopped
        }

        func stop() {
            lock.lock()
            stopped = true
            lock.unlock()
        }
    }

    private static func record() {
        if stuckWanted {
            stuckDepth = backtrace(stuckFrames, Int32(stuckMaxDepth))
            stuckWanted = false
        }
        guard recording else { return }
        guard count < maxSamples else {
            if fullAt == 0 { fullAt = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }
            refusedInStretch += 1
            return
        }
        let depth = backtrace(frames + count * maxDepth, Int32(maxDepth))
        depths[count] = depth
        times[count] = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        count += 1
    }

    /// What one stall's samples showed.
    private struct StallTally {
        var count = 0
        var inclusive: [String: Int] = [:]
        /// The top of each stack.
        var selfCounts: [String: Int] = [:]
        /// The call out of the app's own code each sample was in (the frame
        /// just above the innermost Moments frame): what system work an app
        /// function waited on.
        var callsOut: [String: Int] = [:]
        /// Samples with each area (SwiftUI, SQLite, Moments, ...) anywhere
        /// on the stack.
        var areas: [String: Int] = [:]
        /// The area of the top of each stack.
        var topAreas: [String: Int] = [:]
        /// The same two, for the samples without any Moments frame: the work
        /// no app function is named in (a page being built, drawn, committed).
        var withoutMoments = 0
        var areasWithoutMoments: [String: Int] = [:]
        var topAreasWithoutMoments: [String: Int] = [:]
    }

    /// Stops sampling and returns the report. Call on the main thread.
    /// With `stalls` (start and end in `CACurrentMediaTime` seconds, the
    /// worst first), the report also lists what ran inside each of those
    /// stretches alone, so a freeze shows its own cause apart from the
    /// phase's other work: the worst in full, the others briefly.
    static func stopAndReport(top: Int = 45, ownTop: Int = 60, selfTop: Int = 30, stalls: [(start: Double, end: Double)] = []) -> String {
        recording = false
        current?.stop()
        current = nil
        var stallTallies: [StallTally] = Array(repeating: StallTally(), count: stalls.count)
        var inclusive: [String: Int] = [:]
        var selfCounts: [String: Int] = [:]
        var names: [UInt: String] = [:]
        var images: [UInt: String] = [:]
        func name(_ address: UnsafeMutableRawPointer) -> String {
            let key = UInt(bitPattern: address)
            if let known = names[key] { return known }
            var info = Dl_info()
            var result = "?"
            if dladdr(address, &info) != 0, let symbol = info.dli_sname {
                result = demangle(String(cString: symbol))
            } else if dladdr(address, &info) != 0, let image = info.dli_fname {
                result = "(\(URL(fileURLWithPath: String(cString: image)).lastPathComponent))"
            }
            names[key] = result
            return result
        }
        func area(_ address: UnsafeMutableRawPointer) -> String {
            let key = UInt(bitPattern: address)
            if let known = images[key] { return known }
            var info = Dl_info()
            var result = "?"
            if dladdr(address, &info) != 0, let image = info.dli_fname {
                result = Self.areaName(ofImage: URL(fileURLWithPath: String(cString: image)).lastPathComponent)
            }
            images[key] = result
            return result
        }
        var spacingSum: Double = 0
        var spacingCount = 0
        for sample in 0..<count {
            if sample > 0 {
                // Spacing inside one stretch; a gap (dropped samples, a
                // stretch that was not kept) says nothing about the rate.
                let gap: Double = Double(times[sample] &- times[sample - 1]) / 1e6
                if gap > 0, gap < 50 {
                    spacingSum += gap
                    spacingCount += 1
                }
            }
            let depth = Int(depths[sample])
            // The interrupted code starts below the signal handler's frames.
            var skip = 0
            for index in 0..<min(depth, 6) {
                if let address = frames[sample * maxDepth + index], name(address).contains("sigtramp") {
                    skip = index + 1
                    break
                }
            }
            guard depth > skip else { continue }
            let at: Double = Double(times[sample]) / 1e9
            let stallIndex: Int? = stalls.firstIndex { (window: (start: Double, end: Double)) -> Bool in at >= window.start && at <= window.end }
            var seen = Set<String>()
            var areasSeen = Set<String>()
            var hasMoments = false
            var callOut: String?
            for index in skip..<depth {
                guard let address = frames[sample * maxDepth + index] else { continue }
                let symbol = name(address)
                if index == skip { selfCounts[symbol, default: 0] += 1 }
                if seen.insert(symbol).inserted {
                    inclusive[symbol, default: 0] += 1
                }
                areasSeen.insert(area(address))
                if !hasMoments, symbol.contains("Moments."), !symbol.contains("$main") {
                    hasMoments = true
                    if index > skip, let callee = frames[sample * maxDepth + index - 1] {
                        callOut = String(name(callee).prefix(110)) + "  <-  " + String(symbol.prefix(110))
                    }
                }
            }
            guard let stallIndex else { continue }
            var tally: StallTally = stallTallies[stallIndex]
            tally.count += 1
            let topAddress: UnsafeMutableRawPointer? = frames[sample * maxDepth + skip]
            let topArea: String = topAddress.map { (address: UnsafeMutableRawPointer) -> String in area(address) } ?? "?"
            if let topAddress { tally.selfCounts[name(topAddress), default: 0] += 1 }
            tally.topAreas[topArea, default: 0] += 1
            for symbol in seen { tally.inclusive[symbol, default: 0] += 1 }
            for found in areasSeen { tally.areas[found, default: 0] += 1 }
            if let callOut { tally.callsOut[callOut, default: 0] += 1 }
            if !hasMoments {
                tally.withoutMoments += 1
                tally.topAreasWithoutMoments[topArea, default: 0] += 1
                for found in areasSeen { tally.areasWithoutMoments[found, default: 0] += 1 }
            }
            stallTallies[stallIndex] = tally
        }
        var text = "main thread samples: \(count) (every \(Double(interval) / 1_000) ms"
        // The spacing the samples actually had, which shows a second thread
        // or a slow signal at once.
        if spacingCount > 0 {
            text += String(format: "; measured %.1f ms", spacingSum / Double(spacingCount))
        }
        if keepThreshold > 0 {
            text += String(format: "; only stretches of %.0f ms or more kept", keepThreshold * 1000)
        }
        text += ")"
        if keepThreshold > 0 {
            if refusedKept > 0 {
                text += ", buffer full: \(refusedKept) samples of long stretches did not fit, later stalls are missing from this profile"
            }
        } else if fullAt > startedAt {
            text += String(format: ", buffer full after %.1f s: the rest of the phase is not in this profile", Double(fullAt - startedAt) / 1e9)
        }
        text += "\n"
        text += "inclusive (on the stack):\n"
        for (symbol, hits) in inclusive.sorted(by: { $0.value > $1.value }).prefix(top) {
            text += String(format: "  %5.1f%% %@\n", Double(hits) * 100 / Double(max(count, 1)), String(symbol.prefix(200)))
        }
        // The app's own frames, which the framework lines above hide.
        text += "inclusive, Moments code only:\n"
        for (symbol, hits) in inclusive.filter({ $0.key.contains("Moments.") && !$0.key.contains("$main") }).sorted(by: { $0.value > $1.value }).prefix(ownTop) {
            text += String(format: "  %5.1f%% %@\n", Double(hits) * 100 / Double(max(count, 1)), String(symbol.prefix(240)))
        }
        let byHits = { (left: (key: String, value: Int), right: (key: String, value: Int)) -> Bool in
            left.value != right.value ? left.value > right.value : left.key < right.key
        }
        for (index, stall) in stalls.enumerated() {
            let tally: StallTally = stallTallies[index]
            let milliseconds: Double = (stall.end - stall.start) * 1000
            let own = tally.inclusive.filter { (entry: (key: String, value: Int)) -> Bool in entry.key.contains("Moments.") && !entry.key.contains("$main") }
            let ranked = own.sorted(by: byHits)
            if index == 0 {
                text += String(format: "inside the worst stall (%.0f ms, %d samples), Moments code only:\n", milliseconds, tally.count)
                for (symbol, hits) in ranked.prefix(ownTop) {
                    text += String(format: "  %5.1f%% %@\n", Double(hits) * 100 / Double(max(tally.count, 1)), String(symbol.prefix(240)))
                }
            } else {
                text += String(format: "inside long stall #%d (%.0f ms, %d samples), Moments code only:\n", index + 1, milliseconds, tally.count)
                for (symbol, hits) in ranked.prefix(8) {
                    text += String(format: "  %5.1f%% %@\n", Double(hits) * 100 / Double(max(tally.count, 1)), String(symbol.prefix(240)))
                }
            }
            // A stall that began before sampling did, or after the buffer
            // filled, has no samples; one with only a few says little.
            if tally.count == 0 {
                text += "  (no samples: it began before sampling started or after the sample buffer filled)\n"
                continue
            } else if tally.count < 5 {
                text += "  (too few samples to rely on)\n"
            }
            text += "  areas on the stack: " + areaLine(tally.areas, of: tally.count) + "\n"
            text += "  top of stack by area: " + areaLine(tally.topAreas, of: tally.count) + "\n"
            text += String(format: "  samples without Moments code: %.0f%%", Double(tally.withoutMoments) * 100 / Double(tally.count))
            if tally.withoutMoments > 0 {
                text += "; there, on the stack: " + areaLine(tally.areasWithoutMoments, of: tally.withoutMoments)
                text += "; top of stack: " + areaLine(tally.topAreasWithoutMoments, of: tally.withoutMoments)
            }
            text += "\n"
            if index == 0 {
                text += "inside the worst stall, calls out of Moments code (callee  <-  innermost Moments frame):\n"
                for (symbol, hits) in tally.callsOut.sorted(by: byHits).prefix(20) {
                    text += String(format: "  %5.1f%% %@\n", Double(hits) * 100 / Double(tally.count), symbol)
                }
                text += "inside the worst stall, top of stack:\n"
                for (symbol, hits) in tally.selfCounts.sorted(by: byHits).prefix(selfTop) {
                    text += String(format: "  %5.1f%% %@\n", Double(hits) * 100 / Double(tally.count), String(symbol.prefix(200)))
                }
            } else {
                text += "  calls out of Moments code:\n"
                for (symbol, hits) in tally.callsOut.sorted(by: byHits).prefix(5) {
                    text += String(format: "  %5.1f%% %@\n", Double(hits) * 100 / Double(tally.count), symbol)
                }
            }
        }
        text += "self (top of stack):\n"
        for (symbol, hits) in selfCounts.sorted(by: { $0.value > $1.value }).prefix(selfTop) {
            text += String(format: "  %5.1f%% %@\n", Double(hits) * 100 / Double(max(count, 1)), String(symbol.prefix(200)))
        }
        return text
    }

    /// "SwiftUI 62%, SQLite 20%, ..." for the areas seen in `total` samples.
    private static func areaLine(_ counts: [String: Int], of total: Int) -> String {
        let ranked: [(key: String, value: Int)] = counts.sorted { (left: (key: String, value: Int), right: (key: String, value: Int)) -> Bool in
            left.value != right.value ? left.value > right.value : left.key < right.key
        }
        let parts: [String] = ranked.prefix(10).map { (entry: (key: String, value: Int)) -> String in
            String(format: "%@ %.0f%%", entry.key, Double(entry.value) * 100 / Double(max(total, 1)))
        }
        return parts.joined(separator: ", ")
    }

    /// The kind of work a library does, from its file name, so a stall's
    /// system frames read as "SwiftUI", "SQLite", "Core Animation" rather
    /// than as a list of symbols.
    static func areaName(ofImage image: String) -> String {
        if image.hasPrefix("Moments") { return "Moments" }
        switch image {
        case "SwiftUI", "SwiftUICore", "AttributeGraph":
            return "SwiftUI"
        case "AppKit", "UIFoundation":
            return "AppKit"
        case "QuartzCore", "CoreAnimation":
            return "Core Animation"
        case "CoreData", "SwiftData":
            return "SwiftData/Core Data"
        case "libsqlite3.dylib":
            return "SQLite"
        case "Foundation", "CoreFoundation":
            return "Foundation"
        case "libswiftCore.dylib":
            return "Swift runtime"
        case "libobjc.A.dylib":
            return "ObjC runtime"
        case "libsystem_malloc.dylib":
            return "malloc"
        case "libsystem_kernel.dylib", "libsystem_pthread.dylib", "libsystem_platform.dylib", "libdispatch.dylib", "libsystem_c.dylib":
            return "system"
        default:
            return image
        }
    }

    /// The main thread's stack, `samples` times, from another thread: for a
    /// main thread that stopped answering, where a profile report (which runs
    /// on the main thread) can never be written. Call off the main thread.
    static func stuckStacks(samples: Int = 4, gap: UInt32 = 500_000, top: Int = 70) -> String {
        guard let mainThread else { return "main thread stack: unknown thread\n" }
        var text = ""
        var previous: [UInt] = []
        for index in 1...max(1, samples) {
            stuckDepth = 0
            stuckWanted = true
            pthread_kill(mainThread, SIGUSR2)
            var waited: UInt32 = 0
            while stuckWanted, waited < 2_000_000 {
                usleep(1_000)
                waited += 1_000
            }
            if stuckWanted {
                stuckWanted = false
                text += "main thread stack \(index): the main thread did not take the signal within 2 s\n"
            } else {
                var addresses: [UInt] = []
                var skipping = true
                for frame in 0..<Int(stuckDepth) {
                    guard let address = stuckFrames[frame] else { continue }
                    // The handler's own frames sit above the interrupted code.
                    if skipping {
                        if frame < 6, symbolName(address).contains("sigtramp") { skipping = false }
                        continue
                    }
                    addresses.append(UInt(bitPattern: address))
                }
                if skipping {
                    // No signal trampoline found: keep everything.
                    addresses = (0..<Int(stuckDepth)).compactMap { stuckFrames[$0].map { UInt(bitPattern: $0) } }
                }
                if addresses == previous {
                    text += "main thread stack \(index): same as the one before\n"
                } else {
                    text += "main thread stack \(index) (\(addresses.count) frames):\n"
                    for address in addresses.prefix(top) {
                        text += "  " + String(symbolName(UnsafeMutableRawPointer(bitPattern: address)!).prefix(240)) + "\n"
                    }
                }
                previous = addresses
            }
            if index < samples { usleep(gap) }
        }
        return text
    }

    private static func symbolName(_ address: UnsafeMutableRawPointer) -> String {
        var info = Dl_info()
        if dladdr(address, &info) != 0, let symbol = info.dli_sname {
            return demangle(String(cString: symbol))
        }
        if dladdr(address, &info) != 0, let image = info.dli_fname {
            return "(\(URL(fileURLWithPath: String(cString: image)).lastPathComponent))"
        }
        return "?"
    }

    private typealias Demangle = @convention(c) (UnsafePointer<CChar>?, Int, UnsafeMutablePointer<CChar>?, UnsafeMutablePointer<Int>?, UInt32) -> UnsafeMutablePointer<CChar>?
    private static let swiftDemangle: Demangle? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "swift_demangle") else { return nil }
        return unsafeBitCast(symbol, to: Demangle.self)
    }()

    private static func demangle(_ symbol: String) -> String {
        guard symbol.hasPrefix("$s") || symbol.hasPrefix("_$s"), let swiftDemangle else { return symbol }
        return symbol.withCString { pointer in
            guard let output = swiftDemangle(pointer, strlen(pointer), nil, nil, 0) else { return symbol }
            defer { free(output) }
            return String(cString: output)
        }
    }
}
#endif

#if DEBUG
/// UI tests, `-MomentsUITestStuckLog <file>`: from launch on, a background
/// thread asks the main thread to answer once a second. When it has not
/// answered for three seconds, the main thread's stack goes to the file (up
/// to three times), so a test whose UI queries time out can say where the
/// app was stuck. Without the argument, any UI-test launch
/// (`-MomentsUITesting`) writes to `/tmp/moments-stuck-auto-<pid>.log`, which
/// the UI-test workflow prints at the end, so a hang in any test leaves a
/// stack. Outside UI tests it does nothing.
enum StuckWatchdog {
    private nonisolated(unsafe) static var started = false
    private nonisolated(unsafe) static var lastAnswer: UInt64 = 0

    /// Call on the main thread.
    static func startIfAsked() {
        let arguments = ProcessInfo.processInfo.arguments
        guard !started else { return }
        let path: String
        if let index = arguments.firstIndex(of: "-MomentsUITestStuckLog"), index + 1 < arguments.count {
            path = arguments[index + 1]
        } else if arguments.contains("-MomentsUITesting") {
            path = "/tmp/moments-stuck-auto-\(getpid()).log"
        } else {
            return
        }
        started = true
        let url = URL(fileURLWithPath: path)
        MainThreadSampler.prepareForStuckStacks()
        lastAnswer = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        Thread.detachNewThread {
            var written = 0
            var text = ""
            while written < 3 {
                DispatchQueue.main.async { StuckWatchdog.lastAnswer = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }
                usleep(1_000_000)
                let now: UInt64 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
                let last: UInt64 = StuckWatchdog.lastAnswer
                guard now > last else { continue }
                let silent: Double = Double(now - last) / 1e9
                guard silent > 3 else { continue }
                written += 1
                text += String(format: "stuck %d: the main thread has not answered for %.1f s\n", written, silent)
                text += MainThreadSampler.stuckStacks()
                try? text.write(to: url, atomically: true, encoding: .utf8)
                usleep(4_000_000)
            }
        }
    }
}
#endif
