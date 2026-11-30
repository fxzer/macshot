// 计时器到期可以早于当前抓帧完成，停滚请求必须保留到有空处理。
nonisolated struct ScrollCaptureSettlement {
    private(set) var generation = 0
    private var pending = false
    private var ready = false

    mutating func schedule() -> Int {
        generation &+= 1
        pending = true
        ready = false
        return generation
    }

    mutating func timerFired(for generation: Int) {
        guard self.generation == generation, pending else { return }
        ready = true
    }

    mutating func finishScrolling() {
        ready = pending
    }

    mutating func takeReadyFrame(isCapturing: Bool) -> Bool {
        guard ready, !isCapturing else { return false }
        cancel()
        return true
    }

    mutating func cancel() {
        generation &+= 1
        pending = false
        ready = false
    }
}
