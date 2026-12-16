import SwiftUI
import UniformTypeIdentifiers

// MARK: - Geometry

private let nodeW: CGFloat = 210
private let nodeH: CGFloat = 66
private let grid: CGFloat = 20

/// The Flow tab: a canvas of agents with lead → subagent lines.
struct FlowView: View {
    @EnvironmentObject var state: AppState
    @State private var naming: NamingKind?
    @State private var nameText = ""
    @State private var confirmDelete = false

    enum NamingKind: Identifiable { case new, rename; var id: Int { self == .new ? 0 : 1 } }

    var body: some View {
        VStack(spacing: 0) {
            if let f = state.flows.flow(state.flowID) {
                FlowToolbar(flow: f, onNew: { beginNaming(.new) }, onRename: { beginNaming(.rename) }, onDelete: { confirmDelete = true })
                Rectangle().fill(Theme.line).frame(height: 1)
                HStack(spacing: 0) {
                    FlowCanvas(flowID: f.id).id(f.id)
                    Rectangle().fill(Theme.line).frame(width: 1)
                    FlowPalette(flow: f).frame(width: 220)
                }
            } else {
                emptyState
            }
        }
        .background(Theme.bg)
        .onAppear { if state.flows.flow(state.flowID) == nil { state.flowID = state.flows.flows.first?.id } }
        .alert(naming == .new ? "New flow" : "Rename flow", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField("name", text: $nameText)
            Button("Cancel", role: .cancel) { naming = nil }
            Button(naming == .new ? "Create" : "Rename") { finishNaming() }
        }
        .confirmationDialog("Delete this flow?", isPresented: $confirmDelete) {
            Button("Delete flow", role: .destructive) {
                if let id = state.flowID { state.flows.delete(id); state.flowID = state.flows.flows.first?.id }
            }
        } message: { Text("The agents themselves stay; only this canvas and its lines go away.") }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "point.3.connected.trianglepath.dotted").font(.system(size: 34)).foregroundColor(Theme.faint)
            Text("agent teams").font(Theme.mono(16, .semibold)).foregroundColor(Theme.text)
            Text("Lay agents out like a flowchart. Draw a line from a lead to other agents\nto make them its subagents; the lead can then hand them tasks with `agenthub`.")
                .font(Theme.mono(12)).foregroundColor(Theme.dim).multilineTextAlignment(.center)
            Button { beginNaming(.new) } label: {
                Text("＋ new flow").font(Theme.mono(12.5, .semibold)).padding(.horizontal, 14).padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Theme.raised))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.line))
            }.buttonStyle(.plain).foregroundColor(Theme.text)
            Spacer()
        }.frame(maxWidth: .infinity)
    }

    private func beginNaming(_ k: NamingKind) {
        nameText = k == .rename ? (state.flows.flow(state.flowID)?.name ?? "") : "team \(state.flows.flows.count + 1)"
        naming = k
    }

    private func finishNaming() {
        let n = nameText.trimmingCharacters(in: .whitespacesAndNewlines)
        defer { naming = nil }
        guard !n.isEmpty else { return }
        if naming == .new {
            let f = state.flows.add(Flow(name: String(n.prefix(40))))
            state.flowID = f.id
        } else if var f = state.flows.flow(state.flowID) {
            f.name = String(n.prefix(40)); state.flows.update(f)
        }
    }
}

// MARK: - Toolbar

private struct FlowToolbar: View {
    @EnvironmentObject var state: AppState
    let flow: Flow
    let onNew: () -> Void, onRename: () -> Void, onDelete: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "point.3.connected.trianglepath.dotted").foregroundColor(Theme.dim).font(.system(size: 12))
            Menu {
                ForEach(state.flows.flows) { f in
                    Button(f.name) { state.flowID = f.id }
                }
                Divider()
                Button("New flow…", action: onNew)
                Button("Rename…", action: onRename)
                Button("Delete flow…", role: .destructive, action: onDelete)
            } label: {
                Text(flow.name).font(Theme.mono(13, .semibold))
            }
            .menuStyle(.borderlessButton).fixedSize()
            Text("\(flow.nodes.count) agents · \(flow.links.count) links").font(Theme.mono(11)).foregroundColor(Theme.faint)
            Spacer()
            let running = flow.nodes.filter { state.existingSession($0.agent)?.isRunning == true }.count
            ToolButton(title: "▶ start team", disabled: flow.nodes.isEmpty) { state.startTeam(flow) }
            ToolButton(title: "■ stop team", disabled: running == 0) { state.stopTeam(flow) }
        }
        .padding(.horizontal, 14)
        .frame(height: 42)
        .background(Theme.panel)
    }
}

