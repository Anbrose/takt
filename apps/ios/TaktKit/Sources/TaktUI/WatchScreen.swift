import SwiftUI
import TaktAPI

/// 消息: what the watch collected for one task. Header: start time over the task name; the forecast for the
/// start, then the news (tap opens the source). Opening it marks everything seen; the new dots fade out.
struct WatchScreen: View {
    let task: TaskSummary
    @Bindable var watch: WatchModel
    let timeZone: TimeZone
    let onBack: () -> Void
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduce
    /// Items that were new when the screen opened; their dots stay a moment, then fade.
    @State private var fresh: Set<String> = []

    /// How long the new dots stay before fading.
    static let dotTime: Duration = .milliseconds(1400)

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(spacing: 10) {
                    if let w = watch.view?.watch?.weather {
                        WeatherCard(weather: w)
                            .transition(.opacity)
                    }
                    ForEach(watch.view?.watch?.items ?? [], id: \.id) { item in
                        Button { open(item) } label: {
                            ItemCard(item: item, isNew: fresh.contains(item.id))
                        }
                        .buttonStyle(.plain)
                        .accessibilityValue(fresh.contains(item.id) ? "有新消息" : "")
                        .accessibilityAddTraits(.isLink)
                        .transition(.opacity)
                    }
                }
                .padding(EdgeInsets(top: 4, leading: Metrics.gutter, bottom: 24, trailing: Metrics.gutter))
                .animation(reduce ? Motion.fade : Motion.settle, value: watch.view?.watch?.items.map(\.id))
            }
        }
        .background(Palette.bg.ignoresSafeArea())
        .task {
            if watch.view == nil { await watch.load() }
            fresh = Set((watch.view?.watch?.items ?? []).filter(\.isNew).map(\.id))
            await watch.markSeen()
            try? await Task.sleep(for: Self.dotTime)
            withAnimation(Motion.fade) { fresh = [] }
        }
    }

    private var header: some View {
        HStack(spacing: 0) {
            BackButton(action: onBack).accessibilityIdentifier("watch.back")
            VStack(alignment: .leading, spacing: 2) {
                Text(startText)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.muted)
                Text(task.name)
                    .font(.system(size: 24, weight: .bold))
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 8)
        }
        .padding(EdgeInsets(top: 12, leading: Metrics.gutter, bottom: 12, trailing: Metrics.gutter))
    }

    /// 「12月20日 10:00」 in the project's time zone.
    private var startText: String {
        guard let s = watch.startsAt ?? task.startsAt else { return "" }
        return WatchText.start(s, in: timeZone)
    }

    private func open(_ item: WatchItem) {
        guard let url = URL(string: item.url) else { return }
        openURL(url)
    }
}

/// Condition icon · temperature · rain chance, and the Apple 天气 attribution link.
struct WeatherCard: View {
    let weather: WatchWeather
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                Image(systemName: WatchText.symbol(weather.conditionCode))
                    .font(.system(size: 34, weight: .medium))
                    .foregroundStyle(Palette.accentText)
                    .frame(width: 40, height: 40)
                    .accessibilityHidden(true)
                Text("\(Int(weather.temperatureC.rounded()))°")
                    .font(.system(size: 40, weight: .bold))
                    .kerning(-1)
                    .foregroundStyle(Palette.text)
                    .contentTransition(.numericText())
                Spacer(minLength: 0)
                HStack(spacing: 4) {
                    Image(systemName: "drop").font(.system(size: 14, weight: .semibold))
                    Text("\(Int((weather.precipitationChance * 100).rounded()))%")
                        .contentTransition(.numericText())
                }
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(Palette.text)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("降水 \(Int((weather.precipitationChance * 100).rounded()))%")
            }
            Button {
                if let url = URL(string: weather.attributionUrl) { openURL(url) }
            } label: {
                Text("Apple 天气 · 数据来源")
                    .font(.system(size: 12))
                    .underline()
                    .foregroundStyle(Palette.muted)
                    .frame(minHeight: 24)
            }
            .buttonStyle(.plain)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Palette.line, lineWidth: 1))
    }
}

/// One collected item: summary, then keyword tag · source host · relative time. A small dot while new.
struct ItemCard: View {
    let item: WatchItem
    let isNew: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(item.summary)
                .font(.system(size: 15))
                .lineSpacing(3)
                .foregroundStyle(Palette.text)
                .frame(maxWidth: .infinity, alignment: .leading)
                .multilineTextAlignment(.leading)
            HStack(spacing: 8) {
                Text(item.keyword)
                    .fontWeight(.semibold)
                    .foregroundStyle(Palette.accentText)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(Palette.soft, in: RoundedRectangle(cornerRadius: 6))
                Text(item.source).lineLimit(1)
                Spacer(minLength: 0)
                Text(WatchText.ago(item.publishedAt ?? item.foundAt))
            }
            .font(.system(size: 12))
            .foregroundStyle(Palette.muted)
        }
        .padding(EdgeInsets(top: 14, leading: 22, bottom: 14, trailing: 16))
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 16))
        .overlay(alignment: .topLeading) {
            Circle()
                .fill(Palette.accent)
                .frame(width: 6, height: 6)
                .offset(x: 9, y: 21)
                .opacity(isNew ? 1 : 0)
                .accessibilityHidden(true)
        }
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Palette.line, lineWidth: 1))
        .contentShape(RoundedRectangle(cornerRadius: 16))
    }
}

/// Formatting for 消息.
enum WatchText {
    static func start(_ date: Date, in tz: TimeZone) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.timeZone = tz
        f.dateFormat = "M月d日 HH:mm"
        return f.string(from: date)
    }

    /// 「2小时前」, 「昨天」…
    static func ago(_ date: Date, now: Date = Date()) -> String {
        let f = RelativeDateTimeFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateTimeStyle = .named
        f.unitsStyle = .short
        return f.localizedString(for: date, relativeTo: now).replacingOccurrences(of: " ", with: "")
    }

    /// SF Symbol for a WeatherKit condition code.
    static func symbol(_ code: String) -> String {
        let c = code.lowercased()
        if c.contains("thunder") { return "cloud.bolt.rain" }
        if c.contains("snow") || c.contains("flurr") || c.contains("blizzard") || c.contains("sleet") { return "cloud.snow" }
        if c.contains("hail") || c.contains("freezing") { return "cloud.sleet" }
        if c.contains("drizzle") || c.contains("rain") || c.contains("shower") { return "cloud.rain" }
        if c.contains("fog") || c.contains("haze") || c.contains("smok") { return "cloud.fog" }
        if c.contains("wind") || c.contains("breez") { return "wind" }
        if c == "partlycloudy" || c == "mostlyclear" { return "cloud.sun" }
        if c.contains("cloud") { return "cloud" }
        if c.contains("hot") || c.contains("clear") || c.contains("sunny") { return "sun.max" }
        return "cloud"
    }
}
