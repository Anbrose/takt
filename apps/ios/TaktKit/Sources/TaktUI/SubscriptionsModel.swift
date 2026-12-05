import Foundation
import Observation
import TaktAPI

/// 订阅: every task with 「使用AI获取信息」 on, so watches buried in deep levels can be found and stopped.
@MainActor
@Observable
public final class SubscriptionsModel {
    public struct Group: Identifiable {
        /// Project id, or `Self.endedId` for the 已开始 group.
        public let id: String
        public let name: String
        public let items: [WatchListItem]
    }

    public static let endedId = "ended"

    private let backend: any TaktBackend
    /// nil until loaded.
    public private(set) var items: [WatchListItem]?
    public private(set) var failed = false

    public init(backend: any TaktBackend) {
        self.backend = backend
    }

    /// Upcoming watches grouped by project (in the order their soonest task starts), then 已开始.
    public var groups: [Group] {
        guard let items else { return [] }
        var order: [String] = []
        var byProject: [String: [WatchListItem]] = [:]
        for i in items where !i.ended {
            if byProject[i.projectId] == nil { order.append(i.projectId) }
            byProject[i.projectId, default: []].append(i)
        }
        var out = order.map { Group(id: $0, name: byProject[$0]![0].projectName, items: byProject[$0]!) }
        let ended = items.filter(\.ended)
        if !ended.isEmpty { out.append(Group(id: Self.endedId, name: "已开始", items: ended)) }
        return out
    }

    public func load() async {
        do {
            items = try await backend.watches()
            failed = false
        } catch {
            failed = items == nil
        }
    }

    /// The server keeps the list; the row goes once the stop is confirmed there.
    public func stop(_ taskId: String) async -> Bool {
        do {
            _ = try await backend.deleteWatch(taskId)
            items?.removeAll { $0.task.id == taskId }
            return true
        } catch {
            return false
        }
    }

    /// A WatchModel for the 消息 page of one row.
    public func watchModel(for item: WatchListItem) -> WatchModel {
        WatchModel(backend: backend, taskId: item.task.id, startsAt: item.task.startsAt)
    }
}
