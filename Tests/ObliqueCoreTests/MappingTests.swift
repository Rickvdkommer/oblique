import Testing
@testable import ObliqueCore

struct MappingTests {
  func reading(_ side: HandSide, _ status: HandStatus = .inControl, _ features: [HandFeature: Float] = [:]) -> HandReading {
    HandReading(side: side, status: status, features: features)
  }

  let cutoff = Mapping(
    source: .feature(.right, .openness), destination: .fx(.filterCutoff),
    destinationRange: 150...16000, curve: .exponential)
  let grains = Mapping(source: .feature(.left, .openness), destination: .fx(.grainAmount), destinationRange: 0...1)
  let echo = Mapping(source: .feature(.left, .height), destination: .fx(.echoFeedback), destinationRange: 0.15...0.9)

  func near(_ a: Float?, _ b: Float, _ tolerance: Float = 1e-3) -> Bool {
    guard let a else { return false }
    return abs(a - b) <= tolerance * max(1, abs(b))
  }

  @Test func exponentialCurveAndItsInverse() {
    #expect(near(cutoff.value(forSource: 0), 150))
    #expect(near(cutoff.value(forSource: 1), 16000))
    #expect(near(cutoff.value(forSource: 0.5), 1549.19))
    #expect(near(cutoff.sourcePosition(forValue: 1549.19), 0.5))
    for source: Float in [0, 0.2, 0.7, 1] {
      #expect(near(cutoff.sourcePosition(forValue: cutoff.value(forSource: source)), source))
    }
  }

  @Test func linearCurveInvertAndItsInverse() {
    var mapping = echo
    #expect(near(mapping.value(forSource: 0.5), 0.525))
    mapping.invert = true
    #expect(near(mapping.value(forSource: 0.2), 0.75))
    #expect(near(mapping.sourcePosition(forValue: 0.75), 0.2))
    #expect(near(mapping.sourcePosition(forValue: 5), 0))
  }

  @Test func sourceRangeMakesADeadzone() {
    var mapping = grains
    mapping.sourceRange = 0.5...1
    #expect(mapping.value(forSource: 0.3) == 0)
    #expect(mapping.value(forSource: 0.5) == 0)
    #expect(near(mapping.value(forSource: 0.75), 0.5))
    #expect(mapping.value(forSource: 1.2) == 1)
    #expect(near(mapping.sourcePosition(forValue: 0.5), 0.75))
    #expect(mapping.sourcePosition(forValue: 0) == 0.5)
  }

  @Test func inactiveUntilTheHandIsFirstInControl() {
    let engine = MappingEngine(mappings: [echo, grains])
    let output = engine.update(readings: [.left: reading(.left, .arming)], time: 0)
    #expect(output.states[echo.id] == .inactive)
    #expect(output.states[grains.id] == .inactive)
    #expect(output.values.isEmpty)
  }

  @Test func followsWhileInControlAndHoldsWhenTheHandLeaves() {
    let engine = MappingEngine(mappings: [echo])
    var output = engine.update(readings: [.left: reading(.left, .inControl, [.height: 0.4])], time: 0)
    #expect(output.states[echo.id] == .following)
    #expect(near(output.values[.fx(.echoFeedback)], 0.45))
    output = engine.update(readings: [.left: reading(.left, .holding, [.height: 0.7])], time: 1)
    #expect(output.states[echo.id] == .holding(value: echo.value(forSource: 0.7)))
    #expect(near(output.values[.fx(.echoFeedback)], 0.675))
    output = engine.update(readings: [.left: reading(.left, .notSeen)], time: 2)
    #expect(near(output.values[.fx(.echoFeedback)], 0.675))
  }

  @Test func holdsRestoredValuesWhenStartedWhileTheHandIsAway() {
    let engine = MappingEngine(mappings: [echo])
    let output = engine.update(readings: [.left: reading(.left, .outsideZone, [.height: 0.2])], time: 0)
    #expect(near(output.values[.fx(.echoFeedback)], 0.3))
    #expect(output.states[echo.id] == .holding(value: echo.value(forSource: 0.2)))
  }

  @Test func picksUpOnlyWhenTheSourceCrossesTheHeldValue() {
    let engine = MappingEngine(mappings: [echo])
    _ = engine.update(readings: [.left: reading(.left, .inControl, [.height: 0.6])], time: 0)
    _ = engine.update(readings: [.left: reading(.left, .holding, [.height: 0.6])], time: 1)
    var output = engine.update(readings: [.left: reading(.left, .inControl, [.height: 0.2])], time: 2)
    let held = echo.value(forSource: 0.6)
    #expect(output.states[echo.id] == .waitingForPickup(value: held, sourceValue: echo.sourcePosition(forValue: held), direction: .up))
    #expect(near(output.values[.fx(.echoFeedback)], held))
    output = engine.update(readings: [.left: reading(.left, .inControl, [.height: 0.1])], time: 3)
    #expect(near(output.values[.fx(.echoFeedback)], held))
    output = engine.update(readings: [.left: reading(.left, .inControl, [.height: 0.5])], time: 4)
    #expect(near(output.values[.fx(.echoFeedback)], held))
    output = engine.update(readings: [.left: reading(.left, .inControl, [.height: 0.59])], time: 5)
    #expect(output.states[echo.id] == .following)
    #expect(near(output.values[.fx(.echoFeedback)], echo.value(forSource: 0.59)))
  }

  @Test func pickupFromAboveReportsDown() {
    let engine = MappingEngine(mappings: [echo])
    _ = engine.update(readings: [.left: reading(.left, .inControl, [.height: 0.3])], time: 0)
    _ = engine.update(readings: [.left: reading(.left, .holding, [.height: 0.3])], time: 1)
    var output = engine.update(readings: [.left: reading(.left, .inControl, [.height: 0.9])], time: 2)
    guard case .waitingForPickup(_, _, let direction) = output.states[echo.id] else {
      Issue.record("expected pickup")
      return
    }
    #expect(direction == .down)
    output = engine.update(readings: [.left: reading(.left, .inControl, [.height: 0.1])], time: 3)
    #expect(output.states[echo.id] == .following)
  }

