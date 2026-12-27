import SwiftUI

/// A photo lifted by a long press and carried to a step in the dock. Points are global.
@MainActor
@Observable
final class FilesDrag {
    /// Following the finger, shrinking into the step it was put on, or flying back.
    enum Phase { case follow, into, back }

    static let dwell: Duration = .milliseconds(280)
    /// Fingers closer than this to the list's top or bottom edge scroll it.
    static let edge: CGFloat = 26

    let files: FilesModel
    let targets: StepTargets
    var reduce = false

    private(set) var id: String?
    private(set) var phase: Phase = .follow
    /// The finger, then where the ghost ends.
    private(set) var point: CGPoint = .zero
    private(set) var hover: String?
    private(set) var scroll: StepDock.Scroll?
    private(set) var dockUp = false
    /// The dock is in the view tree: from the lift until it has slid out.
    private(set) var dockMounted = false

    @ObservationIgnored private var frames: [StepDock.Zone: CGRect] = [:]
    @ObservationIgnored private var resting: Task<Void, Never>?
    @ObservationIgnored private var scrolling: Task<Void, Never>?
    @ObservationIgnored private var leaving: Task<Void, Never>?
    @ObservationIgnored private var over: StepDock.Zone?
    /// Where the finger was when a run or stage last switched: the row may slide under a still finger, so the next
    /// switch needs it to move first.
    @ObservationIgnored private var switchedAt: CGPoint?
    @ObservationIgnored private var endedAt = Date.distantPast

    init(files: FilesModel, targets: StepTargets) {
        self.files = files
        self.targets = targets
    }

    /// The release that ended a drag isn't a tap on the tile.
    var justDragged: Bool { id != nil || Date().timeIntervalSince(endedAt) < 0.45 }

    func report(_ zone: StepDock.Zone, _ frame: CGRect?) { frames[zone] = frame }

    func lift(_ file: String, at p: CGPoint) {
        guard id == nil, !targets.runs.isEmpty else { return }
        targets.reveal(files.file(file))
        leaving?.cancel()
        if !dockMounted { frames = [:] }
        over = nil
        switchedAt = nil
        hover = nil
        scroll = nil
        point = p
        phase = .follow
        animate(Motion.dock) {
            id = file
            dockMounted = true
            dockUp = true
        }
    }

    /// `file`: the tile the finger is on; a second finger on another tile changes nothing.
    func move(_ file: String, to p: CGPoint) {
        guard id == file, phase == .follow else { return }
        point = p
        let zone = hit(p)
        let step: String? = if case .step(let s) = zone { s } else { nil }
        if hover != step { hover = step }
        rest(on: zone, at: p)
        edgeScroll(p)
    }

    /// `home`: where the tile is, to fly back to.
    func end(_ file: String, released: Bool, home: CGPoint?) {
        guard id == file, phase == .follow else { return }
        resting?.cancel()
        scrolling?.cancel()
        endedAt = Date()
        if released, let run = targets.runId, let step = targets.stage?.steps.first(where: { $0.id == hover }) {
            let row = frames[.step(step.id)]
            animate(Motion.dock) {
                phase = .into
                if let row { point = CGPoint(x: row.minX + 40, y: row.midY) }
            }
            Task { await files.setStep(file, run: run, to: (step.id, step.name)) }
        } else {
            animate(Motion.flyBack) {
                phase = .back
                hover = nil
                if let home { point = home }
            }
        }
        leaving = Task {
            try? await Task.sleep(for: .milliseconds(320))
            animate(Motion.dock) {
                id = nil
                dockUp = false
                hover = nil
            }
            try? await Task.sleep(for: .milliseconds(400))
            if !Task.isCancelled { dockMounted = false }
        }
    }

    // MARK: Private

    private func hit(_ p: CGPoint) -> StepDock.Zone? {
        let inList = frames[.list]?.contains(p) == true
        return frames.first { zone, r in
            guard r.contains(p) else { return false }
            switch zone {
            case .list: return false
            case .step: return inList
            case .run, .stage: return true
            }
        }?.key
    }

    /// A run or stage switches only after the finger rests on it, so passing over changes nothing.
    private func rest(on zone: StepDock.Zone?, at p: CGPoint) {
        if let s = switchedAt, hypot(p.x - s.x, p.y - s.y) < 12 { return }
        switchedAt = nil
        guard zone != over else { return }
        over = zone
        resting?.cancel()
        let act: () -> Void
        switch zone {
        case .run(let r) where r != targets.runId: act = { [targets] in targets.select(run: r) }
        case .stage(let s) where s != targets.stageId: act = { [targets] in targets.select(stage: s) }
        default: return
        }
        resting = Task { [weak self] in
            try? await Task.sleep(for: Self.dwell)
            guard let self, !Task.isCancelled else { return }
            self.switchedAt = self.point
            self.over = nil
            self.animate(Motion.fade, act)
        }
    }

    /// At the list's edge: a row at a time while the finger stays there.
    private func edgeScroll(_ p: CGPoint) {
        guard let list = frames[.list], list.contains(p), p.y < list.minY + Self.edge || p.y > list.maxY - Self.edge else {
            scrolling?.cancel()
            scrolling = nil
            return
        }
        guard scrolling == nil else { return }
        scrolling = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(240))
                guard let self, !Task.isCancelled, self.phase == .follow, let list = self.frames[.list] else { return }
                let up = self.point.y < list.midY
                let rows = (self.targets.stage?.steps ?? []).compactMap { s in self.frames[.step(s.id)].map { (s.id, $0) } }
                let next = up ? rows.last { $0.1.minY < list.minY - 1 } : rows.first { $0.1.maxY > list.maxY + 1 }
                guard let next else { continue }
                self.scroll = .init(step: next.0, top: up)
                try? await Task.sleep(for: .milliseconds(60))
                if let id = self.id { self.move(id, to: self.point) }
            }
        }
    }

    private func animate(_ a: Animation, _ body: () -> Void) { withAnimation(reduce ? Motion.fade : a, body) }
}
