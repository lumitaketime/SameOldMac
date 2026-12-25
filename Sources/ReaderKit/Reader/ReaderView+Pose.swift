import AppKit

/// 設定 → 翻頁：調整紙張和陰影時，停在翻到一半的樣子給人看
extension ReaderView {
    /// 停在翻到 p（0～1）的樣子；書頁還沒準備好時等一下再擺
    public func pose(at p: Double) {
        let waiting = wantedPose != nil && !isPosing
        wantedPose = p
        if waiting { return }
        if placePose() { return }
        Task { @MainActor [weak self] in
            for _ in 0 ..< 60 {
                guard let self, self.wantedPose != nil else { return }
                if self.placePose() { return }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            self?.wantedPose = nil
        }
    }

    /// 放回去，回到平放的書頁
    public func endPose() {
        wantedPose = nil
        if isPosing { completeTurn(commit: false, runQueue: false) }
    }

    public var isInPose: Bool { isPosing }

    private func placePose() -> Bool {
        guard let p = wantedPose, effectiveStyle == .curl else { return false }
        if !isPosing {
            guard phase == .idle, !waitingForSlot, current.isReady else { return false }
            let target = slot(for: .next)
            guard target.isReady else { return false }
            guard curlReady(.next) else {
                captureTextures(current)
                captureTextures(target)
                return false
            }
            beginTurn(.next, boundary: false, grabY: geometry.pageRects[0].minY + geometry.pageSize.height * 0.9)
            guard curl != nil else { completeTurn(commit: false, runQueue: false); return false }
            phase = .tracking
            isPosing = true
        }
        curl?.autoStep(p, lift: turnSettings.autoTurnLift)
        render()
        return true
    }

    /// 參數變了：停著的樣子跟著變
    func refreshPose() {
        if isPosing { _ = placePose() }
    }
}
