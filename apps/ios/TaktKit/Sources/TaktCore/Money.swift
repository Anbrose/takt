import Foundation

/// Mirrors packages/core/src/money.ts. Verified against packages/fixtures/data/schedule.json.
/// 1 `base` = `rates[X]` X; `rates[base]` = 1.
public struct Rates: Sendable, Equatable {
    public var base: String
    public var date: String
    public var rates: [String: Double]
    public init(base: String, date: String, rates: [String: Double]) {
        self.base = base
        self.date = date
        self.rates = rates
    }
}

public struct CostTotal: Sendable, Equatable {
    public var amount: Decimal
    public var unconverted: [Money]
    public init(amount: Decimal, unconverted: [Money]) {
        self.amount = amount
        self.unconverted = unconverted
    }
}

public enum MoneyMath {
    private static func dec(_ d: Double) -> Decimal { Decimal(string: "\(d)") ?? Decimal(d) }

    /// nil = the currency is not supported by `rates`.
    public static func convert(_ m: Money, to: String, rates: Rates) -> Decimal? {
        if m.currency == to { return m.amount }
        func rate(_ code: String) -> Double? { rates.rates[code] ?? (code == rates.base ? 1 : nil) }
        guard let from = rate(m.currency), let target = rate(to), from != 0 else { return nil }
        return m.amount / dec(from) * dec(target)
    }

    /// Own cost plus all descendants', in `currency`. Costs that cannot be converted are listed, not added.
    public static func totals(_ root: PlanTask, currency: String, rates: Rates?) -> [String: CostTotal] {
        var out: [String: CostTotal] = [:]
        func walk(_ t: PlanTask) -> CostTotal {
            var total = CostTotal(amount: 0, unconverted: [])
            if let cost = t.cost {
                let v: Decimal?
                if let rates { v = convert(cost, to: currency, rates: rates) }
                else { v = cost.currency == currency ? cost.amount : nil }
                if let v { total.amount += v } else { total.unconverted.append(cost) }
            }
            for child in t.children {
                let c = walk(child)
                total.amount += c.amount
                total.unconverted += c.unconverted
            }
            out[t.id] = total
            return total
        }
        _ = walk(root)
        return out
    }

    /// "40 分" | "2 小时" | "1 小时 20 分"
    public static func formatMinutes(_ min: Int) -> String {
        if min < 60 { return "\(min) 分" }
        let h = min / 60
        let m = min % 60
        return m == 0 ? "\(h) 小时" : "\(h) 小时 \(m) 分"
    }

    private static let symbols: [String: String] =
        ["CNY": "¥", "JPY": "¥", "USD": "$", "EUR": "€", "GBP": "£", "HKD": "HK$", "KRW": "₩"]
    private static let noDecimals: Set<String> = ["JPY", "KRW"]

    /// Symbol only when `currency` is the home currency; otherwise "<CODE> <amount>".
    public static func formatMoney(_ amount: Decimal, _ currency: String, home: String) -> String {
        var abs = amount < 0 ? -amount : amount
        var src = abs
        NSDecimalRound(&abs, &src, noDecimals.contains(currency) ? 0 : 2, .plain)
        let parts = "\(abs)".split(separator: ".", maxSplits: 1).map(String.init)
        let int = parts.first ?? "0"
        // Decimal drops trailing zeros; toFixed keeps them ("12.50").
        var frac = parts.count > 1 ? parts[1] : nil
        if !noDecimals.contains(currency), let f = frac, f.count < 2 { frac = f + String(repeating: "0", count: 2 - f.count) }
        var grouped = ""
        for (i, ch) in int.reversed().enumerated() {
            if i > 0, i % 3 == 0 { grouped.append(",") }
            grouped.append(ch)
        }
        grouped = String(grouped.reversed())
        let body: String
        if let frac, !frac.allSatisfy({ $0 == "0" }) { body = "\(grouped).\(frac)" } else { body = grouped }
        let sign = amount < 0 && abs != 0 ? "-" : ""
        if currency == home, let symbol = symbols[currency] { return "\(sign)\(symbol)\(body)" }
        return "\(sign)\(currency) \(body)"
    }
}
