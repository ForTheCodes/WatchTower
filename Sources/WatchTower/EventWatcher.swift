import Foundation

/// Watches ~/.watchtower/events for files written by the hook script,
/// turns them into HookEvents (oldest first) and deletes them.
@MainActor
final class EventWatcher {
    private let dir: URL
    private let handler: ([HookEvent]) -> Void
    private var source: DispatchSourceFileSystemObject?
    private var timer: Timer?

    init(dir: URL, handler: @escaping ([HookEvent]) -> Void) {
        self.dir = dir
        self.handler = handler
    }

    func start() {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let fd = open(dir.path, O_EVTONLY)
        if fd >= 0 {
            let src = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd, eventMask: [.write, .rename], queue: .main
            )
            src.setEventHandler { [weak self] in
                MainActor.assumeIsolated { self?.drain() }
            }
            src.setCancelHandler { close(fd) }
            src.resume()
            source = src
        }

        // Safety net in case a file-system notification is missed.
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.drain() }
        }
        drain()
    }

    func drain() {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.creationDateKey], options: [.skipsHiddenFiles]
        ) else { return }

        let files = urls.filter { $0.pathExtension == "json" }
        guard !files.isEmpty else { return }

        let dated: [(url: URL, date: Date)] = files.map { url in
            let date = (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            return (url, date)
        }.sorted { a, b in
            a.date != b.date ? a.date < b.date : a.url.lastPathComponent < b.url.lastPathComponent
        }

        var events: [HookEvent] = []
        for item in dated {
            defer { try? fm.removeItem(at: item.url) }
            guard let data = try? Data(contentsOf: item.url),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let name = object["wt_event"] as? String else { continue }

            let ttyString = object["wt_tty"] as? String ?? ""
            let pid = (object["wt_pid"] as? NSNumber)?.int32Value
            events.append(HookEvent(
                name: name,
                tty: ttyString.isEmpty ? nil : ttyString,
                pid: pid,
                time: item.date,
                payload: object["payload"] as? [String: Any] ?? [:]
            ))
        }
        if !events.isEmpty { handler(events) }
    }
}
