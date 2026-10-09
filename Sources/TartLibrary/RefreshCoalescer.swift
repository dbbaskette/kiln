import Foundation

/// Runs one refresh pass at a time. A request that arrives while a pass is in
/// flight is not dropped: it schedules exactly one more pass, so the last pass
/// always starts after the last request.
@MainActor
final class RefreshCoalescer {
    typealias Pass = (_ finished: @escaping () -> Void) -> Void

    private let pass: Pass
    private var running = false
    private var pending = false

    var isIdle: Bool { !running }

    init(pass: @escaping Pass) { self.pass = pass }

    func request() {
        guard !running else { pending = true; return }
        running = true
        pass { [weak self] in self?.finished() }
    }

    private func finished() {
        running = false
        guard pending else { return }
        pending = false
        request()
    }
}
