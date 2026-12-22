import Foundation

/// Where the taps run that every key or scroll of every app passes through. Were it the main thread, typing or
/// scrolling would stall everywhere whenever Rondelle is busy.
final class EventTapThread {
    /// Apart from each other, too: finding out what is under the pointer can take an app a moment, and typing shouldn't
    /// wait for that.
    static let keys = EventTapThread("keys"), scrolling = EventTapThread("scrolling")

    let runLoop: CFRunLoop

    private init(_ name: String) {
        let ready = DispatchSemaphore(value: 0)
        var loop: CFRunLoop?
        let thread = Thread {
            loop = CFRunLoopGetCurrent()
            // Something to wait for, or the loop would end at once.
            RunLoop.current.add(NSMachPort(), forMode: .common)
            ready.signal()
            while true { autoreleasepool { _ = RunLoop.current.run(mode: .default, before: .distantFuture) } }
        }
        thread.name = "rondelle.taps." + name
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        runLoop = loop ?? CFRunLoopGetMain()
    }

    func perform(_ body: @escaping () -> Void) {
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue, body)
        CFRunLoopWakeUp(runLoop)
    }

    /// Has the main thread decide something, but doesn't wait for it forever: it may be showing an alert, and the
    /// key that would close it is stuck behind this one.
    /// - Parameters:
    ///   - start: how long it may take to get to it. After that `body` won't run any more, and the answer is `late`.
    ///   - finish: how long `body` itself may take. After that it did run, so the answer is `slow`.
    static func ask(start: TimeInterval = 0.15, finish: TimeInterval = 0.4, late: Bool, slow: Bool, _ body: @escaping () -> Bool) -> Bool {
        if Thread.isMainThread { return body() }
        let lock = NSLock(), started = DispatchSemaphore(value: 0), finished = DispatchSemaphore(value: 0)
        var isLate = false, hasStarted = false, answer = slow
        DispatchQueue.main.async {
            lock.lock()
            let mayRun = !isLate
            hasStarted = mayRun
            lock.unlock()
            guard mayRun else { return }
            started.signal()
            let result = body()
            lock.lock()
            answer = result
            lock.unlock()
            finished.signal()
        }
        if started.wait(timeout: .now() + start) == .timedOut {
            lock.lock()
            isLate = !hasStarted
            lock.unlock()
            if isLate { return late }
        }
        _ = finished.wait(timeout: .now() + finish)
        lock.lock()
        defer { lock.unlock() }
        return answer
    }
}
