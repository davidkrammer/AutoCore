import SwiftUI

@main
struct RemoteApp: App {
    @StateObject private var client = RemoteClient()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(client)
                .preferredColorScheme(.dark)
                .tint(Palette.accent)
                .onChange(of: scenePhase, initial: true) { _, phase in
                    // iOS stops background sockets; the client keeps the link a few seconds.
                    if phase == .active { client.becameActive() } else if phase == .background { client.becameInactive() }
                }
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var client: RemoteClient

    var body: some View {
        ZStack {
            if client.state != nil, client.saved != nil {
                MainView()
                    .transition(.opacity)
            } else {
                ConnectView()
                    .transition(.opacity)
            }
        }
        .animation(.smooth(duration: 0.35), value: client.state == nil)
        .background(Palette.canvas.ignoresSafeArea())
        .overlay(alignment: .top) { ToastView() }
    }
}

/// Short answers from the Mac ("Stop automation before manual control").
struct ToastView: View {
    @EnvironmentObject private var client: RemoteClient

    var body: some View {
        ZStack {
            if let toast = client.toast {
                Label(toast.text, systemImage: toast.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(toast.isError ? Palette.warning : Palette.success)
                    .lineLimit(2)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 11)
                    .glassEffect(.regular, in: Capsule())
                    .padding(.horizontal, 20)
                    .transition(.move(edge: .top).combined(with: .opacity).combined(with: .scale(scale: 0.9)))
                    .task(id: toast.id) {
                        try? await Task.sleep(nanoseconds: 2_500_000_000)
                        client.toast = nil
                    }
                    .onTapGesture { client.toast = nil }
            }
        }
        .animation(.bouncy(duration: 0.4), value: client.toast)
    }
}

// MARK: - Finding and pairing the Mac

struct ConnectView: View {
    @EnvironmentObject private var client: RemoteClient

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 28) {
                    hero
                    Group {
                        switch client.phase {
                        case let .pairing(code, mac):
                            pairing(code: code, mac: mac)
                        case let .connecting(message):
                            HStack(spacing: 10) {
                                ProgressView()
                                Text(message).foregroundStyle(.secondary)
                            }
                            .padding(.top, 12)
                        default:
                            VStack(spacing: 14) {
                                if case let .failed(message) = client.phase {
                                    Label(message, systemImage: "exclamationmark.triangle.fill")
                                        .font(.subheadline)
                                        .foregroundStyle(Palette.warning)
                                        .card(tint: Palette.warning)
                                }
                                macList
                            }
                        }
                    }
                    .transition(.blurReplace)
                }
                .animation(.smooth, value: client.phase)
                .padding(20)
            }
            .softEdges()
            .background(Palette.canvas.ignoresSafeArea())
            .toolbar {
                if case .failed = client.phase {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Retry", systemImage: "arrow.clockwise") { client.retry() }
                    }
                }
            }
        }
    }

    private var hero: some View {
        VStack(spacing: 14) {
            Image(systemName: "dot.radiowaves.left.and.right")
                .font(.system(size: 38, weight: .semibold))
                .foregroundStyle(.white)
                .symbolEffect(.variableColor.iterative, options: .repeating, isActive: client.phase == .searching)
                .frame(width: 88, height: 88)
                .background(Palette.primaryGradient, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
                .shadow(color: Palette.accent.opacity(0.35), radius: 24, y: 8)
                .padding(.top, 40)
            Text(RemoteBrand.appName)
                .font(.system(size: 32, weight: .bold, design: .rounded))
            Text("Same Wi-Fi as your Mac.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    private var macList: some View {
        VStack(spacing: 10) {
            if client.macs.isEmpty {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Looking for \(RemoteBrand.macApp)…")
                        .foregroundStyle(.secondary)
                }
                .font(.subheadline)
                .padding(.top, 8)
            }
            ForEach(client.macs) { mac in
                Button {
                    Haptics.tap()
                    client.connect(to: mac)
                } label: {
                    HStack(spacing: 14) {
                        SymbolTile(symbol: "desktopcomputer", size: 42)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(mac.name).font(.headline)
                            Text(mac.macID == client.saved?.macID ? "Allowed" : "Tap to connect")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.bold))
                            .foregroundStyle(.tertiary)
                    }
                    .card(padding: 14)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle())
            }
        }
    }

    private func pairing(code: String, mac: String) -> some View {
        VStack(spacing: 14) {
            Text(code.prefix(3) + " " + code.suffix(3))
                .font(.system(size: 54, weight: .heavy, design: .rounded))
                .monospacedDigit()
                .tracking(3)
                .foregroundStyle(Palette.primaryGradient)
            Text("Click Allow on “\(mac)” if it shows this code.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Cancel", role: .cancel) { client.cancelPairing() }
                .buttonStyle(.glass)
                .padding(.top, 4)
        }
        .card(padding: 24)
    }
}

/// Shrinks a little while pressed.
struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.snappy(duration: 0.18), value: configuration.isPressed)
    }
}
