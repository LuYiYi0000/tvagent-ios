import SwiftUI
import UIKit
import AVKit

enum AgentPage {
    case home, cast, files, settings, remote
}

struct PlayItem: Identifiable {
    let id = UUID()
    let url: URL
    let title: String
}

struct RootView: View {
    @StateObject private var agent = AgentServer()
    @State private var page: AgentPage = .home
    @State private var showAbout = false
    @State private var playItem: PlayItem?

    var body: some View {
        ZStack {
            Color(red: 0.035, green: 0.045, blue: 0.07).ignoresSafeArea()

            VStack(spacing: 0) {
                topBar
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 12) {
                        if page == .home {
                            HomePage(agent: agent, go: { target in self.page = target }, about: { self.showAbout = true })
                        } else if page == .cast {
                            CastPage(agent: agent, engine: agent.castEngine)
                        } else if page == .files {
                            SmbPage(agent: agent, play: { url, name in
                                self.playItem = PlayItem(url: url, title: name)
                            })
                        } else if page == .remote {
                            RemoteCastPage(agent: agent, hub: agent.cast, play: { url in
                                self.playItem = PlayItem(url: url, title: "本机预览")
                            })
                        } else {
                            SettingsPage(agent: agent, about: { self.showAbout = true })
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 30)
                }
            }
        }
        .preferredColorScheme(.dark)
        .onAppear { agent.start() }
        .onChange(of: agent.cast.incomingURL) { _, newValue in
            if let s = newValue, let u = URL(string: s) {
                playItem = PlayItem(url: u, title: agent.cast.incomingTitle)
            }
        }
        .sheet(isPresented: $showAbout) {
            AboutSheet(agent: agent)
        }
        .fullScreenCover(item: $playItem) { item in
            CastPlayerSheet(item: item)
        }
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            if page != .home {
                Button {
                    page = .home
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(Color.white.opacity(0.1)))
                }
                .buttonStyle(.plain)
            }

            Text(titleText)
                .font(.system(size: 17, weight: .semibold))
                .foregroundColor(.white)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 8)
    }

    private var titleText: String {
        switch page {
        case .home:
            return "电视助手"
        case .cast:
            return "投屏"
        case .files:
            return "文件与共享"
        case .settings:
            return "设置"
        case .remote:
            return "远程投屏"
        }
    }
}

// MARK: - 首页

struct HomePage: View {
    @ObservedObject var agent: AgentServer
    let go: (AgentPage) -> Void
    let about: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            hero
            EntryCard(title: "投屏", sub: "DLNA · 倍速", accent: Color(red: 0.24, green: 0.42, blue: 0.85)) {
                go(.cast)
            }
            EntryCard(title: "文件与共享", sub: "SMB · 访问电脑共享 · 关键词搜索", accent: Color(red: 0.16, green: 0.55, blue: 0.42)) {
                go(.files)
            }
            EntryCard(title: "设置", sub: "名称 · 权限 · 服务", accent: Color(red: 0.36, green: 0.37, blue: 0.44)) {
                go(.settings)
            }
            EntryCard(title: "远程投屏", sub: "跨网 · IPv6 直连 · 中继 · 一条不通自动换下一条", accent: Color(red: 0.69, green: 0.48, blue: 0.16)) {
                go(.remote)
            }
            EntryCard(title: "关于", sub: "软件版本信息", accent: Color(red: 0.54, green: 0.36, blue: 0.85), action: about)

            Text("手机端遥控器 App 会自动连上这台设备；投屏不用装东西，视频 App 的「投屏」里选这台手机的名字。")
                .font(.system(size: 11))
                .foregroundColor(.white.opacity(0.42))
                .padding(.top, 2)
                .padding(.horizontal, 4)
        }
        .padding(.top, 4)
    }

    private var heroTitleLine: String {
        "v" + agent.version + " · 端口 " + String(agent.httpPort)
    }

    private var heroTopRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(agent.modelText)
                .font(.system(size: 18, weight: .bold))
                .foregroundColor(.white)
            Spacer(minLength: 0)
            Text(heroTitleLine)
                .font(.system(size: 11))
                .foregroundColor(.white.opacity(0.48))
        }
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 10) {
            heroTopRow
            Text(statusLines)
                .font(.system(size: 12))
                .foregroundColor(.white.opacity(0.65))
                .lineSpacing(3)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(CardBG(radius: 24, tint: 0.10))
    }

    private var statusLines: String {
        let run = agent.running ? "服务运行中" : "服务已停止"
        let line1 = run + " · IP " + agent.ipText + ":" + String(agent.httpPort)
        let line2 = "发现端口 UDP " + String(agent.discoverPort) + " · MAC " + agent.macText
        return line1 + "\n" + line2
    }
}

