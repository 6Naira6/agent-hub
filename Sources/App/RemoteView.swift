import SwiftUI
import CoreImage.CIFilterBuiltins

/// The Remote section: switch remote access on, pair a phone, see and revoke paired devices.
struct RemoteView: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var remote: RemoteServer

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(Theme.line).frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    accessCard
                    if remote.enabled {
                        networkCard
                        pairCard
                    }
                    devicesCard
                    Text("Paired phones can watch every agent's terminal, type into it, start and stop agents, and resume chats. "
                         + "Only paired phones get in; revoke one here and it is cut off immediately.")
                        .font(Theme.mono(10.5)).foregroundColor(Theme.faint)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(20)
                .frame(maxWidth: 720, alignment: .leading)
            }
        }
        .onAppear { remote.refreshTailscale() }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 14) {
            RoundedRectangle(cornerRadius: 2).fill(statusColor).frame(width: 4, height: 34)
            VStack(alignment: .leading, spacing: 4) {
                Text("remote").font(Theme.mono(16, .semibold)).foregroundColor(Theme.text)
                Text("check on and command your agents from your phone, from anywhere")
                    .font(Theme.mono(11)).foregroundColor(Theme.dim)
            }
            Spacer()
            IconButton(symbol: "arrow.clockwise", help: "Re-check Tailscale") { remote.refreshTailscale() }
        }
        .padding(.horizontal, 20).padding(.top, 34).padding(.bottom, 14)
    }

    private var statusColor: Color {
        switch remote.status {
        case .listening: return Theme.green
        case .failed: return Theme.red
        case .starting: return Theme.yellow
        case .off: return Theme.faint
        }
    }

    // MARK: Cards

    private var accessCard: some View {
        Card(title: "access") {
            HStack(spacing: 12) {
                Circle().fill(statusColor).frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 3) {
                    Text(statusText).font(Theme.mono(12.5, .medium)).foregroundColor(Theme.text)
                    Text(statusDetail).font(Theme.mono(10.5)).foregroundColor(Theme.dim)
                }
                Spacer()
                Toggle("", isOn: Binding(get: { remote.enabled }, set: { remote.setEnabled($0) }))
                    .toggleStyle(.switch).labelsHidden().tint(Theme.green)
            }
        }
    }

    private var statusText: String {
        switch remote.status {
        case .off: return "remote access is off"
        case .starting: return "starting…"
        case .listening: return remote.connectedDevices.isEmpty ? "listening · no phone connected" :
            "\(remote.connectedDevices.count) phone\(remote.connectedDevices.count == 1 ? "" : "s") connected"
        case .failed(let why): return "couldn't start: \(why)"
        }
    }

    private var statusDetail: String {
        switch remote.status {
        case .off: return "nothing is listening; your agents are only reachable on this Mac"
        case .failed: return "switch it off and on again, or quit whatever uses port \(RemoteServer.port)"
        default: return "port \(RemoteServer.port) · Tailscale\(remote.allowOtherNetworks ? " and local networks" : " only")"
        }
    }

    private var networkCard: some View {
        Card(title: "network") {
            VStack(alignment: .leading, spacing: 12) {
                let t = remote.tailscale
                HStack(spacing: 10) {
                    Image(systemName: t.connected ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundColor(t.connected ? Theme.green : Theme.yellow)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(t.connected ? "Tailscale connected" : t.installed ? "Tailscale is installed but not connected" : "Tailscale isn't installed")
                            .font(Theme.mono(12.5, .medium)).foregroundColor(Theme.text)
                        Text(t.connected ? "your phone can reach this Mac from anywhere once it's signed in to the same Tailscale account"
                             : "Tailscale links your Mac and iPhone into a private, encrypted network, so this works from uni, 4G, anywhere")
                            .font(Theme.mono(10.5)).foregroundColor(Theme.dim).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if !t.connected {
                    VStack(alignment: .leading, spacing: 6) {
                        step(1, "Install Tailscale on this Mac and sign in", link: "https://tailscale.com/download/mac")
                        step(2, "Install Tailscale on your iPhone (App Store) and sign in with the same account", link: "https://apps.apple.com/app/tailscale/id1470499037")
                        step(3, "Come back here; it's detected automatically", link: nil)
                    }
                    .padding(.leading, 26)
                }
                if !remote.addresses.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(remote.addresses, id: \.self) { a in
                            HStack(spacing: 8) {
                                Text(a).font(Theme.mono(12)).foregroundColor(Theme.text).textSelection(.enabled)
                                CopyButton(text: a)
                            }
                        }
                    }
                    .padding(.leading, 26)
                }
                Toggle(isOn: $remote.allowOtherNetworks) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("also allow this Wi-Fi network").font(Theme.mono(11.5)).foregroundColor(Theme.text)
                        Text("unencrypted; only for a home network you trust · uni Wi-Fi usually blocks it anyway")
                            .font(Theme.mono(10)).foregroundColor(Theme.faint)
                    }
                }
                .toggleStyle(.checkbox)
                .padding(.leading, 26)
            }
        }
    }

    private func step(_ n: Int, _ text: String, link: String?) -> some View {
        HStack(spacing: 8) {
            Text("\(n)").font(Theme.mono(10.5, .semibold)).foregroundColor(Theme.bg)
                .frame(width: 16, height: 16).background(Circle().fill(Theme.dim))
            Text(text).font(Theme.mono(11)).foregroundColor(Theme.text)
            if let l = link, let url = URL(string: l) {
                Link(destination: url) { Image(systemName: "arrow.up.right.square").foregroundColor(Theme.dim) }
            }
        }
    }

    private var pairCard: some View {
        Card(title: "pair a phone") {
            if let code = remote.pairCode, let url = remote.pairURL {
                HStack(alignment: .top, spacing: 20) {
                    QRCode(text: url).frame(width: 168, height: 168)
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Scan with your iPhone camera").font(Theme.mono(12.5, .medium)).foregroundColor(Theme.text)
                        Text("Safari opens Agent Hub and pairs automatically. Then tap Share → Add to Home Screen to keep it like an app.")
                            .font(Theme.mono(10.5)).foregroundColor(Theme.dim).fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 10) {
                            Text(code.code.prefix(4) + "-" + code.code.suffix(4))
                                .font(Theme.mono(20, .semibold)).foregroundColor(Theme.text).textSelection(.enabled)
                            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                                let left = max(0, Int(code.expires.timeIntervalSince(ctx.date)))
                                Text("expires in \(left / 60):\(String(format: "%02d", left % 60))")
                                    .font(Theme.mono(10.5)).foregroundColor(Theme.faint)
                            }
                        }
                        Text("or open \(url.components(separatedBy: "/#").first ?? url) on the phone and type the code")
                            .font(Theme.mono(10)).foregroundColor(Theme.faint).textSelection(.enabled)
                        HStack(spacing: 8) {
                            Chip(label: "new code", symbol: "arrow.clockwise") { remote.newPairCode() }
                            Chip(label: "cancel", symbol: "xmark") { remote.cancelPairCode() }
                        }
                    }
                }
            } else {
                HStack(spacing: 12) {
                    Text(remote.tailscale.connected || remote.allowOtherNetworks
                         ? "Show a QR code for your phone to scan. It works once and expires after 5 minutes."
                         : "Connect Tailscale first (or allow this Wi-Fi network), then pair your phone here.")
                        .font(Theme.mono(11)).foregroundColor(Theme.dim).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Chip(label: "pair a phone", symbol: "qrcode") { remote.newPairCode() }
                        .disabled(remote.status != .listening || remote.addresses.isEmpty)
                        .opacity(remote.status != .listening || remote.addresses.isEmpty ? 0.4 : 1)
                }
            }
        }
    }

    private var devicesCard: some View {
        Card(title: "paired devices") {
            if remote.devices.isEmpty {
                Text("none yet").font(Theme.mono(11)).foregroundColor(Theme.faint)
            } else {
                VStack(spacing: 0) {
                    ForEach(remote.devices) { d in
                        HStack(spacing: 10) {
                            Image(systemName: "iphone").foregroundColor(Theme.dim)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(d.name).font(Theme.mono(12, .medium)).foregroundColor(Theme.text)
                                Text("paired \(Fmt.dateShort.string(from: d.pairedAt))" + (d.lastSeen.map { " · seen \(Fmt.ago($0, now: state.now))" } ?? ""))
                                    .font(Theme.mono(10)).foregroundColor(Theme.faint)
                            }
                            if remote.connectedDevices.contains(d.id) {
                                Text("● connected").font(Theme.mono(10)).foregroundColor(Theme.green)
                            }
                            Spacer()
                            Chip(label: "revoke", symbol: "xmark.circle") { remote.revoke(d) }
                        }
                        .padding(.vertical, 7)
                        if d.id != remote.devices.last?.id { Rectangle().fill(Theme.line).frame(height: 1) }
                    }
                }
            }
        }
    }
}

