import AppKit

/// 觸控板兩指滑動的狀態
struct TrackpadGesture {
    var active = false
    var decided = false
    var tracking = false
    var direction: TurnDirection = .next
    var dx: CGFloat = 0
    var dy: CGFloat = 0
    var grabY: CGFloat = 0
}

/// 在頁緣按住拖曳的狀態
struct EdgeDrag {
    var start: CGPoint = .zero
    var dragging = false
    var tracking = false
    var rightZone = false
    var direction: TurnDirection = .next
}

/// 蓋在書頁上的透明層。PDF 的書頁是圖，整頁都可以按住拖曳。EPUB 只有頁緣（靠外側 20% 頁寬、文字以外的留白）接收滑鼠，其他位置交給書頁（選字、點連結）。
/// 在頁緣的文字上點一下一樣會翻頁（書頁回報點擊，見 pageView(_:didTapAt:)）。
@MainActor
final class EdgeOverlayView: NSView {
    weak var reader: ReaderView?

    override var isFlipped: Bool { true }

    var zoneWidth: CGFloat {
        guard let r = reader else { return 0 }
        return r.geometry.pageSize.width * CGFloat(r.turnSettings.edgeHotZone)
    }

    func isInHotZone(_ p: CGPoint) -> Bool {
        let z = zoneWidth
        guard z > 0, let r = reader?.geometry.pageRects, let left = r.first?.minX, let right = r.last?.maxX else { return false }
        return p.x < left + z || p.x > right - z
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let p = convert(point, from: superview)
        guard bounds.contains(p), let reader, reader.book != nil else { return nil }
        if reader.images != nil { return self }
        guard isInHotZone(p), !reader.isOverText(p) else { return nil }
        return self
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        reader?.edgeMouseDown(convert(event.locationInWindow, from: nil))
    }

    override func mouseDragged(with event: NSEvent) {
        reader?.edgeMouseDragged(convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        reader?.edgeMouseUp(convert(event.locationInWindow, from: nil), clicks: event.clickCount)
    }
}

extension ReaderView {
    // MARK: - 監聽事件