private struct ToolButton: View {
    let title: String
    var disabled = false
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            Text(title).font(Theme.mono(11.5, .medium))
                .foregroundColor(disabled ? Theme.faint : Theme.text)
                .padding(.horizontal, 9).padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 5).fill(hover && !disabled ? Theme.hover : Theme.raised))
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(Theme.line))
        }
        .buttonStyle(.plain).disabled(disabled).onHover { hover = $0 }
    }
}

// MARK: - Palette

private struct FlowPalette: View {
    @EnvironmentObject var state: AppState
    let flow: Flow

    var body: some View {
        let free = state.agents.filter { !flow.has($0.id) }
        VStack(alignment: .leading, spacing: 0) {
            Text("AGENTS").font(Theme.mono(10.5, .semibold)).foregroundColor(Theme.faint)
                .padding(.horizontal, 12).padding(.top, 12).padding(.bottom, 6)
            Text("drag onto the canvas, or click to add").font(Theme.mono(10.5)).foregroundColor(Theme.faint)
                .padding(.horizontal, 12).padding(.bottom, 8)
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(free) { a in PaletteRow(agent: a) { add(a) } }
                    if free.isEmpty {
                        Text(state.agents.isEmpty ? "no agents yet" : "every agent is on this canvas")
                            .font(Theme.mono(11)).foregroundColor(Theme.faint).padding(.horizontal, 12).padding(.vertical, 6)
                    }
                }.padding(.horizontal, 8)
            }
            Spacer(minLength: 0)
            Button { state.sheet = .new(nil) } label: {
                Text("＋ new agent").font(Theme.mono(12, .medium)).frame(maxWidth: .infinity).padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Theme.raised))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.line))
            }
            .buttonStyle(.plain).foregroundColor(Theme.text).padding(10)
            Text("Leads use `agenthub ask <name> \"task\"` in their shell to hand work to subagents.")
                .font(Theme.mono(10)).foregroundColor(Theme.faint).padding(.horizontal, 12).padding(.bottom, 12)
                .fixedSize(horizontal: false, vertical: true)
        }
        .background(Theme.panel)
    }

    /// Click to add: drop it to the right of what's there, on the grid.
    private func add(_ a: Agent) {
        var f = flow
        let maxX = f.nodes.map(\.x).max().map { $0 + Double(nodeW) + 60 } ?? 60
        let col = f.nodes.filter { abs($0.x - maxX) < 1 }.count
        f.nodes.append(FlowNode(agent: a.id, x: maxX, y: 60 + Double(col) * Double(nodeH + 30)))
        state.flows.update(f)
    }
}

private struct PaletteRow: View {
    let agent: Agent
    let onAdd: () -> Void
    @State private var hover = false
    var body: some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 1).fill(Theme.accent(agent.provider)).frame(width: 3, height: 26)
            VStack(alignment: .leading, spacing: 1) {
                Text(agent.name).font(Theme.mono(12, .medium)).foregroundColor(Theme.text).lineLimit(1)
                Text(agent.provider.tag).font(Theme.mono(10)).foregroundColor(Theme.accent(agent.provider))
            }
            Spacer()
            Image(systemName: "plus").font(.system(size: 10)).foregroundColor(hover ? Theme.text : Theme.faint)
        }
        .padding(.horizontal, 6).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 5).fill(hover ? Theme.hover : .clear))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture(perform: onAdd)
        .onDrag { NSItemProvider(object: agent.id.uuidString as NSString) }
    }
}

// MARK: - Canvas

private struct FlowCanvas: View {
    @EnvironmentObject var state: AppState
    let flowID: UUID

    @State private var pan = CGSize(width: 0, height: 0)
    @State private var panBase: CGSize?
    @State private var zoom: CGFloat = 1
    @State private var zoomBase: CGFloat?
    @State private var dragNode: UUID?
    @State private var dragDelta = CGSize.zero
    @State private var linkFrom: UUID?
    @State private var linkPoint = CGPoint.zero
    @State private var selectedLink: FlowLink?
    @State private var selectedNode: UUID?
    @State private var flash: String?
    @State private var size = CGSize(width: 800, height: 600)
    @State private var didFit = false

