import CoreGraphics
import Foundation

/// Where the quick-draw wheel puts its items and what the pointer is over. Items sit on one
/// ring, clockwise from straight up, evenly spaced; the search bubble is the hub. Points are
/// offsets from the wheel's centre with y up (AppKit's screen coordinates).
public struct WheelGeometry: Equatable, Sendable {
    public enum Target: Equatable, Sendable {
        /// Nothing: releasing here closes the wheel without pasting.
        case none
        /// The hub: releasing here opens the search.
        case search
        /// The item at this index.
        case item(Int)
    }

    /// An item's box: a thumbnail over its codename.
    public static let cell = CGSize(width: 92, height: 96)
    /// Room between neighbouring cells along the ring.
    public static let gap: CGFloat = 14
    public static let minRadius: CGFloat = 132
    /// The hub (search bubble) is a circle this far across.
    public static let hubRadius: CGFloat = 54
    /// How far past the cells the pointer still counts as on the wheel.
    public static let outerMargin: CGFloat = 70

    public let count: Int
    public let radius: CGFloat

    public init(count: Int) {
        self.count = max(0, count)
        // A ring long enough for every cell side by side, never smaller than `minRadius`.
        let circumference = CGFloat(self.count) * (Self.cell.width + Self.gap)
        radius = max(Self.minRadius, circumference / (2 * .pi))
    }

    /// Room below the ring for the hint line.
    public static let hintRoom: CGFloat = 34

    /// The square window the wheel needs, its centre the wheel's.
    public var side: CGFloat { 2 * (radius + max(Self.cell.width, Self.cell.height) / 2 + Self.hintRoom) }

    /// The hint line's distance below the centre: under the ring, or under the hub when the
    /// ring is empty.
    public var hintOffset: CGFloat {
        count == 0 ? Self.hubRadius + 18 : radius + Self.cell.height / 2 + 16
    }

    /// Item `index`'s direction, clockwise from straight up, in radians.
    public func angle(_ index: Int) -> Double {
        guard count > 0 else { return 0 }
        return 2 * Double.pi * Double(index) / Double(count)
    }

    /// The centre of item `index`'s cell.
    public func position(_ index: Int) -> CGPoint {
        let a = angle(index)
        return CGPoint(x: radius * CGFloat(sin(a)), y: radius * CGFloat(cos(a)))
    }

    /// What the pointer at `offset` from the centre is over: the hub, the item whose direction
    /// is nearest, or nothing once it is past the ring and its margin.
    public func target(at offset: CGPoint) -> Target {
        let distance = hypot(offset.x, offset.y)
        if distance <= Self.hubRadius { return .search }
        guard count > 0, distance <= radius + Self.cell.height / 2 + Self.outerMargin else { return .none }
        var a = atan2(Double(offset.x), Double(offset.y))
        if a < 0 { a += 2 * .pi }
        let step = 2 * Double.pi / Double(count)
        return .item(Int((a / step).rounded()) % count)
    }

    /// The point that puts a wheel of this size fully inside `bounds` as near to `pointer` as it
    /// can (the wheel opens on the pointer unless that is too near an edge).
    public func centre(near pointer: CGPoint, in bounds: CGRect) -> CGPoint {
        let half = side / 2
        func clamp(_ v: CGFloat, _ lo: CGFloat, _ hi: CGFloat) -> CGFloat { lo > hi ? (lo + hi) / 2 : min(max(v, lo), hi) }
        return CGPoint(x: clamp(pointer.x, bounds.minX + half, bounds.maxX - half),
                       y: clamp(pointer.y, bounds.minY + half, bounds.maxY - half))
    }
}