struct EntryCard: View {
    let title: String
    let sub: String
    let accent: Color
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Circle()
                        .fill(accent)
                        .frame(width: 8, height: 8)
                    Text(title)
                        .font(.system(size: 16, weight: .bold))
                        .foregroundColor(.white.opacity(0.9))
                }
                Text(sub)
                    .font(.system(size: 11))
                    .foregroundColor(.white.opacity(0.5))
                    .padding(.top, 6)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .background(CardBG(radius: 22, tint: 0.08))
        }
        .buttonStyle(.plain)
    }
}

struct CardBG: View {
    var radius: CGFloat = 22
    var tint: Double = 0.08

    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(Color.white.opacity(tint))
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
            )
    }
}

// MARK: - 投屏

struct CastPage: View {
    @ObservedObject var agent: AgentServer
    @ObservedObject var engine: CastEngine
    @State private var fullscreen = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            receiveCard
            if engine.hasItem {
                nowPlayingCard
            } else {
                idleCard
            }
        }
        .padding(.top, 4)
        .fullScreenCover(isPresented: $fullscreen) {
            CastFullScreen(engine: engine, close: { fullscreen = false })
        }
    }

    private var friendly: String {
        agent.deviceName + "投屏助手"
    }

    private var receiveCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("投屏接收")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundColor(.white)
                Spacer(minLength: 0)
                Text(agent.running ? "已发布" : "未发布")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(agent.running ? Color(red: 0.4, green: 0.95, blue: 0.6) : .white.opacity(0.45))
            }

            Text(agent.running ? "视频 App 的「投屏」列表里选「" + friendly + "」" : "服务停了，回首页把服务打开再投")
                .font(.system(size: 13))
                .foregroundColor(.white.opacity(0.7))
                .lineSpacing(2)

            Text("描述地址：http://" + agent.ipText + ":" + String(agent.httpPort) + "/dlna/desc.xml")
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(.white.opacity(0.45))

            Text("手机和这台 iPhone 要在同一个 Wi-Fi；App 在前台才会被搜到，退到后台投屏会断。")
                .font(.system(size: 11))
                .foregroundColor(.white.opacity(0.42))
                .lineSpacing(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(CardBG(radius: 22, tint: 0.10))
    }

    private var idleCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("还没有人投过来")
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(.white.opacity(0.8))
            Text("投过来之后这里会出现标题、进度条和暂停按钮。")
                .font(.system(size: 11))
                .foregroundColor(.white.opacity(0.45))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(CardBG(radius: 22, tint: 0.08))
    }

    private var nowPlayingCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(engine.title.isEmpty ? "正在播放" : engine.title)
                .font(.system(size: 15, weight: .bold))
                .foregroundColor(.white)
                .lineLimit(2)

            Text(engine.urlText)
                .font(.system(size: 10, design: .monospaced))
                .foregroundColor(.white.opacity(0.38))
                .lineLimit(1)

            progressBar

            HStack(spacing: 10) {
                castButton(engine.playing ? "暂停" : "播放") {
                    if engine.playing { engine.pause() } else { engine.play() }
                }
                castButton("停止") {
                    engine.stop()
                }
                castButton("全屏") {
                    if engine.hasItem { fullscreen = true }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(CardBG(radius: 22, tint: 0.08))
    }

    private var progressBar: some View {
        VStack(alignment: .leading, spacing: 4) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.12))
                        .frame(height: 4)
                    Capsule()
                        .fill(Color(red: 0.45, green: 0.72, blue: 1.0))
                        .frame(width: max(0, min(geo.size.width, geo.size.width * ratio)), height: 4)
                }
            }
            .frame(height: 6)

            HStack {
                Text(clock(engine.position))
                Spacer(minLength: 0)
                Text(clock(engine.duration))
            }
            .font(.system(size: 10, design: .monospaced))
            .foregroundColor(.white.opacity(0.4))
        }
    }

    private var ratio: CGFloat {
        guard engine.duration > 0 else { return 0 }
        return CGFloat(min(1, max(0, engine.position / engine.duration)))
    }

    private func clock(_ seconds: Double) -> String {
        let total = Int(max(0, seconds))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    private func castButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.white.opacity(0.88))
                .frame(maxWidth: .infinity)
                .frame(height: 38)
                .background(RoundedRectangle(cornerRadius: 19, style: .continuous).fill(Color.white.opacity(0.14)))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 播放器（投屏全屏复用同一个 AVPlayer，避免两份声音）

