// LogicBridge: additions to the AppKit Swift overlay from macOS 14/15 that Logic Pro 13 imports and that Apple's
// open-source overlay (swift-5.2.5) predates. Public names and signatures follow Apple's documented API so that the
// mangled symbol names match; the implementations are written here on top of the Objective-C AppKit.
import Foundation
@_exported import AppKit

extension NSMenuItem {
    /// A section header item with the given title (macOS 14): not selectable, shown as a heading of the items below.
    public static func sectionHeader(title: String) -> NSMenuItem {
        return NSMenuItem.__sectionHeader(withTitle: title)
    }
}

extension NSPopUpButton {
    /// A pull-down button that shows `image` and pulls down `pullDownMenu` (macOS 15). The button's content is the
    /// image, not an item of the menu, so every item of the menu stays in the menu.
    public convenience init(image: NSImage, pullDownMenu: NSMenu) {
        self.init(frame: NSRect(), pullsDown: true)
        self.menu = pullDownMenu
        if let cell = self.cell as? NSPopUpButtonCell {
            cell.usesItemFromMenu = false
            let item = NSMenuItem(title: "", action: nil, keyEquivalent: "")
            item.image = image
            cell.menuItem = item
        }
        self.imagePosition = .imageOnly
        self.sizeToFit()
    }
}

// MARK: - Text field suggestions (macOS 15)
// The delegate API is complete; Cocotron's NSTextField does not show a suggestion menu yet (open), so the field keeps
// the delegate and nothing asks it for suggestions.

public struct NSSuggestionItem<RepresentedValue> {
    public var representedValue: RepresentedValue
    public var title: AttributedString
    public var secondaryTitle: AttributedString?
    public var toolTip: String?
    public var image: NSImage?
    public init(representedValue: RepresentedValue, title: String) {
        self.representedValue = representedValue
        self.title = AttributedString(title)
    }
    public init(representedValue: RepresentedValue, attributedTitle: AttributedString) {
        self.representedValue = representedValue
        self.title = attributedTitle
    }
}
public struct NSSuggestionItemSection<RepresentedValue> {
    public var title: String?
    public var items: [NSSuggestionItem<RepresentedValue>]
    public init(title: String? = nil, items: [NSSuggestionItem<RepresentedValue>]) {
        self.title = title
        self.items = items
    }
}
public struct NSSuggestionItemResponse<RepresentedValue> {
    public enum Phase {
        case intermediate
        case final
    }
    public enum Highlight {
        case none
        case firstSelectableItem
        case item(NSSuggestionItem<RepresentedValue>)
    }
    public var itemSections: [NSSuggestionItemSection<RepresentedValue>]
    public var phase: Phase = .final
    public var preferredHighlight: Highlight = .none
    public init(itemSections: [NSSuggestionItemSection<RepresentedValue>]) { self.itemSections = itemSections }
    public init(items: [NSSuggestionItem<RepresentedValue>]) { self.itemSections = [NSSuggestionItemSection(items: items)] }
}

/// Class-bound as in Apple's SDK (clients pass the delegate as a class existential).
public protocol NSTextSuggestionsDelegate<SuggestionItemType>: AnyObject {
    associatedtype SuggestionItemType
    func textField(_ textField: NSTextField, provideUpdatedSuggestions responseHandler: @escaping (NSSuggestionItemResponse<SuggestionItemType>) -> Void)
    func textField(_ textField: NSTextField, textCompletionFor item: NSSuggestionItem<SuggestionItemType>) -> String?
    func textField(_ textField: NSTextField, didSelect item: NSSuggestionItem<SuggestionItemType>)
    func _textField(_ textField: NSTextField, didSelectTrailingHeaderButtonFor section: NSSuggestionItemSection<SuggestionItemType>) -> Bool
}
extension NSTextSuggestionsDelegate {
    public func textField(_ textField: NSTextField, provideUpdatedSuggestions responseHandler: @escaping (NSSuggestionItemResponse<SuggestionItemType>) -> Void) {}
    public func textField(_ textField: NSTextField, textCompletionFor item: NSSuggestionItem<SuggestionItemType>) -> String? { nil }
    public func textField(_ textField: NSTextField, didSelect item: NSSuggestionItem<SuggestionItemType>) {}
    public func _textField(_ textField: NSTextField, didSelectTrailingHeaderButtonFor section: NSSuggestionItemSection<SuggestionItemType>) -> Bool { false }
}

