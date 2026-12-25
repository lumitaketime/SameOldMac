import AppKit
import Metal

enum TurnPhase {
    case idle
    /// 使用者正在拖曳或滑動
    case tracking
    /// 放開後，彈簧往「翻過去」或「彈回」移動
    case settling
    /// 點擊或按鍵觸發的自動翻頁
    case auto
}

/// 翻頁的狀態機與動畫。仿真翻頁用 Metal 畫在書頁上面（ReaderView+Curl.swift）；滑動與淡入直接移動書頁。
extension ReaderView {
    /// 設定的翻頁方式，加上系統「減少動態效果」與顯示卡的限制
    var effectiveStyle: PageTurnStyle {
        let style = readerAppearance.turnStyle
        if style == .none { return .none }
        if !Self.ignoresReduceMotion, NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { return .fade }
        if style == .curl, curlOverlay == nil { return .slide }
        return style
    }

    func slot(for dir: TurnDirection) -> PageSlot { dir == .next ? next : previous }

    // MARK: - 自動翻頁（點擊、按鍵）

    public func turn(_ dir: TurnDirection) {
        endZoom()
        endPose()
        switch phase {
        case .tracking:
            return
        case .auto, .settling:
            // 連續快速翻頁：這一次直接做完，接著播下一次
            if queuedTurns.count < 2 { queuedTurns.append(dir) }
            finishTurnImmediately()
        case .idle:
            if waitingForSlot {
                if queuedTurns.count < 2 { queuedTurns.append(dir) }
                return
            }
            startAutoTurn(dir, duration: turnSettings.autoTurnDuration)
        }
    }

    func startAutoTurn(_ dir: TurnDirection, duration: Double, triedTextures: Bool = false) {
        guard current.isReady else { return }
        let target = slot(for: dir)
        if target.isEmptyEnd { queuedTurns.removeAll(); return }
        let style = effectiveStyle
        let needsTextures = style == .curl && !triedTextures && !curlReady(dir)
        if !target.isReady || needsTextures {
            // 下一頁還在排版，或書頁圖還沒拍好：等好了再翻
            waitingForSlot = true
            Task { @MainActor [weak self] in
                var ok = await target.waitReady(timeout: 3)
                if ok, style == .curl, let self {
                    let from = self.current
                    _ = await self.captureTextures(from)?.value
                    _ = await self.captureTextures(target)?.value
                    ok = target.isReady && from === self.current
                }
                guard let self else { return }
                self.waitingForSlot = false
                if ok, self.phase == .idle, target === self.slot(for: dir) {
                    self.startAutoTurn(dir, duration: duration, triedTextures: true)
                } else {
                    self.queuedTurns.removeAll()
                }
            }
            return
        }
        if style == .none {
            rotate(dir)
            runQueuedTurn()
            return
        }
        beginTurn(dir, boundary: false, grabY: geometry.pageRects[0].minY + geometry.pageSize.height * 0.9)
        phase = .auto
        autoStart = CACurrentMediaTime()
        autoDuration = max(0.05, duration)
        startDisplayLink()
    }

    /// grabY 是畫面上的高度
    func beginTurn(_ dir: TurnDirection, boundary: Bool, grabY: CGFloat) {
        turnDirection = dir
        boundaryTurn = boundary
        progress = 0
        velocity = 0
        samples.removeAll()
        fingerSamples.removeAll()
        curl = nil
        activeStyle = effectiveStyle
        if activeStyle == .curl {
            if curlReady(dir) {
                curl = CurlTurn(width: Double(geometry.pageSize.width), height: Double(geometry.pageSize.height),
                                grabY: Double(grabY - geometry.pageRects[0].minY), forward: dir == .next)
            } else {
                activeStyle = .slide
            }
        }
        let target = slot(for: dir)
        orderSlots(target: target)
        target.alphaValue = boundary ? 0 : 1
        let pages = current.pages
        Task { @MainActor in
            for p in pages { await p.clearSelection() }
        }
    }

    /// 動畫做到一半又要翻頁：這一次直接做完
    func finishTurnImmediately() {
        switch phase {
        case .idle:
            return
        case .auto:
            completeTurn(commit: !boundaryTurn, runQueue: false)
        case .settling:
            completeTurn(commit: settleTarget >= 1 && !boundaryTurn, runQueue: false)
        case .tracking:
            completeTurn(commit: false, runQueue: false)
        }
    }

    func completeTurn(commit: Bool, runQueue: Bool = true) {
        stopDisplayLink()
        phase = .idle
        isPosing = false
        progress = 0
        curl = nil
        if commit {
            rotate(turnDirection)
        } else {
            resetSlotFrames()
            orderSlots()
        }
        // 書頁已經換好（同一個畫面更新裡生效），畫布才拿掉，不會閃
        curlOverlay?.hide()
        if needsRecapture {
            needsRecapture = false
            for slot in [current, next, previous] { recapture(slot) }
        }
        if runQueue {
            runQueuedTurn()
        } else if !queuedTurns.isEmpty {
            DispatchQueue.main.async { [weak self] in self?.runQueuedTurn() }
        }
    }

