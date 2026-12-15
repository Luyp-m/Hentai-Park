import SwiftUI
import ParkCore
#if os(iOS)
import UIKit
#endif

enum ParkStyle {
    static func symbol(_ media: String) -> String {
        switch media {
        case "video": return "play.rectangle.fill"
        case "voice": return "headphones"
        case "game": return "gamecontroller.fill"
        case "novel": return "text.book.closed.fill"
        default: return "book.fill"
        }
    }

    static func feedback() {
        #if os(iOS)
        UISelectionFeedbackGenerator().selectionChanged()
        #endif
    }
}

extension View {
    func parkToolbar() -> some View {
        padding(.horizontal, 16).padding(.vertical, 6)
            .frame(minHeight: 54)
            .background(.thinMaterial)
    }

    @ViewBuilder func parkList() -> some View {
        #if os(iOS)
        listStyle(.insetGrouped)
        #else
        self
        #endif
    }

    func parkHeading() -> some View {
        font(.system(.largeTitle, design: .rounded).bold())
            .padding(.top, 6)
            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 8, trailing: 0))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }
}

struct ParkBack: View {
    let title: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: "chevron.backward").font(.headline)
                .frame(width: 44, height: 44)
                .background(.regularMaterial, in: Circle())
        }.accessibilityLabel(Text(title)).buttonStyle(.plain)
    }
}

struct ParkLink: View {
    let title: String
    let symbol: String
    let tone: Color
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: symbol).font(.body.weight(.semibold)).foregroundColor(.white)
                    .frame(width: 32, height: 32).background(tone.gradientFallback, in: RoundedRectangle(cornerRadius: 9))
                Text(title).foregroundColor(.primary)
                Spacer()
                Image(systemName: "chevron.forward").font(.caption.bold()).foregroundColor(.secondary)
            }.frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

private extension Color {
    var gradientFallback: LinearGradient {
        LinearGradient(colors: [self.opacity(0.78), self], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

struct DiscoveryActions: View {
    let tr: (String) -> String
    let search: () -> Void
    let history: () -> Void
    let charts: () -> Void
    let sites: () -> Void
    let subscriptions: () -> Void
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        VStack(spacing: 16) {
            Button(action: search) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                    Text(tr("搜索"))
                    Spacer()
                }.foregroundColor(.secondary).padding(.horizontal).frame(minHeight: 48)
                    .background(.regularMaterial, in: Capsule())
                    .overlay(Capsule().stroke(Color.secondary.opacity(0.15)))
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .top), count: size.isAccessibilitySize ? 2 : 4), spacing: 14) {
                shortcut("浏览历史", "clock.arrow.circlepath", .indigo, history)
                shortcut("排行榜", "chart.bar.fill", .orange, charts)
                shortcut("全部站点", "square.grid.2x2.fill", .teal, sites)
                shortcut("订阅", "bell.fill", .pink, subscriptions)
            }
        }.buttonStyle(.plain).padding(.bottom, 5)
            .listRowInsets(EdgeInsets()).listRowBackground(Color.clear).listRowSeparator(.hidden)
    }

    private func shortcut(_ key: String, _ symbol: String, _ tone: Color, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 7) {
                Image(systemName: symbol).font(.title3.weight(.semibold)).foregroundColor(tone)
                    .frame(minWidth: 48, minHeight: 48)
                    .background(tone.opacity(0.13), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                Text(tr(key)).font(.caption.weight(.medium)).multilineTextAlignment(.center)
            }.frame(maxWidth: .infinity).contentShape(Rectangle())
        }
    }
}