private var _lbSuggestionsDelegateKey: UInt8 = 0
private final class _LBSuggestionsDelegateBox { weak var delegate: (any NSTextSuggestionsDelegate)?; init(_ d: any NSTextSuggestionsDelegate) { delegate = d } }
extension NSTextField {
    public var suggestionsDelegate: (any NSTextSuggestionsDelegate)? {
        get { (objc_getAssociatedObject(self, &_lbSuggestionsDelegateKey) as? _LBSuggestionsDelegateBox)?.delegate }
        set { objc_setAssociatedObject(self, &_lbSuggestionsDelegateKey, newValue.map { _LBSuggestionsDelegateBox($0) }, .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }
}

// MARK: - Diffable table data source (macOS 11)

public struct NSDiffableDataSourceSnapshot<SectionIdentifierType: Hashable & Sendable, ItemIdentifierType: Hashable & Sendable> {
    internal var sections: [SectionIdentifierType] = []
    internal var items: [SectionIdentifierType: [ItemIdentifierType]] = [:]
    public init() {}
    public var numberOfSections: Int { sections.count }
    public var numberOfItems: Int { sections.reduce(0) { $0 + (items[$1]?.count ?? 0) } }
    public var sectionIdentifiers: [SectionIdentifierType] { sections }
    public var itemIdentifiers: [ItemIdentifierType] { sections.flatMap { items[$0] ?? [] } }
    public func itemIdentifiers(inSection identifier: SectionIdentifierType) -> [ItemIdentifierType] { items[identifier] ?? [] }
    public mutating func appendSections(_ identifiers: [SectionIdentifierType]) {
        for s in identifiers where items[s] == nil { sections.append(s); items[s] = [] }
    }
    public mutating func appendItems(_ identifiers: [ItemIdentifierType], toSection sectionIdentifier: SectionIdentifierType? = nil) {
        guard let section = sectionIdentifier ?? sections.last else {
            fatalError("NSDiffableDataSourceSnapshot: appendItems needs a section (none appended)")
        }
        items[section, default: []].append(contentsOf: identifiers)
    }
    /// Reloading redraws the rows; the identifiers themselves do not change.
    public mutating func reloadItems(_ identifiers: [ItemIdentifierType]) {}
    public mutating func deleteAllItems() { sections = []; items = [:] }
}

open class NSTableViewDiffableDataSource<SectionIdentifierType: Hashable & Sendable, ItemIdentifierType: Hashable & Sendable>: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    public typealias CellProvider = (NSTableView, NSTableColumn, Int, ItemIdentifierType) -> NSView
    public typealias RowProvider = (NSTableView, Int, AnyHashable) -> NSTableRowView
    public typealias SectionHeaderViewProvider = (NSTableView, Int, SectionIdentifierType) -> NSView

    private weak var tableView: NSTableView?
    private let cellProvider: CellProvider
    private var current = NSDiffableDataSourceSnapshot<SectionIdentifierType, ItemIdentifierType>()
    /// Rows in table order: a section header (when a header provider is set) or an item.
    private var rows: [(section: SectionIdentifierType, item: ItemIdentifierType?)] = []

    public var rowViewProvider: RowProvider?
    public var sectionHeaderViewProvider: SectionHeaderViewProvider? { didSet { rebuildRows() } }

    public init(tableView: NSTableView, cellProvider: @escaping CellProvider) {
        self.tableView = tableView
        self.cellProvider = cellProvider
        super.init()
        tableView.dataSource = self
        // Views come from the table's delegate; the data source serves them unless the app set a delegate itself.
        if tableView.delegate == nil { tableView.delegate = self }
    }

    open func snapshot() -> NSDiffableDataSourceSnapshot<SectionIdentifierType, ItemIdentifierType> { current }
    open func apply(_ snapshot: NSDiffableDataSourceSnapshot<SectionIdentifierType, ItemIdentifierType>, animatingDifferences: Bool = true, completion: (() -> Void)? = nil) {
        current = snapshot
        rebuildRows()
        tableView?.reloadData()
        completion?()
    }
    open func itemIdentifier(forRow row: Int) -> ItemIdentifierType? { rows.indices.contains(row) ? rows[row].item : nil }
    /// The section row and its child rows have distinct identities. Returning
    /// the parent here also makes the delegate size every item as a header.
    open func sectionIdentifier(forRow row: Int) -> SectionIdentifierType? {
        guard rows.indices.contains(row), rows[row].item == nil else { return nil }
        return rows[row].section
    }
    open func row(forItemIdentifier identifier: ItemIdentifierType) -> Int? { rows.firstIndex { $0.item == identifier } }
    open func row(forSectionIdentifier identifier: SectionIdentifierType) -> Int? { rows.firstIndex { $0.item == nil && $0.section == identifier } }

    private func rebuildRows() {
        rows = []
        for s in current.sections {
            if sectionHeaderViewProvider != nil { rows.append((s, nil)) }
            for i in current.items[s] ?? [] { rows.append((s, i)) }
        }
    }

    @objc public func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    @objc public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row) else { return nil }
        let entry = rows[row]
        if let item = entry.item {
            guard let column = tableColumn ?? tableView.tableColumns.first else { return nil }
            return cellProvider(tableView, column, row, item)
        }
        return sectionHeaderViewProvider?(tableView, row, entry.section)
    }
    @objc public func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        guard let provider = rowViewProvider, rows.indices.contains(row) else { return nil }
        let entry = rows[row]
        return provider(tableView, row, entry.item.map { AnyHashable($0) } ?? AnyHashable(entry.section))
    }
    @objc public func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool { rows.indices.contains(row) && rows[row].item == nil }
}

