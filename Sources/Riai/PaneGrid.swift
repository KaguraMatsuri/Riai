import SwiftUI

struct LayoutCommands: View {
    let model: WorkspaceModel
    var body: some View {
        let language = model.language
        if model.expanded {
            Button(language.text(.restoreLayout), systemImage: "rectangle.split.2x2") {
                model.toggleExpand(model.selected)
            }
        } else if model.order.count > 1 {
            Button(language.text(.expand), systemImage: "arrow.up.left.and.arrow.down.right") {
                model.toggleExpand(model.selected)
            }
            Button(language.text(.hidePane), systemImage: "minus.rectangle") { model.remove(model.selected) }
            if model.order.count == 2 {
                Button(language.text(model.stacked ? .sideBySide : .stack),
                       systemImage: model.stacked ? "rectangle.split.2x1" : "rectangle.split.1x2") {
                    model.stacked.toggle()
                }
            }
        }
        if model.order.count < AIService.allCases.count {
            if model.order.count > 1 { Divider() }
            Section(language.text(.addPane)) {
                ForEach(AIService.allCases.filter { !model.order.contains($0) }) { service in
                    Button(service.rawValue, systemImage: "plus") { model.add(service) }
                }
            }
            Divider()
            Button(language.text(.showAll), systemImage: "square.grid.2x2") { model.showAll() }
        }
        if model.order.count > 1 && !model.expanded {
            Menu(language.text(.moveFirst)) {
                ForEach(model.order.dropFirst()) { service in
                    Button(service.rawValue) { model.moveFirst(service) }
                }
            }
        }
        Divider()
        Button(language.text(.resetWorkspace), systemImage: "arrow.counterclockwise") {
            model.resetWorkspace()
        }.disabled(model.clearing)
    }
}

// Frames have a stable service identity even when the row/column count changes.
// A three-pane layout gives the first page the full height.
struct PaneFrames {
    let pages: [CGRect]
    let column: CGRect?
    let row: CGRect?

    // The drag starts at the rendered edge, even at a clamped split ratio.
    // Share the clamp without allocating another set of page frames per event.
    fileprivate static func length(_ full: CGFloat, _ fraction: CGFloat, gap: CGFloat, column: Bool) -> CGFloat {
        let limit = min((full - gap) / 2, column ? 340 : 218)
        return min(full - gap - limit, max(limit, (full * fraction - gap / 2).rounded()))
    }

    init(size: CGSize, count: Int, stacked: Bool, split: CGPoint) {
        let w = max(0, size.width), h = max(0, size.height)
        let gap = min(8, w, h)
        let sideBySide = count == 2 && !stacked
        let columns = count >= 3 || sideBySide
        let rows = count >= 3 || (count == 2 && stacked)
        let x = columns ? Self.length(w, split.x, gap: gap, column: true) : w
        let y = rows ? Self.length(h, split.y, gap: gap, column: false) : h
        let right = x + gap, bottom = y + gap
        let rowStart = count == 3 ? right : 0
        column = columns ? CGRect(x: x, y: 0, width: gap, height: h) : nil
        row = rows ? CGRect(x: rowStart, y: y, width: w - rowStart, height: gap) : nil
        var frames = [CGRect(x: 0, y: 0, width: x, height: count == 3 ? h : y)]
        if columns { frames.append(CGRect(x: right, y: 0, width: w - right, height: y)) }
        if rows && count != 3 { frames.append(CGRect(x: 0, y: bottom, width: x, height: h - bottom)) }
        if rows && columns { frames.append(CGRect(x: right, y: bottom, width: w - right, height: h - bottom)) }
        pages = frames
    }
}

struct PaneGrid: View {
    let model: WorkspaceModel
    @GestureState private var resizing: CGPoint?
    @GestureState private var moving: Move?
    // After a zoom the full-size cell can host any service. Keep its SwiftUI
    // identity separate from the service currently displayed inside it.
    @ViewState private var expandedSlot: AIService?