struct ResumeTile: View {
    let work: LibraryWork
    let featured: Bool
    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: ParkStyle.symbol(work.media)).font(.title2)
                .frame(width: 48, height: 56)
                .background(Color.accentColor.opacity(0.13), in: RoundedRectangle(cornerRadius: 14))
                .foregroundColor(.accentColor)
            VStack(alignment: .leading, spacing: 5) {
                Text(work.title).font(featured ? .title3.bold() : .headline)
                if let chapter = work.chapters.first(where: { $0.id == work.historyChapter }),
                   !chapter.title.isEmpty, chapter.title != work.title {
                    Text(chapter.title).font(.subheadline).foregroundColor(.secondary)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: work.media == "video" || work.media == "voice" ? "play.circle.fill" : "arrow.forward.circle.fill")
                .font(.title2).foregroundColor(.accentColor)
        }.padding(.vertical, featured ? 14 : 6).contentShape(Rectangle())
    }
}

struct ParkPlaceholder: View {
    var body: some View {
        VStack(spacing: 18) {
            ForEach(0..<3, id: \.self) { _ in
                HStack(spacing: 14) {
                    RoundedRectangle(cornerRadius: 12).frame(width: 52, height: 64)
                    VStack(alignment: .leading, spacing: 10) {
                        Capsule().frame(height: 14)
                        Capsule().frame(width: 116, height: 10)
                    }
                }.foregroundColor(.secondary.opacity(0.14))
            }
        }.padding().accessibilityHidden(true).overlay(ProgressView())
    }
}

struct ParkResult<Title: View>: View {
    let item: SiteWork
    let session: ProgressSession
    let source: String
    var interactive = true
    @Environment(\.blurCovers) private var privateCovers
    @ViewBuilder let title: () -> Title
    var body: some View {
        HStack(spacing: 12) {
            if !privateCovers, let cover = item.cover, !cover.isEmpty {
                ShelfCover(session: session, source: source, address: cover).frame(width: 60, height: 80)
            }
            VStack(alignment: .leading, spacing: 5) {
                title().font(.headline).foregroundColor(.primary)
                if let authors = item.authors, !authors.isEmpty {
                    Label(authors.prefix(3).joined(separator: " · "), systemImage: "person")
                        .font(.caption).foregroundColor(.secondary).lineLimit(1)
                }
                if let subtitle = item.subtitle, !subtitle.isEmpty, subtitle != item.title {
                    Text(subtitle).font(.subheadline).foregroundColor(.secondary).lineLimit(2)
                }
            }
            Spacer(minLength: 0)
            if interactive { Image(systemName: "chevron.forward").font(.caption.bold()).foregroundColor(.secondary) }
        }.padding(.vertical, 6).frame(minHeight: 48).contentShape(Rectangle())
    }
}


// Native push destinations own the title, back button and interactive pop gesture.
// iOS 15, multi-column layouts and modal content keep their explicit close actions.
private struct ParkStackKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var parkStack: Bool {
        get { self[ParkStackKey.self] }
        set { self[ParkStackKey.self] = newValue }
    }
}

struct ParkHeader<Actions: View>: View {
    let title: String
    let backTitle: String
    let back: () -> Void
    @ViewBuilder let actions: () -> Actions
    @Environment(\.parkStack) private var native

    var body: some View {
        #if os(iOS)
        if native, #available(iOS 16, *) {
            Color.clear.frame(height: 0)
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar(.visible, for: .navigationBar)
                .toolbar {
                    ToolbarItemGroup(placement: .navigationBarTrailing) { actions() }
                }
        } else { inline }
        #else
        inline
        #endif
    }

    private var inline: some View {
        HStack {
            ParkBack(title: backTitle, action: back)
            Text(title).font(.headline).lineLimit(1)
            Spacer()
            actions()
        }.parkToolbar()
    }
}

