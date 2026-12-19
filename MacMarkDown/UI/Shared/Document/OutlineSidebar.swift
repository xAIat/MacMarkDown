import SwiftUI

/// Heading navigator shown on the left of the document panes. Clicking a
/// heading moves the editor caret to its line (which also drives synchronized
/// scrolling to the matching preview position).
struct OutlineSidebar: View {
    let items: [DocumentOutlineItem]
    let onSelect: (DocumentOutlineItem) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Outline")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider()

            if items.isEmpty {
                Text("No Headings")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(12)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(items) { item in
                            Button {
                                onSelect(item)
                            } label: {
                                Text(item.title.isEmpty ? String(localized: "Untitled Heading") : item.title)
                                    .font(.system(
                                        size: 12,
                                        weight: item.level <= 1 ? .semibold : .regular
                                    ))
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                    .padding(.leading, CGFloat(max(0, item.level - 1)) * 10)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .padding(.vertical, 3)
                            .padding(.horizontal, 10)
                            .help(item.title)
                            .accessibilityLabel(Text(
                                item.title.isEmpty
                                    ? String(localized: "Untitled Heading")
                                    : item.title
                            ))
                            .accessibilityValue(Text(
                                String(
                                    format: String(localized: "Heading Level %lld"),
                                    Int64(item.level)
                                )
                            ))
                            .accessibilityHint(Text("Jump to Heading"))
                        }
                    }
                    .padding(.vertical, 6)
                }
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Outline"))
    }
}
