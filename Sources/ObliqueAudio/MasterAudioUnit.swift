import AVFoundation
import AudioToolbox
import ObliqueAUBridge
import ObliqueDSP

/// The last stage of the graph as an in-process AUv3 effect: it runs the transport, renders the
/// groove and mixes it with the melodic bus (pump, pad high-pass, whole-mix filter, limiter).
public final class MasterAudioUnit: AUAudioUnit {
  public static let componentDescription = AudioComponentDescription(
    componentType: kAudioUnitType_Effect,
    componentSubType: fourCC("obms"),
    componentManufacturer: fourCC("Oblq"),
    componentFlags: 0,
    componentFlagsMask: 0
  )

  static let maxFrames: AUAudioFrameCount = 8192

  private static let registration: Void = {
    AUAudioUnit.registerSubclass(MasterAudioUnit.self, as: componentDescription, name: "Oblique: Master", version: 1)
  }()

  public static func register() { _ = registration }

  let kernel: KernelHandle
  private let buffers: OpaquePointer
  private let kernelRenderBlock: AUInternalRenderBlock
  private var inputBus: AUAudioUnitBus
  private var outputBus: AUAudioUnitBus
  private var inputArray: AUAudioUnitBusArray!
  private var outputArray: AUAudioUnitBusArray!
  private var tree: AUParameterTree!
  private var transport: KernelHandle?
  private var groove: KernelHandle?

  public override init(componentDescription: AudioComponentDescription, options: AudioComponentInstantiationOptions = []) throws {
    let kernel = KernelHandle(pointer: ob_master_create())
    self.kernel = kernel
    buffers = ObliqueBuffersCreate(UInt32(Self.maxFrames))
    kernelRenderBlock = ObliqueMakeMasterRenderBlock(kernel.pointer, buffers)
    let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
    inputBus = try AUAudioUnitBus(format: format)
    outputBus = try AUAudioUnitBus(format: format)
    try super.init(componentDescription: componentDescription, options: options)
    inputBus.maximumChannelCount = 2
    outputBus.maximumChannelCount = 2
    inputArray = AUAudioUnitBusArray(audioUnit: self, busType: .input, busses: [inputBus])
    outputArray = AUAudioUnitBusArray(audioUnit: self, busType: .output, busses: [outputBus])
    tree = KernelParameters.tree(
      count: ob_master_param_count(),
      info: { ob_master_param_info($0, $1) },
      get: { ob_master_get_param(kernel.pointer, $0) },
      set: { ob_master_set_param(kernel.pointer, $0, $1) }
    )
    maximumFramesToRender = 4096
  }

  deinit {
    ob_master_destroy(kernel.pointer)
    ObliqueBuffersDestroy(buffers)
  }

  public override var inputBusses: AUAudioUnitBusArray { inputArray }
  public override var outputBusses: AUAudioUnitBusArray { outputArray }

  public override var parameterTree: AUParameterTree? {
    get { tree }
    set {}
  }

  public override var channelCapabilities: [NSNumber]? { [2, 2] }
  public override var canProcessInPlace: Bool { true }
  public override var tailTime: TimeInterval { 0.01 }
  public override var latency: TimeInterval { Double(ob_master_latency_frames(kernel.pointer)) / outputBus.format.sampleRate }
  public override var internalRenderBlock: AUInternalRenderBlock { kernelRenderBlock }

  /// Before the engine starts: the transport this unit drives and the groove it renders.
  func attach(transport: KernelHandle, groove: KernelHandle) {
    self.transport = transport
    self.groove = groove
    ObliqueBuffersAttach(buffers, transport.pointer, groove.pointer)
  }

  public override func allocateRenderResources() throws {
    guard maximumFramesToRender <= Self.maxFrames else {
      throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioUnitErr_TooManyFramesToProcess))
    }
    try super.allocateRenderResources()
    let rate = outputBus.format.sampleRate
    ob_master_prepare(kernel.pointer, rate, maximumFramesToRender)
    if let transport { ob_transport_prepare(transport.pointer, rate) }
    if let groove { ob_groove_prepare(groove.pointer, rate, maximumFramesToRender) }
  }
}
