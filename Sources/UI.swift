import SwiftUI

struct RootView: View {
    @StateObject private var agent = AgentServer()

    var body: some View {
        ZStack {
            Color(red: 0.035, green: 0.045, blue: 0.07).ignoresSafeArea()

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    HeaderView()
                    DeviceCard(agent: agent)
                    ServiceCard(agent: agent)
                    EventCard(agent: agent)
                }
                .padding(16)
                .padding(.bottom, 30)
            }
        }
        .preferredColorScheme(.dark)
        .onAppear { agent.start() }
    }
}

struct HeaderView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("电视助手")
                .font(.system(size: 26, weight: .bold))
                .foregroundColor(.white)
            Text("iOS 版 · 被控端")
                .font(.system(size: 12))
                .foregroundColor(.white.opacity(0.5))
        }
        .padding(.top, 8)
    }
}

struct DeviceCard: View {
    @ObservedObject var agent: AgentServer

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("这台设备")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.white.opacity(0.8))
            InfoRow(label: "名称", value: agent.deviceName)
            InfoRow(label: "类型", value: "手机")
            InfoRow(label: "型号", value: agent.modelText)
            InfoRow(label: "IP", value: agent.ipText + ":" + String(agent.httpPort))
            InfoRow(label: "MAC", value: agent.macText)
            InfoRow(label: "版本", value: "v" + agent.version)
        }
        .glassCard()
    }
}

struct ServiceCard: View {
    @ObservedObject var agent: AgentServer

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Circle()
                    .fill(agent.running ? Color(red: 0.35, green: 0.9, blue: 0.6) : Color.white.opacity(0.3))
                    .frame(width: 8, height: 8)
                Text(agent.running ? "服务运行中" : "服务已停止")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.white)
            }

            Text("HTTP " + String(agent.httpPort) + " · 发现 " + String(agent.discoverPort))
                .font(.system(size: 11))
                .foregroundColor(.white.opacity(0.5))

            Button {
                agent.toggle()
            } label: {
                Text(agent.running ? "停止服务" : "启动服务")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 46)
                    .background(
                        RoundedRectangle(cornerRadius: 23, style: .continuous)
                            .fill(Color.white.opacity(agent.running ? 0.12 : 0.22))
                    )
            }
            .buttonStyle(.plain)

            Text("iPhone 上跑着这页，手机遥控器就能在设备页搜到它")
                .font(.system(size: 11))
                .foregroundColor(.white.opacity(0.4))
        }
        .glassCard()
    }
}

struct EventCard: View {
    @ObservedObject var agent: AgentServer

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("事件日志")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.white.opacity(0.8))

            if agent.events.isEmpty {
                Text("还没有请求，等遥控器来找")
                    .font(.system(size: 12))
                    .foregroundColor(.white.opacity(0.4))
                    .padding(.vertical, 12)
            } else {
                ForEach(agent.events.suffix(20).reversed(), id: \.self) { line in
                    Text(line)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(.white.opacity(0.75))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .glassCard()
    }
}

struct InfoRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 12))
                .foregroundColor(.white.opacity(0.45))
            Spacer(minLength: 8)
            Text(value)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(.white)
                .lineLimit(1)
        }
    }
}

struct GlassBackground: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(Color.white.opacity(0.07))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
            )
    }
}

extension View {
    func glassCard() -> some View {
        modifier(GlassBackground())
    }
}
