// Immediate-mode Canvas rendering into the same local AppKit surface as adjacent views.
import Foundation
import CoreGraphics
import AppKit

@_silgen_name("NSCurrentGraphicsPort")
internal func currentCanvasPort() -> Unmanaged<CGContext>?

extension Path: Shape {
    public typealias AnimatableData = EmptyAnimatableData
    public func path(in rect: CGRect) -> Path { self }
    public init(_ path: CGPath) {
        let box = PathBox()
        path.applyWithBlock { item in
            let e = item.pointee
            if e.type.rawValue == 4 { box.elements.append(.closeSubpath); return }
            guard let p = e.points else { return }
            switch e.type.rawValue {
            case 0: box.elements.append(.move(to: p[0]))
            case 1: box.elements.append(.line(to: p[0]))
            case 2: box.elements.append(.quadCurve(to: p[1], control: p[0]))
            case 3: box.elements.append(.curve(to: p[2], control1: p[0], control2: p[1]))
            default: break
            }
        }
        storage = box.elements.isEmpty ? .empty : .path(box)
    }
    private func mutableGeometry() -> CGMutablePath {
        let path = CGMutablePath()
        for e in _elements() {
            switch e {
            case .move(let a): CGPathMoveToPoint(path,nil,a.x,a.y)
            case .line(let a): CGPathAddLineToPoint(path,nil,a.x,a.y)
            case .quadCurve(let a,let b): CGPathAddQuadCurveToPoint(path,nil,b.x,b.y,a.x,a.y)
            case .curve(let a,let b,let c): CGPathAddCurveToPoint(path,nil,b.x,b.y,c.x,c.y,a.x,a.y)
            case .closeSubpath: path.closeSubpath()
            }
        }
        return path
    }
    public var cgPath: CGPath {
        let p = mutableGeometry()
        if case .stroked(let s) = storage {
            let style = s.style
            let outline = CGPathCreateCopyByStrokingPath(p,nil,style.lineWidth,style.lineCap,style.lineJoin,style.miterLimit)
            if let outline = outline { return outline }
        }
        return p
    }
    public var currentPoint: CGPoint? { isEmpty ? nil : CGPathGetCurrentPoint(cgPath) }
    public mutating func addLines(_ points: [CGPoint]) {
        guard !points.isEmpty else { return }
        let p = mutableGeometry()
        CGPathAddLines(p,nil,points,points.count)
        self = Path(p)
    }
    public mutating func addPath(_ path: Path, transform: CGAffineTransform) {
        let p = mutableGeometry()
        var t = transform
        CGPathAddPath(p,&t,path.cgPath)
        self = Path(p)
    }
    public func applying(_ transform: CGAffineTransform) -> Path {
        var p = Path()
        p.addPath(self,transform:transform)
        return p
    }
    public func offsetBy(dx: CGFloat, dy: CGFloat) -> Path {
        applying(CGAffineTransformMakeTranslation(dx,dy))
    }
    public mutating func addArc(center: CGPoint, radius: CGFloat, startAngle: Angle, endAngle: Angle,
                                clockwise: Bool, transform: CGAffineTransform = CGAffineTransformIdentity) {
        guard radius.isFinite, radius >= 0, startAngle.radians.isFinite, endAngle.radians.isFinite else { return }
        let p = mutableGeometry()
        var t = transform
        CGPathAddArc(p,&t,center.x,center.y,radius,CGFloat(startAngle.radians),CGFloat(endAngle.radians),clockwise)
        self = Path(p)
    }
}

