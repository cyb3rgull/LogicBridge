// LogicBridge: Foundation's FormatStyle API (macOS 12+) as Logic Pro 13 uses it. The protocol is swift-foundation's
// (FoundationEssentials/Formatting, Apache-2.0); the number and measurement styles follow Apple's public API (resilient
// types: names and signatures fix the ABI, the stored layout is ours) and format with NSNumberFormatter /
// NSMeasurementFormatter, i.e. with the ICU data the rest of Foundation uses.
import ObjectiveC

public protocol FormatStyle<FormatInput, FormatOutput>: Codable, Hashable {
    associatedtype FormatInput
    associatedtype FormatOutput
    func format(_ value: FormatInput) -> FormatOutput
    func locale(_ locale: Locale) -> Self
}
extension FormatStyle {
    public func locale(_ locale: Locale) -> Self { self }
}
public protocol ParseStrategy: Codable, Hashable {
    associatedtype ParseInput
    associatedtype ParseOutput
    func parse(_ value: ParseInput) throws -> ParseOutput
}
public protocol ParseableFormatStyle: FormatStyle {
    associatedtype Strategy: ParseStrategy where Strategy.ParseInput == FormatOutput, Strategy.ParseOutput == FormatInput
    var parseStrategy: Strategy { get }
}

// MARK: - Number format configuration

public enum NumberFormatStyleConfiguration {
    public typealias RoundingRule = FloatingPointRoundingRule
    public struct Precision: Codable, Hashable, Sendable {
        internal var minFraction: Int?
        internal var maxFraction: Int?
        internal var minSignificant: Int?
        internal var maxSignificant: Int?
        public static func fractionLength(_ val: Int) -> Precision {
            Precision(minFraction: val, maxFraction: val)
        }
        public static func fractionLength<R: RangeExpression>(_ limits: R) -> Precision where R.Bound == Int {
            let r = limits.relative(to: 0..<100)
            return Precision(minFraction: r.lowerBound, maxFraction: max(r.lowerBound, r.upperBound - 1))
        }
        public static func significantDigits(_ val: Int) -> Precision {
            Precision(minSignificant: val, maxSignificant: val)
        }
        public static func significantDigits<R: RangeExpression>(_ limits: R) -> Precision where R.Bound == Int {
            let r = limits.relative(to: 1..<100)
            return Precision(minSignificant: r.lowerBound, maxSignificant: max(r.lowerBound, r.upperBound - 1))
        }
    }
    public struct Notation: Codable, Hashable, Sendable {
        internal var raw: Int
        public static var automatic: Notation { Notation(raw: 0) }
        public static var scientific: Notation { Notation(raw: 1) }
        public static var compactName: Notation { Notation(raw: 2) }
    }
    public struct Grouping: Codable, Hashable, Sendable {
        internal var raw: Int
        public static var automatic: Grouping { Grouping(raw: 0) }
        public static var never: Grouping { Grouping(raw: 1) }
    }
}

internal struct _LBNumberSettings: Codable, Hashable, Sendable {
    var precision: NumberFormatStyleConfiguration.Precision?
    var notation: NumberFormatStyleConfiguration.Notation = .automatic
    var grouping: NumberFormatStyleConfiguration.Grouping = .automatic

    // Keep settings value-semantic and older archives decodable. ICU applies
    // the rule after the percent multiplier, in units of the displayed number.
    enum Rounding: String, Codable, Hashable, Sendable {
        case ceiling, floor, up, down, halfEven, halfUp

        init(_ rule: FloatingPointRoundingRule) {
            switch rule {
            case .up: self = .ceiling
            case .down: self = .floor
            case .towardZero: self = .down
            case .awayFromZero: self = .up
            case .toNearestOrEven: self = .halfEven
            case .toNearestOrAwayFromZero: self = .halfUp
            @unknown default: self = .halfEven
            }
        }
    }
    var rounding: Rounding?
    var increment: Double?

    mutating func round(_ rule: FloatingPointRoundingRule, increment step: Double?) {
        rounding = Rounding(rule)
        if let step = step { increment = step.isFinite && step > 0 ? step : nil }
    }

