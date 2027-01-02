import Foundation

/// What a condition is compared with, as the thing a reader is asked for.
public enum ShelfValueKind: Hashable, Sendable {
    case nothing
    /// Typed.
    case words
    /// Typed, several of them.
    case manyWords
    /// Picked from a list.
    case one
    case several
    case number(ShelfField.Unit)
    case range(ShelfField.Unit)
    case day
    case days
    /// Another part the same person had.
    case role
}

public extension ShelfField.Unit {
    /// The number as it is typed: 50 for a half, 100 for a hundred megabytes.
    func shown(_ stored: Double) -> Double {
        switch self {
        case .ratio: (stored * 10000).rounded() / 100
        case .bytes: (stored / 1_048_576 * 100).rounded() / 100
        default: stored
        }
    }

    func stored(_ shown: Double) -> Double {
        let shown = shown.isFinite ? max(shown, 0) : 0
        return switch self {
        case .ratio: min(shown, 100) / 100
        case .percent: min(shown, 100)
        case .stars: min(shown, 5)
        case .bytes: (shown * 1_048_576).rounded()
        default: shown
        }
    }

    /// What follows the box it is typed in.
    var suffix: String? {
        switch self {
        case .ratio, .percent: "%"
        case .bytes: "MB"
        case .stars: "stars"
        case .count, .seconds: nil
        }
    }
}

/// Changing a condition one choice at a time, so that whatever is on screen is
/// something the server takes.
public extension ShelfCondition {
    private var known: ShelfField? { ShelfField.named(field) }
    private var unit: ShelfField.Unit? {
        if counts { return .count }
        if case let .number(unit) = known?.kind { return unit }
        return nil
    }

    var valueKind: ShelfValueKind {
        guard comparison.takesValue, let known else { return .nothing }
        if comparison == .intersects { return .role }
        if let unit { return comparison == .between ? .range(unit) : .number(unit) }
        switch known.kind {
        case .date: return comparison == .between ? .days : .day
        case .status, .choice: return comparison.takesList ? .several : .one
        case .list: return .several
        case .text:
            guard comparison.takesList else { return .words }
            return known.isFromLibrary ? .several : .manyWords
        case .number: return .nothing
        }
    }

    /// Compares another way, keeping what it was compared with where that still
    /// means something.
    mutating func compare(_ other: ShelfComparison) {
        let before = valueKind
        comparison = other
        guard valueKind != before else { return }
        value = Self.carried(value, to: valueKind, of: self)
    }

    /// Asks how many there are, or which.
    mutating func count(_ on: Bool) {
        guard on != counts, let known, known.isCountable else { return }
        counts = on
        if on {
            (comparison, value) = (.greaterThan, .number(1))
        } else {
            (comparison, value) = (known.blank().comparison, known.blank().value)
        }
    }

    private static func carried(_ value: ShelfValue?, to kind: ShelfValueKind, of condition: ShelfCondition) -> ShelfValue? {
        switch kind {
        case .nothing: return nil
        case .words, .one:
            switch value {
            case let .text(text): return .text(text)
            case let .list(items): return .text(items.first ?? "")
            default: return .text("")
            }
        case .day:
            switch value {
            case let .text(day): return .text(day)
            case let .dates(from, _): return .text(from)
            default: return .text("")
            }
        case .days:
            if case let .text(day) = value { return .dates(day, day) }
            return .dates("", "")
        case .several, .manyWords:
            switch value {
            case let .list(items): return .list(items)
            case let .text(text): return .list(text.isEmpty ? [] : [text])
            default: return .list([])
            }
        case let .number(unit):
            switch value {
            case .number, .field: return value
            case let .between(.number(from), _): return .number(from)
            case let .between(.field(other), _): return .field(other)
            default: return .number(unit == .count ? 1 : condition.firstNumber)
            }
        case let .range(unit):
            switch value {
            case let .number(number): return .between(.number(number), .number(max(number, unit == .stars ? 5 : number)))
            case let .field(other): return .between(.number(0), .field(other))
            default: return .between(.number(0), .number(condition.firstNumber))
            }
        case .role: return .field(.init(qualifier: condition.field == "narrators" ? "aut" : "nrt"))
        }
    }

    private var firstNumber: Double {
        if case let .number(number) = known?.blank().value { number } else { 1 }
    }

    /// The other fields this one's number can be held against.
    func comparableReferences() -> [ShelfValue.Reference] {
        guard let known, !counts else { return [] }
        return known.comparable.map { .init(field: $0.id) }
    }

    /// Whether it says enough to be run: a name typed, a person chosen.
    var isComplete: Bool {
        guard comparison.takesValue else { return true }
        switch value {
        case nil: return false
        case let .text(text): return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case let .list(items): return !items.isEmpty
        case let .dates(from, to): return !from.isEmpty && !to.isEmpty
        case .number, .between, .field: return true
        }
    }
}

/// A rule by where it is: `[2, 0]` is the first rule of the group that is third.
public extension ShelfRuleGroup {
    func rule(at path: [Int]) -> ShelfRule? {
        guard let first = path.first else { return .group(self) }
        guard rules.indices.contains(first) else { return nil }
        guard path.count > 1 else { return rules[first] }
        guard case let .group(inner) = rules[first] else { return nil }
        return inner.rule(at: Array(path.dropFirst()))
    }

    mutating func replace(at path: [Int], with rule: ShelfRule) {
        guard let first = path.first else {
            if case let .group(group) = rule { self = group }
            return
        }
        guard rules.indices.contains(first) else { return }
        guard path.count > 1 else {
            rules[first] = rule
            return
        }
        guard case var .group(inner) = rules[first] else { return }
        inner.replace(at: Array(path.dropFirst()), with: rule)
        rules[first] = .group(inner)
    }

    mutating func remove(at path: [Int]) {
        guard let first = path.first, rules.indices.contains(first) else { return }
        guard path.count > 1 else {
            rules.remove(at: first)
            return
        }
        guard case var .group(inner) = rules[first] else { return }
        inner.remove(at: Array(path.dropFirst()))
        rules[first] = .group(inner)
    }

    /// Adds a rule at the end of the group at `path`, or after the rule at `next`
    /// of it.
    ///
    /// - Returns: where it is.
    @discardableResult
    mutating func add(_ rule: ShelfRule, to path: [Int] = [], after next: Int? = nil) -> [Int]? {
        guard case var .group(group) = self.rule(at: path) else { return nil }
        let index = next.map { min($0 + 1, group.rules.count) } ?? group.rules.count
        group.rules.insert(rule, at: index)
        replace(at: path, with: .group(group))
        return path + [index]
    }

    /// Whether every rule says enough to be run, and no group inside is empty. An
    /// empty one would match everything, or nothing.
    var isComplete: Bool {
        rules.allSatisfy { rule in
            switch rule {
            case let .condition(condition): condition.isComplete
            case let .group(group): !group.rules.isEmpty && group.isComplete
            case .unknown: true
            }
        }
    }
}