struct PlayerLayerView: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> PlayerHostView {
        let view = PlayerHostView()
        view.attach(player)
        return view
    }

    func updateUIView(_ uiView: PlayerHostView, context: Context) {
        uiView.attach(player)
    }
}

final class PlayerHostView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }

    func attach(_ player: AVPlayer) {
        guard let layer = self.layer as? AVPlayerLayer else { return }
        layer.player = player
        layer.videoGravity = .resizeAspect
        backgroundColor = .black
    }
}

struct CastFullScreen: View {
    @ObservedObject var engine: CastEngine
    let close: () -> Void

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            PlayerLayerView(player: engine.player)
                .ignoresSafeArea()

            VStack {
                HStack {
                    Button(action: close) {
                        Image(systemName: "xmark")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundColor(.white)
                            .frame(width: 34, height: 34)
                            .background(Circle().fill(Color.black.opacity(0.45)))
                    }
                    .buttonStyle(.plain)
                    Spacer(minLength: 0)
                    Text(engine.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white.opacity(0.85))
                        .lineLimit(1)
                }
                .padding(.horizontal, 18)
                .padding(.top, 12)

                Spacer(minLength: 0)

                HStack(spacing: 18) {
                    Button {
                        if engine.playing { engine.pause() } else { engine.play() }
                    } label: {
                        Image(systemName: engine.playing ? "pause.fill" : "play.fill")
                            .font(.system(size: 20, weight: .bold))
                            .foregroundColor(.white)
                            .frame(width: 52, height: 52)
                            .background(Circle().fill(Color.white.opacity(0.16)))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.bottom, 40)
            }
        }
        .preferredColorScheme(.dark)
    }
}

// MARK: - 系统分享（日志导出用）

struct ShareFile: Identifiable {
    let id = UUID()
    let url: URL
}

struct ShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

// MARK: - 设置

