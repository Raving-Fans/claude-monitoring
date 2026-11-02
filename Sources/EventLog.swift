import Foundation

/// Liest ~/.claude-deck/events.jsonl fortlaufend, haelt den Zustand aktuell und
/// sichert ihn in state.json. Die Datei wird bei Start rotiert, wenn sie gross wird.
final class EventLog {
    let dir: URL
    let eventsURL: URL
    let stateURL: URL
    let store: Store
    private var offset: UInt64 = 0
    private var source: DispatchSourceFileSystemObject?
    private var fd: Int32 = -1
    private var pollTimer: Timer?
    private var saveWork: DispatchWorkItem?
    private var partial = Data()

    init(dir: URL, store: Store) {
        self.dir = dir
        self.eventsURL = dir.appendingPathComponent("events.jsonl")
        self.stateURL = dir.appendingPathComponent("state.json")
        self.store = store
    }

    func start() {
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var savedOffset: UInt64 = 0
        if let data = try? Data(contentsOf: stateURL) { savedOffset = store.restore(from: data) }
        if !fm.fileExists(atPath: eventsURL.path) { fm.createFile(atPath: eventsURL.path, contents: nil) }
        // Nur Events nachholen, die seit dem letzten Sichern dazukamen. Ist die Datei
        // kleiner als gemerkt, wurde sie ersetzt: dann alles neu lesen.
        let size = ((try? fm.attributesOfItem(atPath: eventsURL.path))?[.size] as? UInt64) ?? 0
        offset = size >= savedOffset ? savedOffset : 0
        store.replaying = true
        readNew(initial: true)
        store.replaying = false
        rotateIfLarge()
        watch()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in self?.readNew(initial: false) }
    }

    /// Grosse Datei zur Seite legen: der Zustand steckt schon in state.json.
    private func rotateIfLarge() {
        let fm = FileManager.default
        guard let attrs = try? fm.attributesOfItem(atPath: eventsURL.path), let size = attrs[.size] as? UInt64, size > 3_000_000 else { return }
        let old = dir.appendingPathComponent("events.previous.jsonl")
        try? fm.removeItem(at: old)
        try? fm.moveItem(at: eventsURL, to: old)
        fm.createFile(atPath: eventsURL.path, contents: nil)
        offset = 0
        save()
    }

    private func watch() {
        if fd >= 0 { close(fd) }
        fd = open(eventsURL.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .extend, .delete, .rename], queue: .main)
        src.setEventHandler { [weak self] in
            guard let self = self else { return }
            let flags = src.data
            if flags.contains(.delete) || flags.contains(.rename) {
                // Datei wurde ersetzt: neu oeffnen
                self.offset = 0
                self.watch()
                return
            }
            self.readNew(initial: false)
        }
        src.setCancelHandler { [fd = self.fd] in if fd >= 0 { close(fd) } }
        source?.cancel()
        source = src
        src.resume()
    }

    private func readNew(initial: Bool) {
        guard let h = try? FileHandle(forReadingFrom: eventsURL) else { return }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        if size < offset { offset = 0; partial.removeAll() }
        guard size > offset else { return }
        try? h.seek(toOffset: offset)
        let data = h.readData(ofLength: Int(size - offset))
        offset = size
        consume(data)
    }

    private func consume(_ newData: Data) {
        partial.append(newData)
        var changed = false
        while let nl = partial.firstIndex(of: 0x0A) {
            let line = partial.subdata(in: partial.startIndex..<nl)
            partial.removeSubrange(partial.startIndex...nl)
            guard !line.isEmpty, let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
            store.apply(Event(raw: obj))
            changed = true
        }
        if changed { store.onChange?(); scheduleSave() }
    }

    func scheduleSave() {
        saveWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.save() }
        saveWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: w)
    }

    func save() {
        guard let data = store.snapshot(offset: offset) else { return }
        try? data.write(to: stateURL, options: .atomic)
    }
}
