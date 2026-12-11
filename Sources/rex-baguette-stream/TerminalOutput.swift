import Darwin
import Foundation

/// One writer for all graphics and control sequences. Frame production waits for its
/// completion asynchronously, leaving input free even when the PTY stops draining.
final class TerminalOutput {
    private let queue = DispatchQueue(label: "rex.baguette.output", qos: .userInitiated)
    private let descriptor: Int32
    private let lock = NSLock()
    private var closing = false
    private var originalFlags: Int32 = -1

    init(descriptor: Int32 = STDOUT_FILENO) {
        self.descriptor = descriptor
    }

    func start() {
        originalFlags = fcntl(descriptor, F_GETFL)
        if originalFlags >= 0 {
            _ = fcntl(descriptor, F_SETFL, originalFlags | O_NONBLOCK)
        }
    }

    func submit(data: Data, completion: (() -> Void)? = nil) {
        queue.async {
            self.write(data: data)
            completion?()
        }
    }

    func finish(reset: Data) {
        lock.withLock { closing = true }
        queue.sync {
            // Terminate a partial APC and release synchronized output before resetting modes.
            write(data: Data("\u{1B}\\\u{1B}[?2026l".utf8) + reset, deadline: .now() + .milliseconds(250))
            if originalFlags >= 0 { _ = fcntl(descriptor, F_SETFL, originalFlags) }
        }
    }

    private func write(data: Data, deadline: DispatchTime? = nil) {
        data.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return }
            var offset = 0
            while offset < data.count {
                if let deadline {
                    if DispatchTime.now() >= deadline { return }
                } else if lock.withLock({ closing }) { return }
                let count = Darwin.write(descriptor, base.advanced(by: offset), data.count - offset)
                if count > 0 {
                    offset += count
                } else if count < 0, errno == EAGAIN {
                    var item = pollfd(fd: descriptor, events: Int16(POLLOUT), revents: 0)
                    _ = poll(&item, 1, 40)
                } else if count >= 0 || errno != EINTR {
                    return
                }
            }
        }
    }
}
