// LogicBridge: the Swift overlay of CoreGraphics (/usr/lib/swift/libswiftCoreGraphics.dylib), the part Logic Pro 12.3.1
// and its frameworks import. The API follows Apple's open-source overlay (swift 5.3.3, stdlib/public/Darwin/CoreGraphics,
// Apache-2.0 with Runtime Library Exception); the bodies call the C functions directly, because this SDK has no API notes
// that rename them. CGFloat itself lives in the CoreFoundation overlay (CGFloat.swift, @_originallyDefinedIn CoreGraphics).
// CGPath.subtracting(_:using:) (macOS 13) is not in that overlay; its signature is taken from Logic's import.
@_exported import CoreGraphics
import Darwin

// MARK: CGColor

extension CGColor {
  public class var white: CGColor { return CGColorGetConstantColor(kCGColorWhite)! }
  public class var black: CGColor { return CGColorGetConstantColor(kCGColorBlack)! }
  public class var clear: CGColor { return CGColorGetConstantColor(kCGColorClear)! }
}

// MARK: CGPathFillRule

public enum CGPathFillRule: Int {
  /// Nonzero winding number fill rule.
  case winding
  /// Even-odd fill rule.
  case evenOdd
}

// MARK: CGContext

extension CGContext {
  public func setLineDash(phase: CGFloat, lengths: [CGFloat]) {
    CGContextSetLineDash(self, phase, lengths, numericCast(lengths.count))
  }

  public func move(to point: CGPoint) {
    CGContextMoveToPoint(self, point.x, point.y)
  }

  public func addLine(to point: CGPoint) {
    CGContextAddLineToPoint(self, point.x, point.y)
  }

  /// Any open subpath is implicitly closed.
  public func fillPath(using rule: CGPathFillRule = .winding) {
    switch rule {
    case .winding: CGContextFillPath(self)
    case .evenOdd: CGContextEOFillPath(self)
    }
  }

  public func clip(using rule: CGPathFillRule = .winding) {
    switch rule {
    case .winding: CGContextClip(self)
    case .evenOdd: CGContextEOClip(self)
    }
  }

  public func draw(_ image: CGImage, in rect: CGRect, byTiling: Bool = false) {
    if byTiling {
      CGContextDrawTiledImage(self, rect, image)
    } else {
      CGContextDrawImage(self, rect, image)
    }
  }

  public var textPosition: CGPoint {
    get { return CGContextGetTextPosition(self) }
    set { CGContextSetTextPosition(self, newValue.x, newValue.y) }
  }
}

// MARK: CGPath

extension CGPath {
  public func contains(_ point: CGPoint, using rule: CGPathFillRule = .winding,
                       transform: CGAffineTransform = CGAffineTransformIdentity) -> Bool {
    var t = transform
    return CGPathContainsPoint(self, &t, point, rule == .evenOdd)
  }

  /// The region of this path that is not inside `other`. When CoreGraphics cannot compute it (it returns NULL for
  /// geometry it cannot process), the path itself is returned unchanged.
  public func subtracting(_ other: CGPath, using rule: CGPathFillRule = .winding) -> CGPath {
    return CGPathCreateCopyBySubtractingPath(self, other, rule == .evenOdd) ?? self
  }
}

extension CGMutablePath {
  public func move(to point: CGPoint, transform: CGAffineTransform = CGAffineTransformIdentity) {
    var t = transform
    CGPathMoveToPoint(self, &t, point.x, point.y)
  }

  public func addLine(to point: CGPoint, transform: CGAffineTransform = CGAffineTransformIdentity) {
    var t = transform
    CGPathAddLineToPoint(self, &t, point.x, point.y)
  }

  public func addLines(between points: [CGPoint], transform: CGAffineTransform = CGAffineTransformIdentity) {
    var t = transform
    CGPathAddLines(self, &t, points, points.count)
  }

  public func addRoundedRect(in rect: CGRect, cornerWidth: CGFloat, cornerHeight: CGFloat,
                             transform: CGAffineTransform = CGAffineTransformIdentity) {
    var t = transform
    CGPathAddRoundedRect(self, &t, rect, cornerWidth, cornerHeight)
  }

  public func addPath(_ path: CGPath, transform: CGAffineTransform = CGAffineTransformIdentity) {
    var t = transform
    CGPathAddPath(self, &t, path)
  }
}

// MARK: Geometry conformances

extension CGPoint: Equatable {
  public static func == (lhs: CGPoint, rhs: CGPoint) -> Bool {
    return lhs.x == rhs.x && lhs.y == rhs.y
  }
}

extension CGSize: Equatable {
  public static func == (lhs: CGSize, rhs: CGSize) -> Bool {
    return lhs.width == rhs.width && lhs.height == rhs.height
  }
}

extension CGSize: Hashable {
  public func hash(into hasher: inout Hasher) {
    hasher.combine(width)
    hasher.combine(height)
  }
}

extension CGRect: Equatable {
  public static func == (lhs: CGRect, rhs: CGRect) -> Bool {
    return CGRectEqualToRect(lhs, rhs)
  }
}
