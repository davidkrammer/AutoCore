import SwiftUI

/// Two tabs: the Mac window's tools, and the live picture. The iPhone,
/// account and Mac sit in a sheet behind the account button.
struct MainView: View {
    @EnvironmentObject private var client: RemoteClient
    @SceneStorage("tab") private var tab = "control"
    @State private var showsSetup = false

    var body: some View {
        TabView(selection: $tab) {
            Tab("Control", systemImage: "square.grid.2x2.fill", value: "control") {
                NavigationStack {
                    ControlTab()
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { WindowToolbar(showsSetup: $showsSetup) }
                }
            }
            Tab("Live", systemImage: "play.rectangle.fill", value: "live") {
                NavigationStack {
                    LiveView()
                        .background(Color.black.ignoresSafeArea())
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { WindowToolbar(showsSetup: $showsSetup) }
                }
            }
        }
        .tabBarMinimizeBehavior(.never)
        .onAppear {
            if tab != "live" && tab != "control" { tab = "control" }
            client.wantsFrames = tab == "live"
        }
        .onChange(of: tab) { _, new in
            Haptics.select()
            client.wantsFrames = new == "live"
        }
        .sheet(isPresented: $showsSetup) {
            SetupSheet()
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
        .overlay(alignment: .top) { connectionBanner }
    }

    @ViewBuilder private var connectionBanner: some View {
        ZStack {
            if case let .connecting(message) = client.phase {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(message).font(.footnote.weight(.semibold))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .glassEffect(.regular, in: Capsule())
                .padding(.top, 54)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.smooth, value: client.phase)
    }
}

private struct ControlTab: View {
    @EnvironmentObject private var client: RemoteClient

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ModeBar()
                if let panel = client.state?.panel {
                    PanelView(panel: panel)
                        .id(client.state?.mode)
                        .transition(.opacity.combined(with: .offset(y: 8)))
                } else {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 60)
                }
            }
            .animation(.smooth(duration: 0.3), value: client.state?.mode)
            .padding(.horizontal, 16)
            .padding(.bottom, 30)
        }
        .softEdges()
        .scrollDismissesKeyboard(.interactively)
        .background(Palette.canvas.ignoresSafeArea())
    }
}

/// The Mac window's tabs as icons; the chosen one shows its name. A
/// running tool locks the others like on the Mac.
struct ModeBar: View {
    @EnvironmentObject private var client: RemoteClient
    @Namespace private var selection

    var body: some View {
        let window = client.selectedSummary
        let current = client.currentMode
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(window?.modes ?? []) { mode in
                    let selected = mode.id == current
                    let locked = window?.lockedMode != nil && window?.lockedMode != mode.id
                    let tint = Palette.tint(mode.tint ?? "accent")
                    Button {
                        guard !selected else { return }
                        Haptics.select()
                        client.select(mode: mode.id)
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: mode.symbol ?? "circle")
                                .font(.system(size: 16, weight: .semibold))
                            if selected {
                                Text(mode.title)
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                                    .fixedSize()
                                    .transition(.opacity.combined(with: .scale(scale: 0.8, anchor: .leading)))
                            }
                        }
                        .foregroundStyle(selected ? Color.white : tint)
                        .frame(minWidth: 44, minHeight: 44)
                        .padding(.horizontal, selected ? 16 : 0)
                        .background {
                            if selected {
                                Capsule().fill(tint.gradient)
                                    .matchedGeometryEffect(id: "selected", in: selection)
                                    .shadow(color: tint.opacity(0.4), radius: 10, y: 4)
                            } else {
                                Capsule().fill(Palette.surface)
                            }
                        }
                        .overlay(alignment: .topTrailing) {
                            if locked {
                                Image(systemName: "lock.fill")
                                    .font(.system(size: 8, weight: .bold))
                                    .foregroundStyle(.secondary)
                                    .offset(x: -4, y: 4)
                            }
                        }
                        .contentShape(Capsule())
                    }
                    .buttonStyle(PressStyle())
                    .disabled(locked)
                    .opacity(locked ? 0.35 : 1)
                    .accessibilityLabel(Text(mode.title))
                }
            }
            .padding(.vertical, 6)
            .animation(.snappy(duration: 0.3), value: current)
        }
        .scrollClipDisabled()
    }
}