struct SettingsPage: View {
    @ObservedObject var agent: AgentServer
    let about: () -> Void
    @State private var draftName = ""
    @State private var shareItem: ShareFile?
    @State private var exportHint = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            nameCard
            InfoCard(title: "权限", text: "需要「本地网络」权限：同一 Wi-Fi 下的遥控器才能找到并连上这台设备。第一次打开弹窗时点允许。")
            serviceCard
            logCard
            HStack(spacing: 12) {
                DisabledCard(title: "重启设备")
                DisabledCard(title: "关机")
            }
            aboutRow
        }
        .padding(.top, 4)
        .onAppear { draftName = agent.deviceName }
        .sheet(item: $shareItem) { item in
            ShareSheet(url: item.url)
        }
    }

    private var nameCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("设备名")
                .font(.system(size: 16, weight: .bold))
                .foregroundColor(.white)
            TextField("电视助手", text: $draftName)
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .foregroundColor(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.08)))
            Button {
                agent.rename(draftName)
            } label: {
                Text("保存名称")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 40)
                    .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color.white.opacity(0.18)))
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(CardBG(radius: 22, tint: 0.08))
    }

    private var serviceCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("服务")
                .font(.system(size: 16, weight: .bold))
                .foregroundColor(.white)
            Toggle(isOn: serviceBinding) {
                Text(agent.running ? "服务运行中" : "服务已停止")
                    .font(.system(size: 13))
                    .foregroundColor(.white.opacity(0.8))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(CardBG(radius: 22, tint: 0.08))
    }

    private var logCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("日志")
                .font(.system(size: 16, weight: .bold))
                .foregroundColor(.white)
            Text("运行日志每天一个文件，导出后可以直接发人；导出会合并成一个带日期的文件。")
                .font(.system(size: 11))
                .foregroundColor(.white.opacity(0.45))
                .lineSpacing(2)
            Button {
                if let url = agent.exportLogs() {
                    shareItem = ShareFile(url: url)
                } else {
                    exportHint = "导出失败，去看「文件 → 电视助手 → 日志」里有没有写权限"
                }
            } label: {
                Text("导出日志")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 40)
                    .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color.white.opacity(0.18)))
            }
            .buttonStyle(.plain)
            if !exportHint.isEmpty {
                Text(exportHint)
                    .font(.system(size: 11))
                    .foregroundColor(.white.opacity(0.5))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(CardBG(radius: 22, tint: 0.08))
    }

    private var serviceBinding: Binding<Bool> {
        Binding(
            get: { agent.running },
            set: { _ in agent.toggle() }
        )
    }

    private var aboutRow: some View {
        Button(action: about) {
            HStack {
                Text("关于")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(.white)
                Spacer(minLength: 0)
                Text(aboutHint)
                    .font(.system(size: 12))
                    .foregroundColor(.white.opacity(0.6))
            }
            .padding(16)
            .background(CardBG(radius: 22, tint: 0.08))
        }
        .buttonStyle(.plain)
    }

    private var aboutHint: String {
        "软件版本 v" + agent.version + "  ›"
    }
}

struct InfoCard: View {
    let title: String
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 16, weight: .bold))
                .foregroundColor(.white)
            Text(text)
                .font(.system(size: 12))
                .foregroundColor(.white.opacity(0.6))
                .lineSpacing(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(CardBG(radius: 22, tint: 0.08))
    }
}

struct DisabledCard: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.system(size: 15, weight: .semibold))
            .foregroundColor(.white.opacity(0.35))
            .frame(maxWidth: .infinity)
            .frame(height: 48)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(Color.white.opacity(0.05))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
            )
    }
}

// MARK: - 通用小件

struct RowCard: View {
    let title: String
    let value: String

    var body: some View {
        HStack {
            Text(title)
                .font(.system(size: 13))
                .foregroundColor(.white.opacity(0.7))
            Spacer(minLength: 8)
            Text(value)
                .font(.system(size: 12))
                .foregroundColor(.white.opacity(0.45))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 14)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color.white.opacity(0.06))
        )
    }
}

struct AboutSheet: View {
    @ObservedObject var agent: AgentServer
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            Color(red: 0.035, green: 0.045, blue: 0.07).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 14) {
                Text("关于 · 软件版本")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundColor(.white)

                Text(aboutText)
                    .font(.system(size: 12))
                    .foregroundColor(.white.opacity(0.7))
                    .lineSpacing(4)

                Button {
                    dismiss()
                } label: {
                    Text("知道了")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 46)
                        .background(
                            RoundedRectangle(cornerRadius: 23, style: .continuous)
                                .fill(Color.white.opacity(0.18))
                        )
                }
                .buttonStyle(.plain)

                Spacer(minLength: 0)
            }
            .padding(20)
        }
        .presentationDetents([.medium, .large])
    }

    private var aboutText: String {
        var lines: [String] = []
        lines.append("电视助手 v" + agent.version + "（版本号 2）")
        lines.append("协议版本：ver 18")
        lines.append("型号：" + agent.modelText)
        lines.append("系统：iOS " + UIDevice.current.systemVersion)
        lines.append("本机 IP：" + agent.ipText)
        lines.append("MAC：" + agent.macText)
        lines.append("")
        lines.append("端口：8765 控制与投屏 / 8767 设备发现")
        lines.append("iOS 版：DLNA 投屏接收已接入；FTP/SFTP、SMB 客户端暂未接入")
        lines.append("包名：com.luyiyi.tvagent")
        return lines.joined(separator: "\n")
    }
}

