import MapKit
import SwiftUI
import TaktAPI

/// 地点 + suggestions (title, grey address), as in 新建任务 and 编辑任务. A pick fills the field and shows the
/// pin; editing the text again drops the pick (free text stays 未定位).
struct PlaceField<F: Hashable>: View {
    @Binding var place: String
    @Binding var picked: PlaceChoice?
    let focus: FocusState<F?>.Binding
    let field: F
    /// Located tasks nearby, to rank suggestions.
    var near: [TaskSummary] = []
    var onSubmit: () -> Void = {}
    @State private var search = PlaceSearch()
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("地点").font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.muted)
            TextField("", text: $place)
                .font(.system(size: 16))
                .foregroundStyle(Palette.text)
                .padding(.leading, 14)
                .padding(.trailing, 44)
                .frame(height: 48)
                .background(Palette.bg, in: RoundedRectangle(cornerRadius: Metrics.controlRadius))
                .overlay(
                    RoundedRectangle(cornerRadius: Metrics.controlRadius)
                        .strokeBorder(picked == nil ? Palette.line : Palette.accent, lineWidth: 1)
                )
                .overlay(alignment: .trailing) {
                    Image(systemName: "mappin.and.ellipse")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Palette.accentText)
                        .padding(.trailing, 14)
                        .opacity(picked == nil ? 0 : 1)
                        .accessibilityHidden(true)
                }
                .focused(focus, equals: field)
                .submitLabel(.done)
                .onSubmit(onSubmit)
                .accessibilityLabel(picked == nil ? "地点" : "地点，已定位")
                .onChange(of: place) { _, text in
                    if let p = picked, p.name != text { picked = nil }
                    if picked == nil { search.update(text) }
                }

            if showSuggestions {
                suggestions.transition(.opacity)
            }
        }
        .motion(Motion.fade, value: showSuggestions, reduce: reduce)
        .onAppear { search.bias(to: near.compactMap(Self.coordinate)) }
    }

    private var suggestions: some View {
        VStack(spacing: 0) {
            ForEach(search.suggestions) { s in
                Button { pick(s) } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "mappin")
                            .font(.system(size: 14))
                            .foregroundStyle(Palette.muted)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(s.title)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(Palette.text)
                            if !s.subtitle.isEmpty {
                                Text(s.subtitle)
                                    .font(.system(size: 12))
                                    .foregroundStyle(Palette.muted)
                            }
                        }
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.horizontal, 14)
                    .frame(minHeight: 52)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(s.title)，\(s.subtitle)")
            }
        }
        .padding(.vertical, 4)
        .background(Palette.bg, in: RoundedRectangle(cornerRadius: Metrics.controlRadius))
        .overlay(RoundedRectangle(cornerRadius: Metrics.controlRadius).strokeBorder(Palette.line, lineWidth: 1))
    }

    private var showSuggestions: Bool {
        focus.wrappedValue == field && picked == nil && !place.isEmpty && !search.suggestions.isEmpty
    }

    private static func coordinate(_ t: TaskSummary) -> CLLocationCoordinate2D? {
        guard let lat = t.lat, let lng = t.lng else { return nil }
        return CLLocationCoordinate2D(latitude: lat, longitude: lng)
    }

    private func pick(_ s: PlaceSearch.Suggestion) {
        Task {
            guard let choice = await search.resolve(s) else { return }
            picked = choice
            place = choice.name
            search.clear()
        }
    }
}
