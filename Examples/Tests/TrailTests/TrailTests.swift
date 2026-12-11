import Serena
import SerenaRender
import SerenaTesting
import Testing

@testable import SerenaTrail

@Suite("Trail guide")
struct TrailTests {
  @Test("Route navigation wraps and restores an overview centered on the ridge")
  @AppActor
  func navigation() {
    let guide = TrailGuide()
    guide.chooseRoute(-1)
    #expect(guide.trail.title == "Elk Traverse")
    guide.select(4)
    guide.magnify(1)
    guide.magnify(1)
    guide.magnify(1)
    #expect(guide.zoom == 2)
    #expect(guide.stop.name == "High Camp")
    guide.chooseRoute(1)
    #expect(guide.stop.name == "Larch Ridge")
    #expect(guide.zoom == 0)
    for trail in Trail.trails {
      #expect(trail.bends.count == trail.stops.count - 1)
    }
  }

  @Test("Scale is isotropic and every route fits in the smallest window")
  func overview() {
    for size: SIMD2<Float> in [[716, 780], [896, 800], [1056, 900], [1536, 1080]] {
      let camera = MapCamera(size: size, focus: .zero, zoom: 0)
      let delta = camera.project([100, 100]) - camera.project(.zero)
      #expect(abs(delta.x - camera.kilometer) < 0.001)
      #expect(abs(delta.y - camera.kilometer) < 0.001)
      for trail in Trail.trails {
        for stop in trail.stops {
          #expect(camera.contains(camera.project(stop.point)))
        }
      }
    }
  }

  @Test("Projected marks remain clickable beside the ruler, compass and zoom controls")
  @AppActor
  func projectedClicks() async throws {
    for size: SIMD2<Float> in [[716, 780], [896, 800]] {
      let session = try await HeadlessSession(
        width: Int(size.x) + 384, height: Int(size.y), theme: .light
      ) { TrailView() }
      try await session.settle()
      for (index, trail) in Trail.trails.enumerated() {
        if index > 0 {
          #expect(try await session.press(id: "next-route"))
          try await session.settle()
        }
        let focus = trail.stops[2].point
        let overview = MapCamera(size: size, focus: focus, zoom: 0)
        let camera = MapCamera(size: size, focus: focus, zoom: 1)
        // Pine Creek is in view at minimum size but beyond the map at 1280 × 800.
        let mark = trail.stops[index == 0 && size.x == 896 ? 3 : 4]
        try await session.click(at: overview.project(mark.point) + [384, 0])
        try await session.settle()
        let initial = try await session.treeJSON()
        #expect(initial.contains("Map at \(mark.name)"))
        #expect(try await session.press(id: "leg-3"))
        #expect(try await session.press(id: "zoom-in"))
        try await session.settle()
        let projected = camera.project(mark.point)
        try #require(camera.contains(projected))
        let compass = camera.compassAnchor(for: trail)
        let ruler = camera.rulerAnchor(for: trail)
        let zoomBottom = size.y - camera.zoomBottomInset(for: trail)
        #expect(
          projected.x + 18 <= size.x - 28 - 44 || projected.y + 18 <= zoomBottom - 89
            || projected.y - 18 >= zoomBottom)
        #expect(abs(projected.x - compass.x) > 50 || abs(projected.y - compass.y) > 60)
        #expect(
          projected.x < ruler.x - 24 || projected.x > ruler.x + camera.kilometer + 24
            || abs(projected.y - ruler.y) > 40)
        try await session.click(at: projected + [384, 0])
        try await session.settle()
        let zoomed = try await session.treeJSON()
        #expect(zoomed.contains("Map at \(mark.name)"))
      }
    }
  }

  @Test("Map, profile and itinerary follow the same waypoint and route")
  @AppActor
  func explore() async throws {
    let session = try await HeadlessSession(width: 1280, height: 800, theme: .light) {
      TrailView()
    }
    try await session.settle()
    let png = try await session.snapPNG()
    #expect(png.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]))
    let tree = try await session.treeJSON()
    #expect(tree.contains("trail-guide"))
    #expect(tree.contains("Larch Ridge"))
    #expect(tree.contains("map-stop-2"))
    let ridge = try await session.framebuffer()

    #expect(try await session.press(id: "map-stop-2"))
    try await session.settle()
    let lake = try await session.framebuffer()
    #expect(PixelDiff.compare(ridge, lake).mismatchedPixels > 2_000)
    let changed = try await session.treeJSON()
    #expect(changed.contains("Profile at Mirror Lake"))
    #expect(changed.contains("Itinerary at Mirror Lake"))

    #expect(try await session.press(id: "profile-stop-4"))
    try await session.settle()
    let saddle = try await session.treeJSON()
    #expect(saddle.contains("Map at Elk Saddle"))
    #expect(try await session.press(id: "leg-5"))
    try await session.settle()
    let finish = try await session.treeJSON()
    #expect(finish.contains("Profile at Pine Creek"))

    #expect(try await session.press(id: "zoom-in"))
    try await session.settle()
    let zoomed = try await session.framebuffer()
    #expect(PixelDiff.compare(lake, zoomed).mismatchedPixels > 400_000)
    #expect(try await session.press(id: "zoom-out"))
    #expect(try await session.press(id: "next-route"))
    try await session.settle()
    let second = try await session.treeJSON()
    #expect(second.contains("Map at North Cove"))
    let switched = try await session.framebuffer()
    #expect(PixelDiff.compare(ridge, switched).mismatchedPixels > 10_000)
    #expect(try await session.press(id: "previous-route"))
    try await session.settle()
    let restored = try await session.treeJSON()
    #expect(restored.contains("Map at Larch Ridge"))
  }
}
