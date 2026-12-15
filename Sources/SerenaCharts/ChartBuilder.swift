/// A heterogeneous collection of marks is evaluated once per chart update.
public enum ChartMark: Sendable {
  case bar(BarMark)
  case line(LineMark)
  case area(AreaMark)
  case point(PointMark)
  case rectangle(RectangleMark)
  case rule(RuleMark)
}

/// Use conditionals and ordinary Swift loops to declare the contents of a chart.
@resultBuilder
public enum ChartBuilder {
  public static func buildExpression(_ mark: BarMark) -> [ChartMark] { [.bar(mark)] }
  public static func buildExpression(_ mark: LineMark) -> [ChartMark] { [.line(mark)] }
  public static func buildExpression(_ mark: AreaMark) -> [ChartMark] { [.area(mark)] }
  public static func buildExpression(_ mark: PointMark) -> [ChartMark] { [.point(mark)] }
  public static func buildExpression(_ mark: RectangleMark) -> [ChartMark] { [.rectangle(mark)] }
  public static func buildExpression(_ mark: RuleMark) -> [ChartMark] { [.rule(mark)] }
  public static func buildExpression(_ mark: ChartMark) -> [ChartMark] { [mark] }
  public static func buildExpression(_ marks: [ChartMark]) -> [ChartMark] { marks }

  public static func buildBlock(_ parts: [ChartMark]...) -> [ChartMark] {
    parts.flatMap { $0 }
  }

  public static func buildOptional(_ marks: [ChartMark]?) -> [ChartMark] { marks ?? [] }
  public static func buildEither(first marks: [ChartMark]) -> [ChartMark] { marks }
  public static func buildEither(second marks: [ChartMark]) -> [ChartMark] { marks }

  public static func buildArray(_ groups: [[ChartMark]]) -> [ChartMark] {
    groups.flatMap { $0 }
  }
}
