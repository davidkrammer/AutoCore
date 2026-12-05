import SwiftUI

/// The mirrored iPhone, live. A tap here is a tap there; a drag plays on
/// the iPhone as drawn, with its speed and curves.
struct LiveView: View {
    @EnvironmentObject private var client: RemoteClient
    @State private var dragLine: [CGPoint] = []
    @State private var pathRecorder = TouchPathRecorder()
    @State private var ripple: Ripple?
    @State private var typing = false
    @State private var typed = ""

    struct Ripple: Identifiable, Equatable {
        let id = UUID()
        let point: CGPoint
    }

    private var window: RemoteWindow? { client.selectedSummary }

    var body: some View {
        GeometryReader { geometry in
            let aspect = window?.aspect ?? (1242.0 / 2688.0)
            let rect = Self.fit(aspect: aspect, in: CGRect(origin: .zero, size: geometry.size))
            ZStack(alignment: .topLeading) {
                Color.black
                if let frame = client.frame, client.frameWindow == window?.id {
                    Image(uiImage: frame)
                        .resizable()
                        .interpolation(.medium)
                        .frame(width: rect.width, height: rect.height)
                        .clipShape(RoundedRectangle(cornerRadius: 30, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 30, style: .continuous).strokeBorder(Palette.hairline))
                        .position(x: rect.midX, y: rect.midY)
                        .accessibilityLabel(Text("Mirrored iPhone screen"))
                    if dragLine.count > 1 {
                        Path { path in path.addLines(dragLine) }
                            .stroke(Palette.accent.opacity(0.9),
                                    style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
                            .allowsHitTesting(false)
                    }
                    if let window, window.controlReady, !window.busy, let quick = window.quick, !quick.isEmpty {
                        QuickButtons(actions: quick)
                            .position(x: rect.maxX - 34, y: rect.minY + rect.height * 0.70)
                    }
                    if let ripple {
                        Circle()
                            .stroke(Palette.accent, lineWidth: 3)
                            .frame(width: 44, height: 44)
                            .position(ripple.point)
                            .transition(.scale(scale: 0.4).combined(with: .opacity))
                            .id(ripple.id)
                    }
                } else {
                    placeholder
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)
                }
            }
            .contentShape(Rectangle())
            .gesture(gesture(in: rect))
        }
        .overlay(alignment: .top) { runBanner }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { keyboardButton }
        }
        .alert("Type on the iPhone", isPresented: $typing) {
            TextField("Text", text: $typed)
            Button("Cancel", role: .cancel) { typed = "" }
            Button("Send") {
                client.type(typed)
                typed = ""
            }
        } message: {
            Text("Tap a text field on the iPhone first.")
        }
    }

    @ViewBuilder private var placeholder: some View {
        VStack(spacing: 12) {
            if let window, !window.mirroring {
                Image(systemName: "iphone.slash")
                    .font(.system(size: 40, weight: .light))
                    .foregroundStyle(.secondary)
                Text("No iPhone mirrored")
                    .font(.headline)
                Text("Tap the account button to connect one.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ProgressView()
                Text("Loading…")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 30, style: .continuous))
    }

    /// What runs, with Stop, so the picture stays free for watching.
    @ViewBuilder private var runBanner: some View {
        if let status = runningStatus {
            HStack(spacing: 10) {
                StatusDot(color: Palette.tint(status.tint), pulsing: true)
                    .padding(.leading, 4)
                VStack(alignment: .leading, spacing: 0) {
                    Text(status.pill)
                        .font(.caption2.weight(.heavy))
                        .tracking(0.6)
                        .foregroundStyle(Palette.tint(status.tint))
                    Text(status.title)
                        .font(.footnote.weight(.semibold))
                        .lineLimit(1)
                        .contentTransition(.opacity)
                }
                Spacer(minLength: 4)
                if let stop = status.actions.first(where: { $0.style == .destructive }) {
                    Button {
                        Haptics.tap()
                        client.perform(stop.id)
                    } label: {
                        Image(systemName: stop.symbol ?? "stop.fill")
                            .font(.footnote.weight(.bold))
                            .foregroundStyle(.white)
                            .frame(width: 36, height: 36)
                            .background(Palette.danger.gradient, in: Circle())
                    }
                    .buttonStyle(PressStyle())
                    .accessibilityLabel(Text(stop.title))
                }
            }
            .padding(.leading, 12)
            .padding(.trailing, 6)
            .padding(.vertical, 6)
            .glassEffect(.regular, in: Capsule())
            .padding(.horizontal, 16)
            .padding(.top, 4)
        } else if let window, window.busy {
            Label("Taps are off while a run controls the iPhone", systemImage: "hand.raised.slash")
                .font(.footnote.weight(.medium))
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .glassEffect(.regular, in: Capsule())
                .padding(.top, 4)
        }
    }

    private var runningStatus: RemoteStatus? {
        guard client.state?.window == window?.id else { return nil }
        for block in client.state?.panel?.blocks ?? [] {
            if case let .status(status) = block.kind, status.actions.contains(where: { $0.style == .destructive }) {
                return status
            }
        }
        return nil
    }

    private var keyboardButton: some View {
        Button {
            typing = true
        } label: {
            Image(systemName: "keyboard")
        }
        .disabled(window?.controlReady != true || window?.busy == true)
        .accessibilityLabel(Text("Type on the iPhone"))
    }

    private func gesture(in rect: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { value in
                guard rect.contains(value.startLocation) else { return }
                let point = Self.normalized(value.location, in: rect)
                pathRecorder.add(x: point.x, y: point.y, at: value.time)
                if Self.distance(value.startLocation, value.location) >= 12 || !dragLine.isEmpty {
                    dragLine.append(value.location)
                }
            }
            .onEnded { value in
                defer {
                    dragLine = []
                    pathRecorder.reset()
                }
                guard client.frame != nil, rect.contains(value.startLocation) else { return }
                let start = Self.normalized(value.startLocation, in: rect)
                if dragLine.isEmpty, Self.distance(value.startLocation, value.location) < 12 {
                    Haptics.tap()
                    withAnimation(.easeOut(duration: 0.35)) { ripple = Ripple(point: value.startLocation) }
                    Task {
                        try? await Task.sleep(nanoseconds: 400_000_000)
                        withAnimation { ripple = nil }
                    }
                    client.tap(start)
                } else {
                    let end = Self.normalized(value.location, in: rect)
                    pathRecorder.add(x: end.x, y: end.y, at: value.time)
                    // As drawn and as fast, so a flick stays a flick.
                    Haptics.tap()
                    client.drag(path: pathRecorder.path)
                }
            }
    }

    static func fit(aspect: Double, in bounds: CGRect) -> CGRect {
        let inset = bounds.insetBy(dx: 10, dy: 8)
        guard aspect > 0, inset.width > 0, inset.height > 0 else { return inset }
        var width = inset.width
        var height = width / aspect
        if height > inset.height {
            height = inset.height
            width = height * aspect
        }
        return CGRect(x: inset.midX - width / 2, y: inset.minY, width: width, height: height)
    }

    static func normalized(_ point: CGPoint, in rect: CGRect) -> CGPoint {
        CGPoint(x: min(1, max(0, (point.x - rect.minX) / rect.width)),
                y: min(1, max(0, (point.y - rect.minY) / rect.height)))
    }

    static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }
}

