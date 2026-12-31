import HomelabCore
import SwiftUI
import WidgetKit

/// Draws whatever the server sent, in the size that the person chose.
struct WidgetFaceView: View {
    let entry: PageEntry
    /// Stands in for the heading until there is a page.
    let name: String

    @Environment(\.widgetFamily) private var family
    @Environment(\.palette) private var palette

    var body: some View {
        if let page = entry.page {
            let face = page.face(at: entry.date)
            switch family {
            case .accessoryInline: Text(face.lock.inline)
            case .accessoryCircular: circular(face.lock)
            case .accessoryRectangular: rectangular(face.lock)
            case .systemSmall: small(face, page)
            default: wide(face, page)
            }
        } else {
            waiting
        }
    }

    // MARK: Home Screen

    private func small(_ face: WidgetPage.Face, _ page: WidgetPage) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            header(face.small.heading, face, page)
            if let value = face.small.value {
                Text(value).font(WidgetTypeface.metric).foregroundStyle(palette.textPrimary)
            }
            if let title = face.small.title {
                Text(title).font(WidgetTypeface.title).foregroundStyle(palette.textPrimary)
            }
            Text(face.small.caption(now: entry.date))
                .font(WidgetTypeface.detail)
                .foregroundStyle(palette.textSecondary)
                .lineLimit(2)
            Spacer(minLength: 0)
            if let footnote = face.small.footnote {
                Text(footnote)
                    .font(WidgetTypeface.detail)
                    .foregroundStyle(face.small.footnoteTone.map(palette.color(forTone:)) ?? palette.textTertiary)
                    .lineLimit(2)
            }
            if let bars = face.small.bars {
                HStack(spacing: 4) {
                    ForEach(bars.indices, id: \.self) { index in
                        Capsule().fill(palette.color(forTone: bars[index])).frame(height: 4)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func wide(_ face: WidgetPage.Face, _ page: WidgetPage) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            header(face.wide.heading, face, page)
            HStack(alignment: .top, spacing: 16) {
                if let value = face.wide.value {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(value).font(WidgetTypeface.metric).foregroundStyle(palette.textPrimary)
                        if let detail = face.wide.detail {
                            Text(detail)
                                .font(WidgetTypeface.detail.weight(.medium))
                                .foregroundStyle(palette.textSecondary)
                        }
                    }
                }
                rows(face.wide)
            }
            Spacer(minLength: 0)
            if family == .systemLarge, let footnote = face.wide.footnote {
                Text(footnote).font(WidgetTypeface.detail).foregroundStyle(palette.textTertiary)
            }
        }
    }

    private func rows(_ wide: WidgetPage.Wide) -> some View {
        VStack(alignment: .leading, spacing: family == .systemLarge ? 12 : 8) {
            if wide.rows.isEmpty, let empty = wide.empty {
                Text(empty).font(WidgetTypeface.body).foregroundStyle(palette.textSecondary)
            }
            ForEach(wide.rows.indices, id: \.self) { index in
                let row = wide.rows[index]
                HStack(spacing: 8) {
                    Circle().fill(palette.color(forTone: row.tone)).frame(width: 8, height: 8)
                    Text(row.title)
                        .font(WidgetTypeface.body.weight(.medium))
                        .foregroundStyle(palette.textPrimary)
                    Spacer(minLength: 4)
                    Text(row.caption(now: entry.date))
                        .font(WidgetTypeface.detail)
                        .foregroundStyle(palette.textSecondary)
                }
                .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// A dot, a name and the age of the reading. A clock marks one that is too old.
    private func header(_ title: String, _ face: WidgetPage.Face, _ page: WidgetPage) -> some View {
        HStack(spacing: 4) {
            Circle().fill(palette.color(forTone: face.tone)).frame(width: 8, height: 8)
            Text(title)
                .font(WidgetTypeface.detail.weight(.semibold))
                .foregroundStyle(palette.textSecondary)
            Spacer(minLength: 0)
            Text(RelativeTime.ago(page.updatedAt, now: entry.date))
                .font(WidgetTypeface.detail)
                .foregroundStyle(palette.textTertiary)
            if page.isExpired(at: entry.date) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(WidgetTypeface.detail)
                    .foregroundStyle(palette.textSecondary)
                    .accessibilityLabel("Old reading")
            }
        }
        .lineLimit(1)
    }

    // MARK: Lock Screen

    /// Accessory families render tinted or monochrome, so these carry no colour
    /// of their own — the symbol does the work.
    private func circular(_ lock: WidgetPage.Lock) -> some View {
        ZStack {
            AccessoryWidgetBackground()
            VStack(spacing: 2) {
                Image(systemName: lock.symbol).font(WidgetTypeface.body.weight(.medium))
                Text(lock.short).font(WidgetTypeface.detail.weight(.semibold))
            }
        }
    }

    private func rectangular(_ lock: WidgetPage.Lock) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Image(systemName: lock.symbol).font(WidgetTypeface.detail.weight(.medium))
                Text(lock.heading).font(WidgetTypeface.body.weight(.semibold))
            }
            Text(lock.title).font(WidgetTypeface.body)
            Text(lock.caption(now: entry.date))
                .font(WidgetTypeface.detail)
                .foregroundStyle(.secondary)
        }
        .lineLimit(1)
    }

    // MARK: Before the first page

    @ViewBuilder private var waiting: some View {
        switch family {
        case .accessoryInline: Text("\(name) · no reading")
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: "questionmark.circle").font(WidgetTypeface.body.weight(.medium))
            }
        default:
            VStack(alignment: .leading, spacing: 4) {
                Text(name).font(WidgetTypeface.detail.weight(.semibold)).foregroundStyle(palette.textSecondary)
                Text("No reading yet").font(WidgetTypeface.title).foregroundStyle(palette.textPrimary)
                Text("Open Homelab on your home network.")
                    .font(WidgetTypeface.detail)
                    .foregroundStyle(palette.textSecondary)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