    private var flow: Flow { state.flows.flow(flowID) ?? Flow(name: "") }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                gridLayer
                linksLayer.allowsHitTesting(false)
                ForEach(flow.nodes, id: \.agent) { n in
                    if let a = state.store.agent(n.agent) { nodeView(a, n) }
                }
                if flow.nodes.isEmpty { hint }
                overlayControls
            }
            .coordinateSpace(name: "canvas")
            .clipped()
            .onAppear { size = geo.size; if !didFit { didFit = true; fit() } }
            .onChange(of: geo.size) { size = $0 }
            .onChange(of: flow.nodes.count) { [old = flow.nodes.count] n in
                // Something was added off-screen (e.g. clicked in from the palette): bring it into view.
                if n > old, let last = flow.nodes.last, !CGRect(origin: .zero, size: size).contains(rect(last)) { fit() }
            }
            .onDrop(of: [UTType.plainText], isTargeted: nil) { providers, loc in drop(providers, at: loc) }
            .gesture(MagnificationGesture()
                .onChanged { v in
                    let base = zoomBase ?? zoom; if zoomBase == nil { zoomBase = zoom }
                    setZoom(base * v, around: CGPoint(x: size.width / 2, y: size.height / 2))
                }
                .onEnded { _ in zoomBase = nil })
        }
        .background(deleteShortcut)
    }

    // MARK: coordinates

    private func screen(_ x: Double, _ y: Double) -> CGPoint {
        CGPoint(x: CGFloat(x) * zoom + pan.width, y: CGFloat(y) * zoom + pan.height)
    }
    private func world(_ p: CGPoint) -> CGPoint {
        CGPoint(x: (p.x - pan.width) / zoom, y: (p.y - pan.height) / zoom)
    }
    /// Node's top-left on screen, including an in-progress drag.
    private func origin(_ n: FlowNode) -> CGPoint {
        let d = n.agent == dragNode ? dragDelta : .zero
        return screen(n.x + Double(d.width), n.y + Double(d.height))
    }
    private func rect(_ n: FlowNode) -> CGRect {
        CGRect(origin: origin(n), size: CGSize(width: nodeW * zoom, height: nodeH * zoom))
    }

    private func setZoom(_ z: CGFloat, around c: CGPoint) {
        let nz = min(2, max(0.4, z))
        pan = CGSize(width: c.x - (c.x - pan.width) * nz / zoom, height: c.y - (c.y - pan.height) * nz / zoom)
        zoom = nz
    }

    private func fit() {
        guard !flow.nodes.isEmpty else { pan = .zero; zoom = 1; return }
        let xs = flow.nodes.map { CGFloat($0.x) }, ys = flow.nodes.map { CGFloat($0.y) }
        let minX = xs.min()!, maxX = xs.max()! + nodeW, minY = ys.min()!, maxY = ys.max()! + nodeH
        let pad: CGFloat = 60
        let z = min(1.2, max(0.4, min((size.width - pad * 2) / max(1, maxX - minX), (size.height - pad * 2) / max(1, maxY - minY))))
        zoom = z
        pan = CGSize(width: (size.width - (maxX - minX) * z) / 2 - minX * z, height: (size.height - (maxY - minY) * z) / 2 - minY * z)
    }

    private func edit(_ change: (inout Flow) -> Void) {
        var f = flow; change(&f); state.flows.update(f)
    }

    private func say(_ s: String) {
        flash = s
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) { if flash == s { flash = nil } }
    }

    // MARK: layers

    private var gridLayer: some View {
        Canvas { ctx, sz in
            let step = grid * zoom
            guard step >= 6 else { return }
            let ox = pan.width.truncatingRemainder(dividingBy: step), oy = pan.height.truncatingRemainder(dividingBy: step)
            var x = ox
            while x < sz.width {
                var y = oy
                while y < sz.height {
                    ctx.fill(Path(ellipseIn: CGRect(x: x - 0.75, y: y - 0.75, width: 1.5, height: 1.5)), with: .color(Theme.line))
                    y += step
                }
                x += step
            }
        }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 3)
            .onChanged { v in
                let base = panBase ?? pan; if panBase == nil { panBase = pan }
                pan = CGSize(width: base.width + v.translation.width, height: base.height + v.translation.height)
            }
            .onEnded { _ in panBase = nil })
        .onTapGesture { loc in tapBackground(loc) }
    }

    /// How far the curve's handles reach: forward lines ease across; lines that go back loop wide.
    private func bend(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        b.x >= a.x + 20 * zoom ? max(40 * zoom, (b.x - a.x) / 2) : max(70 * zoom, abs(b.y - a.y) / 2, (a.x - b.x) / 2)
    }

    private func linkPath(_ from: CGPoint, _ to: CGPoint) -> Path {
        var p = Path()
        p.move(to: from)
        let dx = bend(from, to)
        p.addCurve(to: to, control1: CGPoint(x: from.x + dx, y: from.y), control2: CGPoint(x: to.x - dx, y: to.y))
        return p
    }

    private func ends(_ l: FlowLink) -> (CGPoint, CGPoint)? {
        guard let a = flow.nodes.first(where: { $0.agent == l.from }), let b = flow.nodes.first(where: { $0.agent == l.to }) else { return nil }
        let ra = rect(a), rb = rect(b)
        return (CGPoint(x: ra.maxX, y: ra.midY), CGPoint(x: rb.minX, y: rb.midY))
    }

    private var linksLayer: some View {
        Canvas { ctx, _ in
            for l in flow.links {
                guard let (a, b) = ends(l) else { continue }
                let sel = l == selectedLink
                let color = sel ? Theme.yellow : Theme.dim.opacity(0.8)
                ctx.stroke(linkPath(a, b), with: .color(color), style: StrokeStyle(lineWidth: (sel ? 2.4 : 1.6) * max(0.7, zoom), lineCap: .round))
                // arrowhead into the subagent
                let s = 7 * max(0.7, zoom)
                var head = Path()
                head.move(to: b)
                head.addLine(to: CGPoint(x: b.x - s, y: b.y - s * 0.6))
                head.addLine(to: CGPoint(x: b.x - s, y: b.y + s * 0.6))
                head.closeSubpath()
                ctx.fill(head, with: .color(color))
            }
            if let from = linkFrom, let n = flow.nodes.first(where: { $0.agent == from }) {
                let r = rect(n)
                ctx.stroke(linkPath(CGPoint(x: r.maxX, y: r.midY), linkPoint), with: .color(Theme.green),
                           style: StrokeStyle(lineWidth: 1.8, lineCap: .round, dash: [5, 4]))
            }
        }
    }

    private var hint: some View {
        VStack(spacing: 8) {
            Text("drag agents here from the right")
                .font(Theme.mono(13, .medium)).foregroundColor(Theme.dim)
            Text("then drag from a box's ● handle to another box to make it a subagent")
                .font(Theme.mono(11.5)).foregroundColor(Theme.faint)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
    }

    private var overlayControls: some View {
        VStack {
            Spacer()
            HStack(alignment: .bottom) {
                if let f = flash {
                    Text(f).font(Theme.mono(11.5)).foregroundColor(Theme.text)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Theme.raised))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.red.opacity(0.6)))
                } else if selectedLink != nil || selectedNode != nil {
                    ToolButton(title: selectedLink != nil ? "✕ remove line" : "✕ remove from flow") { deleteSelection() }
                    Text(selectedLink != nil ? "or press delete" : "or press delete · double-click opens the terminal")
                        .font(Theme.mono(10.5)).foregroundColor(Theme.faint)
                }
                Spacer()
                HStack(spacing: 4) {
                    ToolButton(title: "−") { setZoom(zoom / 1.2, around: CGPoint(x: size.width / 2, y: size.height / 2)) }
                    Text("\(Int((zoom * 100).rounded()))%").font(Theme.mono(10.5)).foregroundColor(Theme.dim).frame(width: 40)
                    ToolButton(title: "+") { setZoom(zoom * 1.2, around: CGPoint(x: size.width / 2, y: size.height / 2)) }
                    ToolButton(title: "fit") { fit() }
                }
            }
            .padding(12)
        }
    }

    /// Hidden buttons for ⌫ / Esc.
    private var deleteShortcut: some View {
        ZStack {
            Button("") { deleteSelection() }.keyboardShortcut(.delete, modifiers: [])
            Button("") { selectedLink = nil; selectedNode = nil; linkFrom = nil }.keyboardShortcut(.escape, modifiers: [])
        }
        .opacity(0).allowsHitTesting(false)
    }

    private func deleteSelection() {
        if let l = selectedLink { edit { $0.unlink(l) }; selectedLink = nil }
        else if let n = selectedNode { edit { $0.remove(agent: n) }; selectedNode = nil }
    }

    private func tapBackground(_ loc: CGPoint) {
        selectedNode = nil
        selectedLink = nil
        // Lines aren't hit-testable views; find the nearest one.
        var best: (FlowLink, CGFloat)?
        for l in flow.links {
            guard let (a, b) = ends(l) else { continue }
            let dx = bend(a, b)
            let c1 = CGPoint(x: a.x + dx, y: a.y), c2 = CGPoint(x: b.x - dx, y: b.y)
            for i in 0...40 {
                let t = CGFloat(i) / 40, u = 1 - t
                let px = u*u*u*a.x + 3*u*u*t*c1.x + 3*u*t*t*c2.x + t*t*t*b.x
                let py = u*u*u*a.y + 3*u*u*t*c1.y + 3*u*t*t*c2.y + t*t*t*b.y
                let d = hypot(px - loc.x, py - loc.y)
                if d < 8, d < (best?.1 ?? .infinity) { best = (l, d) }
            }
        }
        selectedLink = best?.0
    }

    private func drop(_ providers: [NSItemProvider], at loc: CGPoint) -> Bool {
        guard let p = providers.first else { return false }
        _ = p.loadObject(ofClass: NSString.self) { obj, _ in
            guard let s = obj as? String, let id = UUID(uuidString: s) else { return }
            DispatchQueue.main.async {
                guard state.store.agent(id) != nil, !flow.has(id) else { return }
                let w = world(loc)
                let x = ((Double(w.x) - Double(nodeW) / 2) / Double(grid)).rounded() * Double(grid)
                let y = ((Double(w.y) - Double(nodeH) / 2) / Double(grid)).rounded() * Double(grid)
                edit { $0.nodes.append(FlowNode(agent: id, x: x, y: y)) }
                selectedNode = id
            }
        }
        return true
    }

    private func finishLink(at loc: CGPoint) {
        defer { linkFrom = nil }
        guard let from = linkFrom else { return }
        guard let target = flow.nodes.first(where: { rect($0).insetBy(dx: -6, dy: -6).contains(loc) })?.agent else { return }
        var f = flow
        if target == from { return }
        if f.links.contains(FlowLink(from: from, to: target)) { return say("already linked") }
        if f.wouldCycle(from, target) {
            return say("can't: \(state.store.agent(target)?.name ?? "that agent") already leads \(state.store.agent(from)?.name ?? "this one") — that would be a loop")
        }
        if f.link(from, target) { state.flows.update(f); selectedLink = FlowLink(from: from, to: target); selectedNode = nil }
    }

    // MARK: node

    @ViewBuilder
    private func nodeView(_ a: Agent, _ n: FlowNode) -> some View {
        let r = rect(n)
        FlowNodeBox(agent: a, zoom: zoom, selected: selectedNode == a.id,
                    subCount: flow.children(of: a.id).count, isSub: !flow.parents(of: a.id).isEmpty)
            .frame(width: r.width, height: r.height)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { state.openTerminal(a.id) }
            .onTapGesture { selectedNode = a.id; selectedLink = nil }
            .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .named("canvas"))
                .onChanged { v in
                    dragNode = a.id; selectedNode = a.id; selectedLink = nil
                    dragDelta = CGSize(width: v.translation.width / zoom, height: v.translation.height / zoom)
                }
                .onEnded { _ in
                    let nx = ((n.x + Double(dragDelta.width)) / Double(grid)).rounded() * Double(grid)
                    let ny = ((n.y + Double(dragDelta.height)) / Double(grid)).rounded() * Double(grid)
                    edit { f in if let i = f.nodes.firstIndex(where: { $0.agent == a.id }) { f.nodes[i].x = nx; f.nodes[i].y = ny } }
                    dragNode = nil; dragDelta = .zero
                })
            .contextMenu { menu(a) }
            .position(x: r.midX, y: r.midY)
        // Inbound dot (visual) and outbound handle (drag to link).
        Circle().fill(Theme.bg).overlay(Circle().stroke(Theme.dim, lineWidth: 1.2))
            .frame(width: 9 * max(0.8, zoom), height: 9 * max(0.8, zoom))
            .position(x: r.minX, y: r.midY).allowsHitTesting(false)
        LinkHandle(zoom: zoom, active: linkFrom == a.id)
            .position(x: r.maxX, y: r.midY)
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("canvas"))
                .onChanged { v in linkFrom = a.id; linkPoint = v.location }
                .onEnded { v in finishLink(at: v.location) })
            .help("drag to another agent to make it a subagent")
    }

    @ViewBuilder
    private func menu(_ a: Agent) -> some View {
        let running = state.existingSession(a.id)?.isRunning == true
        if running { Button("Stop") { state.stop(a) } } else { Button("Start") { state.startFromFlow(a) } }
        Button("Open terminal") { state.openTerminal(a.id) }
        Button("Edit…") { state.sheet = .edit(a) }
        Divider()
        if !flow.children(of: a.id).isEmpty {
            Button("Remove its lines") { edit { f in f.links.removeAll { $0.from == a.id } } }
        }
        Button("Remove from flow") { edit { $0.remove(agent: a.id) }; if selectedNode == a.id { selectedNode = nil } }
    }
}

