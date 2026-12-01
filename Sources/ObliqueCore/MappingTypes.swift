import Foundation

public enum MappingSource: Hashable, Sendable, Codable {
  case feature(HandSide, HandFeature)

  public var side: HandSide {
    switch self {
    case .feature(let side, _): side
    }
  }
}

public enum MappingCurve: String, Sendable, Codable, CaseIterable {
  case linear
  /// Equal ratios per equal movement (min * (max/min)^t); for frequencies. Requires min > 0.
  case exponential
}

/// Follows a feature, with hold and pickup rules.
public struct Mapping: Identifiable, Sendable, Codable, Equatable {
  public var id: UUID
  public var enabled: Bool
  public var source: MappingSource
  /// Part of the source's 0...1 range that is used; values outside clamp to the ends.
  public var sourceRange: ClosedRange<Float>
  public var destination: ParamRef
  /// In parameter units (e.g. 150...16000 Hz).
  public var destinationRange: ClosedRange<Float>
  public var curve: MappingCurve
  public var invert: Bool

  public init(
    id: UUID = UUID(),
    enabled: Bool = true,
    source: MappingSource,
    sourceRange: ClosedRange<Float> = 0...1,
    destination: ParamRef,
    destinationRange: ClosedRange<Float>,
    curve: MappingCurve = .linear,
    invert: Bool = false
  ) {
    self.id = id
    self.enabled = enabled
    self.source = source
    self.sourceRange = sourceRange
    self.destination = destination
    self.destinationRange = destinationRange
    self.curve = curve
    self.invert = invert
  }
}

public enum PickupDirection: String, Sendable, Codable {
  /// The hand has to move up (source increasing) to reach the held value.
  case up
  case down
}

public enum MappingState: Sendable, Equatable {
  /// Disabled, or no value yet (its hand has never been in control).
  case inactive
  case following
  /// Holding `value` (destination units) because the hand left or the value was set from outside.
  case holding(value: Float)
  /// Hand is back but the parameter waits until the source crosses `sourceValue`.
  case waitingForPickup(value: Float, sourceValue: Float, direction: PickupDirection)
}

public struct MappingOutput: Sendable {
  /// Current value for every enabled destination, whether hand-driven or held.
  public var values: [ParamRef: Float]
  public var states: [UUID: MappingState]

  public init(values: [ParamRef: Float] = [:], states: [UUID: MappingState] = [:]) {
    self.values = values
    self.states = states
  }
}
