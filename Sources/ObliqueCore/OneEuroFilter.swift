/// Casiez, Roussel & Vogel's 1€ filter: a low-pass whose cutoff rises with speed,
/// so a still hand is steady and a moving hand has little lag.
public struct OneEuroFilter: Sendable {
  public var minCutoff: Float
  public var beta: Float
  public var dCutoff: Float
  private var previous: (value: Float, raw: Float, time: Double)?
  private var derivative: Float = 0

  public init(minCutoff: Float = 1.0, beta: Float = 1.0, dCutoff: Float = 1.0) {
    self.minCutoff = minCutoff
    self.beta = beta
    self.dCutoff = dCutoff
  }

  public mutating func filter(_ x: Float, time: Double) -> Float {
    guard let previous else {
      self.previous = (x, x, time)
      return x
    }
    let dt = Float(time - previous.time)
    guard dt > 0 else { return previous.value }
    derivative += Self.alpha(cutoff: dCutoff, dt: dt) * ((x - previous.raw) / dt - derivative)
    let cutoff = minCutoff + beta * abs(derivative)
    let value = previous.value + Self.alpha(cutoff: cutoff, dt: dt) * (x - previous.value)
    self.previous = (value, x, time)
    return value
  }

  public mutating func reset() {
    previous = nil
    derivative = 0
  }

  static func alpha(cutoff: Float, dt: Float) -> Float {
    1 / (1 + 1 / (2 * .pi * cutoff * dt))
  }
}