    func applyRounding(_ f: NumberFormatter) {
        if let rounding = rounding {
            switch rounding {
            case .ceiling: f.roundingMode = .ceiling
            case .floor: f.roundingMode = .floor
            case .down: f.roundingMode = .down
            case .up: f.roundingMode = .up
            case .halfEven: f.roundingMode = .halfEven
            case .halfUp: f.roundingMode = .halfUp
            }
        }
        if let step = increment, step > 0, step.isFinite {
            // An increment such as 0.25 displays two fractional digits even
            // when the rounded value is a whole number. Avoid binary tails.
            let parts = String(step).split(separator: "e")
            let exponent = parts.count == 2 ? (Int(parts[1]) ?? 0) : 0
            let digits = parts[0].split(separator: ".")
            let fraction = digits.count == 2 && digits[1] != "0" ? digits[1].count : 0
            let scale = max(fraction - exponent, precision?.minFraction ?? 0)
            f.minimumFractionDigits = scale
            f.maximumFractionDigits = scale
            f.roundingIncrement = NSNumber(value: step)
        }
    }

    func string(_ value: NSNumber, locale: Locale, percent: Bool) -> String {
        if notation == .compactName { return _compactName(value.doubleValue, locale: locale) }
        let f = NumberFormatter()
        f.locale = locale
        f.numberStyle = percent ? .percent : (notation == .scientific ? .scientific : .decimal)
        if grouping == .never { f.usesGroupingSeparator = false }
        if let p = precision {
            if let v = p.minFraction { f.minimumFractionDigits = v }
            if let v = p.maxFraction { f.maximumFractionDigits = v }
            if let v = p.minSignificant { f.usesSignificantDigits = true; f.minimumSignificantDigits = v }
            if let v = p.maxSignificant { f.usesSignificantDigits = true; f.maximumSignificantDigits = v }
        } else if percent {
            f.maximumFractionDigits = 15
        } else if !(value.objCType.pointee == 0x71 || value.objCType.pointee == 0x51 || value.objCType.pointee == 0x69) {
            f.maximumFractionDigits = 15   // floating point: as many digits as the value has, like Apple's default
        }
        applyRounding(f)
        return f.string(from: value) ?? value.description
    }
    /// Compact names in the style of ICU's short compact notation (1.2K, 3.4M, 5B).
    private func _compactName(_ v: Double, locale: Locale) -> String {
        let units: [(Double, String)] = [(1e12, "T"), (1e9, "B"), (1e6, "M"), (1e3, "K")]
        for (scale, suffix) in units where abs(v) >= scale {
            let f = NumberFormatter(); f.locale = locale; f.numberStyle = .decimal; f.maximumFractionDigits = abs(v) / scale < 10 ? 1 : 0
            applyRounding(f)
            return (f.string(from: NSNumber(value: v / scale)) ?? "\(v / scale)") + suffix
        }
        let f = NumberFormatter(); f.locale = locale; f.numberStyle = .decimal; f.maximumFractionDigits = 0
        applyRounding(f)
        return f.string(from: NSNumber(value: v)) ?? "\(v)"
    }
}

// MARK: - Integer and floating-point styles

public struct IntegerFormatStyle<Value: BinaryInteger>: FormatStyle, Codable, Hashable, Sendable {
    public var locale: Locale
    internal var settings = _LBNumberSettings()
    public init(locale: Locale = .autoupdatingCurrent) { self.locale = locale }
    public func format(_ value: Value) -> String { settings.string(NSNumber(value: Int64(clamping: value)), locale: locale, percent: false) }
    public func locale(_ locale: Locale) -> IntegerFormatStyle { var c = self; c.locale = locale; return c }
    public func precision(_ p: NumberFormatStyleConfiguration.Precision) -> IntegerFormatStyle { var c = self; c.settings.precision = p; return c }
    public func notation(_ n: NumberFormatStyleConfiguration.Notation) -> IntegerFormatStyle { var c = self; c.settings.notation = n; return c }
    public func grouping(_ g: NumberFormatStyleConfiguration.Grouping) -> IntegerFormatStyle { var c = self; c.settings.grouping = g; return c }

    public struct Percent: FormatStyle, Codable, Hashable, Sendable {
        public var locale: Locale
        internal var settings = _LBNumberSettings()
        public init(locale: Locale = .autoupdatingCurrent) { self.locale = locale }
        /// An integer percent style shows the value itself as percent (50 -> "50%").
        public func format(_ value: Value) -> String { settings.string(NSNumber(value: Double(Int64(clamping: value)) / 100), locale: locale, percent: true) }
        public func locale(_ locale: Locale) -> Percent { var c = self; c.locale = locale; return c }
        public func precision(_ p: NumberFormatStyleConfiguration.Precision) -> Percent { var c = self; c.settings.precision = p; return c }
    }
}