  @Test func returningAtTheHeldValuePicksUpImmediately() {
    let engine = MappingEngine(mappings: [echo])
    _ = engine.update(readings: [.left: reading(.left, .inControl, [.height: 0.3])], time: 0)
    _ = engine.update(readings: [.left: reading(.left, .holding, [.height: 0.3])], time: 1)
    let output = engine.update(readings: [.left: reading(.left, .inControl, [.height: 0.31])], time: 2)
    #expect(output.states[echo.id] == .following)
  }

  @Test func deadzonePickupIsImmediateInsideTheDeadzone() {
    var mapping = grains
    mapping.sourceRange = 0.5...1
    let engine = MappingEngine(mappings: [mapping])
    _ = engine.update(readings: [.left: reading(.left, .inControl, [.openness: 0.3])], time: 0)
    _ = engine.update(readings: [.left: reading(.left, .holding, [.openness: 0.3])], time: 1)
    let output = engine.update(readings: [.left: reading(.left, .inControl, [.openness: 0.1])], time: 2)
    #expect(output.states[mapping.id] == .following)
  }

  @Test func overridePutsContinuousMappingsIntoPickup() {
    let engine = MappingEngine(mappings: [cutoff])
    _ = engine.update(readings: [.right: reading(.right, .inControl, [.openness: 0.5])], time: 0)
    engine.override(.fx(.filterCutoff), value: 5000)
    var output = engine.update(readings: [.right: reading(.right, .inControl, [.openness: 0.5])], time: 1)
    let target = cutoff.sourcePosition(forValue: 5000)
    #expect(output.states[cutoff.id] == .waitingForPickup(value: 5000, sourceValue: target, direction: .up))
    #expect(output.values[.fx(.filterCutoff)] == 5000)
    output = engine.update(readings: [.right: reading(.right, .inControl, [.openness: target + 0.05])], time: 2)
    #expect(output.states[cutoff.id] == .following)
  }

  @Test func overrideWhileTheHandIsAwayHoldsThenPicksUp() {
    let engine = MappingEngine(mappings: [echo])
    engine.override(.fx(.echoFeedback), value: 0.8)
    var output = engine.update(readings: [.left: reading(.left, .notSeen)], time: 0)
    #expect(output.values[.fx(.echoFeedback)] == 0.8)
    output = engine.update(readings: [.left: reading(.left, .inControl, [.height: 0.1])], time: 1)
    #expect(output.values[.fx(.echoFeedback)] == 0.8)
    guard case .waitingForPickup = output.states[echo.id] else {
      Issue.record("expected pickup")
      return
    }
  }

  @Test func disabledMappingsAreInactive() {
    var disabled = echo
    disabled.enabled = false
    let engine = MappingEngine(mappings: [disabled])
    let output = engine.update(readings: [.left: reading(.left, .inControl, [.height: 0.5])], time: 0)
    #expect(output.states[disabled.id] == .inactive)
    #expect(output.values[.fx(.echoFeedback)] == nil)
  }

  @Test func lastEnabledMappingWinsForADestination() {
    let other = Mapping(source: .feature(.right, .height), destination: .fx(.echoFeedback), destinationRange: 0...0.1)
    var disabled = Mapping(source: .feature(.right, .x), destination: .fx(.echoFeedback), destinationRange: 5...6)
    disabled.enabled = false
    let engine = MappingEngine(mappings: [echo, other, disabled])
    let readings = [
      HandSide.left: reading(.left, .inControl, [.height: 0.5]),
      .right: reading(.right, .inControl, [.height: 1, .x: 0.5]),
    ]
    #expect(near(engine.update(readings: readings, time: 0).values[.fx(.echoFeedback)], 0.1))
    engine.mappings = [other, echo]
    #expect(near(engine.update(readings: readings, time: 1).values[.fx(.echoFeedback)], 0.525))
  }

  @Test func replacingMappingsKeepsStatesByID() {
    let engine = MappingEngine(mappings: [echo, grains])
    _ = engine.update(readings: [.left: reading(.left, .inControl, [.height: 0.6, .openness: 0.5])], time: 0)
    _ = engine.update(readings: [.left: reading(.left, .holding, [.height: 0.6, .openness: 0.5])], time: 1)
    var edited = echo
    edited.destinationRange = 0.15...0.95
    engine.mappings = [edited]
    let output = engine.update(readings: [.left: reading(.left, .inControl, [.height: 0.1, .openness: 0.2])], time: 2)
    guard case .waitingForPickup(let value, _, .up) = output.states[echo.id] else {
      Issue.record("expected the held echo to wait for pickup")
      return
    }
    #expect(near(value, echo.value(forSource: 0.6)))
    #expect(output.states[grains.id] == nil)
    engine.mappings = [edited, grains]
    #expect(engine.update(readings: [.left: reading(.left, .inControl, [.openness: 0.2])], time: 3).states[grains.id] == .following)
  }

  @Test func resetStatesForgetsHolds() {
    let engine = MappingEngine(mappings: [echo])
    _ = engine.update(readings: [.left: reading(.left, .inControl, [.height: 0.6])], time: 0)
    _ = engine.update(readings: [.left: reading(.left, .holding, [.height: 0.6])], time: 1)
    engine.resetStates()
    let output = engine.update(readings: [.left: reading(.left, .inControl, [.height: 0.1])], time: 2)
    #expect(output.states[echo.id] == .following)
  }

}
