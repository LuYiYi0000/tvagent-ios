import SwiftUI

struct TVControlPage: View {
    @ObservedObject var control: TVControl
    @State private var codeInput = ""
    @State private var textInput = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            statusCard
            if control.selected == nil {
                deviceListCard
            } else {
                if control.needPair {
                    pairCard
                }
                if control.connected {
                    padCard
                    textCard
                }
            }
            logCard
        }
        .padding(.top, 4)
        .onAppear {
            if control.devices.isEmpty {
                control.scan()
            }
        }
    }

    // MARK: - 状态

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(control.selected == nil ? "未选择电视" : control.selected!.host)
                    .font(.system(size: 17, weight: .bold))
                    .foregroundColor(.white)
                Spacer(minLength: 0)
                Text(control.connected ? "已连接" : (control.busy ? "连接中" : "未连接"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(control.connected ? Color(red: 0.4, green: 0.95, blue: 0.6) : .white.opacity(0.5))
            }

            if !control.tvName.isEmpty {
                Text(control.tvName)
                    .font(.system(size: 12))
                    .foregroundColor(.white.opacity(0.7))
            }

            Text(control.statusLine)
                .font(.system(size: 12))
                .foregroundColor(.white.opacity(0.6))
                .lineSpacing(2)

            if !control.volumeLine.isEmpty {
                Text("电视音量：" + control.volumeLine)
                    .font(.system(size: 11))
                    .foregroundColor(.white.opacity(0.45))
            }

            HStack(spacing: 10) {
                smallButton(title: control.scanning ? "扫描中…" : "重新扫描") {
                    control.scan()
                }
                smallButton(title: "重新连接") {
                    control.connect()
                }
                smallButton(title: "断开") {
                    control.disconnect()
                }
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(CardBG(radius: 22, tint: 0.10))
    }

    private func smallButton(title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.white.opacity(0.85))
                .padding(.horizontal, 12)
                .frame(height: 32)
                .background(Capsule().fill(Color.white.opacity(0.12)))
        }
        .buttonStyle(.plain)
    }

    // MARK: - 设备列表

    private var deviceListCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("局域网里的电视")
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(.white.opacity(0.85))

            if control.devices.isEmpty {
                Text(control.scanning ? "扫着呢，等十几秒" : "没扫到。确认手机和电视同一个 Wi-Fi，电视别休眠")
                    .font(.system(size: 12))
                    .foregroundColor(.white.opacity(0.45))
                    .lineSpacing(2)
            } else {
                ForEach(control.devices) { device in
                    deviceRow(device)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(CardBG(radius: 22, tint: 0.08))
    }

    private func deviceRow(_ device: TVDevice) -> some View {
        Button {
            control.select(device)
        } label: {
            HStack(spacing: 10) {
                Circle()
                    .fill(device.canRemote ? Color(red: 0.35, green: 0.75, blue: 0.95) : Color.white.opacity(0.25))
                    .frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 3) {
                    Text(device.host)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(.white.opacity(0.9))
                    Text("端口 " + device.portline + (device.canRemote ? " · 可直接遥控" : " · 需要先配对"))
                        .font(.system(size: 11))
                        .foregroundColor(.white.opacity(0.45))
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.white.opacity(0.3))
            }
            .padding(.vertical, 10)
            .padding(.horizontal, 12)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(0.06)))
        }
        .buttonStyle(.plain)
    }

    // MARK: - 配对

    private var pairCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("配对这台电视")
                .font(.system(size: 16, weight: .bold))
                .foregroundColor(.white)
            Text("点下面按钮后，电视屏幕上会跳出一组 6 位的配对码，看着电视把码输进来。以前用遥控器 App 配过同一台电视的话，通常不用再配，直接重连就能用。")
                .font(.system(size: 11))
                .foregroundColor(.white.opacity(0.55))
                .lineSpacing(3)

            if control.waitingCode {
                TextField("电视上的 6 位码", text: $codeInput)
                    .textFieldStyle(.plain)
                    .autocapitalization(.allCharacters)
                    .disableAutocorrection(true)
                    .font(.system(size: 20, weight: .semibold, design: .monospaced))
                    .foregroundColor(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 12)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.10)))
            }

            HStack(spacing: 10) {
                Button {
                    codeInput = ""
                    control.startPair()
                } label: {
                    Text(control.waitingCode ? "换个新码" : "开始配对")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 42)
                        .background(RoundedRectangle(cornerRadius: 21, style: .continuous).fill(Color.white.opacity(0.18)))
                }
                .buttonStyle(.plain)

                if control.waitingCode {
                    Button {
                        let code = codeInput
                        codeInput = ""
                        control.submitCode(code)
                    } label: {
                        Text("确认")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundColor(Color(red: 0.03, green: 0.06, blue: 0.09))
                            .frame(width: 88)
                            .frame(height: 42)
                            .background(RoundedRectangle(cornerRadius: 21, style: .continuous).fill(Color(red: 0.55, green: 0.85, blue: 1.0)))
                    }
                    .buttonStyle(.plain)
                }
            }

            if !control.pairingHint.isEmpty {
                Text(control.pairingHint)
                    .font(.system(size: 11))
                    .foregroundColor(Color(red: 1.0, green: 0.72, blue: 0.4))
                    .lineSpacing(2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(CardBG(radius: 22, tint: 0.08))
    }

    // MARK: - 遥控面板

    private var padCard: some View {
        VStack(spacing: 14) {
            HStack(spacing: 10) {
                padKey("电源", system: "power", key: TVKey.power)
                padKey("静音", system: "speaker.slash.fill", key: TVKey.mute)
                padKey("音量-", system: "speaker.minus.fill", key: TVKey.volumeDown)
                padKey("音量+", system: "speaker.plus.fill", key: TVKey.volumeUp)
            }

            dpad

            HStack(spacing: 10) {
                padKey("返回", system: "arrow.uturn.left", key: TVKey.back)
                padKey("主页", system: "house.fill", key: TVKey.home)
                padKey("菜单", system: "line.3.horizontal", key: TVKey.menu)
                padKey("播放", system: "playpause.fill", key: TVKey.playPause)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity)
        .background(CardBG(radius: 26, tint: 0.08))
    }

    private var dpad: some View {
        ZStack {
            Circle()
                .fill(Color.white.opacity(0.07))
                .frame(width: 210, height: 210)
                .overlay(
                    Circle().strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
                )

            VStack(spacing: 0) {
                dKey("chevron.up", key: TVKey.up)
                HStack(spacing: 0) {
                    dKey("chevron.left", key: TVKey.left)
                    Button {
                        control.send(TVKey.ok, "确定")
                    } label: {
                        Text("OK")
                            .font(.system(size: 17, weight: .bold))
                            .foregroundColor(.white)
                            .frame(width: 70, height: 70)
                            .background(Circle().fill(Color.white.opacity(0.16)))
                    }
                    .buttonStyle(.plain)
                    dKey("chevron.right", key: TVKey.right)
                }
                dKey("chevron.down", key: TVKey.down)
            }
        }
    }

    private func dKey(_ system: String, key: Int) -> some View {
        Button {
            control.send(key, system)
        } label: {
            Image(systemName: system)
                .font(.system(size: 18, weight: .semibold))
                .foregroundColor(.white.opacity(0.9))
                .frame(width: 70, height: 70)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func padKey(_ title: String, system: String, key: Int) -> some View {
        Button {
            control.send(key, title)
        } label: {
            VStack(spacing: 5) {
                Image(systemName: system)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(.white.opacity(0.9))
                Text(title)
                    .font(.system(size: 10))
                    .foregroundColor(.white.opacity(0.55))
            }
            .frame(maxWidth: .infinity)
            .frame(height: 58)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(0.09)))
        }
        .buttonStyle(.plain)
    }

    // MARK: - 文字

    private var textCard: some View {
        HStack(spacing: 10) {
            TextField("给电视发文字（搜索框里打字）", text: $textInput)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .foregroundColor(.white)
                .padding(.horizontal, 12)
                .frame(height: 42)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.09)))

            Button {
                control.sendText(textInput)
                textInput = ""
            } label: {
                Text("发送")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 68, height: 42)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.18)))
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - 日志

    private var logCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("诊断日志（也会写进「文件 → 电视助手 → 日志」）")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(.white.opacity(0.6))

            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(control.logs.suffix(60).enumerated()), id: \.offset) { item in
                        Text(item.element)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundColor(.white.opacity(0.45))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .frame(height: 120)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.white.opacity(0.04)))
    }
}