public struct FloatingPointFormatStyle<Value: BinaryFloatingPoint>: FormatStyle, Codable, Hashable, Sendable {
    public var locale: Locale
    internal var settings = _LBNumberSettings()
    public init(locale: Locale = .autoupdatingCurrent) { self.locale = locale }
    public func format(_ value: Value) -> String { settings.string(NSNumber(value: Double(value)), locale: locale, percent: false) }
    public func locale(_ locale: Locale) -> FloatingPointFormatStyle { var c = self; c.locale = locale; return c }
    public func precision(_ p: NumberFormatStyleConfiguration.Precision) -> FloatingPointFormatStyle { var c = self; c.settings.precision = p; return c }
    public typealias Configuration = NumberFormatStyleConfiguration
    public func rounded(rule: Configuration.RoundingRule = .toNearestOrEven, increment: Double? = nil) -> Self {
        var result = self
        result.settings.round(rule, increment: increment)
        return result
    }
    public func notation(_ n: NumberFormatStyleConfiguration.Notation) -> FloatingPointFormatStyle { var c = self; c.settings.notation = n; return c }
    public func grouping(_ g: NumberFormatStyleConfiguration.Grouping) -> FloatingPointFormatStyle { var c = self; c.settings.grouping = g; return c }

    public struct Percent: FormatStyle, Codable, Hashable, Sendable {
        public var locale: Locale
        internal var settings = _LBNumberSettings()
        public init(locale: Locale = .autoupdatingCurrent) { self.locale = locale }
        public typealias Configuration = NumberFormatStyleConfiguration
        public func rounded(rule: Configuration.RoundingRule = .toNearestOrEven, increment: Double? = nil) -> Self {
            var result = self
            result.settings.round(rule, increment: increment)
            return result
        }
        /// A floating-point percent style scales by 100 (0.5 -> "50%").
        public func format(_ value: Value) -> String { settings.string(NSNumber(value: Double(value)), locale: locale, percent: true) }
        public func locale(_ locale: Locale) -> Percent { var c = self; c.locale = locale; return c }
        public func precision(_ p: NumberFormatStyleConfiguration.Precision) -> Percent { var c = self; c.settings.precision = p; return c }
    }
}

extension FormatStyle where Self == FloatingPointFormatStyle<Double> {
    public static var number: FloatingPointFormatStyle<Double> { FloatingPointFormatStyle() }
}
extension FormatStyle where Self == FloatingPointFormatStyle<Double>.Percent {
    public static var percent: FloatingPointFormatStyle<Double>.Percent { FloatingPointFormatStyle<Double>.Percent() }
}
extension FormatStyle where Self == IntegerFormatStyle<Int> {
    public static var number: IntegerFormatStyle<Int> { IntegerFormatStyle() }
}

extension BinaryInteger {
    public func formatted() -> String { IntegerFormatStyle<Self>().format(self) }
    public func formatted<S: FormatStyle>(_ format: S) -> S.FormatOutput where Self == S.FormatInput { format.format(self) }
}
extension BinaryFloatingPoint {
    public func formatted() -> String { FloatingPointFormatStyle<Self>().format(self) }
    public func formatted<S: FormatStyle>(_ format: S) -> S.FormatOutput where Self == S.FormatInput { format.format(self) }
}

// MARK: - Measurements

public struct MeasurementFormatUnitUsage<UnitType: Dimension>: Codable, Hashable, Sendable {
    internal var raw: Int
    /// The unit the measurement already has.
    public static var asProvided: MeasurementFormatUnitUsage<UnitType> { MeasurementFormatUnitUsage(raw: 0) }
    /// The unit the locale prefers for this dimension.
    public static var general: MeasurementFormatUnitUsage<UnitType> { MeasurementFormatUnitUsage(raw: 1) }
}