private struct LinkHandle: View {
    let zoom: CGFloat
    let active: Bool
    @State private var hover = false
    var body: some View {
        let d = 12 * max(0.8, zoom)
        Circle().fill(active || hover ? Theme.green : Theme.raised)
            .overlay(Circle().stroke(active || hover ? Theme.green : Theme.dim, lineWidth: 1.4))
            .frame(width: d, height: d)
            .frame(width: d + 12, height: d + 12)
            .contentShape(Circle())
            .onHover { h in hover = h; if h { NSCursor.crosshair.push() } else { NSCursor.pop() } }
    }
}

private struct FlowNodeBox: View {
    @EnvironmentObject var state: AppState
    let agent: Agent
    let zoom: CGFloat
    let selected: Bool
    let subCount: Int
    let isSub: Bool

    var body: some View {
        let status = state.statusWord(agent.id)
        let accent = Theme.accent(agent.provider)
        HStack(spacing: 0) {
            Rectangle().fill(accent).frame(width: 3 * zoom)
            VStack(alignment: .leading, spacing: 4 * zoom) {
                HStack(spacing: 6 * zoom) {
                    Circle().fill(color(status)).frame(width: 7 * zoom, height: 7 * zoom)
                    Text(agent.name).font(Theme.mono(12.5 * zoom, .semibold)).foregroundColor(Theme.text).lineLimit(1)
                    Spacer(minLength: 0)
                    if subCount > 0 {
                        Text("lead·\(subCount)").font(Theme.mono(9.5 * zoom, .medium)).foregroundColor(Theme.green)
                    } else if isSub {
                        Text("sub").font(Theme.mono(9.5 * zoom, .medium)).foregroundColor(Theme.dim)
                    }
                }
                HStack(spacing: 6 * zoom) {
                    Text(agent.provider.tag).font(Theme.mono(10.5 * zoom, .medium)).foregroundColor(accent)
                    Text(Shell.abbreviate(agent.resolvedFolder)).font(Theme.mono(10.5 * zoom)).foregroundColor(Theme.faint)
                        .lineLimit(1).truncationMode(.head)
                    Spacer(minLength: 0)
                    Text(status == "waiting" ? "needs you" : status).font(Theme.mono(10 * zoom)).foregroundColor(color(status))
                }
            }
            .padding(.horizontal, 10 * zoom)
        }
        .background(RoundedRectangle(cornerRadius: 7 * zoom).fill(Theme.panel))
        .clipShape(RoundedRectangle(cornerRadius: 7 * zoom))
        .overlay(RoundedRectangle(cornerRadius: 7 * zoom).stroke(selected ? Theme.text.opacity(0.85) : Theme.line, lineWidth: selected ? 1.5 : 1))
        .shadow(color: .black.opacity(0.35), radius: 6 * zoom, y: 2 * zoom)
    }

    private func color(_ s: String) -> Color {
        switch s {
        case "working": return Theme.yellow
        case "waiting": return Theme.red
        case "idle": return Theme.green
        default: return Theme.faint
        }
    }
}

// MARK: - Sidebar entry

struct FlowButton: View {
    @EnvironmentObject var state: AppState
    @State private var hover = false

    var body: some View {
        Button { state.openFlow() } label: {
            HStack(spacing: 8) {
                Rectangle().fill(state.showFlow ? Theme.text : .clear).frame(width: 2, height: 22)
                Image(systemName: "point.3.connected.trianglepath.dotted").font(.system(size: 11)).foregroundColor(Theme.dim)
                Text("flow").font(Theme.mono(12.5, state.showFlow ? .semibold : .regular)).foregroundColor(Theme.text)
                Spacer()
                let n = state.flows.flows.count
                Text(n == 0 ? "teams" : "\(n) flow\(n == 1 ? "" : "s")").font(Theme.mono(10.5)).foregroundColor(Theme.faint)
            }
            .padding(.trailing, 10)
            .frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 5).fill(state.showFlow ? Theme.raised : hover ? Theme.hover.opacity(0.5) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}