struct ParkDrill<Root: View, Next: View>: View {
    let presented: Bool
    var pop: (() -> Void)? = nil
    var destinationTitle: String = ""
    @ViewBuilder let root: () -> Root
    @ViewBuilder let next: () -> Next
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.parkStack) private var stack

    var body: some View {
        #if os(iOS)
        if #available(iOS 16, *), stack, let pop {
            root().navigationDestination(isPresented: Binding(
                get: { presented },
                set: { if !$0 && presented { pop() } }
            )) {
                next()
                    .environment(\.parkStack, true)
                    .navigationTitle(destinationTitle)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar(.visible, for: .navigationBar)
            }
        } else {
            // Readers own their dismissal so that they can save progress before leaving.
            ZStack {
                root().allowsHitTesting(!presented).accessibilityHidden(presented)
                    .opacity(presented ? 0 : 1)
                if presented {
                    next()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(uiColor: .systemBackground).ignoresSafeArea())
                        .environment(\.parkStack, false)
                        .transition(reduced ? .opacity : .move(edge: .trailing))
                        .zIndex(1)
                }
            }
            .animation(reduced ? nil : .easeOut(duration: 0.24), value: presented)
            .navigationBarHidden(!stack || presented)
        }
        #else
        if presented { next() } else { root() }
        #endif
    }
}


extension View {
    @ViewBuilder func parkEdgeBack(enabled: Bool = true, _ action: @escaping () -> Void) -> some View {
        #if os(iOS)
        if enabled { modifier(ParkEdgeBack(action: action)) } else { self }
        #else
        self
        #endif
    }

    @ViewBuilder func parkDismissKeyboard() -> some View {
        #if os(iOS)
        if #available(iOS 16, *) { scrollDismissesKeyboard(.interactively) }
        else { self }
        #else
        self
        #endif
    }
}

#if os(iOS)
private struct ParkEdgeBack: ViewModifier {
    let action: () -> Void
    @Environment(\.layoutDirection) private var direction
    @Environment(\.accessibilityReduceMotion) private var reduced
    @GestureState private var offset: CGFloat = 0
    func body(content: Content) -> some View {
        let sign: CGFloat = direction == .rightToLeft ? -1 : 1
        GeometryReader { geometry in
            content.frame(width: geometry.size.width, height: geometry.size.height)
                .background(Color(uiColor: .systemBackground))
                .offset(x: reduced ? 0 : offset * sign)
                .animation(reduced || offset > 0 ? nil : .easeOut(duration: 0.16), value: offset)
                .overlay(alignment: .leading) {
                    Color.clear.frame(width: 18).contentShape(Rectangle())
                        .accessibilityHidden(true)
                        .gesture(DragGesture(minimumDistance: 10, coordinateSpace: .global)
                            .updating($offset) { value, state, _ in
                                let delta = value.translation.width * sign
                                if delta > abs(value.translation.height) { state = delta }
                            }.onEnded { value in
                                let delta = value.translation.width * sign
                                guard delta > max(36, abs(value.translation.height)),
                                      delta > geometry.size.width * 0.32 ||
                                      value.predictedEndTranslation.width * sign > geometry.size.width * 0.6 else { return }
                                action()
                            })
                }
        }
    }
}
#endif


// Keep text entry and actions visually stable while pages load.
struct ParkSearchField: View {
    @Binding var text: String
    let focus: FocusState<Bool>.Binding
    let tr: (String) -> String
    let identifier: String
    let submit: () -> Void
    let clear: () -> Void
    var prompt: String? = nil

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: "magnifyingglass").foregroundColor(.secondary)
            TextField(prompt ?? tr("搜索"), text: $text)
                .textFieldStyle(.plain).focused(focus).submitLabel(.search)
                .disableAutocorrection(true).onSubmit(submit)
                .accessibilityIdentifier(identifier)
            if !text.isEmpty {
                Button {
                    text = ""
                    clear()
                    focus.wrappedValue = true
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundColor(.secondary)
                        .frame(width: 44, height: 44)
                }.buttonStyle(.plain).accessibilityLabel(Text(tr("清空")))
            }
        }
        .padding(.leading, 14).padding(.trailing, text.isEmpty ? 12 : 0)
        .frame(minHeight: 46)
        .background(Color.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous)
            .strokeBorder(focus.wrappedValue ? Color.accentColor.opacity(0.55) : .clear))
    }
}

