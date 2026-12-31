import SwiftUI
import UIKit

enum AgentPage {
    case home, cast, files, settings
}

struct RootView: View {
    @StateObject private var agent = AgentServer()
    @State private var page: AgentPage = .home
    @State private var showAbout = false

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
                            CastPage(agent: agent)
                        } else if page == .files {
                            FilesPage(agent: agent)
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
        .sheet(isPresented: $showAbout) {
            AboutSheet(agent: agent)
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
            EntryCard(title: "文件与共享", sub: "HTTP 共享 · 访问电脑 SMB", accent: Color(red: 0.16, green: 0.55, blue: 0.42)) {
                go(.files)
            }
            EntryCard(title: "设置", sub: "名称 · 权限 · 服务", accent: Color(red: 0.36, green: 0.37, blue: 0.44)) {
                go(.settings)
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

    private var hero: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(agent.modelText)
                    .font(.system(size: 18, weight: .bold))
                    .foregroundColor(.white)
                Spacer(minLength: 0)
                Text("v" + agent.version + " · 端口 " + String(agent.httpPort))
                    .font(.system(size: 11))
                    .foregroundColor(.white.opacity(0.48))
            }
            .padding(.bottom, 10)

            Text(statusLines)
                .font(.system(size: 12))
                .foregroundColor(.white.opacity(0.65))
                .lineSpacing(3)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .background(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(Color.white.opacity(0.10))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
        )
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
            .background(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(Color.white.opacity(0.08))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 投屏

struct CastPage: View {
    @ObservedObject var agent: AgentServer

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 10) {
                Text("投屏接收")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundColor(.white)

                Text(agent.running ? "已广播「" + agent.deviceName + "」，等手机来投" : "服务已停止，先回首页打开服务")
                    .font(.system(size: 13))
                    .foregroundColor(.white.opacity(0.66))

                Text("DLNA 地址：http://" + agent.ipText + ":" + String(agent.httpPort) + "/dlna")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(.white.opacity(0.45))

                Text("iOS 版目前只做到「被发现 + 收发控制」，DLNA 渲染器和播放器还没接进来，这一条我单独做一版。")
                    .font(.system(size: 11))
                    .foregroundColor(.white.opacity(0.42))
                    .lineSpacing(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassCard()

            RowCard(title: "播放速度", value: "1.0× · 待接入")
            RowCard(title: "手势", value: "左侧亮度 · 右侧音量 · 横滑进度")
        }
        .padding(.top, 4)
    }
}

// MARK: - 文件与共享

struct FilesPage: View {
    @ObservedObject var agent: AgentServer

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                Text("文件共享")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundColor(.white)
                Text("浏览器打开下面的地址，就能在这台 iPhone 上存取文件：")
                    .font(.system(size: 12))
                    .foregroundColor(.white.opacity(0.6))
                Text("http://" + agent.ipText + ":" + String(agent.httpPort) + "/files")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(Color(red: 0.56, green: 0.71, blue: 1.0))
                Text("iOS 不允许 App 常驻后台开 FTP/SFTP 服务，这里用 HTTP 共享代替；SMB 客户端访问电脑共享还没接。")
                    .font(.system(size: 11))
                    .foregroundColor(.white.opacity(0.42))
                    .lineSpacing(2)
                    .padding(.top, 2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassCard()

            VStack(alignment: .leading, spacing: 8) {
                Text("本机文件")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.white.opacity(0.8))
                if documentItems.isEmpty {
                    Text("还没有文件")
                        .font(.system(size: 12))
                        .foregroundColor(.white.opacity(0.4))
                } else {
                    ForEach(documentItems, id: \.self) { name in
                        Text(name)
                            .font(.system(size: 12))
                            .foregroundColor(.white.opacity(0.75))
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassCard()
        }
        .padding(.top, 4)
    }

    private var documentItems: [String] {
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let list = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
        return list.sorted()
    }
}

// MARK: - 设置

struct SettingsPage: View {
    @ObservedObject var agent: AgentServer
    let about: () -> Void
    @State private var draftName = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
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
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color.white.opacity(0.08))
                    )
                Button {
                    agent.rename(draftName)
                } label: {
                    Text("保存名称")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 40)
                        .background(
                            RoundedRectangle(cornerRadius: 20, style: .continuous)
                                .fill(Color.white.opacity(0.18))
                        )
                }
                .buttonStyle(.plain)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassCard()

            VStack(alignment: .leading, spacing: 10) {
                Text("权限")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(.white)
                Text("需要「本地网络」权限：同一 Wi-Fi 下的遥控器才能找到并连上这台设备。第一次打开弹窗时点允许。")
                    .font(.system(size: 12))
                    .foregroundColor(.white.opacity(0.6))
                    .lineSpacing(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassCard()

            VStack(alignment: .leading, spacing: 10) {
                Text("服务")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(.white)
                Toggle(isOn: Binding(get: { agent.running }, set: { _ in agent.toggle() })) {
                    Text(agent.running ? "服务运行中" : "服务已停止")
                        .font(.system(size: 13))
                        .foregroundColor(.white.opacity(0.8))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassCard()

            HStack(spacing: 12) {
                DisabledCard(title: "重启设备")
                DisabledCard(title: "关机")
            }

            Button(action: about) {
                HStack {
                    Text("关于")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundColor(.white)
                    Spacer(minLength: 0)
                    Text("软件版本 v" + agent.version + "  ›")
                        .font(.system(size: 12))
                        .foregroundColor(.white.opacity(0.6))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 16)
                .background(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .fill(Color.white.opacity(0.08))
                )
            }
            .buttonStyle(.plain)
        }
        .padding(.top, 4)
        .onAppear { draftName = agent.deviceName }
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
        lines.append("iOS 版：DLNA 接收、FTP/SFTP、SMB 客户端暂未接入")
        lines.append("包名：com.luyiyi.tvagent")
        return lines.joined(separator: "\n")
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
