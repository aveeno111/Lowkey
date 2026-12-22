import Darwin
import Foundation

/// Publishes the current track to the local Discord desktop client over its IPC socket.
/// All mutable state except `onStatus` is confined to `queue`.
final class DiscordPresence {
    /// Called on a background queue whenever the status text changes.
    var onStatus: ((String) -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return statusHandler }
        set { lock.lock(); statusHandler = newValue; lock.unlock() }
    }

    private struct Activity {
        let track: Track
        let startMs: Int64

        init?(_ now: NowPlaying?) {
            guard let now, !now.paused else { return nil }
            track = now.track
            startMs = Int64(now.stamp.timeIntervalSince1970 * 1000) - Int64(now.positionMs)
        }

        func matches(_ other: Activity) -> Bool {
            track == other.track && abs(startMs - other.startMs) < 2000
        }

        var json: [String: Any] {
            var timestamps: [String: Any] = ["start": startMs]
            if track.durationMs > 0 { timestamps["end"] = startMs + Int64(track.durationMs) }
            var activity: [String: Any] = [
                "type": 2, "status_display_type": 2, "timestamps": timestamps,
                "details": Self.fit(track.title) ?? "Unknown title",
            ]
            if let artist = Self.fit(track.artist) { activity["state"] = artist }
            var assets: [String: Any] = [:]
            if let url = track.artworkURL, url.scheme?.lowercased() == "https", url.absoluteString.utf16.count <= 256 {
                assets["large_image"] = url.absoluteString
            }
            if let album = Self.fit(track.album) { assets["large_text"] = album }
            if !assets.isEmpty { activity["assets"] = assets }
            return activity
        }

        /// Discord requires 2 to 128 characters (UTF-16 units). Returns nil for blank text.
        private static func fit(_ text: String) -> String? {
            var out = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !out.isEmpty else { return nil }
            if out.utf16.count > 128 {
                var units = 0
                out = String(out.prefix { units += $0.utf16.count; return units <= 128 })
            }
            // Zero-width space: invisible, and not removed by whitespace trimming.
            while out.utf16.count < 2 { out += "\u{200B}" }
            return out
        }
    }

    private enum Opcode { static let handshake: UInt32 = 0, frame: UInt32 = 1, close: UInt32 = 2, ping: UInt32 = 3, pong: UInt32 = 4 }
    private enum Handshake { case ready, rejected, failed }

    private static let maxFrameLength = 1 << 20
    private static let coalesceDelay = 1.0

    private let directory: String
    private let retryInterval: Double
    private let queue = DispatchQueue(label: "lowkey.discord", qos: .utility)
    private let lock = NSLock()
    private var statusHandler: ((String) -> Void)?

    private var clientID = ""
    private var rejected = false
    private var status = "Off"
    private var desired: Activity?
    private var shown: Activity?                 // what Discord currently displays for us
    private var fd: Int32 = -1
    private var reader: DispatchSourceRead?      // owns fd once connected
    private var buffer = Data()
    private var flushTimer: DispatchSourceTimer?
    private var retryTimer: DispatchSourceTimer?
    private var lastReconnect: DispatchTime?

    convenience init() { self.init(directory: NSTemporaryDirectory()) }

    init(directory: String, retryInterval: Double = 30) {
        self.directory = directory
        self.retryInterval = retryInterval
    }

    deinit {
        flushTimer?.cancel()
        retryTimer?.cancel()
        reader?.cancel()
    }

    func configure(clientID id: String) {
        let id = id.trimmingCharacters(in: .whitespacesAndNewlines)
        queue.async { [weak self] in self?.reconfigure(id) }
    }

    func update(_ now: NowPlaying?) {
        let activity = Activity(now)
        queue.async { [weak self] in self?.setDesired(activity) }
    }

    // MARK: state (on queue)

    private func reconfigure(_ id: String) {
        if id == clientID, fd >= 0 { return }
        if fd >= 0, shown != nil { _ = sendActivity(nil) }
        disconnect()
        flushTimer?.cancel(); flushTimer = nil
        retryTimer?.cancel(); retryTimer = nil
        lastReconnect = nil
        rejected = false
        clientID = id
        guard !id.isEmpty else { setStatus("Off"); return }
        // Try once even when nothing is playing, so the user sees whether the ID works.
        if connect() { flush() } else { scheduleRetryIfPlaying() }
    }

    private func setDesired(_ activity: Activity?) {
        desired = activity
        if activity == nil { retryTimer?.cancel(); retryTimer = nil }
        guard !clientID.isEmpty, !rejected, retryTimer == nil, flushTimer == nil, !isCurrent else { return }
        flushTimer = timer(after: Self.coalesceDelay, leeway: 0.1) { $0.flushTimer = nil; $0.flush() }
    }

    private var isCurrent: Bool {
        guard let desired else { return shown == nil }
        return shown.map(desired.matches) ?? false
    }

    private func flush() {
        guard !clientID.isEmpty, !rejected, !isCurrent else { return }
        if fd < 0, !connect() { scheduleRetryIfPlaying(); return }
        if !sendActivity(desired) { connectionLost() }
    }

    /// Reconnects once right away; if that was already tried recently, waits for the retry timer.
    private func connectionLost() {
        disconnect()
        guard !clientID.isEmpty, !rejected else { return }
        setStatus("Waiting for Discord")
        guard desired != nil else { return }
        let now = DispatchTime.now()
        if let last = lastReconnect, now < last + retryInterval { scheduleRetryIfPlaying(); return }
        lastReconnect = now
        if !connect() || !sendActivity(desired) {
            disconnect()
            if !rejected { setStatus("Waiting for Discord") }
            scheduleRetryIfPlaying()
        }
    }

    private func scheduleRetryIfPlaying() {
        guard desired != nil, !rejected, !clientID.isEmpty, retryTimer == nil else { return }
        retryTimer = timer(after: retryInterval, leeway: retryInterval / 10) { $0.retryTimer = nil; $0.flush() }
    }

    private func timer(after seconds: Double, leeway: Double, _ action: @escaping (DiscordPresence) -> Void) -> DispatchSourceTimer {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + seconds, leeway: .milliseconds(Int(leeway * 1000)))
        t.setEventHandler { [weak self] in if let self { action(self) } }
        t.resume()
        return t
    }

    private func setStatus(_ new: String) {
        guard new != status else { return }
        status = new
        onStatus?(new)
    }

    private func reject() {
        disconnect()
        rejected = true
        retryTimer?.cancel(); retryTimer = nil
        flushTimer?.cancel(); flushTimer = nil
        setStatus("Discord rejected the application ID")
    }

    // MARK: connection (on queue)

    private func connect() -> Bool {
        for index in 0...9 {
            let path = (directory as NSString).appendingPathComponent("discord-ipc-\(index)")
            guard let socket = Self.open(path) else { continue }
            fd = socket
            buffer.removeAll()
            switch handshake() {
            case .ready:
                startReading()
                setStatus("Connected")
                return true
            case .rejected:
                reject()
                return false
            case .failed:
                disconnect()
            }
        }
        setStatus("Waiting for Discord")
        return false
    }

    private static func open(_ path: String) -> Int32? {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        let s = socket(AF_UNIX, SOCK_STREAM, 0)
        guard s >= 0 else { return nil }
        _ = fcntl(s, F_SETFD, FD_CLOEXEC)
        var on: Int32 = 1
        var timeout = timeval(tv_sec: 2, tv_usec: 0)
        let size = socklen_t(MemoryLayout<timeval>.size)
        setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(s, SOL_SOCKET, SO_SNDTIMEO, &timeout, size)
        setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &timeout, size)
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(s, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else { close(s); return nil }
        return s
    }

    private func disconnect() {
        if let reader { reader.cancel() } else if fd >= 0 { close(fd) }   // the reader's cancel handler closes fd
        reader = nil
        fd = -1
        shown = nil
        buffer.removeAll()
    }

    private func handshake() -> Handshake {
        guard send(Opcode.handshake, ["v": 1, "client_id": clientID]) else { return .failed }
        let deadline = DispatchTime.now() + 2
        while DispatchTime.now() < deadline {
            guard let next = nextFrame() else { return .failed }
            guard let (opcode, body) = next.frame else {
                if receive(flags: 0) != .data { return .failed }
                continue
            }
            switch opcode {
            case Opcode.frame:
                if Self.object(body)?["evt"] as? String == "READY" { return .ready }
            case Opcode.close:
                return Self.isRejection(body) ? .rejected : .failed
            case Opcode.ping:
                if !write(Opcode.pong, body) { return .failed }
            default: break
            }
        }
        return .failed
    }

    private func startReading() {
        let socket = fd
        let source = DispatchSource.makeReadSource(fileDescriptor: socket, queue: queue)
        source.setEventHandler { [weak self] in self?.readable() }
        source.setCancelHandler { close(socket) }
        reader = source
        source.resume()
    }

    private func readable() {
        guard fd >= 0 else { return }
        let result = receive(flags: MSG_DONTWAIT)
        while true {
            guard let next = nextFrame() else { connectionLost(); return }
            guard let (opcode, body) = next.frame else { break }
            if opcode == Opcode.close {
                if Self.isRejection(body) { reject() } else { connectionLost() }
                return
            }
            if opcode == Opcode.ping, !write(Opcode.pong, body) { connectionLost(); return }
        }
        if result == .closed { connectionLost() }
    }

    private func sendActivity(_ activity: Activity?) -> Bool {
        let args: [String: Any] = ["pid": Int(getpid()), "activity": activity.map { $0.json as Any } ?? NSNull()]
        guard send(Opcode.frame, ["cmd": "SET_ACTIVITY", "nonce": UUID().uuidString, "args": args]) else { return false }
        shown = activity
        return true
    }

    // MARK: framing

    private struct Parsed { let frame: (UInt32, Data)? }
    private enum Received { case data, nothing, closed }

    private func receive(flags: Int32) -> Received {
        var chunk = [UInt8](repeating: 0, count: 16384)
        while true {
            let n = recv(fd, &chunk, chunk.count, flags)
            if n > 0 { buffer.append(contentsOf: chunk[..<n]); return .data }
            if n == 0 { return .closed }
            if errno == EINTR { continue }
            return errno == EAGAIN ? .nothing : .closed
        }
    }

    /// Returns nil when the stream is invalid, or a nil `frame` when more bytes are needed.
    private func nextFrame() -> Parsed? {
        guard buffer.count >= 8 else { return Parsed(frame: nil) }
        let header = [UInt8](buffer.prefix(8))
        func word(_ at: Int) -> UInt32 { (0..<4).reduce(0) { $0 | UInt32(header[at + $1]) << UInt32(8 * $1) } }
        let length = Int(word(4))
        guard length <= Self.maxFrameLength else { return nil }
        guard buffer.count >= 8 + length else { return Parsed(frame: nil) }
        let body = Data(buffer.dropFirst(8).prefix(length))
        buffer = Data(buffer.dropFirst(8 + length))
        return Parsed(frame: (word(0), body))
    }

    private func send(_ opcode: UInt32, _ object: [String: Any]) -> Bool {
        guard let body = try? JSONSerialization.data(withJSONObject: object) else { return false }
        return write(opcode, body)
    }

    private func write(_ opcode: UInt32, _ body: Data) -> Bool {
        var bytes: [UInt8] = []
        for word in [opcode, UInt32(body.count)] { withUnsafeBytes(of: word.littleEndian) { bytes.append(contentsOf: $0) } }
        bytes.append(contentsOf: body)
        return bytes.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let n = Darwin.send(fd, raw.baseAddress! + offset, raw.count - offset, 0)
                if n > 0 { offset += n } else if n < 0, errno == EINTR { continue } else { return false }
            }
            return true
        }
    }

    private static func object(_ body: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
    }

    /// Close code 4000 means the client ID is invalid; other codes can be temporary.
    private static func isRejection(_ body: Data) -> Bool { object(body)?["code"] as? Int == 4000 }
}