struct ParkFilterStrip<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 9) { content() }
                .font(.subheadline.weight(.medium))
                .buttonStyle(.bordered).buttonBorderShape(.capsule)
                .padding(.horizontal, 16)
        }.fixedSize(horizontal: false, vertical: true)
    }
}

struct ParkSiteHeading: View {
    let name: String
    var count: Int? = nil
    var body: some View {
        HStack(spacing: 10) {
            Text(String(name.prefix(1))).font(.subheadline.bold()).foregroundColor(.accentColor)
                .frame(width: 32, height: 32)
                .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                .accessibilityHidden(true)
            Text(name).font(.headline).foregroundColor(.primary)
            Spacer(minLength: 4)
            if let count { Text(String(count)).font(.caption.monospacedDigit()).foregroundColor(.secondary) }
        }.textCase(nil).padding(.vertical, 3)
    }
}

#if os(iOS)
// Present the keyboard only after UIKit has completed the push transition.
struct ParkFirstAppearance: UIViewControllerRepresentable {
    let perform: () -> Void
    final class Observer: UIViewController {
        var perform: (() -> Void)?
        var appeared = false
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard !appeared else { return }
            appeared = true
            perform?()
        }
    }
    func makeUIViewController(context: Context) -> Observer {
        let controller = Observer()
        controller.view.isUserInteractionEnabled = false
        controller.perform = perform
        return controller
    }
    func updateUIViewController(_ controller: Observer, context: Context) { controller.perform = perform }
}
#endif


struct ParkLocalSearch: View {
    @Binding var text: String
    let prompt: String
    let tr: (String) -> String
    @FocusState private var focused: Bool
    var body: some View {
        ParkSearchField(text: $text, focus: $focused, tr: tr, identifier: "local-search",
                        submit: { focused = false }, clear: {}, prompt: prompt)
    }
}

private struct ParkItemRoute<Item: Identifiable, Page: View>: ViewModifier {
    @Binding var item: Item?
    let page: (Item) -> Page
    @Environment(\.parkStack) private var stack
    func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 16, *), stack {
            content.navigationDestination(isPresented: Binding(
                get: { item != nil }, set: { if !$0 { item = nil } }
            )) {
                if let item {
                    page(item).environment(\.parkStack, true)
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar(.visible, for: .navigationBar)
                }
            }
        } else {
            content.sheet(item: $item) { page($0).environment(\.parkStack, false) }
        }
        #else
        content.sheet(item: $item, content: page)
        #endif
    }
}

extension View {
    func parkRoute<Item: Identifiable, Page: View>(item: Binding<Item?>, @ViewBuilder page: @escaping (Item) -> Page) -> some View {
        modifier(ParkItemRoute(item: item, page: page))
    }
}

// Compact sheets can expand. Long forms and accessibility sizes start full-height.
private struct ParkSheetLayout: ViewModifier {
    let compact: Bool
    @Environment(\.dynamicTypeSize) private var size
    func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 16, *) {
            content.environment(\.parkStack, false)
                .scrollDismissesKeyboard(.interactively)
                .presentationDetents(compact && !size.isAccessibilitySize ? [.medium, .large] : [.large])
                .presentationDragIndicator(.visible)
        } else {
            content.environment(\.parkStack, false)
        }
        #else
        content
        #endif
    }
}

extension View {
    func parkSheet(compact: Bool = false) -> some View {
        modifier(ParkSheetLayout(compact: compact))
    }
}

struct ParkSheetTitle: View {
    let title: String
    let closeLabel: String
    let close: () -> Void
    var body: some View {
        HStack(spacing: 12) {
            Text(title).font(.headline).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button(action: close) {
                Image(systemName: "xmark").font(.subheadline.bold()).foregroundColor(.secondary)
                    .frame(width: 32, height: 32).background(Color.secondary.opacity(0.12), in: Circle())
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel(Text(closeLabel)).keyboardShortcut(.cancelAction)
        }
    }
}
