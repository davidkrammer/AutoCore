import CryptoKit
import Foundation
import Network
import Security
import UIKit

/// A Mac running the app, found on the Wi-Fi.
struct FoundMac: Identifiable, Equatable {
    let id: String
    let name: String
    let macID: UUID?
    let endpoint: NWEndpoint
}

/// The Mac this iPhone is allowed to control, kept in the Keychain.
struct SavedMac: Codable, Equatable {
    var macID: UUID
    var name: String
    var key: Data
    /// The Bonjour service name, to connect at launch without browsing first.
    var service: String?
}

/// Talks to the app on the Mac: finds it, pairs once, then keeps the
/// connection while the app is open and shows what the Mac sends.
@MainActor
final class RemoteClient: ObservableObject {
    enum Phase: Equatable {
        case searching
        case connecting(String)
        case pairing(code: String, mac: String)
        case connected
        case failed(String)
    }

    @Published private(set) var phase = Phase.searching
    @Published private(set) var macs: [FoundMac] = []
    @Published private(set) var saved: SavedMac? = Keychain.loadMac()
    @Published private(set) var state: RemoteState?
    @Published private(set) var frame: UIImage?
    @Published private(set) var frameWindow: UUID?
    @Published var toast: Toast?
    /// The window the Remote looks at.
    @Published private(set) var selectedWindow: UUID?
    /// Whether the live picture is on screen.
    @Published var wantsFrames = false { didSet { if wantsFrames != oldValue { sendWatch() } } }
    /// The demo for screenshots: sample data, no network.
    let isDemo = ProcessInfo.processInfo.arguments.contains("--remote-demo")

    struct Toast: Equatable, Identifiable {
        let id = UUID()
        let text: String
        let isError: Bool
    }

    private var browser: NWBrowser?
    private var link: RemoteLink?
    private var reconnectTask: Task<Void, Never>?
    private var connectTimeout: Task<Void, Never>?
    private var isActive = true
    private var pingTask: Task<Void, Never>?
    /// Keeps the connection for a short while in the background, so a quick
    /// look at another app needs no reconnect.
    private var backgroundTask = UIBackgroundTaskIdentifier.invalid
    private var closeTask: Task<Void, Never>?
    /// Settings and the tab just tapped, shown until the Mac answers.
    @Published private(set) var pending: [String: RemoteValue] = [:]
    @Published private(set) var pendingMode: String?
    private var pendingTimes: [String: Date] = [:]
    private var pendingModeTime = Date.distantPast
    private var lastFrameAt = Date.distantPast
    private let remoteID: UUID = {
        let key = "remoteID"
        if let stored = UserDefaults.standard.string(forKey: key), let id = UUID(uuidString: stored) { return id }
        let id = UUID()
        UserDefaults.standard.set(id.uuidString, forKey: key)
        return id
    }()

    var selectedSummary: RemoteWindow? {
        state?.windows.first { $0.id == selectedWindow } ?? state?.windows.first
    }

    init() {
        if isDemo { loadDemo() }
    }

    // MARK: - Lifecycle

    func becameActive() {
        guard !isDemo else { return }
        isActive = true
        closeTask?.cancel()
        closeTask = nil
        endBackgroundTask()
        startBrowsing()
        if link == nil {
            connectToSavedIfFound()
            // Straight to the saved Mac by name; browsing only if that fails.
            if link == nil, let saved, let service = saved.service {
                connect(to: FoundMac(id: service + saved.macID.uuidString, name: service, macID: saved.macID,
                                     endpoint: .service(name: service, type: RemoteWire.serviceType, domain: "local.", interface: nil)))
            }
        } else if case .connected = phase {
            sendWatch()
        }
    }

