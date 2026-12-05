import SwiftUI

/// Draws a panel the Mac described: the same numbers, settings and buttons.
struct PanelView: View {
    let panel: RemotePanel
    var showsSubtitle = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            ForEach(panel.blocks) { block in
                BlockView(block: block)
            }
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(panel.title)
                    .font(.system(size: 26, weight: .bold, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if showsSubtitle, let subtitle = panel.subtitle {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer()
            if let counter = panel.counter {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(counter.value)
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                    Text(counter.title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 4)
        .padding(.top, 4)
    }
}

struct BlockView: View {
    let block: RemoteBlock

    var body: some View {
        switch block.kind {
        case let .stats(stats): StatsView(stats: stats)
        case let .status(status): StatusCard(status: status)
        case let .notice(notice): NoticeLine(notice: notice)
        case let .actions(actions): ActionsView(actions: actions)
        case let .section(section): SectionCard(section: section)
        case let .goal(goal): GoalCard(goal: goal)
        case let .rows(rows): RowsCard(rows: rows)
        }
    }
}

// MARK: - Numbers

struct StatsView: View {
    let stats: [RemoteStat]

    var body: some View {
        HStack(spacing: 10) {
            ForEach(Array(stats.enumerated()), id: \.offset) { _, stat in
                let tint = Palette.tint(stat.tint)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Circle().fill(tint).frame(width: 7, height: 7)
                        Text(stat.title)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    Text(stat.value)
                        .font(.system(size: 34, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                    if let footnote = stat.footnote {
                        Text(footnote)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(tint.opacity(0.9))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                }
                .card(padding: 14)
            }
        }
        .animation(.snappy, value: stats)
    }
}

// MARK: - A run

struct StatusCard: View {
    let status: RemoteStatus

    var body: some View {
        let tint = Palette.tint(status.tint)
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 12) {
                if let symbol = status.symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 42, height: 42)
                        .background(tint.gradient, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                        .symbolEffect(.pulse, options: .repeating)
                }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        StatusDot(color: tint, pulsing: true, size: 6)
                        Text(status.pill)
                            .font(.caption2.weight(.heavy))
                            .tracking(0.8)
                            .foregroundStyle(tint)
                        Spacer(minLength: 4)
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            if let until = status.until {
                                Label(Self.clock(until.timeIntervalSince(context.date)), systemImage: "hourglass")
                            } else if let since = status.since {
                                Text(Self.clock(context.date.timeIntervalSince(since)))
                            }
                        }
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    }
                    Text(status.title)
                        .font(.headline)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .contentTransition(.opacity)
                }
            }
            if let detail = status.detail, !detail.isEmpty, !Self.repeats(detail, status.title) {
                ShortText(text: detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if let progress = status.progress {
                ProgressView(value: progress).tint(tint)
            }
            if !status.counters.isEmpty {
                HStack(spacing: 0) {
                    ForEach(Array(status.counters.enumerated()), id: \.offset) { _, counter in
                        VStack(spacing: 1) {
                            Text(counter.value)
                                .font(.system(size: 20, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(counter.tint == nil ? Color.primary : Palette.tint(counter.tint))
                                .contentTransition(.numericText())
                            Text(counter.title)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                .padding(.vertical, 10)
                .background(Color.black.opacity(0.22), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            if !status.actions.isEmpty {
                ActionsView(actions: status.actions, compact: true)
            }
        }
        .card(tint: tint)
        .animation(.snappy, value: status)
    }

    /// "Sending to Ann…" under "Sending to Ann" says nothing new.
    static func repeats(_ detail: String, _ title: String) -> Bool {
        func plain(_ text: String) -> String {
            text.lowercased().trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespaces).union(CharacterSet(charactersIn: "…")))
        }
        let a = plain(detail), b = plain(title)
        return !b.isEmpty && (a == b || a.hasPrefix(b) && a.count - b.count < 4)
    }

    static func clock(_ interval: TimeInterval) -> String {
        let seconds = max(0, Int(interval))
        if seconds >= 3600 { return String(format: "%d:%02d:%02d", seconds / 3600, seconds % 3600 / 60, seconds % 60) }
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

struct NoticeLine: View {
    let notice: RemoteNotice

    var body: some View {
        let quiet = notice.tint == "secondary"
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: notice.symbol)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Palette.tint(notice.tint))
            ShortText(text: notice.text, lines: quiet ? 1 : 3)
                .font(.footnote)
                .foregroundStyle(quiet ? Color.secondary : Color.primary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, quiet ? 6 : 12)
        .padding(.vertical, quiet ? 0 : 10)
        .background {
            if !quiet {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Palette.tint(notice.tint).opacity(0.12))
            }
        }
    }
}

// MARK: - Buttons

struct ActionsView: View {
    let actions: [RemoteAction]
    var compact = false
    @EnvironmentObject private var client: RemoteClient
    @State private var confirming: RemoteAction?

    private var primary: RemoteAction? { actions.first { $0.style == .primary && $0.subtitle != nil && !compact } }
    private var others: [RemoteAction] { actions.filter { $0.id != primary?.id } }

    var body: some View {
        VStack(spacing: 10) {
            if let primary {
                Button { run(primary) } label: {
                    HStack(spacing: 14) {
                        if let symbol = primary.symbol {
                            Image(systemName: symbol)
                                .font(.system(size: 20, weight: .semibold))
                                .frame(width: 44, height: 44)
                                .background(.white.opacity(0.2), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(primary.title).font(.headline)
                            if let subtitle = primary.subtitle {
                                Text(subtitle)
                                    .font(.caption)
                                    .opacity(0.85)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                            }
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "play.fill")
                            .font(.footnote)
                            .opacity(0.7)
                    }
                    .foregroundStyle(.white)
                    .padding(14)
                    .frame(maxWidth: .infinity)
                    .background(primary.tint == nil ? AnyShapeStyle(Palette.primaryGradient) : AnyShapeStyle(Palette.tint(primary.tint).gradient),
                                in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                    .shadow(color: (primary.tint == nil ? Palette.accent : Palette.tint(primary.tint)).opacity(0.3), radius: 14, y: 6)
                }
                .buttonStyle(PressStyle())
                .disabled(!primary.enabled)
                .opacity(primary.enabled ? 1 : 0.45)
            }
            let rest = others
            if !rest.isEmpty, rest.count <= 2, rest.allSatisfy({ $0.title.count <= 16 }) {
                HStack(spacing: 10) {
                    ForEach(rest) { button($0) }
                }
            } else {
                VStack(spacing: 8) {
                    ForEach(rest) { button($0, wide: true) }
                }
            }
        }
        .alert(confirming?.title ?? "", isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
               presenting: confirming) { action in
            Button("Cancel", role: .cancel) {}
            Button(action.title, role: .destructive) { client.perform(action.id) }
        } message: { action in
            Text(action.confirm ?? "")
        }
    }

    private func run(_ action: RemoteAction) {
        guard action.enabled else { return }
        if action.confirm != nil {
            confirming = action
            return
        }
        Haptics.tap()
        client.perform(action.id)
    }

    /// Title and symbol only; the Mac's longer help stays on the Mac.
    @ViewBuilder private func button(_ action: RemoteAction, wide: Bool = false) -> some View {
        let tint = action.style == .destructive ? Palette.danger : Palette.tint(action.tint ?? "accent")
        let filled = action.style == .primary
        Button { run(action) } label: {
            HStack(spacing: 8) {
                if let symbol = action.symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 15, weight: .semibold))
                        .frame(width: wide ? 22 : nil)
                }
                Text(action.title)
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                if wide { Spacer(minLength: 0) }
            }
            .foregroundStyle(filled ? Color.white : tint)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: wide ? .leading : .center)
            .background(filled ? AnyShapeStyle(tint.gradient) : AnyShapeStyle(tint.opacity(0.15)),
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(PressStyle())
        .disabled(!action.enabled)
        .opacity(action.enabled ? 1 : 0.4)
    }
}

// MARK: - Settings

struct SectionCard: View {
    let section: RemoteSection

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let title = section.title {
                SectionTitle(text: title).padding(.bottom, 10)
            }
            ForEach(Array(section.controls.enumerated()), id: \.element.id) { index, control in
                if index > 0, control.separated, section.controls[index - 1].separated {
                    Divider().overlay(Palette.hairline).padding(.vertical, 2)
                }
                ControlView(control: control)
                    .padding(.vertical, control.compactPadding ? 4 : 8)
            }
            if let footer = section.footer {
                ShortText(text: footer, lines: 2)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .padding(.top, 6)
            }
        }
        .disabled(!section.enabled)
        .opacity(section.enabled ? 1 : 0.5)
        .card(padding: 14)
    }
}

private extension RemoteControl {
    /// Rows like toggles and steppers get lines between them.
    var separated: Bool {
        switch kind {
        case .toggle, .number, .info, .choice(_, _, _, .menu): return true
        default: return false
        }
    }

    var compactPadding: Bool {
        if case .note = kind { return true }
        return false
    }
}

struct ControlView: View {
    let control: RemoteControl
    @EnvironmentObject private var client: RemoteClient

    var body: some View {
        let pending = client.pending[control.id]
        switch control.kind {
        case let .toggle(title, value):
            let on: Bool = { if case let .bool(new)? = pending { return new }; return value }()
            Toggle(isOn: Binding(get: { on }, set: { Haptics.select(); client.set(control.id, .bool($0)) })) {
                Text(title).font(.subheadline)
            }
            .tint(Palette.accent)
        case let .choice(title, options, value, style):
            let current: String = { if case let .string(new)? = pending { return new }; return value }()
            if style == .menu {
                HStack {
                    if let title { Text(title).font(.subheadline) }
                    Spacer()
                    Picker(title ?? "", selection: Binding(get: { current }, set: { client.set(control.id, .string($0)) })) {
                        ForEach(options) { Text($0.title).tag($0.id) }
                    }
                    .pickerStyle(.menu)
                    .tint(Palette.accent)
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    if let title { SectionTitle(text: title) }
                    ChipFlow(options: options, selected: [current]) { id in
                        guard id != current else { return }
                        Haptics.select()
                        client.set(control.id, .string(id))
                    }
                }
            }
        case let .multi(title, options, values, minimum):
            let current: [String] = { if case let .strings(new)? = pending { return new }; return values }()
            VStack(alignment: .leading, spacing: 8) {
                if let title { SectionTitle(text: title) }
                ChipFlow(options: options, selected: Set(current), multiple: true) { id in
                    var list = current
                    if let index = list.firstIndex(of: id) {
                        guard list.count > minimum else { Haptics.warning(); return }
                        list.remove(at: index)
                    } else {
                        list.append(id)
                    }
                    Haptics.select()
                    client.set(control.id, .strings(list))
                }
            }
        case let .number(title, value, minimum, maximum, step, format, zeroTitle):
            let current: Int = { if case let .int(new)? = pending { return new }; return value }()
            Stepper(value: Binding(get: { current }, set: { Haptics.select(); client.set(control.id, .int($0)) }),
                    in: minimum...maximum, step: step) {
                HStack {
                    Text(title).font(.subheadline)
                    Spacer()
                    Text(current == 0 && zeroTitle != nil ? zeroTitle! : format.map { String(format: $0, current) } ?? "\(current)")
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(Palette.accent)
                        .contentTransition(.numericText())
                }
            }
        case let .text(title, value, placeholder):
            TextSetting(key: control.id, title: title, value: value, placeholder: placeholder)
        case let .info(title, value):
            HStack {
                Text(title).font(.subheadline)
                Spacer()
                Text(value).font(.subheadline).foregroundStyle(.secondary)
            }
        case let .note(text):
            ShortText(text: text, lines: 2)
                .font(.caption)
                .foregroundStyle(.tertiary)
        case let .button(action):
            ActionsView(actions: [action], compact: true)
        }
    }
}

/// Sends the text a moment after typing stops, and on Return.
struct TextSetting: View {
    let key: String
    let title: String
    let value: String
    let placeholder: String
    @EnvironmentObject private var client: RemoteClient
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionTitle(text: title)
            HStack {
                Image(systemName: "magnifyingglass")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                TextField(placeholder, text: $draft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focused)
                    .submitLabel(.done)
                    .onSubmit { client.set(key, .string(draft)) }
                if !draft.isEmpty && focused {
                    Button {
                        draft = ""
                        client.set(key, .string(""))
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .task(id: draft) {
                guard focused, draft != value else { return }
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard !Task.isCancelled else { return }
                client.set(key, .string(draft))
            }
        }
        .onAppear { draft = value }
        .onChange(of: value) { _, new in if !focused { draft = new } }
    }
}

struct ChipFlow: View {
    let options: [RemoteOption]
    let selected: Set<String>
    var multiple = false
    let onTap: (String) -> Void

    var body: some View {
        FlowLayout(spacing: 7) {
            ForEach(options) { option in
                let on = selected.contains(option.id)
                let tint = Palette.tint(option.tint ?? "accent")
                Button { onTap(option.id) } label: {
                    HStack(spacing: 5) {
                        if let symbol = option.symbol {
                            Image(systemName: symbol)
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(option.tint != nil && !on ? tint : on ? Color.white : Color.secondary)
                        } else if multiple && on {
                            Image(systemName: "checkmark").font(.system(size: 11, weight: .bold))
                        }
                        Text(option.title)
                            .font(.system(size: 14, weight: .semibold))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 13)
                    .padding(.vertical, 8)
                    .foregroundStyle(on ? Color.white : Color.primary.opacity(0.8))
                    .background(on ? AnyShapeStyle((option.tint != nil && multiple ? tint : Palette.accent).opacity(0.9).gradient)
                                   : AnyShapeStyle(Color.white.opacity(0.07)),
                                in: Capsule())
                }
                .buttonStyle(PressStyle())
            }
        }
        .animation(.snappy(duration: 0.2), value: selected)
    }
}

// MARK: - Goal

struct GoalCard: View {
    let goal: RemoteGoal
    @EnvironmentObject private var client: RemoteClient
    @State private var editing = false
    @State private var entry = ""

    var body: some View {
        let done = (goal.count ?? 0) >= goal.goal
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                SectionTitle(text: goal.title)
                Spacer()
                if goal.editKey != nil {
                    Button(goal.count == nil ? "Enter" : "Correct") {
                        entry = goal.count.map(String.init) ?? ""
                        editing = true
                    }
                    .font(.footnote.weight(.semibold))
                    .tint(Palette.accent)
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(goal.count.map { $0.formatted() } ?? "–")
                    .font(.system(size: 32, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                Text("/ \(goal.goal.formatted())")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if done {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.title3)
                        .foregroundStyle(Palette.success)
                } else if let estimate = goal.estimate {
                    Label(estimate, systemImage: "clock")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.08))
                    Capsule().fill(done ? AnyShapeStyle(Palette.success.gradient) : AnyShapeStyle(Palette.primaryGradient))
                        .frame(width: geometry.size.width * min(1, Double(goal.count ?? 0) / Double(max(1, goal.goal))))
                }
            }
            .frame(height: 8)
            if !goal.detail.isEmpty {
                ShortText(text: goal.detail, lines: 1)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .card()
        .alert(goal.title, isPresented: $editing) {
            TextField("Count", text: $entry).keyboardType(.numberPad)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                let digits = entry.filter(\.isNumber)
                if let key = goal.editKey, let count = Int(digits) { client.set(key, .int(count)) }
            }
        } message: {
            Text("The number the iPhone shows.")
        }
    }
}

// MARK: - Lists

struct RowsCard: View {
    let rows: RemoteRows
    /// Long lists show this many until "Show all".
    private let preview = 5
    @State private var expanded = false

    var body: some View {
        let shown = expanded ? rows.rows : Array(rows.rows.prefix(preview))
        VStack(alignment: .leading, spacing: 6) {
            if let title = rows.title {
                HStack {
                    SectionTitle(text: title)
                    Spacer()
                    if rows.rows.count > preview {
                        Text("\(rows.rows.count)")
                            .font(.footnote.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(.bottom, 2)
            }
            if rows.rows.isEmpty, let empty = rows.empty {
                Text(empty)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(spacing: 0) {
                ForEach(Array(shown.enumerated()), id: \.element.id) { index, row in
                    if index > 0 {
                        Rectangle().fill(Palette.hairline).frame(height: 1)
                            .padding(.leading, row.symbol == nil && row.image == nil ? 0 : 42)
                    }
                    RowView(row: row)
                }
            }
            if rows.rows.count > preview {
                Button {
                    Haptics.tap()
                    withAnimation(.snappy) { expanded.toggle() }
                } label: {
                    HStack(spacing: 4) {
                        Text(expanded ? "Show less" : "Show all")
                        Image(systemName: "chevron.down")
                            .rotationEffect(.degrees(expanded ? 180 : 0))
                    }
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Palette.accent)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if let footer = rows.footer {
                ShortText(text: footer, lines: 1)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .padding(.top, 2)
            }
        }
        .card(padding: 14)
    }
}

struct RowView: View {
    let row: RemoteRow
    @EnvironmentObject private var client: RemoteClient

    var body: some View {
        let content = HStack(spacing: 12) {
            if let image = row.image, let url = URL(string: image) {
                AsyncImage(url: url) { phase in
                    if let image = phase.image {
                        image.resizable().interpolation(.none).scaledToFit()
                    } else {
                        Color.white.opacity(0.06).clipShape(Circle())
                    }
                }
                .frame(width: 30, height: 30)
            } else if let symbol = row.symbol {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.tint(row.tint))
                    .frame(width: 30, height: 30)
                    .background(Palette.tint(row.tint).opacity(0.14), in: Circle())
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(row.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                if let detail = row.detail, !detail.isEmpty {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 6)
            if let trailing = row.trailing, !trailing.isEmpty {
                if row.action != nil {
                    Text(trailing)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Palette.tint(row.tint ?? "accent"))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Palette.tint(row.tint ?? "accent").opacity(0.15), in: Capsule())
                } else {
                    Text(trailing)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            if let checked = row.checked {
                Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 20))
                    .foregroundStyle(checked ? Palette.accent : Color.secondary.opacity(0.5))
                    .contentTransition(.symbolEffect(.replace))
            } else if row.action != nil && row.trailing == nil {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 7)
        .contentShape(Rectangle())
        .opacity(row.enabled ? 1 : 0.5)

        if let action = row.action, row.enabled {
            Button {
                Haptics.tap()
                client.perform(action)
            } label: { content }
            .buttonStyle(PressStyle())
        } else {
            content
        }
    }
}

/// Lays out views in rows, wrapping when a row is full.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(subviews, width: proposal.width ?? .infinity)
        let height = rows.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(0, rows.count - 1))
        return CGSize(width: proposal.width ?? rows.map(\.width).max() ?? 0, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(subviews, width: bounds.width) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            if !current.indices.isEmpty, current.width + spacing + size.width > width {
                rows.append(current)
                current = Row()
            }
            current.width += (current.indices.isEmpty ? 0 : spacing) + size.width
            current.height = max(current.height, size.height)
            current.indices.append(index)
        }
        if !current.indices.isEmpty { rows.append(current) }
        return rows
    }
}
