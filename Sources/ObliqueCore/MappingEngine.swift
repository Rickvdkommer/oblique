import Foundation

/// Turns hand readings into parameter values, with hold and pickup rules.
/// Not thread-safe: call from one serial queue.
public final class MappingEngine {
  public var mappings: [Mapping] {
    didSet {
      let ids = Set(mappings.map(\.id))
      runtimes = runtimes.filter { ids.contains($0.key) }
    }
  }
  private var runtimes: [UUID: Runtime] = [:]

  struct Runtime {
    var state = MappingState.inactive
    var lastValue: Float?
  }

  static let pickupTolerance: Float = 0.02

  public init(mappings: [Mapping]) {
    self.mappings = mappings
  }

  public func update(readings: [HandSide: HandReading], time: Double) -> MappingOutput {
    var output = MappingOutput()
    for mapping in mappings {
      guard mapping.enabled else {
        runtimes[mapping.id] = nil
        output.states[mapping.id] = .inactive
        continue
      }
      var runtime = runtimes[mapping.id] ?? Runtime()
      let value = follow(mapping, &runtime, readings[mapping.source.side])
      runtime.lastValue = value ?? runtime.lastValue
      runtimes[mapping.id] = runtime
      output.states[mapping.id] = runtime.state
      if let value {
        output.values[mapping.destination] = value
      }
    }
    return output
  }

  /// A change from outside (a UI slider, an effect being picked): enabled mappings to `ref`
  /// hold it until their hand picks it up.
  public func override(_ ref: ParamRef, value: Float) {
    for mapping in mappings where mapping.enabled && mapping.destination == ref {
      runtimes[mapping.id, default: Runtime()].state = .holding(value: value)
    }
  }

  public func resetStates() {
    runtimes = [:]
  }

  private func follow(_ mapping: Mapping, _ runtime: inout Runtime, _ reading: HandReading?) -> Float? {
    let source = reading.flatMap { Self.sourceValue(mapping.source, $0) }
    guard let reading, reading.status.isInControl, let live = source else {
      if let held = runtime.state.heldValue {
        runtime.state = .holding(value: held)
        return held
      }
      guard let value = source.map(mapping.value(forSource:)) ?? runtime.lastValue else {
        runtime.state = .inactive
        return nil
      }
      runtime.state = .holding(value: value)
      return value
    }

    let position = live.clamped(mapping.sourceRange.lowerBound, mapping.sourceRange.upperBound)
    switch runtime.state {
    case .inactive, .following:
      runtime.state = .following
      return mapping.value(forSource: live)
    case .holding(let value):
      let target = mapping.sourcePosition(forValue: value)
      if abs(position - target) <= Self.pickupTolerance {
        runtime.state = .following
        return mapping.value(forSource: live)
      }
      runtime.state = .waitingForPickup(value: value, sourceValue: target, direction: position < target ? .up : .down)
      return value
    case .waitingForPickup(let value, let target, let direction):
      let reached =
        switch direction {
        case .up: position >= target - Self.pickupTolerance
        case .down: position <= target + Self.pickupTolerance
        }
      guard reached else { return value }
      runtime.state = .following
      return mapping.value(forSource: live)
    }
  }

  static func sourceValue(_ source: MappingSource, _ reading: HandReading) -> Float? {
    switch source {
    case .feature(_, let feature): reading.features[feature]
    }
  }
}

extension MappingState {
  var heldValue: Float? {
    switch self {
    case .holding(let value), .waitingForPickup(let value, _, _): value
    case .inactive, .following: nil
    }
  }
}

extension Mapping {
  /// Destination value for a source value, through `sourceRange`, `invert` and `curve`.
  public func value(forSource source: Float) -> Float {
    let (low, high) = (sourceRange.lowerBound, sourceRange.upperBound)
    var t: Float = high > low ? ((source - low) / (high - low)).clamped() : (source >= high ? 1 : 0)
    if invert {
      t = 1 - t
    }
    let (minimum, maximum) = (destinationRange.lowerBound, destinationRange.upperBound)
    return curve == .exponential && minimum > 0
      ? minimum * pow(maximum / minimum, t)
      : minimum + t * (maximum - minimum)
  }

  /// The source value inside `sourceRange` that maps to `value`; values outside the destination range clamp.
  public func sourcePosition(forValue value: Float) -> Float {
    let (minimum, maximum) = (destinationRange.lowerBound, destinationRange.upperBound)
    let clamped = value.clamped(minimum, maximum)
    var t: Float =
      if maximum <= minimum { 0 }
      else if curve == .exponential && minimum > 0 { log(clamped / minimum) / log(maximum / minimum) }
      else { (clamped - minimum) / (maximum - minimum) }
    if invert {
      t = 1 - t
    }
    return sourceRange.lowerBound + t * (sourceRange.upperBound - sourceRange.lowerBound)
  }
}

extension HandStatus {
  /// Driving: in control, or in control with joints briefly below the confidence floor.
  var isInControl: Bool {
    self == .inControl || self == .lowConfidence
  }
}