    func becameInactive() {
        guard !isDemo else { return }
        isActive = false
        reconnectTask?.cancel()
        browser?.cancel()
        browser = nil
        // No picture in the background; the connection stays a little longer.
        if case .connected = phase { send(.watch(window: selectedWindow, mode: nil, frames: false)) }
        endBackgroundTask()
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Remote") { [weak self] in
            MainActor.assumeIsolated { self?.closeNow() }
        }
        closeTask?.cancel()
        closeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 25_000_000_000)
            guard !Task.isCancelled else { return }
            self?.closeNow()
        }
    }

    private func closeNow() {
        closeTask?.cancel()
        closeTask = nil
        if !isActive {
            pingTask?.cancel()
            connectTimeout?.cancel()
            link?.close(nil)
            link = nil
            frame = nil
            if case .connected = phase { phase = .connecting(NSLocalizedString("Reconnecting…", comment: "")) }
        }
        endBackgroundTask()
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    private func startBrowsing() {
        guard browser == nil else { return }
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: RemoteWire.serviceType, domain: nil), using: .tcp)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let found = results.compactMap { result -> FoundMac? in
                guard case let .service(name, _, _, _) = result.endpoint else { return nil }
                var macID: UUID?
                if case let .bonjour(txt) = result.metadata, let id = txt["id"] { macID = UUID(uuidString: id) }
                return FoundMac(id: name + (macID?.uuidString ?? ""), name: name, macID: macID, endpoint: result.endpoint)
            }.sorted { $0.name < $1.name }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.macs = found
                    self?.connectToSavedIfFound()
                }
            }
        }
        browser.stateUpdateHandler = { [weak self] state in
            if case let .failed(error) = state {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.phase = .failed(error.localizedDescription) }
                }
            }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    private func connectToSavedIfFound() {
        guard isActive, link == nil, let saved,
              let mac = macs.first(where: { $0.macID == saved.macID }) else { return }
        connect(to: mac)
    }

    // MARK: - Connecting

    func connect(to mac: FoundMac) {
        guard !isDemo else { return }
        reconnectTask?.cancel()
        link?.close(nil)
        phase = .connecting(String(format: NSLocalizedString("Connecting to %@…", comment: ""), mac.name))
        let parameters = NWParameters.tcp
        if let tcp = parameters.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options {
            tcp.enableKeepalive = true
            tcp.keepaliveIdle = 5
            tcp.keepaliveInterval = 2
            tcp.keepaliveCount = 3
            tcp.noDelay = true
        }
        let connection = NWConnection(to: mac.endpoint, using: parameters)
        let link = RemoteLink(connection: connection, label: "remote")
        self.link = link
        // A Mac that moved or sleeps: give up quickly and browse instead.
        connectTimeout?.cancel()
        connectTimeout = Task { [weak self, weak link] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled, let self, let link, self.link === link, !link.isEncrypted else { return }
            link.close(NSLocalizedString("The Mac did not answer.", comment: ""))
        }
        let privateKey = Curve25519.KeyAgreement.PrivateKey()
        let nonce = RemoteCipher.randomNonce()
        let hasKey = saved?.macID == mac.macID && saved != nil
        var welcomed = false
        let hello = RemoteHello(version: RemoteWire.version, remoteID: remoteID, name: Self.displayName,
                                model: Self.modelName, hasKey: hasKey,
                                publicKey: privateKey.publicKey.rawRepresentation, nonce: nonce)
        link.onReady = { link.sendJSON(hello) }
        link.onMessage = { [weak self] data in
            if !welcomed {
                welcomed = true
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self?.welcome(data, link: link, mac: mac, privateKey: privateKey, nonce: nonce)
                    }
                }
                return
            }
            self?.received(data, link: link)
        }
        link.onClose = { [weak self] reason in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.closed(link: link, mac: mac, reason: reason) }
            }
        }
        link.start()
    }

    private func welcome(_ data: Data, link: RemoteLink, mac: FoundMac,
                         privateKey: Curve25519.KeyAgreement.PrivateKey, nonce: Data) {
        guard self.link === link else { return }
        guard let welcome = try? JSONDecoder.remote.decode(RemoteWelcome.self, from: data),
              let serverKey = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: welcome.publicKey),
              let shared = try? privateKey.sharedSecretFromKeyAgreement(with: serverKey) else {
            link.close(NSLocalizedString("The Mac answered something unreadable.", comment: ""))
            return
        }
        switch welcome.mode {
        case .rejected:
            phase = .failed(welcome.message ?? NSLocalizedString("The Mac refused the connection.", comment: ""))
            self.link = nil
            link.close(nil)
        case .session:
            guard let saved, saved.macID == welcome.macID else {
                link.close(nil)
                return
            }
            link.encrypt(with: RemoteCipher(shared: shared, pairKey: saved.key, clientNonce: nonce,
                                            serverNonce: welcome.nonce, isServer: false))
            if saved.name != welcome.macName || saved.service != mac.name {
                self.saved?.name = welcome.macName
                self.saved?.service = mac.name
                Keychain.saveMac(self.saved)
            }
            connectTimeout?.cancel()
            phase = .connected
            sendWatch()
            startPing()
        case .pairing:
            link.encrypt(with: RemoteCipher(shared: shared, pairKey: nil, clientNonce: nonce,
                                            serverNonce: welcome.nonce, isServer: false))
            connectTimeout?.cancel()
            pendingPair = SavedMac(macID: welcome.macID, name: welcome.macName,
                                   key: RemoteCipher.pairKey(shared: shared, clientNonce: nonce, serverNonce: welcome.nonce),
                                   service: mac.name)
            phase = .pairing(code: RemoteCipher.pairingCode(shared: shared, clientNonce: nonce, serverNonce: welcome.nonce),
                             mac: welcome.macName)
        }
    }

    private var pendingPair: SavedMac?

    /// On the link's queue.
    nonisolated private func received(_ data: Data, link: RemoteLink) {
        switch RemotePayload.decode(data) {
        case let .frame(window, jpeg)?:
            if let ack = RemotePayload.json(RemoteCommand.frameReceived) { link.send(ack) }
            guard let image = UIImage(data: jpeg)?.preparingForDisplay() else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard self.link === link else { return }
                    self.frame = image
                    self.frameWindow = window
                    self.lastFrameAt = Date()
                }
            }
        case let .json(body)?:
            guard let event = try? JSONDecoder.remote.decode(RemoteEvent.self, from: body) else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.handle(event, link: link) }
            }
        case nil:
            break
        }
    }

    private func handle(_ event: RemoteEvent, link: RemoteLink) {
        guard self.link === link else { return }
        switch event {
        case let .state(state):
            if selectedWindow == nil || !state.windows.contains(where: { $0.id == selectedWindow }) {
                let remembered = UserDefaults.standard.string(forKey: "windowName")
                selectedWindow = state.windows.first { $0.name == remembered }?.id ?? state.window ?? state.windows.first?.id
                if selectedWindow != state.window { sendWatch() }
            }
            self.state = state
            // The Mac has answered what was tapped.
            let now = Date()
            pendingTimes = pendingTimes.filter { now.timeIntervalSince($0.value) < 0.35 }
            pending = pending.filter { pendingTimes[$0.key] != nil }
            if pendingMode != nil, now.timeIntervalSince(pendingModeTime) >= 0.35 { pendingMode = nil }
        case let .result(ok, message):
            if case .pairing = phase {
                phase = .failed(message)
                return
            }
            if !ok {
                // Show the Mac's value again.
                pending.removeAll()
                pendingTimes.removeAll()
                pendingMode = nil
                Haptics.warning()
            }
            toast = Toast(text: message, isError: !ok)
        case .paired:
            guard let pendingPair else { return }
            saved = pendingPair
            Keychain.saveMac(pendingPair)
            self.pendingPair = nil
            phase = .connecting(NSLocalizedString("Allowed. Connecting…", comment: ""))
            self.link = nil
            link.close(nil)
            Task {
                try? await Task.sleep(nanoseconds: 600_000_000)
                self.connectToSavedIfFound()
            }
        case .pong:
            break
        }
    }

    private func closed(link: RemoteLink, mac: FoundMac, reason: String?) {
        guard self.link === link else { return }
        self.link = nil
        pingTask?.cancel()
        connectTimeout?.cancel()
        frame = nil
        guard isActive else { return }
        if case .pairing = phase {
            phase = .failed(reason ?? NSLocalizedString("The Mac closed the connection.", comment: ""))
            return
        }
        if case .failed = phase { return }
        guard saved != nil else {
            phase = .failed(reason ?? NSLocalizedString("The connection ended.", comment: ""))
            return
        }
        phase = .connecting(NSLocalizedString("Reconnecting…", comment: ""))
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard let self, !Task.isCancelled, self.isActive, self.link == nil else { return }
            // Bonjour may have lost the Mac for a moment; browse again.
            self.browser?.cancel()
            self.browser = nil
            self.startBrowsing()
            if let mac = self.macs.first(where: { $0.macID == self.saved?.macID }) { self.connect(to: mac) }
        }
    }

    private func startPing() {
        pingTask?.cancel()
        pingTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                self?.send(.ping)
            }
        }
    }

    func cancelPairing() {
        link?.close(nil)
        link = nil
        pendingPair = nil
        phase = .searching
    }

    func forgetMac() {
        Keychain.saveMac(nil)
        saved = nil
        link?.close(nil)
        link = nil
        state = nil
        frame = nil
        phase = .searching
    }

    func retry() {
        phase = .searching
        browser?.cancel()
        browser = nil
        startBrowsing()
        connectToSavedIfFound()
    }

    // MARK: - Commands

    private func send(_ command: RemoteCommand) {
        guard let link, link.isEncrypted, let payload = RemotePayload.json(command) else { return }
        link.send(payload)
    }

    func select(window: UUID) {
        selectedWindow = window
        if let name = state?.windows.first(where: { $0.id == window })?.name {
            UserDefaults.standard.set(name, forKey: "windowName")
        }
        frame = nil
        sendWatch()
    }

    func select(mode: String) {
        guard let window = selectedWindow else { return }
        if isDemo { state?.mode = mode; return }
        pendingMode = mode
        let time = Date()
        pendingModeTime = time
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if self?.pendingModeTime == time { self?.pendingMode = nil }
        }
        send(.watch(window: window, mode: mode, frames: wantsFrames))
    }

    /// The tab on screen: the one just tapped until the Mac shows it.
    var currentMode: String? { pendingMode ?? state?.mode }

    private func sendWatch() {
        guard case .connected = phase else { return }
        send(.watch(window: selectedWindow, mode: nil, frames: wantsFrames))
    }

    func tap(_ point: CGPoint) {
        guard let window = selectedWindow else { return }
        send(.tap(window: window, x: Double(point.x), y: Double(point.y)))
    }

    func drag(from start: CGPoint, to end: CGPoint, duration: Double) {
        guard let window = selectedWindow else { return }
        send(.drag(window: window, fromX: Double(start.x), fromY: Double(start.y),
                   toX: Double(end.x), toY: Double(end.y), duration: duration))
    }

    /// A drag as the finger drew it.
    func drag(path: TouchPath) {
        guard let window = selectedWindow, path.samples.count > 1 else { return }
        send(.path(window: window, path: path))
    }

    /// A quick action's button, or one of its options.
    func quick(_ id: String, option: String? = nil) {
        guard let window = selectedWindow else { return }
        send(.quick(window: window, id: id, option: option))
    }

    func type(_ text: String) {
        guard let window = selectedWindow, !text.isEmpty else { return }
        send(.type(window: window, text: text))
    }

    func set(_ key: String, _ value: RemoteValue) {
        guard let window = state?.window else { return }
        pending[key] = value
        let time = Date()
        pendingTimes[key] = time
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard let self, self.pendingTimes[key] == time else { return }
            self.pendingTimes[key] = nil
            self.pending[key] = nil
        }
        send(.set(window: window, key: key, value: value))
    }

    func perform(_ action: String) {
        guard let window = state?.window else { return }
        send(.action(window: window, id: action))
    }

    var frameIsStale: Bool { Date().timeIntervalSince(lastFrameAt) > 3 }

    /// iOS only tells apps "iPhone"; the model says more on the Mac.
    private static var displayName: String {
        let name = UIDevice.current.name
        guard name == "iPhone" || name.isEmpty else { return name }
        let models = ["iPhone18,1": "iPhone 17 Pro", "iPhone18,2": "iPhone 17 Pro Max", "iPhone18,3": "iPhone 17",
                      "iPhone18,4": "iPhone Air", "iPhone17,1": "iPhone 16 Pro", "iPhone17,2": "iPhone 16 Pro Max",
                      "iPhone17,3": "iPhone 16", "iPhone17,4": "iPhone 16 Plus", "iPhone17,5": "iPhone 16e",
                      "iPhone16,1": "iPhone 15 Pro", "iPhone16,2": "iPhone 15 Pro Max", "iPhone15,4": "iPhone 15",
                      "iPhone15,5": "iPhone 15 Plus", "iPhone11,2": "iPhone XS", "iPhone11,6": "iPhone XS Max"]
        #if targetEnvironment(simulator)
        return "iPhone Simulator"
        #else
        return models[modelName] ?? modelName
        #endif
    }

    private static var modelName: String {
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { buffer in
            String(decoding: buffer.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
    }

    // MARK: - Demo

    private func loadDemo() {
        guard let url = Bundle.main.url(forResource: "demo-state", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let state = try? JSONDecoder.remote.decode(RemoteState.self, from: data) else {
            phase = .searching
            return
        }
        self.state = state
        selectedWindow = state.window
        saved = SavedMac(macID: UUID(), name: state.macName, key: Data())
        phase = .connected
        if let image = Bundle.main.url(forResource: "demo-frame", withExtension: "jpg").flatMap({ UIImage(contentsOfFile: $0.path) }) {
            frame = image
            frameWindow = state.window
            lastFrameAt = .distantFuture
        }
    }
}

/// The paired Mac's key, only on this iPhone.
enum Keychain {
    /// The Keychain item for the pairing key: this app's bundle ID.
    private static let service = Bundle.main.bundleIdentifier ?? "autocore.remote"
    private static let account = "mac"

    static func loadMac() -> SavedMac? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service, kSecAttrAccount as String: account,
                                    kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(SavedMac.self, from: data)
    }

    static func saveMac(_ mac: SavedMac?) {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service, kSecAttrAccount as String: account]
        SecItemDelete(query as CFDictionary)
        guard let mac, let data = try? JSONEncoder().encode(mac) else { return }
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
    }
}