    private struct Move {
        let service: AIService
        let offset: CGSize
        let location: CGPoint
    }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let single = model.order.count == 1
        if single && expandedSlot == nil {
            // Keep one native container as the active service changes.
            PageContent(model: model, pinned: nil)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
        } else {
            let slots = single ? [expandedSlot ?? model.selected] : model.visible
            grid(slots, single: single)
                .onChange(of: slots.count, initial: true) { _, count in
                    if model.expanded { expandedSlot = model.selected }
                    else if count > 1 { expandedSlot = nil }
                }
        }
    }

    private func grid(_ slots: [AIService], single: Bool) -> some View {
        GeometryReader { proxy in
            let frames = PaneFrames(size: proxy.size, count: slots.count, stacked: !single && model.stacked,
                                    split: single ? .zero : (resizing ?? model.split))
            let target = moving.flatMap { move in frames.pages.firstIndex { $0.contains(move.location) } }
            ZStack(alignment: .topLeading) {
                ForEach(Array(slots.enumerated()), id: \.element) { index, service in
                    let frame = frames.pages[index]
                    let pane = model.session(service)
                    let selected = single || model.selected == service
                    let multi = slots.count > 1
                    let dragging = moving?.service == service
                    VStack(spacing: 0) {
                        if !single {
                            PaneHeader(model: model, session: pane, selected: selected,
                                       gesture: titleGesture(service, visible: slots, frames: frames))
                                .frame(height: multi ? 36 : 0, alignment: .top)
                                .clipped()
                                .opacity(multi ? 1 : 0)
                                .allowsHitTesting(multi)
                                .accessibilityHidden(!multi)
                        }
                        PageContent(model: model, pinned: single ? nil : pane, draggingDivider: resizing != nil)
                            .equatable()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .frame(width: frame.width, height: frame.height)
                    .clipped()
                    .overlay {
                        if multi {
                            Rectangle().strokeBorder(selected ? Color.accentColor.opacity(0.65) : Color.primary.opacity(0.09),
                                                     lineWidth: selected ? 1.5 : 1)
                                .allowsHitTesting(false)
                        }
                    }
                    .overlay {
                        if target == index && !dragging {
                            Rectangle().fill(Color.accentColor.opacity(0.12))
                                .strokeBorder(Color.accentColor, lineWidth: 3)
                                .allowsHitTesting(false)
                        }
                    }
                    .position(x: frame.midX, y: frame.midY)
                    .offset(dragging ? moving?.offset ?? .zero : .zero)
                    .zIndex(dragging ? 2 : selected ? 1 : 0)
                    .transition(.opacity)
                    .onDisappear {
                        // Departing panes leave the window when the zoom settles.
                        // Only one of them needs to prepare the inactive pages.
                        guard model.expanded, service == model.order.first(where: { $0 != model.selected }) else { return }
                        let selected = model.selected
                        Task { @MainActor [weak model = model] in
                            await model?.prepareExpandedPages(for: selected)
                        }
                    }
                }
                if let column = frames.column { divider(column, column: true, size: proxy.size) }
                if let row = frames.row { divider(row, column: false, size: proxy.size) }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            .coordinateSpace(name: "panes")
            .clipped()
            .animation(reduceMotion || single ? nil : .smooth(duration: 0.27), value: !single && model.expanded)
            .animation(reduceMotion || single ? nil : .easeOut(duration: 0.18), value: single ? [] : model.order)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: !single && model.stacked)
        }
        .background(.bar)
    }

    private func titleGesture(_ service: AIService, visible: [AIService], frames: PaneFrames) -> some Gesture {
        // Measure in the stationary grid, not in the moving header.
        DragGesture(minimumDistance: 0, coordinateSpace: .named("panes"))
            .onChanged { _ in model.activate(service) }
            .updating($moving) { value, state, _ in
                let delta = value.translation
                if state != nil || hypot(delta.width, delta.height) >= 5 {
                    state = Move(service: service, offset: delta, location: value.location)
                }
            }
            .onEnded { value in
                guard visible == model.visible else { return }
                if hypot(value.translation.width, value.translation.height) >= 5,
                   let index = frames.pages.firstIndex(where: { $0.contains(value.location) }) {
                    model.swap(service, with: visible[index])
                }
                model.activate(service)
                model.session(service).focus()
            }
    }

    private func divider(_ rect: CGRect, column: Bool, size: CGSize) -> some View {
        func position(_ translation: CGSize) -> CGPoint {
            var next = model.split
            let full = column ? size.width : size.height
            let gap = column ? rect.width : rect.height
            let edge = PaneFrames.length(full, column ? next.x : next.y, gap: gap, column: column)
            let offset = column ? translation.width : translation.height
            let ratio = min(1, max(0, (edge + gap / 2 + offset) / max(full, 1)))
            if column { next.x = ratio } else { next.y = ratio }
            return next
        }
        return Capsule().fill(.secondary.opacity(0.38))
            .frame(width: column ? 3 : 32, height: column ? 32 : 3)
            .frame(width: rect.width, height: rect.height)
            .contentShape(Rectangle())
            .onHover { inside in
                if inside { (column ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).set() }
                else { NSCursor.arrow.set() }
            }
            .onTapGesture(count: 2) {
                if column { model.split.x = 0.5 } else { model.split.y = 0.5 }
            }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("panes"))
                .updating($resizing) { event, state, transaction in
                    transaction.disablesAnimations = true
                    let next = position(event.translation)
                    if let current = state {
                        let full = column ? size.width : size.height
                        let gap = column ? rect.width : rect.height
                        func edge(_ point: CGPoint) -> CGFloat {
                            PaneFrames.length(full, column ? point.x : point.y, gap: gap, column: column)
                        }
                        if edge(current) == edge(next) { return }
                    }
                    state = next
                }
                .onEnded { event in model.split = position(event.translation) })
            .position(x: rect.midX, y: rect.midY)
    }
}