public struct Canvas<Symbols: View>: View {
    public typealias Body = Never
    public var body: Never { _primitiveBody(Self.self) }
    public var isOpaque: Bool
    public var colorMode: ColorRenderingMode
    public var rendersAsynchronously: Bool
    public var renderer: (inout GraphicsContext, CGSize) -> Void
}
extension Canvas where Symbols == EmptyView {
    public init(opaque: Bool = false, colorMode: ColorRenderingMode = .nonLinear,
                rendersAsynchronously: Bool = false, renderer: @escaping (inout GraphicsContext, CGSize) -> Void) {
        self.isOpaque = opaque
        self.colorMode = colorMode
        self.rendersAsynchronously = rendersAsynchronously
        self.renderer = renderer
    }
}
extension Canvas: _PrimitiveView {
    func _resolve(_ ctx: _Context) -> [_Element] {
        _activeNode?.readsAll = true   // the environment is read when it draws
        return [_CanvasElement(renderer,ctx.env)]
    }
}
private final class _CanvasElement: _Element {
    let render: (inout GraphicsContext, CGSize) -> Void
    let env: EnvironmentValues
    init(_ renderer: @escaping (inout GraphicsContext, CGSize) -> Void, _ env: EnvironmentValues) {
        render = renderer
        self.env = env
    }
    override func sizeThatFits(_ p: _Proposal) -> CGSize {
        CGSize(width:p.width ?? 10, height:p.height ?? 10)
    }
    override var paints: Bool { true }
    override func draw(_ dc: _DrawContext) {
        let size = frame.size
        guard size.width > 0, size.height > 0, size.width.isFinite, size.height.isFinite,
              let port = currentCanvasPort()?.takeUnretainedValue() else { return }
        port.saveGState()
        defer { port.restoreGState() }
        CGContextClipToRect(port,CGRect(origin:_zeroPoint,size:size))
        var context = GraphicsContext(port:port,env:env,alpha:dc.opacity)
        render(&context,size)
    }
}

@frozen
public struct GraphicsContext {
    @frozen public struct ClipOptions: OptionSet {
        public let rawValue: UInt32
        public init(rawValue: UInt32) { self.rawValue = rawValue }
        public static let inverse = ClipOptions(rawValue: 1)
    }
    public mutating func clip(to path: Path,style: FillStyle = FillStyle(),options: ClipOptions = []) {
        makeUnique()
        storage.clips.append((path.applying(storage.matrix).cgPath,style,options))
    }
    public func drawLayer(content: (inout GraphicsContext) throws -> Void) rethrows {
        var layer = GraphicsContext(port: storage.port, env: environment, alpha: 1)
        try withCGContext { c in
            CGContextBeginTransparencyLayer(c,nil)
            defer { CGContextEndTransparencyLayer(c) }
            try content(&layer)
        }
    }
    @frozen public struct GradientOptions: OptionSet {
        public let rawValue: UInt32
        public init(rawValue: UInt32) { self.rawValue = rawValue }
    }
    public struct Shading {
        internal let paint: (EnvironmentValues,CGRect) -> NSColorBox?
        public static func color(_ color: Color) -> Self {
            Self { env,_ in color.provider.resolve(env) }
        }
        public static var foreground: Self { style(ForegroundStyle()) }
        public static func style<S: ShapeStyle>(_ style: S) -> Self {
            Self { env,_ in _resolveStyle(style,env) }
        }
        public static func linearGradient(_ gradient: Gradient,startPoint: CGPoint,endPoint: CGPoint,
                                          options: GradientOptions = []) -> Self {
            Self { env,r in
                guard let first = gradient.stops.first else { return nil }
                let colors = gradient.stops.map { $0.color.provider.resolve(env).color }
                func unit(_ p: CGPoint) -> UnitPoint {
                    UnitPoint(x:(p.x-r.origin.x)/max(r.size.width,0.0001),y:(p.y-r.origin.y)/max(r.size.height,0.0001))
                }
                var box = first.color.provider.resolve(env)
                box.gradient = _GradientPaint(colors: colors,locations:gradient.stops.map { $0.location },
                                              start:unit(startPoint),end:unit(endPoint))
                return box
            }
        }
    }
    // The value crossing the renderer boundary consists of one strong
    // reference. Copies share the drawing destination, never mutable paint
    // state. Array and EnvironmentValues retain their own value semantics.
    @usableFromInline
    internal final class Storage {
        let port: CGContext
        var clips: [(CGPath, FillStyle, ClipOptions)] = []
        var matrix = CGAffineTransformIdentity
        var environment: EnvironmentValues
        var opacity: Double = 1
        var alpha: CGFloat
        /// R526: filters added with addFilter (R526Gestures.swift).
        var filters: [Filter] = []

        init(port: CGContext, env: EnvironmentValues, alpha: CGFloat) {
            self.port = port
            self.environment = env
            self.alpha = alpha
        }
        init(copying other: Storage) {
            port = other.port
            environment = other.environment
            alpha = other.alpha
            opacity = other.opacity
            matrix = other.matrix
            clips = other.clips
            filters = other.filters
        }
    }

    @usableFromInline internal var storage: Storage