private struct Card<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title.uppercased()).font(Theme.mono(10, .semibold)).foregroundColor(Theme.faint).tracking(1)
            content
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(Theme.panel))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.line, lineWidth: 1))
        }
    }
}

private struct CopyButton: View {
    let text: String
    @State private var copied = false
    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc").font(.system(size: 10)).foregroundColor(Theme.dim)
        }
        .buttonStyle(.plain).help("Copy")
    }
}

struct QRCode: View {
    let text: String
    var body: some View {
        if let img = Self.make(text) {
            Image(nsImage: img).interpolation(.none).resizable()
                .padding(8).background(Color.white).cornerRadius(6)
        } else {
            Color.white.cornerRadius(6)
        }
    }

    static func make(_ s: String) -> NSImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(s.utf8)
        f.correctionLevel = "M"
        guard let out = f.outputImage else { return nil }
        let rep = NSCIImageRep(ciImage: out)
        let img = NSImage(size: rep.size); img.addRepresentation(rep)
        return img
    }
}

/// Sidebar entry for the Remote section.
struct RemoteButton: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var remote: RemoteServer
    @State private var hover = false

    var body: some View {
        Button { state.openRemote() } label: {
            HStack(spacing: 8) {
                Rectangle().fill(state.showRemote ? Theme.text : .clear).frame(width: 2, height: 22)
                Image(systemName: "iphone.radiowaves.left.and.right").font(.system(size: 11)).foregroundColor(Theme.dim)
                Text("remote").font(Theme.mono(12.5, state.showRemote ? .semibold : .regular)).foregroundColor(Theme.text)
                Spacer()
                if remote.status == .listening {
                    Circle().fill(Theme.green).frame(width: 6, height: 6)
                    Text(remote.connectedDevices.isEmpty ? "on" : "\(remote.connectedDevices.count) connected")
                        .font(Theme.mono(10.5)).foregroundColor(Theme.faint)
                } else {
                    Text("off").font(Theme.mono(10.5)).foregroundColor(Theme.faint)
                }
            }
            .padding(.trailing, 10)
            .frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 5).fill(state.showRemote ? Theme.raised : hover ? Theme.hover.opacity(0.5) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

private struct Chip: View {
    let label: String
    let symbol: String
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 10))
                Text(label).font(Theme.mono(11, .medium))
            }
            .foregroundColor(Theme.text)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 5).fill(hover ? Theme.hover : Theme.raised))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(Theme.line, lineWidth: 1))
            .fixedSize()
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}
