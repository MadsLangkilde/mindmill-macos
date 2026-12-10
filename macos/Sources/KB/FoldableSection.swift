import SwiftUI

/// A list section that folds: the whole header toggles it, and the arrow has its own space at the trailing edge,
/// shown on hover (and while folded), so nothing in the header moves. Used instead of `Section(isExpanded:)`, whose
/// sidebar arrow appears on hover and pushes the header's badges aside. The sidebar's own folding is turned off: its
/// arrow showed beside this one, and a section it folded behind this one's back left rows that took no clicks.
struct FoldableSection<Content: View, Header: View>: View {
    @Binding var isExpanded: Bool
    @ViewBuilder var content: Content
    @ViewBuilder var header: Header
    var headerSpacing = false

    init(isExpanded: Binding<Bool>, headerSpacing: Bool = false, @ViewBuilder content: () -> Content, @ViewBuilder header: () -> Header) {
        _isExpanded = isExpanded
        self.headerSpacing = headerSpacing
        self.content = content()
        self.header = header()
    }

    var body: some View {
        Section {
            if isExpanded { content }
        } header: {
            FoldHeader(isExpanded: $isExpanded) { header }
                .padding(.bottom, headerSpacing && isExpanded ? 8 : 0)
        }
        .collapsible(false)
    }
}

struct FoldHeader<Label: View>: View {
    @Binding var isExpanded: Bool
    @ViewBuilder var label: Label
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 6) {
            label.frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.bold))
                .foregroundStyle(.secondary)
                .rotationEffect(.degrees(isExpanded ? 90 : 0))
                .frame(width: HeaderButton.size, height: HeaderButton.size)
                .opacity(hovering || !isExpanded ? 1 : 0)
        }
        .padding(.trailing, HeaderButton.trailing)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { withAnimation(.snappy) { isExpanded.toggle() } }
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(isExpanded ? "Fold" : "Unfold")
        .help(isExpanded ? "Click to fold" : "Click to unfold")
    }
}

/// A small button at the trailing edge of a list section header, such as + for a new item: the same size and inset
/// as a folding header's arrow, so they line up.
struct HeaderButton: View {
    static let size: CGFloat = 20
    static let trailing: CGFloat = 10
    let systemImage: String
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.callout.weight(.semibold))
                .frame(width: Self.size, height: Self.size)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .padding(.trailing, Self.trailing)
        .help(help)
    }
}

/// Folds its content under a label, like a DisclosureGroup, but the whole label row folds and unfolds it; on the
/// Mac a DisclosureGroup answers only to its arrow. Buttons inside the label keep their own clicks.
struct FoldingDisclosure<Label: View, Content: View>: View {
    private let isExpanded: Binding<Bool>?
    @State private var own = false
    private let content: Content
    private let label: Label

    init(isExpanded: Binding<Bool>? = nil, @ViewBuilder content: () -> Content, @ViewBuilder label: () -> Label) {
        self.isExpanded = isExpanded
        self.content = content()
        self.label = label()
    }

    var body: some View {
        let open = isExpanded ?? $own
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(open.wrappedValue ? 90 : 0))
                    .frame(width: 12)
                label.frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(Rectangle())
            .onTapGesture { withAnimation(.snappy) { open.wrappedValue.toggle() } }
            .accessibilityAddTraits(.isButton)
            .accessibilityHint(open.wrappedValue ? "Folds it" : "Unfolds it")
            if open.wrappedValue {
                content.padding(.leading, 18)
            }
        }
    }
}

extension FoldingDisclosure where Label == Text {
    init(_ title: String, isExpanded: Binding<Bool>? = nil, @ViewBuilder content: () -> Content) {
        self.init(isExpanded: isExpanded, content: content) { Text(title) }
    }
}