    func runQueuedTurn() {
        guard phase == .idle, !waitingForSlot, !queuedTurns.isEmpty else { return }
        let dir = queuedTurns.removeFirst()
        startAutoTurn(dir, duration: turnSettings.rapidTurnDuration)
    }

    // MARK: - 跟手翻頁（觸控板、滑鼠拖曳）

    /// 開始跟手；回傳 false 表示現在不能翻（例如下一頁還沒排好）
    func trackingBegan(_ dir: TurnDirection, grabY: CGFloat) -> Bool {
        queuedTurns.removeAll()
        if phase != .idle { finishTurnImmediately() }
        guard current.isReady, !waitingForSlot else { return false }
        if effectiveStyle == .none {
            turn(dir)
            return false
        }
        let target = slot(for: dir)
        if !target.isReady && !target.isEmptyEnd { return false }
        if target.isEmptyEnd, effectiveStyle == .curl, !canLiftBoundary(dir) { return false }
        beginTurn(dir, boundary: target.isEmptyEnd, grabY: grabY)
        phase = .tracking
        return true
    }

    /// 手指從開始的地方移動了多少點（畫面座標）
    func trackingMoved(dx: CGFloat, dy: CGFloat) {
        guard phase == .tracking else { return }
        let limit = boundaryTurn ? turnSettings.boundaryLift : 1
        let outward = Double(spineOnLeft ? dx : -dx)   // 往離開書脊的方向是正
        let now = CACurrentMediaTime()
        if curl != nil {
            curl?.drag(by: SIMD2(outward, Double(dy)), limit: limit)
            fingerSamples.append((now, curl?.finger ?? .zero))
            fingerSamples.removeAll { now - $0.t > 0.1 }
        } else {
            let w = max(Double(bounds.width), 1)
            progress = min(max((turnDirection == .next ? -outward : outward) / w, 0), limit)
            samples.append((now, progress))
            samples.removeAll { now - $0.t > 0.1 }
        }
        render()
    }

    /// 放開：翻過一半或快速甩動就翻過去，否則彈回
    func trackingEnded() {
        guard phase == .tracking else { return }
        let now = CACurrentMediaTime()
        let speed: Double, done: Double
        if let c = curl {
            var v = SIMD2<Double>(0, 0)
            if let a = fingerSamples.first, let b = fingerSamples.last, b.t - a.t > 0.008, now - b.t < 0.12 {
                v = (b.f - a.f) / (b.t - a.t)
            }
            curl?.velocity = v
            speed = c.speed(v)
            done = c.progress
        } else {
            var v = 0.0
            if let a = samples.first, let b = samples.last, b.t - a.t > 0.008, now - b.t < 0.12 {
                v = (b.p - a.p) / (b.t - a.t)
            }
            velocity = v
            speed = v * Double(bounds.width)
            done = progress
        }
        let flick = turnSettings.flickVelocity
        let commit = !boundaryTurn && speed > -flick && (done > turnSettings.commitProgress || speed > flick)
        settleTarget = commit ? 1 : 0
        phase = .settling
        startDisplayLink()
    }

    // MARK: - 畫面

    func render() {
        if curl != nil {
            renderCurl()
            return
        }
        let w = bounds.width
        let p = CGFloat(progress)
        let target = slot(for: turnDirection)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if activeStyle == .fade {
            current.frame.origin.x = 0
            target.frame.origin.x = 0
            current.alphaValue = boundaryTurn ? 1 : 1 - p
        } else {
            // 下一頁：目前這頁往書脊那一側滑走
            let sign: CGFloat = (turnDirection == .next) == spineOnLeft ? -1 : 1
            current.frame.origin.x = sign * p * w
            target.frame.origin.x = sign * p * w - sign * w
        }
        CATransaction.commit()
    }

    // MARK: - 每一格

    func startDisplayLink() {
        lastFrameTime = CACurrentMediaTime()
        if turnLink == nil {
            let link = self.displayLink(target: self, selector: #selector(stepFrame(_:)))
            link.add(to: .main, forMode: .common)
            turnLink = link
        }
        turnLink?.isPaused = false
    }

    func stopDisplayLink() {
        turnLink?.isPaused = true
    }

    @objc func stepFrame(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        let dt = min(0.05, max(0.001, now - lastFrameTime))
        lastFrameTime = now
        switch phase {
        case .auto:
            let t = (now - autoStart) / autoDuration
            if t >= 1 { completeTurn(commit: true); return }
            progress = TurnMotion.easeInOut(t)
            curl?.autoStep(progress, lift: turnSettings.autoTurnLift)
            render()
        case .settling:
            let done: Bool
            if curl != nil {
                done = curl?.springStep(toGoal: settleTarget >= 1, response: turnSettings.springResponse, dt: dt) ?? true
            } else {
                let w = max(Double(bounds.width), 1)
                var pos = progress, vel = velocity
                done = TurnMotion.springStep(position: &pos, velocity: &vel, target: settleTarget,
                                             response: turnSettings.springResponse, dt: dt,
                                             restDistance: 0.5 / w, restSpeed: 5 / w)
                progress = pos
                velocity = vel
            }
            if done { completeTurn(commit: settleTarget >= 1 && !boundaryTurn) } else { render() }
        default:
            stopDisplayLink()
        }
    }
}