extension Measurement where UnitType: Dimension {
    public struct FormatStyle: Foundation.FormatStyle, Codable, Hashable, Sendable {
        public struct UnitWidth: Codable, Hashable, Sendable {
            internal var raw: Int
            public static var wide: UnitWidth { UnitWidth(raw: 0) }
            public static var abbreviated: UnitWidth { UnitWidth(raw: 1) }
            public static var narrow: UnitWidth { UnitWidth(raw: 2) }
        }
        public var width: UnitWidth
        public var locale: Locale
        public var usage: MeasurementFormatUnitUsage<UnitType>?
        public var numberFormatStyle: FloatingPointFormatStyle<Double>?
        public init(width: UnitWidth, locale: Locale = .autoupdatingCurrent, usage: MeasurementFormatUnitUsage<UnitType> = .general,
                    numberFormatStyle: FloatingPointFormatStyle<Double>? = nil) {
            self.width = width; self.locale = locale; self.usage = usage; self.numberFormatStyle = numberFormatStyle
        }
        public func format(_ measurement: Measurement<UnitType>) -> String {
            let f = MeasurementFormatter()
            f.locale = locale
            f.unitStyle = width == .wide ? .long : (width == .narrow ? .short : .medium)
            f.unitOptions = usage == .general ? [] : .providedUnit
            let nf = NumberFormatter(); nf.locale = locale; nf.numberStyle = .decimal; nf.maximumFractionDigits = 15
            if let p = numberFormatStyle?.settings.precision {
                if let v = p.minFraction { nf.minimumFractionDigits = v }
                if let v = p.maxFraction { nf.maximumFractionDigits = v }
            }
            numberFormatStyle?.settings.applyRounding(nf)
            f.numberFormatter = nf
            return f.string(from: measurement)
        }
        public func locale(_ locale: Locale) -> Measurement<UnitType>.FormatStyle { var c = self; c.locale = locale; return c }
        // Hashable/Codable over the stored values (the generic dimension is part of the type).
        public static func == (a: Self, b: Self) -> Bool { a.width == b.width && a.locale == b.locale && a.usage == b.usage && a.numberFormatStyle == b.numberFormatStyle }
        public func hash(into h: inout Hasher) { h.combine(width); h.combine(locale); h.combine(usage); h.combine(numberFormatStyle) }
    }
    public func formatted<S: Foundation.FormatStyle>(_ style: S) -> S.FormatOutput where S.FormatInput == Measurement<UnitType> { style.format(self) }
    public func formatted() -> String { FormatStyle(width: .abbreviated).format(self) }
}
extension FormatStyle {
    public static func measurement<UnitType>(width: Measurement<UnitType>.FormatStyle.UnitWidth = .abbreviated,
                                             usage: MeasurementFormatUnitUsage<UnitType> = .general,
                                             numberFormatStyle: FloatingPointFormatStyle<Double>? = nil) -> Self
        where Self == Measurement<UnitType>.FormatStyle {
        Measurement<UnitType>.FormatStyle(width: width, usage: usage, numberFormatStyle: numberFormatStyle)
    }
}

// MARK: - AttributedString(localized:)

extension AttributedString {
    public struct FormattingOptions: OptionSet, Hashable, Sendable {
        public let rawValue: UInt
        public init(rawValue: UInt) { self.rawValue = rawValue }
        /// Marks each interpolated value's range with its replacement index (not recorded yet; the text is complete).
        public static let applyReplacementIndexAttribute = FormattingOptions(rawValue: 1 << 0)
    }
    public init(localized keyAndValue: String.LocalizationValue, options: FormattingOptions = [], table: String? = nil,
                bundle: Bundle? = nil, locale: Locale? = nil, comment: StaticString? = nil) {
        self.init(String(localized: keyAndValue, table: table, bundle: bundle, locale: locale ?? .current, comment: comment))
    }
}

// MARK: - NotificationCenter.Notifications (macOS 12)

extension NotificationCenter {
    /// The notifications of one name (and sender) as an asynchronous sequence. Each iterator observes from the moment
    /// it is made and buffers what arrives until it is asked.
    public final class Notifications: AsyncSequence, @unchecked Sendable {
        public typealias Element = Notification
        internal let center: NotificationCenter
        internal let name: Notification.Name?
        internal weak var object: AnyObject?
        internal init(center: NotificationCenter, name: Notification.Name?, object: AnyObject?) {
            self.center = center; self.name = name; self.object = object
        }
        public struct Iterator: AsyncIteratorProtocol {
            internal var base: AsyncStream<Notification>.Iterator
            internal let token: _LBObserverToken
            public mutating func next() async -> Notification? { await base.next() }
        }
        public func makeAsyncIterator() -> Iterator {
            var continuation: AsyncStream<Notification>.Continuation!
            let stream = AsyncStream<Notification>(bufferingPolicy: .unbounded) { continuation = $0 }
            let c = continuation!
            let observer = center.addObserver(forName: name, object: object, queue: nil) { c.yield($0) }
            let token = _LBObserverToken(center: center, observer: observer, continuation: c)
            return Iterator(base: stream.makeAsyncIterator(), token: token)
        }
    }
    public func notifications(named name: Notification.Name, object: AnyObject? = nil) -> Notifications {
        Notifications(center: self, name: name, object: object)
    }
}
/// Removes the observer when the iterator goes away.
internal final class _LBObserverToken: @unchecked Sendable {
    let center: NotificationCenter
    let observer: NSObjectProtocol
    let continuation: AsyncStream<Notification>.Continuation
    init(center: NotificationCenter, observer: NSObjectProtocol, continuation: AsyncStream<Notification>.Continuation) {
        self.center = center; self.observer = observer; self.continuation = continuation
    }
    deinit { center.removeObserver(observer); continuation.finish() }
}