    func installMonitors() {
        removeMonitors()
        if let m = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel, handler: { [weak self] e in
            let consumed = MainActor.assumeIsolated { () -> Bool in
                guard let self else { return false }
                return self.handleScroll(e) == nil
            }
            return consumed ? nil : e
        }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] e in
            let consumed = MainActor.assumeIsolated { () -> Bool in
                guard let self else { return false }
                return self.handleKey(e) == nil
            }
            return consumed ? nil : e
        }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged], handler: { [weak self] e in
            MainActor.assumeIsolated { self?.handleMouseMoved(e) }
            return e
        }) { monitors.append(m) }
    }

    func removeMonitors() {
        for m in monitors { NSEvent.removeMonitor(m) }
        monitors.removeAll()
    }

    // MARK: - 鍵盤

    func handleKey(_ e: NSEvent) -> NSEvent? {
        guard keyboardEnabled, capturesKeys, let window, e.window === window, book != nil else { return e }
        // 正在輸入文字時不攔
        if window.firstResponder is NSText { return e }
        let mods = e.modifierFlags.intersection([.command, .option, .control])
        if mods == [.command] {
            // ⌘＋／⌘－（美式鍵盤的 ⌘= 也算放大）：EPUB 改字級，PDF 放大書頁
            switch e.charactersIgnoringModifiers {
            case "=" where canZoom, "+" where canZoom:
                zoom(by: 1.3)
                return nil
            case "-" where canZoom, "_" where canZoom:
                zoom(by: 1 / 1.3)
                return nil
            case "0" where canZoom:
                endZoom()
                return nil
            case "=", "+":
                delegate?.readerView(self, changeFontSizeBy: 1)
                return nil
            case "-", "_":
                delegate?.readerView(self, changeFontSizeBy: -1)
                return nil
            default:
                return e
            }
        }
        if !mods.isEmpty { return e }
        let forwardOnRight = spineOnLeft
        switch e.keyCode {
        case 53 where isZoomed: endZoom()                             // Esc
        case 123: turn(forwardOnRight ? .previous : .next)            // ←
        case 124: turn(forwardOnRight ? .next : .previous)            // →
        case 125, 121: turn(.next)                                    // ↓、Page Down
        case 126, 116: turn(.previous)                                // ↑、Page Up
        case 49: turn(e.modifierFlags.contains(.shift) ? .previous : .next)  // 空白鍵
        default: return e
        }
        return nil
    }

    // MARK: - 觸控板與滑鼠滾輪

    func handleScroll(_ e: NSEvent) -> NSEvent? {
        // 目錄打開時（keyboardEnabled 關掉），捲動交給目錄
        guard keyboardEnabled, let window, e.window === window, book != nil else { return e }
        let p = convert(e.locationInWindow, from: nil)
        guard bounds.contains(p) else { return e }

        // 放大時：捲動是移動書頁
        if let zoomView {
            let k: CGFloat = e.hasPreciseScrollingDeltas ? 1 : 12
            zoomView.pan(dx: e.scrollingDeltaX * k, dy: e.scrollingDeltaY * k)
            return nil
        }

        // 手指離開後的慣性捲動一律不理會
        if !e.momentumPhase.isEmpty { return gesture.tracking || gesture.active ? nil : e }

        // 一般滑鼠的滾輪（沒有手勢階段）：一格翻一頁
        if e.phase.isEmpty {
            guard !e.hasPreciseScrollingDeltas else { return e }
            let delta = abs(e.scrollingDeltaY) >= abs(e.scrollingDeltaX) ? e.scrollingDeltaY : -e.scrollingDeltaX
            wheelAccumulator += delta
            let now = CACurrentMediaTime()
            if abs(wheelAccumulator) >= 1, now - lastWheelTurn > 0.18 {
                turn(wheelAccumulator < 0 ? .next : .previous)
                lastWheelTurn = now
                wheelAccumulator = 0
            }
            return nil
        }

        if e.phase.contains(.mayBegin) {
            gesture = TrackpadGesture()
            gesture.active = true
            return e
        }
        if e.phase.contains(.began) {
            gesture = TrackpadGesture()
            gesture.active = true
        }

        // 換算成手指實際移動的方向，「自然捲動」開或關手感都一樣
        let fx = e.isDirectionInvertedFromDevice ? e.scrollingDeltaX : -e.scrollingDeltaX
        let fy = e.isDirectionInvertedFromDevice ? e.scrollingDeltaY : -e.scrollingDeltaY

        if e.phase.contains(.began) || e.phase.contains(.changed) {
            if !gesture.decided {
                gesture.dx += fx
                gesture.dy += fy
                if abs(gesture.dx) + abs(gesture.dy) < 4 { return nil }
                gesture.decided = true
                if abs(gesture.dx) > abs(gesture.dy) {
                    // 手指往書脊那一側移動是下一頁
                    let dir: TurnDirection = (gesture.dx < 0) == spineOnLeft ? .next : .previous
                    gesture.direction = dir
                    gesture.grabY = min(max(p.y, bounds.height * 0.1), bounds.height * 0.9)
                    gesture.tracking = trackingBegan(dir, grabY: gesture.grabY)
                    if gesture.tracking { trackTrackpad() }
                    return nil
                }
                return e
            }
            if gesture.tracking {
                gesture.dx += fx
                trackTrackpad()
                return nil
            }
            return gesture.decided && abs(gesture.dx) > abs(gesture.dy) ? nil : e
        }

        if e.phase.contains(.ended) || e.phase.contains(.cancelled) {
            let wasTracking = gesture.tracking
            gesture.tracking = false
            gesture.active = false
            if wasTracking {
                trackingEnded()
                return nil
            }
        }
        return e
    }

    /// 觸控板只看左右；離中線越遠，紙角抬得越高，紙會斜著捲
    private func trackTrackpad() {
        let half = max(bounds.height / 2, 1)
        let k = Double((gesture.grabY - half) / half)
        let q = min(max(curl?.progress ?? 0, 0), 1)
        let lift = -k * turnSettings.autoTurnLift * Double(bounds.height) * sin(.pi * q)
        trackingMoved(dx: gesture.dx, dy: CGFloat(lift))
    }

    // MARK: - 頁緣點擊與拖曳

    func edgeMouseDown(_ p: CGPoint) {
        drag = EdgeDrag()
        drag.start = p
        drag.rightZone = p.x > bounds.midX
        // 點右緣：由左往右的書是下一頁
        drag.direction = drag.rightZone == spineOnLeft ? .next : .previous
    }

    func edgeMouseDragged(_ p: CGPoint) {
        let dx = p.x - drag.start.x, dy = p.y - drag.start.y
        if !drag.dragging {
            if images != nil {
                // 整頁都能拖：看往哪一邊拖決定翻的方向
                guard abs(dx) >= CGFloat(turnSettings.clickSlop) else { return }
                drag.direction = (dx < 0) == spineOnLeft ? .next : .previous
            } else {
                guard hypot(dx, dy) >= CGFloat(turnSettings.clickSlop) else { return }
            }
            drag.dragging = true
            // 靠近上下角就當成抓住頁角，紙會斜著捲
            let page = geometry.pageRects[0]
            var y = drag.start.y
            if y > page.minY + page.height * 0.85 { y = page.maxY } else if y < page.minY + page.height * 0.15 { y = page.minY }
            drag.tracking = trackingBegan(drag.direction, grabY: y)
        }
        guard drag.tracking else { return }
        trackingMoved(dx: dx, dy: dy)
    }

    func edgeMouseUp(_ p: CGPoint, clicks: Int) {
        if !drag.dragging {
            if CACurrentMediaTime() > ignoreTapsUntil {
                if edgeOverlay.isInHotZone(p) {
                    turn(drag.direction)
                } else if clicks == 2, canZoom {
                    zoom(to: 2, around: p)
                } else {
                    delegate?.readerViewDidTapCenter(self)
                }
            }
        } else if drag.tracking {
            trackingEnded()
        }
        drag = EdgeDrag()
    }

    /// 書頁回報的點擊剛好落在頁緣（例如點在連結旁邊）
    func edgeClick(at p: CGPoint) {
        let right = p.x > bounds.midX
        turn(right == spineOnLeft ? .next : .previous)
    }

    // MARK: - 滑鼠移動（顯示工具列）

    func handleMouseMoved(_ e: NSEvent) {
        guard let window, e.window === window else { return }
        delegate?.readerView(self, pointerMovedTo: convert(e.locationInWindow, from: nil))
    }
}