    private mutating func makeUnique() {
        if !isKnownUniquelyReferenced(&storage) {
            storage = Storage(copying: storage)
        }
    }
    public var environment: EnvironmentValues {
        get { storage.environment }
        set { makeUnique(); storage.environment = newValue }
    }
    public var opacity: Double {
        get { storage.opacity }
        set { makeUnique(); storage.opacity = newValue }
    }
    fileprivate init(port: CGContext,env: EnvironmentValues,alpha: CGFloat) {
        storage = Storage(port: port, env: env, alpha: alpha)
    }
    public mutating func translateBy(x: CGFloat,y: CGFloat) {
        makeUnique()
        storage.matrix = CGAffineTransformTranslate(storage.matrix,x,y)
    }
    public mutating func scaleBy(x: CGFloat,y: CGFloat) {
        makeUnique()
        storage.matrix = CGAffineTransformScale(storage.matrix,x,y)
    }
    public mutating func rotate(by angle: Angle) {
        makeUnique()
        storage.matrix = CGAffineTransformRotate(storage.matrix,CGFloat(angle.radians))
    }

    public func withCGContext(content: (CGContext) throws -> Void) rethrows {
        let port = storage.port
        port.saveGState()
        let old = CGContextIsPathEmpty(port) ? nil : CGContextCopyPath(port)
        defer {
            port.restoreGState()
            CGContextBeginPath(port)
            if let old = old { port.addPath(old) }
        }
        CGContextBeginPath(port)
        for (path,style,options) in storage.clips {
            CGContextSetShouldAntialias(port,style.isAntialiased)
            if options.contains(.inverse) { CGContextAddRect(port,CGContextGetClipBoundingBox(port)) }
            port.addPath(path)
            if style.isEOFilled || options.contains(.inverse) { CGContextEOClip(port) } else { CGContextClip(port) }
        }
        CGContextConcatCTM(port,storage.matrix)
        CGContextSetAlpha(port,storage.alpha*CGFloat(max(0,min(1,opacity))))
        try content(port)
    }
    public func fill(_ path: Path,with shading: Shading,style: FillStyle = FillStyle()) {
        draw(path,shading,style,nil)
    }
    public func stroke(_ path: Path,with shading: Shading,lineWidth: CGFloat = 1) {
        stroke(path,with:shading,style:StrokeStyle(lineWidth:lineWidth))
    }
    public func stroke(_ path: Path,with shading: Shading,style: StrokeStyle) {
        draw(path,shading,FillStyle(),style)
    }
    private func draw(_ path: Path,_ shading: Shading,_ fill: FillStyle,_ stroke: StrokeStyle?) {
        guard !path.isEmpty else { return }
        withCGContext { c in
            CGContextSetShouldAntialias(c,fill.isAntialiased)
            if let st = stroke {
                CGContextSetLineWidth(c,st.lineWidth)
                CGContextSetLineCap(c,st.lineCap)
                CGContextSetLineJoin(c,st.lineJoin)
                CGContextSetMiterLimit(c,st.miterLimit)
                if !st.dash.isEmpty { CGContextSetLineDash(c,st.dashPhase,st.dash,UInt32(st.dash.count)) }
            }
            let bounds = path.boundingRect
            let r = stroke.map { CGRectInset(bounds,-$0.lineWidth/2,-$0.lineWidth/2) } ?? bounds
            guard let box = shading.paint(environment,r) else { return }
            if !storage.filters.isEmpty {
                // R526: shadow and blur filters (R526Gestures.swift).
                if !_lbDrawFilters(stroke.map { path.strokedPath($0) } ?? path, box) { return }
            }
            c.saveGState(); defer { c.restoreGState() }
            if box.blend != 0 { _setBlendMode(c, box.blend) }
            let dc = _DrawContext()
            let shape = stroke.map { path.strokedPath($0) } ?? path
            for shadow in box.shadows where !shadow.style.isInner { shadow.draw(shape,dc) }
            CGContextBeginPath(c)
            let filled = box.gradient != nil || box.materialWhite != nil || box.glassBlurPoints != nil
            // (R566: the outline is made here, the context has no replacePathWithStrokedPath: a line with a gradient became a filled area)
            c.addPath(filled ? shape.cgPath : path.cgPath)
            if filled {
                if fill.isEOFilled { CGContextEOClip(c) } else { CGContextClip(c) }
                box.fill(r,dc)
            } else if stroke != nil {
                box.color.setStroke()
                CGContextStrokePath(c)
            } else {
                box.color.setFill()
                if fill.isEOFilled { CGContextEOFillPath(c) } else { CGContextFillPath(c) }
            }
            for shadow in box.shadows where shadow.style.isInner { shadow.draw(shape,dc) }
        }
    }
}
