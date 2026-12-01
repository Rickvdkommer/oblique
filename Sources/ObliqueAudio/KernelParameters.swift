import AudioToolbox
import ObliqueDSP

/// A C kernel pointer that is safe to share: every function called through it is
/// either lock-free (params, meters) or only used from the render thread.
struct KernelHandle: @unchecked Sendable {
  let pointer: OpaquePointer
}

public func fourCC(_ code: String) -> FourCharCode {
  code.utf8.reduce(0) { ($0 << 8) | FourCharCode($1) }
}

enum KernelParameters {
  static func tree(
    count: UInt32,
    info: (UInt32, UnsafeMutablePointer<ObParamInfo>) -> Bool,
    get: @escaping @Sendable (UInt32) -> Float,
    set: @escaping @Sendable (UInt32, Float) -> Void
  ) -> AUParameterTree {
    var parameters: [AUParameter] = []
    for id in 0..<count {
      var meta = ObParamInfo()
      guard info(id, &meta) else { continue }
      var flags: AudioUnitParameterOptions = [.flag_IsReadable, .flag_IsWritable, .flag_CanRamp]
      if meta.flags & UInt32(OB_PARAM_LOG) != 0 { flags.insert(.flag_DisplayLogarithmic) }
      let parameter = AUParameterTree.createParameter(
        withIdentifier: String(cString: meta.identifier),
        name: String(cString: meta.name),
        address: AUParameterAddress(id),
        min: meta.min,
        max: meta.max,
        unit: unit(meta.unit),
        unitName: nil,
        flags: flags,
        valueStrings: nil,
        dependentParameters: nil
      )
      parameter.value = meta.def
      parameters.append(parameter)
    }
    let tree = AUParameterTree.createTree(withChildren: parameters)
    tree.implementorValueObserver = { parameter, value in set(UInt32(parameter.address), value) }
    tree.implementorValueProvider = { parameter in get(UInt32(parameter.address)) }
    return tree
  }

  static func unit(_ unit: UInt32) -> AudioUnitParameterUnit {
    switch Int(unit) {
    case Int(OB_UNIT_HZ): .hertz
    case Int(OB_UNIT_SECONDS): .seconds
    case Int(OB_UNIT_MS): .milliseconds
    case Int(OB_UNIT_CENTS): .cents
    case Int(OB_UNIT_SEMITONES): .relativeSemiTones
    case Int(OB_UNIT_BPM): .BPM
    case Int(OB_UNIT_DB): .decibels
    case Int(OB_UNIT_BOOL): .boolean
    case Int(OB_UNIT_INDEXED): .indexed
    case Int(OB_UNIT_RATIO): .ratio
    case Int(OB_UNIT_PERCENT): .percent
    default: .generic
    }
  }
}