// MARK: - 远程投屏（跨网）

struct RemoteCastPage: View {
    @ObservedObject var agent: AgentServer
    @ObservedObject var hub: RemoteCastHub
    let play: (URL) -> Void

    @State private var peer = ""
    @State private var peerToken = ""
    @State private var relay = ""
    @State private var mediaURL = ""
    @State private var tokenText = ""
    @State private var allowOn = true
    @State private var onState = false
    @State private var showScanner = false
    @State private var showQrBig = false
    @State private var scanHint = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            switchCard
            selfCard
            sendCard
            recvCard
            relayCard
            hintCard
        }
        .padding(.top, 4)
        .onAppear {
            peer = hub.peer
            peerToken = hub.peerToken
            relay = hub.relay
            tokenText = hub.token
            allowOn = hub.allowReceive
            onState = hub.enabled
        }
        .fullScreenCover(isPresented: $showScanner) {
            QrScanView(onResult: { text in
                showScanner = false
                applyScan(text)
            }, onClose: {
                showScanner = false
            })
            .ignoresSafeArea()
        }
        .sheet(isPresented: $showQrBig) {
            ZStack {
                Color.black.ignoresSafeArea()
                VStack(spacing: 14) {
                    if let img = QrImage.make(hub.qrPayload(port: agent.httpPort), size: 900) {
                        Image(uiImage: img)
                            .interpolation(.none)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: 320, maxHeight: 320)
                    }
                    Text(hub.dialText(port: agent.httpPort))
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(.white.opacity(0.8))
                        .textSelection(.enabled)
                    Text("让对方用「扫一扫」扫这张")
                        .font(.system(size: 11))
                        .foregroundColor(.white.opacity(0.5))
                    Button {
                        showQrBig = false
                    } label: {
                        Text("关闭")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 30)
                            .padding(.vertical, 10)
                            .background(Capsule().fill(Color.white.opacity(0.16)))
                    }
                    .buttonStyle(.plain)
                }
                .padding(20)
            }
            .presentationDetents([.medium])
        }
    }

    private var header: some View {
        HStack {
            Text("远程投屏 · 跨网")
                .font(.system(size: 18, weight: .bold))
                .foregroundColor(.white)
            Spacer(minLength: 0)
            Button {
                showScanner = true
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "qrcode.viewfinder")
                        .font(.system(size: 12, weight: .semibold))
                    Text("扫一扫")
                        .font(.system(size: 12, weight: .semibold))
                }
                .foregroundColor(.white)
                .padding(.horizontal, 13)
                .padding(.vertical, 7)
                .background(Capsule().fill(Color.white.opacity(0.18)))
            }
            .buttonStyle(.plain)
        }
    }

    private func applyScan(_ text: String) {
        guard let p = RemoteCastHub.parseScan(text) else {
            scanHint = "这不是投屏码，再扫一次"
            return
        }
        peer = p.addr
        peerToken = p.token
        hub.peer = p.addr
        hub.peerToken = p.token
        if !hub.enabled {
            hub.enabled = true
            onState = true
        }
        scanHint = "扫到了：" + p.addr + (p.token.isEmpty ? "" : "  令牌 " + p.token) + "，点「发出去」"
    }

    // 总开关
    private var switchCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(isOn: Binding(
                get: { onState },
                set: { v in onState = v; hub.enabled = v }
            )) {
                Text("远程投屏开关")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(.white)
            }
            Text("默认关闭。开了这一页才可用：外面的设备能凭地址+令牌投进来，这台的画面也能发出去。关着时对外接口一律拒绝，本机原有的局域网投屏照常。")
                .font(.system(size: 11))
                .foregroundColor(.white.opacity(0.5))
                .lineSpacing(2)
            Text(onState ? "已开启 · 可收可发" : "未开启 · 只做本地投屏")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(onState ? Color(red: 0.62, green: 0.88, blue: 0.7) : Color(red: 1.0, green: 0.7, blue: 0.7))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard()
    }

    // 我的连我地址
    private var selfCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("把这行给对方")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(.white)
                Spacer(minLength: 0)
                Button {
                    UIPasteboard.general.string = hub.dialText(port: agent.httpPort)
                    tokenText = hub.token
                } label: {
                    Text("复制")
                        .font(.system(size: 11))
                        .foregroundColor(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Color.white.opacity(0.18)))
                }
                .buttonStyle(.plain)
                Button {
                    tokenText = hub.newToken()
                } label: {
                    Text("换令牌")
                        .font(.system(size: 11))
                        .foregroundColor(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Color.white.opacity(0.14)))
                }
                .buttonStyle(.plain)
            }

            Text(v6Line)
                .font(.system(size: 12, design: .monospaced))
                .foregroundColor(!onState ? .white.opacity(0.35)
                                 : (hubV6 == nil ? Color(red: 1.0, green: 0.7, blue: 0.7) : Color(red: 0.82, green: 0.9, blue: 1.0)))
            Text(v4Line)
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(.white.opacity(0.6))
            Text("令牌   " + tokenText + "     对方填：" + hub.dialText(port: agent.httpPort))
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(.white.opacity(0.6))
                .textSelection(.enabled)

            if onState, let img = QrImage.make(hub.qrPayload(port: agent.httpPort), size: 480) {
                Image(uiImage: img)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 180, height: 180)
                    .onTapGesture { showQrBig = true }
                Text("对方点「扫一扫」直接扫这张，不用打字；点二维码可放大")
                    .font(.system(size: 10))
                    .foregroundColor(.white.opacity(0.45))
            } else if !onState {
                Text("开关打开后这里会出现二维码")
                    .font(.system(size: 10))
                    .foregroundColor(.white.opacity(0.35))
            }

            Text(agent.running ? "服务在跑，外部能连进来" : "服务已停止，先回首页打开服务")
                .font(.system(size: 11))
                .foregroundColor(.white.opacity(0.45))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard()
    }

    private var hubV6: String? { RemoteCastHub.localV6() }

    private var v6Line: String {
        if let v6 = hubV6 { return "IPv6   [" + v6 + "]:" + String(agent.httpPort) }
        return "IPv6   没有公网 IPv6（运营商没给，或 Wi-Fi 没开 IPv6）"
    }

    private var v4Line: String {
        let v4 = RemoteCastHub.localV4() ?? "没拿到 IPv4"
        let tail = RemoteCastHub.isLan(v4) ? "（内网，跨网要做端口映射）" : ""
        return "IPv4   " + v4 + ":" + String(agent.httpPort) + tail
    }

    // 发出去
    private var sendCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("把这台的画面发过去")
                .font(.system(size: 15, weight: .bold))
                .foregroundColor(.white)
            Text("填对方的连我地址和令牌，IPv6 写成 [2408:xxxx::1]:8765，可以填多行。")
                .font(.system(size: 11))
                .foregroundColor(.white.opacity(0.5))

            field("对方地址，例如 [2408:8200::1]:8765", $peer)
            field("对方令牌", $peerToken)
            field("要发的视频地址（http/https，可以先在本机播一下）", $mediaURL)

            if !scanHint.isEmpty {
                Text(scanHint)
                    .font(.system(size: 11))
                    .foregroundColor(Color(red: 0.62, green: 0.88, blue: 0.7))
            }

            HStack(spacing: 10) {
                Button {
                    hub.peer = peer
                    hub.peerToken = peerToken
                    let playing = mediaURL.trimmingCharacters(in: .whitespacesAndNewlines)
                    hub.send(port: agent.httpPort,
                             currentURL: playing.isEmpty ? nil : playing,
                             currentTitle: "")
                } label: {
                    Text(hub.sending ? "正在试…" : "发出去")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 40)
                        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color.white.opacity(0.18)))
                }
                .buttonStyle(.plain)

                Button {
                    let s = mediaURL.trimmingCharacters(in: .whitespacesAndNewlines)
                    if let u = URL(string: s) { play(u) }
                } label: {
                    Text("本机先播")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(width: 100)
                        .frame(height: 40)
                        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color.white.opacity(0.10)))
                }
                .buttonStyle(.plain)
            }

            if !hub.lastResult.isEmpty {
                Text(hub.lastResult)
                    .font(.system(size: 12))
                    .foregroundColor(hub.lastResult.hasPrefix("已") ? Color(red: 0.62, green: 0.88, blue: 0.7) : Color(red: 1.0, green: 0.7, blue: 0.7))
            }

            if !hub.attempts.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(hub.attempts.enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundColor(line.contains("✓") ? Color(red: 0.62, green: 0.88, blue: 0.7)
                                             : line.contains("✗") ? Color(red: 1.0, green: 0.7, blue: 0.7)
                                             : .white.opacity(0.5))
                    }
                }
            }

            Text("全部通道都不通时，把「拉流兜底」里的链接发给对方，他自己点开也能看：\n" + hub.pullLink(port: agent.httpPort, url: mediaURL))
                .font(.system(size: 10, design: .monospaced))
                .foregroundColor(.white.opacity(0.42))
                .lineSpacing(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard()
    }

    // 接收
    private var recvCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(isOn: Binding(
                get: { allowOn },
                set: { v in allowOn = v; hub.allowReceive = v }
            )) {
                Text("接收别人的投屏")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(.white)
            }
            Text("关掉之后，就算别人知道令牌也投不进来。收到就自动用系统播放器放。")
                .font(.system(size: 11))
                .foregroundColor(.white.opacity(0.5))
            if let inc = hub.incomingURL {
                Text("刚收到：" + inc)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.white.opacity(0.45))
                    .lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard()
    }

    private var relayCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("中继服务器（可选）")
                .font(.system(size: 15, weight: .bold))
                .foregroundColor(.white)
            Text("两边都没有公网地址时用：填一台你能访问的服务器，它会收到 /relay/push 的 JSON 再转给对方。不填就用不到这条通道，其它照常。")
                .font(.system(size: 11))
                .foregroundColor(.white.opacity(0.5))
                .lineSpacing(2)
            field("例如 relay.abc.com:9000", $relay)
            Button {
                hub.relay = relay
            } label: {
                Text("保存中继地址")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 38)
                    .background(RoundedRectangle(cornerRadius: 19, style: .continuous).fill(Color.white.opacity(0.12)))
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard()
    }

    private var hintCard: some View {
        Text("跨网投屏怎么用：\n1. 两台都开「电视助手」，各自在这一页看自己的连我地址和令牌。\n2. 把要看的视频在本机播起来，再把这台的地址+令牌填到对方那台的「发给谁」。\n3. 对方点「发出去」，通道会自动切换，哪条通就用哪条。\n公网 IPv6 最省事；IPv4 要两端都有公网 IP 或在路由器上把 8765 映射出去。")
            .font(.system(size: 11))
            .foregroundColor(.white.opacity(0.52))
            .lineSpacing(3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassCard()
    }

    private func field(_ hint: String, _ text: Binding<String>) -> some View {
        TextField(hint, text: text)
            .textFieldStyle(.plain)
            .font(.system(size: 13))
            .foregroundColor(.white)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.08)))
    }
}

struct CastPlayerSheet: View {
    let item: PlayItem
    @Environment(\.dismiss) private var dismiss
    @State private var player = AVPlayer()

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 0) {
                HStack {
                    Text(item.title.isEmpty ? "投屏播放" : item.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(.white)
                            .frame(width: 34, height: 34)
                            .background(Circle().fill(Color.white.opacity(0.14)))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)

                VideoPlayer(player: player)
                    .ignoresSafeArea(edges: .bottom)
            }
        }
        .onAppear {
            player.replaceCurrentItem(with: AVPlayerItem(url: item.url))
            player.play()
        }
        .onDisappear {
            player.pause()
        }
    }
}

// MARK: - 样式

struct GlassBackground: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(Color.white.opacity(0.08))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
            )
    }
}

extension View {
    func glassCard() -> some View {
        modifier(GlassBackground())
    }
}