/// Account button (opens the iPhone & Mac sheet) and the window's name; a
/// menu switches between windows.
struct WindowToolbar: ToolbarContent {
    @EnvironmentObject private var client: RemoteClient
    @Binding var showsSetup: Bool

    var body: some ToolbarContent {
        let window = client.selectedSummary
        ToolbarItem(placement: .topBarLeading) {
            Button {
                showsSetup = true
            } label: {
                AccountBadge(name: window?.account, size: 30)
                    .overlay(alignment: .bottomTrailing) {
                        Circle()
                            .fill(Palette.link(window?.link))
                            .frame(width: 10, height: 10)
                            .overlay(Circle().stroke(Color.black, lineWidth: 2))
                            .offset(x: 1, y: 1)
                    }
            }
            .accessibilityLabel(Text("iPhone and Mac"))
        }
        .sharedBackgroundVisibility(.hidden)
        ToolbarItem(placement: .principal) {
            let windows = client.state?.windows ?? []
            Menu {
                ForEach(windows) { item in
                    Button {
                        client.select(window: item.id)
                    } label: {
                        Label(item.account.map { "\($0) · \(item.name)" } ?? item.name,
                              systemImage: item.id == window?.id ? "checkmark" : "iphone")
                    }
                }
            } label: {
                VStack(spacing: 0) {
                    HStack(spacing: 4) {
                        Text(window?.account ?? window?.name ?? RemoteBrand.macApp)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        if windows.count > 1 {
                            Image(systemName: "chevron.down")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .foregroundStyle(.primary)
                    if let activity = window?.activity {
                        Text(activity)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(Palette.accent)
                            .lineLimit(1)
                            .contentTransition(.opacity)
                    }
                }
            }
            .disabled(windows.count < 2)
        }
    }
}

/// The window's iPhone (connect or disconnect), its account, the other
/// windows, and the Mac.
struct SetupSheet: View {
    @EnvironmentObject private var client: RemoteClient
    @Environment(\.dismiss) private var dismiss
    @State private var forgetting = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let windows = client.state?.windows, windows.count > 1 {
                        windowPicker(windows)
                    }
                    if let setup = client.state?.setup {
                        PanelView(panel: setup, showsSubtitle: true)
                    }
                    macCard
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 30)
            }
            .softEdges()
            .background(Palette.canvas.ignoresSafeArea())
            .navigationTitle("iPhone & Mac")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }
                }
            }
            .alert("Forget this Mac?", isPresented: $forgetting) {
                Button("Cancel", role: .cancel) {}
                Button("Forget", role: .destructive) { client.forgetMac() }
            } message: {
                Text("To connect again, allow this iPhone on the Mac once more.")
            }
        }
    }

    private func windowPicker(_ windows: [RemoteWindow]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(windows.enumerated()), id: \.element.id) { index, window in
                if index > 0 { Divider().padding(.leading, 46) }
                Button {
                    Haptics.select()
                    client.select(window: window.id)
                } label: {
                    HStack(spacing: 12) {
                        AccountBadge(name: window.account, size: 34)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(window.account ?? window.name).font(.subheadline.weight(.semibold))
                            Text(window.activity ?? window.linkSummary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        if window.id == client.selectedSummary?.id {
                            Image(systemName: "checkmark")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(Palette.accent)
                        }
                    }
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .card(padding: 12)
    }

    private var macCard: some View {
        HStack(spacing: 12) {
            SymbolTile(symbol: "desktopcomputer", size: 34)
            VStack(alignment: .leading, spacing: 1) {
                Text(client.state?.macName ?? client.saved?.name ?? "Mac").font(.subheadline.weight(.semibold))
                Text("\(RemoteBrand.macApp) \(client.state?.appVersion ?? "")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button(role: .destructive) {
                forgetting = true
            } label: {
                Label("Forget", systemImage: "trash")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Palette.danger)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Palette.danger.opacity(0.14), in: Capsule())
            }
            .buttonStyle(PressStyle())
        }
        .card(padding: 12)
    }
}
