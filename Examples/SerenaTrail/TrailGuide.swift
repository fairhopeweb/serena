import Observation
import Serena

struct Waypoint {
  let name: String
  let distance: String
  let altitude: Int
  let point: SIMD2<Float>

  init(_ name: String, _ km: String, _ altitude: Int, _ x: Float, _ y: Float) {
    self.name = name
    self.distance = km
    self.altitude = altitude
    self.point = SIMD2(x, y)
  }

  var elevation: String { "\(altitude / 1000),\(altitude % 1000) m" }
}

struct Trail {
  let title: String
  let grade: String
  let climb: Int
  let duration: String
  let stops: [Waypoint]
  /// Interior bends for each leg, in survey coordinates.
  let bends: [[SIMD2<Float>]]

  var length: String { stops.last?.distance ?? "0" }

  static let trails: [Trail] = [ridge, lake, pass]
  private static let gate = Waypoint("Cedar Gate", "0.0", 1540, 123, 635)
  private static let shore = Waypoint("Mirror Lake", "3.1", 1810, 274, 419)

  private static let ridge = Trail(
    title: "Larch Ridge", grade: "Challenging", climb: 940, duration: "5h 20m",
    stops: [
      gate, shore,
      Waypoint("Larch Ridge", "6.8", 2364, 473, 187),
      Waypoint("Elk Saddle", "9.5", 2120, 680, 325),
      Waypoint("Pine Creek", "12.4", 1650, 736, 621),
    ],
    bends: [
      toLake,
      [
        [292, 391], [281, 367], [288, 344], [307, 330], [304, 313], [337, 296],
        [319, 288], [353, 269], [333, 264], [364, 249], [366, 225], [379, 221],
        [386, 202], [402, 209], [423, 196], [436, 202], [450, 189],
      ],
      [
        [503, 173], [517, 180], [545, 172], [553, 202], [568, 213], [585, 211],
        [598, 226], [596, 245], [612, 254], [622, 276], [650, 271], [647, 290],
        [668, 293], [663, 305],
      ],
      [
        [696, 353], [683, 372], [692, 389], [680, 409], [646, 421], [646, 443],
        [619, 452], [603, 476], [636, 481], [611, 492], [654, 505], [640, 517],
        [675, 533], [697, 530], [717, 543], [708, 559], [725, 571], [722, 593],
      ],
    ]
  )

  private static let toLake: [SIMD2<Float>] = [
    [139, 614], [139, 593], [169, 576], [171, 557], [185, 551], [208, 563],
    [227, 549], [234, 521], [221, 511], [247, 506], [235, 493], [266, 485],
    [279, 464], [263, 445],
  ]

  private static let lake = Trail(
    title: "Mirror Lake", grade: "Moderate", climb: 425, duration: "3h 10m",
    stops: [
      gate, shore,
      Waypoint("North Cove", "5.4", 1835, 219, 197),
      Waypoint("Spruce Bend", "7.2", 1720, 91, 345),
      Waypoint("West Fork", "8.6", 1570, 82, 530),
    ],
    bends: [
      toLake,
      [
        [292, 391], [281, 367], [288, 344], [307, 330], [304, 313], [312, 292],
        [281, 253], [285, 226], [267, 202], [247, 207],
      ],
      [[195, 202], [173, 220], [153, 215], [115, 262], [120, 284], [95, 318]],
      [[92, 363], [113, 379], [103, 408], [120, 434], [88, 467], [97, 490]],
    ]
  )

  private static let pass = Trail(
    title: "Elk Traverse", grade: "Strenuous", climb: 995, duration: "6h 05m",
    stops: [
      gate, shore,
      Waypoint("Alder Pass", "6.5", 2160, 434, 346),
      Waypoint("Elk Saddle", "9.1", 2120, 680, 325),
      Waypoint("High Camp", "13.8", 2280, 719, 120),
    ],
    bends: [
      toLake,
      [[313, 427], [337, 388], [352, 393], [377, 370], [397, 388], [418, 351]],
      [[455, 359], [490, 341], [525, 380], [576, 379], [612, 334], [641, 346]],
      [
        [671, 300], [698, 261], [742, 240], [733, 220], [752, 193], [740, 187],
        [778, 162], [746, 164], [765, 145], [739, 145],
      ],
    ]
  )
}

@AppActor
@Observable
final class TrailGuide {
  private(set) var route = 0
  private(set) var selected = 2
  private(set) var zoom = 0

  var trail: Trail { Trail.trails[route] }
  var stop: Waypoint { trail.stops[selected] }

  func chooseRoute(_ offset: Int) {
    let count = Trail.trails.count
    route = (route + count + offset % count) % count
    selected = 2
    zoom = 0
  }

  func select(_ index: Int) {
    guard trail.stops.indices.contains(index) else { return }
    selected = index
  }

  func magnify(_ delta: Int) {
    zoom = min(2, max(0, zoom + delta))
  }
}
