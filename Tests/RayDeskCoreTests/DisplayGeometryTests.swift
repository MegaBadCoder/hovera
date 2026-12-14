import Testing
import CoreGraphics
@testable import RayDeskCore

private func overlaps(_ a: CGRect, _ b: CGRect) -> Bool {
    a.minX < b.maxX && b.minX < a.maxX && a.minY < b.maxY && b.minY < a.maxY
}

@Test func globalPointMapsUVToBoundsCorners() {
    let bounds = CGRect(x: 100, y: 50, width: 200, height: 100)
    #expect(globalPoint(uv: SIMD2(0, 0), in: bounds) == CGPoint(x: 100, y: 50))
    #expect(globalPoint(uv: SIMD2(1, 1), in: bounds) == CGPoint(x: 300, y: 150))
    #expect(globalPoint(uv: SIMD2(0.5, 0.5), in: bounds) == CGPoint(x: 200, y: 100))
}

@Test func uvOfPointOutsideBoundsIsNil() {
    let bounds = CGRect(x: 0, y: 0, width: 100, height: 100)
    #expect(uv(of: CGPoint(x: -1, y: 50), in: bounds) == nil)
    #expect(uv(of: CGPoint(x: 100, y: 50), in: bounds) == nil)
    #expect(uv(of: CGPoint(x: 50, y: 100), in: bounds) == nil)
}

@Test func uvRoundtripsThroughGlobalPoint() {
    let bounds = CGRect(x: 10, y: 20, width: 300, height: 150)
    let original = SIMD2<Double>(0.37, 0.82)
    let point = globalPoint(uv: original, in: bounds)
    let recovered = uv(of: point, in: bounds)
    #expect(recovered != nil)
    if let recovered {
        #expect(abs(recovered.x - original.x) < 1e-9)
        #expect(abs(recovered.y - original.y) < 1e-9)
    }
}

@Test func arrangeDisplaysOrdersRowByDescendingYaw() {
    let main = CGRect(x: 0, y: 500, width: 1440, height: 900)
    let yaws = [10.0, 30.0, -10.0].map { $0 * .pi / 180 }
    let sizes = [CGSize(width: 400, height: 300), CGSize(width: 400, height: 300), CGSize(width: 400, height: 300)]
    let result = arrangeDisplays(screenYaws: yaws, screenSizes: sizes, main: main, glasses: CGSize(width: 300, height: 200))
    #expect(result.screens.count == 3)
    #expect(result.screens[1].x < result.screens[0].x)
    #expect(result.screens[0].x < result.screens[2].x)
}

@Test func arrangeDisplaysScreensAreAdjacentAndTouchMainTop() {
    let main = CGRect(x: 0, y: 500, width: 1440, height: 900)
    let yaws = [20.0, 0.0, -20.0].map { $0 * .pi / 180 }
    let sizes = [CGSize(width: 400, height: 300), CGSize(width: 500, height: 350), CGSize(width: 350, height: 250)]
    let result = arrangeDisplays(screenYaws: yaws, screenSizes: sizes, main: main, glasses: CGSize(width: 300, height: 200))

    let order = [0, 1, 2]
    for i in 0..<(order.count - 1) {
        let a = result.screens[order[i]]
        let b = result.screens[order[i + 1]]
        #expect(a.x + sizes[order[i]].width == b.x)
    }
    for i in 0..<order.count {
        let origin = result.screens[order[i]]
        let bottom = origin.y + sizes[order[i]].height
        #expect(abs(bottom - main.minY) < 1)
    }
}

@Test func arrangeDisplaysGlassesLeftOfRowTopAlignedKeepsMainBottomEdgeFree() {
    let main = CGRect(x: 0, y: 0, width: 1512, height: 982)
    let sizes = [CGSize(width: 1920, height: 1080), CGSize(width: 1920, height: 1080)]
    let glasses = CGSize(width: 1600, height: 900)
    let result = arrangeDisplays(screenYaws: [0.4, -0.4], screenSizes: sizes, main: main, glasses: glasses)

    let rowLeft = result.screens.map(\.x).min()!
    let rowTop = result.screens.map(\.y).min()!
    #expect(result.glasses == CGPoint(x: rowLeft - glasses.width, y: rowTop))
    let glassesRect = CGRect(origin: result.glasses, size: glasses)
    #expect(glassesRect.maxY <= main.minY || glassesRect.minX >= main.maxX || glassesRect.maxX <= main.minX)
    #expect(glassesRect.minY < main.maxY)
}

