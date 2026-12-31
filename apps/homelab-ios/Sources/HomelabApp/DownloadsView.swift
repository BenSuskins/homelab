import HomelabCore
import SwiftUI

/// Draws the Downloads screen as the server describes it. The server decides what
/// is offered, how it is worded and what needs confirming.
struct DownloadsView: View {
    @Environment(MediaStore.self) private var media
    @Environment(\.palette) private var palette
    @Environment(\.scenePhase) private var phase
    @State private var page: DownloadsPage?
    @State private var available = false
    @State private var restored = false
    @State private var busy = false
    @State private var message: String?
    @State private var confirmation = PendingConfirmation()
    @State private var editing: ScreenNumberField?
    /// The latest search that replaces a stuck download.
    @State private var replacement: ScreenProgress?

    private var client: ScreenClient { media.screens }

    private struct Change {
        let path: String
        var value: Int?
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.cardSpacing) {
                if let message {
                    Text(message).font(Typeface.caption).foregroundStyle(palette.warning)
                }
                if let page {
                    if let stuck = page.stuck { stuckSection(stuck) }
                    if let replacement { ProgressLine(progress: replacement) }
                    SectionHeader(page.heading)
                    controls(page)
                    if page.items.isEmpty {
                        EmptyState(title: page.empty.title, message: page.empty.message, symbol: page.empty.symbol)
                    }
                    ForEach(page.items) { item in row(item) }
                } else if restored && !available {
                    EmptyState(title: "Downloads unavailable", message: "This server does not offer downloads.")
                } else if message == nil {
                    VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
                        SectionHeader("Queue")
                        ForEach(0..<4, id: \.self) { _ in Card { SkeletonActionRow() } }
                    }
                    .skeleton("Loading downloads")
                }
                if busy, page != nil || message != nil { ProgressView() }
            }
            .disabled(busy)
            .screenMargins()
        }
        .scrollIndicators(.hidden)
        .pushedScreen("Downloads")
        // Before the sheet, which would otherwise refresh when pulled down.
        .refreshable { await refresh() }
        .confirms($confirmation) { perform($0) }
        .sheet(item: $editing) { field in
            NumberFieldEditor(field: field) { value in
                Task { await refresh(after: Change(path: field.path, value: value)) }
            }
        }
        .task(id: phase) {
            guard phase == .active else { return }
            if !restored {
                available = await Backend.current()?.manifest.placement("media.downloads") != nil
                restored = true
            }
            while !Task.isCancelled {
                if editing == nil && !confirmation.isActive { await refresh() }
                do { try await Task.sleep(for: .seconds(8)) } catch { return }
            }
        }
    }

    @ViewBuilder
    private func stuckSection(_ stuck: DownloadsPage.Stuck) -> some View {
        SectionHeader(stuck.heading)
        if let notice = stuck.notice {
            Text(notice).font(Typeface.caption).foregroundStyle(palette.textSecondary)
        }
        ForEach(stuck.rows, id: \.title) { row in
            Card { CopyRowView(row: row, media: media) { replacement = $0 } }
        }
    }

    private func controls(_ page: DownloadsPage) -> some View {
        Card {
            VStack(alignment: .leading, spacing: Metrics.rowSpacing) {
                HStack {
                    ForEach(page.actions) { action in
                        Button { tap(action) } label: {
                            Label(action.label, systemImage: action.symbol ?? "circle")
                        }
                        .disabled(action.isDisabled)
                        if action.id != page.actions.last?.id { Spacer() }
                    }
                }
                .buttonStyle(.bordered)
                RowDivider(leading: 0, trailing: 0)
                if let speeds = page.speeds {
                    speedControls(speeds)
                }
                if let notice = page.notice {
                    Text(notice).font(Typeface.caption).foregroundStyle(palette.textSecondary)
                }
            }
        }
    }

    @ViewBuilder
    private func speedControls(_ speeds: DownloadsPage.Speeds) -> some View {
        Toggle(isOn: Binding(get: { speeds.mode.on }, set: { _ in
            Task { await refresh(after: Change(path: speeds.mode.path)) }
        })) {
            Label(speeds.mode.label, systemImage: speeds.mode.symbol).font(Typeface.headline)
        }
        Text(speeds.mode.detail).font(Typeface.caption).foregroundStyle(palette.textSecondary)
        ForEach(speeds.limits) { field in
            Button { editing = field } label: {
                HStack {
                    Text(field.label).foregroundStyle(palette.textPrimary)
                    Spacer()
                    Text(field.value).monospacedDigit()
                    RowAccessory()
                }
                .frame(minHeight: 44)
            }
        }
    }

    private func row(_ item: DownloadsPage.Item) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(item.title).font(Typeface.headline).lineLimit(3)
                    Spacer()
                    Menu {
                        ForEach(item.actions) { action in
                            Button(action.label, role: action.isDestructive ? .destructive : nil) { tap(action) }
                                .disabled(action.isDisabled)
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle").frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Actions for \(item.title)")
                }
                ProgressView(value: item.progress).tint(palette.color(forTone: item.tone))
                Text(item.detail).font(Typeface.caption).foregroundStyle(palette.textSecondary)
                if let note = item.note {
                    Text(note).font(Typeface.footnote)
                }
            }
        }
    }

    private func tap(_ action: ScreenAction) {
        if action.confirm == nil { perform(action) } else { confirmation.first = action }
    }

    private func perform(_ action: ScreenAction) {
        guard let path = action.path else { return }
        Task { await refresh(after: Change(path: path)) }
    }

    private func refresh(after change: Change? = nil) async {
        guard available, !busy else { return }
        busy = true
        defer { busy = false }
        var problem: String?
        if let change {
            do {
                try await client.post(change.path, value: change.value)
            } catch {
                problem = (error as? ScreenFailure)?.message
                    ?? "Could not verify the action. Check the queue before retrying."
            }
        }
        do {
            let latest: DownloadsPage = try await client.load(DownloadsPage.path)
            page = latest
        } catch {
            problem = problem ?? (error as? ScreenFailure)?.message ?? "Refresh failed. Showing last reading."
        }
        if !Task.isCancelled { message = problem }
    }
}

private struct NumberFieldEditor: View {
    @Environment(\.dismiss) private var dismiss
    let field: ScreenNumberField
    let save: (Int) -> Void
    @State private var input = ""

    private var value: Int? {
        guard let number = Int(input), (0...field.maximum).contains(number) else { return nil }
        return number
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: Metrics.rowSpacing) {
                Text(field.heading).font(Typeface.headline)
                Text(field.detail).font(Typeface.caption)
                HStack {
                    TextField(field.prompt, text: $input)
                        .keyboardType(.numberPad)
                        .controlField()
                    Text(field.unit)
                }
                Text(field.note).font(Typeface.caption)
                if !input.isEmpty && value == nil {
                    Text(field.invalid).font(Typeface.caption)
                }
                Spacer()
            }
            .padding(Metrics.gutter)
            .screenBackground()
            .navigationTitle(field.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        guard let value else { return }
                        dismiss()
                        save(value)
                    }.disabled(value == nil)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}
