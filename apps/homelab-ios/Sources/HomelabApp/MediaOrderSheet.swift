import HomelabCore
import SwiftUI

/// Makes or edits a request, with whatever choices the server offers.
struct OrderSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    @State private var order: Order
    @State private var isSending = false
    @State private var failure: String?

    private let form: OrderForm
    private let media: MediaStore
    /// Hears what the server had to add, if anything.
    private let onSent: (String?) async -> Void

    init(form: OrderForm, media: MediaStore, onSent: @escaping (String?) async -> Void) {
        self.form = form
        self.media = media
        self.onSent = onSent
        _order = State(initialValue: Order(form: form))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
                    if !form.quality.options.isEmpty { quality }
                    if let choice = form.seasons, !choice.options.isEmpty { seasons(choice) }
                }
                .disabled(isSending)
                .screenMargins()
                .padding(.top, 8)
            }
            .safeAreaInset(edge: .bottom) { footer }
            .screenBackground()
            .navigationTitle(form.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(isSending)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(isSending)
    }

    private var footer: some View {
        VStack(spacing: 8) {
            if let failure { Text(failure).font(Typeface.caption).foregroundStyle(palette.negative) }
            Button { Task { await send() } } label: {
                if isSending { ProgressView() } else { Text(form.button) }
            }
            .buttonStyle(.homelabProminent)
            .disabled(isSending || !order.isComplete)
        }
        .padding(.horizontal, Metrics.gutter)
        .padding(.vertical, 12)
        .background(palette.canvas)
    }

    private var quality: some View {
        let chosen = form.quality.options.first { $0.value == order.quality }
        return RowCard {
            Menu {
                Picker(form.quality.heading, selection: $order.quality) {
                    ForEach(Array(form.quality.options.enumerated()), id: \.offset) { _, option in
                        Text(option.label).tag(option.value)
                    }
                }
            } label: {
                ValueRow(title: form.quality.heading, value: chosen?.label, accessory: .unfold)
            }
            .buttonStyle(.plain)
        }
    }

    private func seasons(_ choice: OrderForm.Seasons) -> some View {
        VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
            SectionHeader(choice.heading)
            RowCard {
                if let all = choice.all {
                    ChoiceRow(title: all, isChosen: order.everySeason) { order.toggleEverySeason() }
                }
                ForEach(choice.options) { season in
                    ChoiceRow(title: season.title, detail: season.detail, isChosen: order.includes(season.number)) {
                        order.toggle(season.number)
                    }
                }
            }
        }
    }

    private func send() async {
        guard !isSending else { return }
        isSending = true
        failure = nil
        defer { isSending = false }
        do {
            let notice = try await media.submit(order, to: form)
            dismiss()
            await onSent(notice)
        } catch {
            failure = media.message(for: error)
        }
    }
}

/// One of several things that can be chosen together.
private struct ChoiceRow: View {
    @Environment(\.palette) private var palette
    let title: String
    var detail: String?
    let isChosen: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: Metrics.rowSpacing) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(Typeface.body).foregroundStyle(palette.textPrimary)
                    if let detail { Text(detail).font(Typeface.caption).foregroundStyle(palette.textSecondary) }
                }
                Spacer(minLength: 0)
                Image(systemName: "checkmark")
                    .font(Typeface.body.weight(.semibold))
                    .foregroundStyle(palette.accent)
                    .opacity(isChosen ? 1 : 0)
                    .accessibilityHidden(true)
            }
            .cardRow()
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}