@Test func arrangeDisplaysNoPairwiseOverlapForVaryingScreenCounts() {
    let main = CGRect(x: 0, y: 500, width: 1440, height: 900)
    let glassesSize = CGSize(width: 300, height: 200)

    for count in 1...4 {
        let yaws = (0..<count).map { Double($0 * 15 - 20) * .pi / 180 }
        let sizes = (0..<count).map { CGSize(width: 300 + $0 * 20, height: 200 + $0 * 10) }
        let result = arrangeDisplays(screenYaws: yaws, screenSizes: sizes, main: main, glasses: glassesSize)

        var rects: [CGRect] = [main, CGRect(origin: result.glasses, size: glassesSize)]
        for i in 0..<count {
            rects.append(CGRect(origin: result.screens[i], size: sizes[i]))
        }

        for i in 0..<rects.count {
            for j in (i + 1)..<rects.count {
                #expect(!overlaps(rects[i], rects[j]))
            }
        }
    }
}

@Test(arguments: [960, 1280, 1440])
func singleScaledScreenAvoidsOverlapWithViture(width: Int) {
    let main = CGRect(x: 0, y: 0, width: 1512, height: 982)
    let size = CGSize(width: width, height: width * 9 / 16)
    let glasses = CGSize(width: 1920, height: 1200)
    let result = arrangeDisplays(screenYaws: [0], screenSizes: [size], main: main, glasses: glasses)
    let rect = CGRect(origin: result.glasses, size: glasses)
    #expect(!overlaps(rect, main))
    #expect(rect.maxX == result.screens[0].x)
    #expect(rect.maxY > result.screens[0].y)
}

@Suite struct MixedResolutionCursorTests {
    private let center = CGRect(x: -960, y: -1080, width: 1920, height: 1080)
    private let left = CGRect(x: -2560, y: -900, width: 1600, height: 900)
    private let right = CGRect(x: 960, y: -720, width: 1280, height: 720)
    private let mac = CGRect(x: -756, y: 0, width: 1512, height: 982)
    private let glasses = CGRect(x: -4480, y: -900, width: 1920, height: 1200)

    private func move(_ previous: CGPoint, _ proposed: CGPoint, dx: CGFloat, dy: CGFloat = 0) -> CGPoint? {
        remappedCursor(previous: previous, proposed: proposed, delta: CGVector(dx: dx, dy: dy),
                       panels: [right, left, center], main: mac, glasses: glasses, preferredPanel: nil)
    }

    @Test func crossingEitherWayKeepsRelativeHeightAndHorizontalTravel() {
        let middle = CGPoint(x: 957, y: -540)
        let side = CGPoint(x: 963, y: -360)
        #expect(move(middle, CGPoint(x: side.x, y: middle.y), dx: 6) == side)
        #expect(move(side, CGPoint(x: middle.x, y: side.y), dx: -6) == middle)
        let bottom = CGPoint(x: 959, y: -1)
        #expect(move(bottom, CGPoint(x: 962, y: -1), dx: 3) == CGPoint(x: 962, y: -1))
    }

    @Test func pushingPastExposedEdgesOfTallerPanelReachesBothNeighbors() {
        let atLeft = CGPoint(x: center.minX, y: -972)
        let atRight = CGPoint(x: center.maxX - 1, y: -972)
        #expect(move(CGPoint(x: center.minX + 1, y: -972), atLeft, dx: -1) == nil)
        #expect(move(atLeft, atLeft, dx: -3) == CGPoint(x: left.maxX - 1, y: -810))
        #expect(move(atRight, atRight, dx: 3) == CGPoint(x: right.minX, y: -648))
        #expect(move(atLeft, atLeft, dx: 3) == nil)
        #expect(move(atRight, atRight, dx: 0, dy: -3) == nil)
    }

    @Test func sameHeightNeedsNoCorrectionEvenAtTheEdge() {
        let neighbor = center.offsetBy(dx: center.width, dy: 0)
        let edge = CGPoint(x: center.maxX - 1, y: -540)
        for proposed in [edge, CGPoint(x: neighbor.minX + 3, y: -540)] {
            let result = remappedCursor(previous: edge, proposed: proposed, delta: CGVector(dx: 4, dy: 0),
                                        panels: [center, neighbor], main: mac, glasses: glasses, preferredPanel: nil)
            #expect(result == nil)
        }
    }

    @Test func macAndGlassesTakePrecedenceAndOuterEdgeHasNoNeighbor() {
        let atBottom = CGPoint(x: 0, y: -1)
        #expect(move(atBottom, CGPoint(x: 0, y: 3), dx: 0, dy: 4) == CGPoint(x: 0, y: 1))
        let beforeGlasses = CGPoint(x: left.minX, y: -400)
        #expect(move(beforeGlasses, CGPoint(x: glasses.maxX - 3, y: -400), dx: -3) == beforeGlasses)
        let outer = CGPoint(x: right.maxX - 1, y: -400)
        #expect(move(outer, outer, dx: 3) == nil)
    }
}
