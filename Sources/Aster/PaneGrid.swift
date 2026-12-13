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
    }
}

// Frames have a stable service identity even when the row/column count changes.
// A three-pane layout gives the first page the full height.
struct PaneFrames {
    let pages: [CGRect]
    let column: CGRect?
    let row: CGRect?

    init(size: CGSize, count: Int, stacked: Bool, split: CGPoint) {
        let w = max(0, size.width), h = max(0, size.height)
        let gap = min(8, w, h)
        let sideBySide = count == 2 && !stacked
        let columns = count >= 3 || sideBySide
        let rows = count >= 3 || (count == 2 && stacked)
        func length(_ full: CGFloat, _ fraction: CGFloat, _ minimum: CGFloat) -> CGFloat {
            let limit = min((full - gap) / 2, minimum)
            return min(full - gap - limit, max(limit, (full * fraction - gap / 2).rounded()))
        }
        let x = columns ? length(w, split.x, 340) : w
        let y = rows ? length(h, split.y, 218) : h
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
    @ViewState private var split = CGPoint(x: 0.5, y: 0.5)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let visible = model.visible
        GeometryReader { proxy in
            let frames = PaneFrames(size: proxy.size, count: visible.count, stacked: model.stacked, split: split)
            ZStack(alignment: .topLeading) {
                ForEach(Array(visible.enumerated()), id: \.element) { index, service in
                    let frame = frames.pages[index]
                    let pane = model.session(service)
                    let selected = model.selected == service
                    let multi = visible.count > 1
                    VStack(spacing: 0) {
                        if multi { PaneHeader(model: model, session: pane, selected: selected) }
                        PageContent(model: model, session: pane)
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
                    .position(x: frame.midX, y: frame.midY)
                    .transition(.opacity)
                }
                if let column = frames.column { divider(column, column: true, size: proxy.size) }
                if let row = frames.row { divider(row, column: false, size: proxy.size) }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            .coordinateSpace(name: "panes")
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: visible)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: model.stacked)
        }
        .background(.bar)
    }

    private func divider(_ rect: CGRect, column: Bool, size: CGSize) -> some View {
        Capsule().fill(.secondary.opacity(0.38))
            .frame(width: column ? 3 : 32, height: column ? 32 : 3)
            .frame(width: rect.width, height: rect.height)
            .contentShape(Rectangle())
            .onHover { inside in
                if inside { (column ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).set() }
                else { NSCursor.arrow.set() }
            }
            .onTapGesture(count: 2) {
                if column { split.x = 0.5 } else { split.y = 0.5 }
            }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("panes")).onChanged { event in
                if column { split.x = event.location.x / max(size.width, 1) }
                else { split.y = event.location.y / max(size.height, 1) }
            })
            .position(x: rect.midX, y: rect.midY)
    }
}

private struct PaneHeader: View {
    let model: WorkspaceModel
    let session: BrowserSession
    let selected: Bool

    var body: some View {
        let language = model.language
        let service = session.service
        HStack(spacing: 9) {
            Button {
                model.activate(service)
                session.focus()
            } label: {
                HStack(spacing: 7) {
                    Circle().fill(selected ? Color.accentColor : Color.secondary.opacity(0.38)).frame(width: 7, height: 7)
                    Text(service.rawValue).fontWeight(.semibold).fixedSize()
                    if session.title != service.rawValue {
                        Text(session.title).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                    }
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            if session.loading { ProgressView().controlSize(.mini) }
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
        .padding(.horizontal, 10)
        .frame(height: 36)
        .background(selected ? Color.accentColor.opacity(0.08) : Color.clear)
        .contextMenu {
            Button(language.text(.moveFirst)) { model.moveFirst(service) }
            Button(language.text(.openInBrowser)) { NSWorkspace.shared.open(session.shareableURL ?? service.home) }
        }
    }
}

private struct PaneGlass: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            content.glassEffect(.regular, in: .capsule)
        } else {
            content.background(.regularMaterial, in: Capsule())
        }
    }
}
