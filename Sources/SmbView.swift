import SwiftUI

struct SmbPage: View {
    @ObservedObject var agent: AgentServer
    @ObservedObject var browser: SmbBrowser
    let play: (URL, String) -> Void

    init(agent: AgentServer, play: @escaping (URL, String) -> Void) {
        _agent = ObservedObject(wrappedValue: agent)
        _browser = ObservedObject(wrappedValue: agent.smb)
        self.play = play
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            connectCard
            if browser.connected {
                browserCard
            } else {
                hintCard
            }
        }
        .padding(.top, 4)
    }

    // MARK: - 连接

    private var connectCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("访问电脑共享")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(.white)
                Spacer(minLength: 0)
                Text(browser.connected ? "已连上" : "未连接")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(browser.connected ? Color(red: 0.4, green: 0.95, blue: 0.6) : .white.opacity(0.45))
            }

            field("电脑地址", text: $browser.host, hint: "192.168.31.10")
            field("共享名", text: $browser.share, hint: "比如 Movies 或 D")
            field("用户名", text: $browser.user, hint: "电脑账户，比如 Administrator")
            secureField("密码", text: $browser.password)

            HStack(spacing: 10) {
                if browser.connected {
                    actionButton("断开") { browser.disconnect() }
                } else {
                    actionButton(browser.busy ? "连接中…" : "连接") {
                        if browser.canConnect { browser.connect() }
                    }
                }
            }

            Text(browser.state)
                .font(.system(size: 11))
                .foregroundColor(.white.opacity(0.5))
                .lineSpacing(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(CardBG(radius: 22, tint: 0.08))
    }

    private var hintCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("电脑那边要做的三件事")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.white.opacity(0.8))
            Text("1. 文件夹右键 → 属性 → 共享 → 高级共享 → 勾「共享此文件夹」\n2. 权限里给账户「完全控制」或「读取」\n3. 设置 → 网络 → 高级共享设置 → 打开网络发现和文件共享，防火墙放行 445 端口")
                .font(.system(size: 11))
                .foregroundColor(.white.opacity(0.45))
                .lineSpacing(3)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(CardBG(radius: 22, tint: 0.06))
    }

    // MARK: - 浏览

    private var browserCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Button {
                    browser.up()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.up")
                            .font(.system(size: 11, weight: .bold))
                        Text("上一级")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundColor(.white.opacity(0.85))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Capsule().fill(Color.white.opacity(0.12)))
                }
                .buttonStyle(.plain)

                Text(browser.path.isEmpty ? "共享根目录" : browser.path)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(.white.opacity(0.5))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }

            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.white.opacity(0.4))
                    TextField("搜文件名关键词", text: $browser.keyword)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13))
                        .foregroundColor(.white)
                        .submitLabel(.search)
                        .onSubmit { browser.search() }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.09)))

                Button {
                    if browser.keyword.trimmingCharacters(in: .whitespaces).isEmpty {
                        browser.clearSearch()
                    } else {
                        browser.search()
                    }
                } label: {
                    Text(browser.searching ? "搜索中" : (browser.keyword.isEmpty ? "清除" : "搜索"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(Color.white.opacity(0.16)))
                }
                .buttonStyle(.plain)
            }

            let rows = browser.keyword.isEmpty ? browser.entries : browser.hits
            if rows.isEmpty {
                Text(browser.busy ? "读取中…" : (browser.keyword.isEmpty ? "这个文件夹是空的" : "没有匹配的文件"))
                    .font(.system(size: 12))
                    .foregroundColor(.white.opacity(0.4))
                    .padding(.vertical, 6)
            } else {
                VStack(spacing: 0) {
                    ForEach(rows) { entry in
                        row(entry)
                        if entry.id != rows.last?.id {
                            Divider().background(Color.white.opacity(0.06))
                        }
                    }
                }
            }

            if !browser.keyword.isEmpty && !browser.hits.isEmpty {
                Text("点文件名直接播放；文件夹点进去再搜。")
                    .font(.system(size: 10))
                    .foregroundColor(.white.opacity(0.35))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(CardBG(radius: 22, tint: 0.08))
    }

    private func row(_ entry: SmbEntry) -> some View {
        Button {
            if entry.isDir {
                browser.clearSearch()
                browser.open(entry)
            } else if let url = browser.streamURL(entry) {
                play(url, entry.name)
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: entry.isDir ? "folder.fill" : iconName(entry.name))
                    .font(.system(size: 14))
                    .foregroundColor(entry.isDir ? Color(red: 0.45, green: 0.72, blue: 1.0) : .white.opacity(0.55))
                    .frame(width: 20)
                Text(entry.name)
                    .font(.system(size: 13))
                    .foregroundColor(.white.opacity(0.88))
                    .lineLimit(1)
                Spacer(minLength: 4)
                if !entry.isDir {
                    Text(sizeText(entry.size))
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(.white.opacity(0.35))
                }
                Image(systemName: entry.isDir ? "chevron.right" : "play.circle")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.white.opacity(0.25))
            }
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - 小组件

    private func field(_ title: String, text: Binding<String>, hint: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 11))
                .foregroundColor(.white.opacity(0.45))
            TextField(hint, text: text)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .foregroundColor(.white)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .padding(.horizontal, 10)
                .padding(.vertical, 9)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.08)))
        }
    }

    private func secureField(_ title: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 11))
                .foregroundColor(.white.opacity(0.45))
            SecureField("没密码就留空", text: text)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .foregroundColor(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 9)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.08)))
        }
    }

    private func actionButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 40)
                .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color.white.opacity(0.18)))
        }
        .buttonStyle(.plain)
    }

    private func iconName(_ name: String) -> String {
        let ext = (name as NSString).pathExtension.lowercased()
        switch ext {
        case "mp4", "mov", "mkv", "avi", "ts", "flv", "m4v": return "film"
        case "mp3", "m4a", "flac", "wav": return "music.note"
        case "jpg", "jpeg", "png", "heic": return "photo"
        default: return "doc"
        }
    }

    private func sizeText(_ size: Int64) -> String {
        if size <= 0 { return "—" }
        let mb = Double(size) / 1024.0 / 1024.0
        if mb >= 1024 { return String(format: "%.1f GB", mb / 1024.0) }
        if mb >= 1 { return String(format: "%.0f MB", mb) }
        return String(format: "%.0f KB", Double(size) / 1024.0)
    }
}
