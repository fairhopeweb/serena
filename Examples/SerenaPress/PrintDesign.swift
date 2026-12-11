import Serena

enum Motif: String, CaseIterable {
  case wave = "Wave"
  case pulse = "Pulse"
  case fold = "Fold"

  var title: String {
    switch self {
    case .wave: "Welle"
    case .pulse: "Puls"
    case .fold: "Falte"
    }
  }

  var plate: String {
    switch self {
    case .wave: "01"
    case .pulse: "02"
    case .fold: "03"
    }
  }
}

enum InkPair: String, CaseIterable {
  case zurich, citrus, flora, dusk, carbon

  var names: (String, String) {
    switch self {
    case .zurich: ("Vermilion", "Ultramarine")
    case .citrus: ("Marigold", "Pine")
    case .flora: ("Magenta", "Aubergine")
    case .dusk: ("Sky", "Indigo")
    case .carbon: ("Silver", "Carbon")
    }
  }

  var colors: (Color, Color) {
    switch self {
    case .zurich: (rgb(0xFA3A18), rgb(0x1339C9))
    case .citrus: (rgb(0xFFAE00), rgb(0x00694B))
    case .flora: (rgb(0xFF508A), rgb(0x5B1A60))
    case .dusk: (rgb(0x4EC4EB), rgb(0x4523B7))
    case .carbon: (rgb(0xA8A8A2), rgb(0x181817))
    }
  }
}

struct PrintDesign {
  var motif = Motif.wave
  var inks = InkPair.zurich
  var lines: Double = 20
  var amplitude: Double = 84
  var phase: Double = 36
  var marks = true
  var grid = false

  var description: String {
    let (first, second) = inks.names
    return "\(motif.title) • \(first) and \(second), \(Int(lines)) lines per plate"
  }

  mutating func vary() {
    lines = .random(in: 10...32).rounded()
    amplitude = .random(in: 42...100).rounded()
    phase = (phase + .random(in: 50...310).rounded()).truncatingRemainder(dividingBy: 360)
  }
}

func rgb(_ hex: Int) -> Color {
  .srgb(
    red: Float((hex >> 16) & 255) / 255,
    green: Float((hex >> 8) & 255) / 255,
    blue: Float(hex & 255) / 255
  )
}

enum Bench {
  static let ink = rgb(0x191A18)
  static let secondary = rgb(0x61625D)
  static let rim = rgb(0xDADAD4)
  static let panel = rgb(0xFCFCFA)
  static let table = rgb(0xE6E5DF)
  static let paper = rgb(0xFFFAEB)
  static let controls: Theme = {
    var theme = Theme.light
    theme.palette.accent = ink
    theme.palette.controlTrack = rim
    theme.palette.controlThumb = ink
    theme.palette.borderStrong = ink
    return theme
  }()
}