private struct PaneHeader<TitleGesture: Gesture>: View {
    let model: WorkspaceModel
    let session: BrowserSession
    let selected: Bool
    let gesture: TitleGesture

    var body: some View {
        GlassEffectContainer(spacing: 0) { controls }
    }

    private var controls: some View {
        let language = model.language
        let service = session.service
        return HStack(spacing: 0) {
            Button {
                model.activate(service)
                session.toggleSidebar()
                session.focus()
            } label: {
                Image(systemName: "sidebar.left")
                    .frame(width: 32, height: 26)
                    .modifier(PaneGlass())
                    .frame(width: 48, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.leading, 2)
            .disabled(!session.canToggleSidebar)
            .accessibilityLabel(service.rawValue + " · " + language.text(.toggleSidebar))
            .help(language.text(.toggleSidebar))
            HStack(spacing: 7) {
                Text(service.rawValue).fontWeight(.semibold).fixedSize()
                if session.title != service.rawValue {
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .medium))
                        .foregroundStyle(.tertiary)
                    Text(session.title).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                }
                Spacer(minLength: 0)
            }
            .padding(.trailing, 9)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(gesture)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { model.activate(service); session.focus() }
            .help(language.text(.dragPane))
            HStack(spacing: 2) {
                Button(language.text(.expand), systemImage: "arrow.up.left.and.arrow.down.right") {
                    model.toggleExpand(service)
                }.help(language.text(.expand))
                Button(language.text(.hidePane), systemImage: "xmark") { model.remove(service) }
                    .help(language.text(.hidePane))
            }
            .buttonStyle(.borderless)
            .labelStyle(.iconOnly)
            .controlSize(.small)
            .padding(.horizontal, 7)
            .frame(height: 24)
            .modifier(PaneGlass())
        }
        .font(.system(size: 12))
        .padding(.trailing, 10)
        .frame(height: 36)
        .background(selected ? Color.accentColor.opacity(0.08) : Color.clear)
        .contextMenu {
            Button(language.text(.signIn)) { model.activate(service); session.restartSignIn() }
            Button(language.text(.moveFirst)) { model.moveFirst(service) }
            Button(language.text(.openInBrowser)) { NSWorkspace.shared.open(session.shareableURL ?? service.home) }
        }
    }
}

private struct PaneGlass: ViewModifier {
    func body(content: Content) -> some View {
        content.glassEffect(.regular, in: .capsule)
    }
}