// MARK: - AttributedString scope (macOS 12)

extension NSColor: @unchecked Sendable {}
extension NSFont: @unchecked Sendable {}
extension AttributeScopes {
    public var appKit: AppKitAttributes.Type { AppKitAttributes.self }
    public struct AppKitAttributes: AttributeScope {
        public let foregroundColor: ForegroundColorAttribute
        public let backgroundColor: BackgroundColorAttribute
        public let font: FontAttribute
        public let foundation: AttributeScopes.FoundationAttributes
        public enum ForegroundColorAttribute: ObjectiveCConvertibleAttributedStringKey {
            public typealias Value = NSColor
            public typealias ObjectiveCValue = NSColor
            public static let name = "NSColor"
            public static func objectiveCValue(for value: NSColor) throws -> NSColor { value }
            public static func value(for object: NSColor) throws -> NSColor { object }
        }
        public enum BackgroundColorAttribute: ObjectiveCConvertibleAttributedStringKey {
            public typealias Value = NSColor
            public typealias ObjectiveCValue = NSColor
            public static let name = "NSBackgroundColor"
            public static func objectiveCValue(for value: NSColor) throws -> NSColor { value }
            public static func value(for object: NSColor) throws -> NSColor { object }
        }
        public enum FontAttribute: ObjectiveCConvertibleAttributedStringKey {
            public typealias Value = NSFont
            public typealias ObjectiveCValue = NSFont
            public static let name = "NSFont"
            public static func objectiveCValue(for value: NSFont) throws -> NSFont { value }
            public static func value(for object: NSFont) throws -> NSFont { object }
        }
    }
}
extension AttributeDynamicLookup {
    public subscript<T: AttributedStringKey>(dynamicMember keyPath: KeyPath<AttributeScopes.AppKitAttributes, T>) -> T { self[T.self] }
}
