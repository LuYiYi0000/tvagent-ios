import SwiftUI
import AVFoundation
import UIKit

// MARK: - 画面层（和投屏共用同一个 AVPlayer，只有一路声音）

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

// MARK: - 全屏播放器（界面照安卓 5.5：中间三圆键 + 底部胶囊进度 + 右下设置收倍速）

struct CastFullScreen: View {
    @ObservedObject var engine: CastEngine
    let close: () -> Void

    @State private var controlsVisible = true
    @State private var hideToken = 0
    @State private var speedPanel = false
    @State private var scrubbing = false
    @State private var scrubRatio: Double = 0
    @State private var dragHorizontal: Bool?
    @State private var dragStartRatio: Double = 0
    @State private var dragStartValue: Double = 0
    @State private var hudText: String?
    @State private var hudFade = 0
    @State private var longPressWork: DispatchWorkItem?
    @State private var boosted = false

    private let speeds: [Double] = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.ignoresSafeArea()
                PlayerLayerView(player: engine.player)
                    .ignoresSafeArea()

                gestureLayer(size: geo.size)

                if scrubbing {
                    thinBar(width: geo.size.width)
                }

                if controlsVisible {
                    chrome
                        .transition(.opacity)
                }

                if let text = hudText {
                    hud(text)
                }
            }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            speedPanel = false
            controlsVisible = true
            scheduleHide()
        }
    }

    // MARK: 手势层

    private func gestureLayer(size: CGSize) -> some View {
        Color.clear
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                togglePlay()
                flash()
            }
            .onTapGesture {
                if speedPanel {
                    speedPanel = false
                    showControls()
                } else if controlsVisible {
                    hideControls()
                } else {
                    showControls()
                }
            }
            .gesture(
                DragGesture(minimumDistance: 12)
                    .onChanged { value in handleDrag(value, size: size) }
                    .onEnded { _ in finishDrag() }
            )
            .onLongPressGesture(minimumDuration: 0.55, maximumDistance: 20, pressing: { pressing in
                handlePress(pressing)
            }, perform: {})
    }

    private func handlePress(_ pressing: Bool) {
        if pressing {
            longPressWork?.cancel()
            let work = DispatchWorkItem {
                if engine.playing {
                    engine.player.rate = 2.0
                    boosted = true
                    showHud("2 倍速")
                }
            }
            longPressWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.55, execute: work)
        } else {
            longPressWork?.cancel()
            longPressWork = nil
            if boosted {
                boosted = false
                engine.player.rate = Float(engine.speed)
            }
        }
    }

    private func handleDrag(_ value: DragGesture.Value, size: CGSize) {
        if dragHorizontal == nil {
            dragHorizontal = abs(value.translation.width) > abs(value.translation.height)
            dragStartRatio = engine.duration > 0 ? engine.position / engine.duration : 0
            dragStartValue = value.startLocation.x < size.width / 2
                ? Double(UIScreen.main.brightness)
                : engine.volumeValue
            if dragHorizontal == true {
                withAnimation(.easeOut(duration: 0.15)) {
                    controlsVisible = false
                    speedPanel = false
                }
                scrubbing = true
                scrubRatio = dragStartRatio
            }
        }

        if dragHorizontal == true {
            let ratio = min(1, max(0, dragStartRatio + Double(value.translation.width) / Double(size.width)))
            scrubRatio = ratio
            if engine.duration > 0 {
                showHud(clock(ratio * engine.duration) + " / " + clock(engine.duration))
            }
        } else {
            let delta = Double(-value.translation.height) / Double(size.height)
            let target = min(1, max(0, dragStartValue + delta))
            if value.startLocation.x < size.width / 2 {
                UIScreen.main.brightness = CGFloat(target)
                showHud("亮度 " + String(Int(target * 100)) + "%")
            } else {
                engine.setVolume(target)
                showHud("音量 " + String(Int(target * 100)) + "%")
            }
        }
    }

    private func finishDrag() {
        if dragHorizontal == true, engine.duration > 0 {
            engine.seek(to: scrubRatio * engine.duration)
        }
        dragHorizontal = nil
        scrubbing = false
        scheduleHudFade()
        showControls()
    }

    // MARK: 完整控制条

    private var chrome: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(.white)
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(Color.white.opacity(0.16)))
                }
                .buttonStyle(.plain)

                Text(engine.title.isEmpty ? "投屏播放" : engine.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.white.opacity(0.9))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 18)
            .padding(.top, 18)

            Spacer(minLength: 0)

            HStack(spacing: 34) {
                circleButton("gobackward.10") { skip(-10) }
                circleButton(engine.playing ? "pause.fill" : "play.fill", big: true) { togglePlay() }
                circleButton("goforward.10") { skip(10) }
            }

            Spacer(minLength: 0)

            HStack(alignment: .bottom, spacing: 10) {
                bottomCapsule
                settingsButton
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 22)
        }
        .background(
            LinearGradient(colors: [Color.black.opacity(0.55), .clear, .clear, Color.black.opacity(0.6)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
                .allowsHitTesting(false)
        )
        .overlay(alignment: .bottomTrailing) {
            if speedPanel {
                speedRow
                    .padding(.trailing, 16)
                    .padding(.bottom, 80)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
    }

    private var bottomCapsule: some View {
        HStack(spacing: 10) {
            Text(clock(engine.position))
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(.white.opacity(0.9))
                .frame(width: 44, alignment: .leading)

            GeometryReader { bar in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.22))
                        .frame(height: 3)
                    Capsule()
                        .fill(Color.white.opacity(0.92))
                        .frame(width: max(0, bar.size.width * ratio), height: 3)
                    Circle()
                        .fill(Color.white)
                        .frame(width: 9, height: 9)
                        .offset(x: max(0, bar.size.width * ratio - 4.5))
                }
                .frame(height: 22)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            guard engine.duration > 0 else { return }
                            let position = min(1, max(0, value.location.x / bar.size.width))
                            scrubbing = true
                            scrubRatio = position
                            hideToken += 1
                            engine.seek(to: Double(position) * engine.duration)
                        }
                        .onEnded { _ in
                            scrubbing = false
                            scheduleHide()
                        }
                )
            }
            .frame(height: 22)

            Text("-" + clock(max(0, engine.duration - engine.position)))
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(.white.opacity(0.75))
                .frame(width: 52, alignment: .trailing)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Capsule().fill(Color.white.opacity(0.14)))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
    }

    private var settingsButton: some View {
        Button {
            speedPanel.toggle()
            if speedPanel { hideToken += 1 } else { scheduleHide() }
        } label: {
            Image(systemName: "gearshape.fill")
                .font(.system(size: 17, weight: .semibold))
                .foregroundColor(.white)
                .frame(width: 46, height: 46)
                .background(Circle().fill(Color.black.opacity(0.34)))
                .overlay(Circle().strokeBorder(Color.white.opacity(0.16), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private var speedRow: some View {
        HStack(spacing: 8) {
            ForEach(speeds, id: \.self) { item in
                let active = abs(engine.speed - item) < 0.01
                Button {
                    engine.setSpeed(item)
                    scheduleHide()
                } label: {
                    Text(speedText(item))
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize()
                        .foregroundColor(active ? .black : .white.opacity(0.92))
                        .frame(width: 52, height: 30)
                        .background(
                            Capsule().fill(active ? Color.white.opacity(0.94) : Color.white.opacity(0.20))
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .fixedSize()
        .padding(8)
        .background(Capsule().fill(Color.black.opacity(0.42)))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
    }

    private func circleButton(_ symbol: String, big: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: big ? 24 : 17, weight: .semibold))
                .foregroundColor(.white)
                .frame(width: big ? 66 : 54, height: big ? 66 : 54)
                .background(Circle().fill(Color.black.opacity(big ? 0.34 : 0.28)))
                .overlay(Circle().strokeBorder(Color.white.opacity(0.18), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private func thinBar(width: CGFloat) -> some View {
        VStack {
            Spacer(minLength: 0)
            HStack(spacing: 10) {
                Text(clock(scrubRatio * engine.duration))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(.white)
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.25))
                        .frame(height: 5)
                    Capsule().fill(Color.white)
                        .frame(width: max(0, (width - 120) * CGFloat(scrubRatio)), height: 5)
                }
                Text(clock(engine.duration))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(.white.opacity(0.8))
            }
            .padding(.horizontal, 30)
            Spacer(minLength: 0)
        }
        .allowsHitTesting(false)
    }

    private func hud(_ text: String) -> some View {
        VStack {
            Spacer(minLength: 0)
            Text(text)
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundColor(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Capsule().fill(Color.black.opacity(0.55)))
                .padding(.bottom, 96)
            Spacer(minLength: 0)
        }
        .allowsHitTesting(false)
    }

    // MARK: 动作

    private var ratio: CGFloat {
        guard engine.duration > 0 else { return 0 }
        if scrubbing { return CGFloat(scrubRatio) }
        return CGFloat(min(1, max(0, engine.position / engine.duration)))
    }

    private func togglePlay() {
        if engine.playing {
            engine.pause()
        } else {
            engine.play()
            scheduleHide()
        }
    }

    private func skip(_ seconds: Double) {
        let target = min(max(0, engine.position + seconds), max(0, engine.duration))
        engine.seek(to: target)
        showHud((seconds > 0 ? "快进 " : "后退 ") + String(Int(abs(seconds))) + " 秒")
        scheduleHudFade()
        scheduleHide()
    }

    private func clock(_ seconds: Double) -> String {
        let total = Int(max(0, seconds))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    private func speedText(_ value: Double) -> String {
        if abs(value - Double(Int(value))) < 0.001 { return String(Int(value)) + "×" }
        return String(format: "%.2g×", value)
    }

    private func flash() {
        if !controlsVisible { showControls() }
    }

    // MARK: 显隐

    private func showControls() {
        withAnimation(.easeOut(duration: 0.16)) { controlsVisible = true }
        scheduleHide()
    }

    private func hideControls() {
        withAnimation(.easeOut(duration: 0.2)) {
            controlsVisible = false
            speedPanel = false
        }
    }

    private func scheduleHide() {
        hideToken += 1
        let token = hideToken
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
            guard token == hideToken else { return }
            if !scrubbing && !speedPanel {
                withAnimation(.easeOut(duration: 0.25)) { controlsVisible = false }
            }
        }
    }

    private func showHud(_ text: String) {
        hudFade += 1
        withAnimation(.easeOut(duration: 0.12)) { hudText = text }
    }

    private func scheduleHudFade() {
        let token = hudFade
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
            guard token == hudFade else { return }
            withAnimation(.easeOut(duration: 0.2)) { hudText = nil }
        }
    }
}
