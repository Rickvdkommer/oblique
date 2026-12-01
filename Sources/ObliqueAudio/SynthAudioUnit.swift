import AVFoundation
import AudioToolbox
import ObliqueAUBridge
import ObliqueDSP

/// The Oblique synth as an in-process AUv3 instrument. All DSP lives in the C kernel;
/// the render block comes from the Objective-C bridge and never touches Swift.
public final class SynthAudioUnit: AUAudioUnit {
  public static let componentDescription = AudioComponentDescription(
    componentType: kAudioUnitType_MusicDevice,
    componentSubType: fourCC("obsy"),
    componentManufacturer: fourCC("Oblq"),
    componentFlags: 0,
    componentFlagsMask: 0
  )

  static let maxFrames: AUAudioFrameCount = 8192

  private static let registration: Void = {
    AUAudioUnit.registerSubclass(SynthAudioUnit.self, as: componentDescription, name: "Oblique: Synth", version: 1)
  }()

  public static func register() { _ = registration }

  let kernel: KernelHandle
  private let buffers: OpaquePointer
  private let kernelRenderBlock: AUInternalRenderBlock
  private var outputBus: AUAudioUnitBus
  private var busArray: AUAudioUnitBusArray!
  private var tree: AUParameterTree!

  public override init(componentDescription: AudioComponentDescription, options: AudioComponentInstantiationOptions = []) throws {
    let kernel = KernelHandle(pointer: ob_synth_create())
    self.kernel = kernel
    buffers = ObliqueBuffersCreate(UInt32(Self.maxFrames))
    kernelRenderBlock = ObliqueMakeSynthRenderBlock(kernel.pointer, buffers)
    outputBus = try AUAudioUnitBus(format: AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!)
    try super.init(componentDescription: componentDescription, options: options)
    outputBus.maximumChannelCount = 2
    busArray = AUAudioUnitBusArray(audioUnit: self, busType: .output, busses: [outputBus])
    tree = KernelParameters.tree(
      count: ob_synth_param_count(),
      info: { ob_synth_param_info($0, $1) },
      get: { ob_synth_get_param(kernel.pointer, $0) },
      set: { ob_synth_set_param(kernel.pointer, $0, $1) }
    )
    maximumFramesToRender = 4096
  }

  deinit {
    ob_synth_destroy(kernel.pointer)
    ObliqueBuffersDestroy(buffers)
  }

  public override var outputBusses: AUAudioUnitBusArray { busArray }

  public override var parameterTree: AUParameterTree? {
    get { tree }
    set {}
  }

  public override var channelCapabilities: [NSNumber]? { [0, 2] }

  public override var internalRenderBlock: AUInternalRenderBlock { kernelRenderBlock }

  public override func allocateRenderResources() throws {
    guard maximumFramesToRender <= Self.maxFrames else {
      throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioUnitErr_TooManyFramesToProcess))
    }
    try super.allocateRenderResources()
    ob_synth_prepare(kernel.pointer, outputBus.format.sampleRate, maximumFramesToRender)
  }

  public func attachInput(_ ring: OpaquePointer, slot: UInt32) {
    ob_synth_attach_input(kernel.pointer, slot, ring)
  }

  /// Before the engine starts: the transport whose clock the synth renders against.
  func attach(transport: KernelHandle) {
    ObliqueBuffersAttach(buffers, transport.pointer, nil)
  }
}