/// The Mac app's round buttons over the picture, e.g. a throw: a tap runs
/// one, a long press shows its options.
private struct QuickButtons: View {
    @EnvironmentObject private var client: RemoteClient
    let actions: [RemoteQuickAction]

    var body: some View {
        VStack(spacing: 12) {
            ForEach(actions) { action in
                Menu {
                    let sections = action.options.reduce(into: [String]()) {
                        if !$0.contains($1.section) { $0.append($1.section) }
                    }
                    ForEach(sections, id: \.self) { section in
                        Section(section) {
                            ForEach(action.options.filter { $0.section == section }) { option in
                                Button {
                                    Haptics.select()
                                    client.quick(action.id, option: option.id)
                                } label: {
                                    if option.checked {
                                        Label(option.title, systemImage: "checkmark")
                                    } else {
                                        Text(option.title)
                                    }
                                }
                            }
                        }
                    }
                } label: {
                    Image(systemName: action.symbol)
                        .font(.system(size: 21, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 54, height: 54)
                        .background(Palette.tint(action.tint ?? "accent").gradient, in: Circle())
                        .overlay(Circle().strokeBorder(.white.opacity(0.35), lineWidth: 1))
                        .shadow(color: .black.opacity(0.4), radius: 10, y: 4)
                } primaryAction: {
                    Haptics.tap()
                    client.quick(action.id)
                }
                .accessibilityLabel(Text(action.title))
            }
        }
    }
}
