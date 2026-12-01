import AVFoundation
import AudioToolbox
import ObliqueAUBridge
import ObliqueDSP

/// The Oblique effects chain as an in-process AUv3 effect (FilterDemo render pattern).
public final class FXAudioUnit: AUAudioUnit {
  public static let componentDescription = AudioComponentDescription(
    componentType: kAudioUnitType_Effect,
    componentSubType: fourCC("obfx"),
    componentManufacturer: fourCC("Oblq"),
    componentFlags: 0,
    componentFlagsMask: 0
  )

  static let maxFrames: AUAudioFrameCount = 8192

  private static let registration: Void = {
    AUAudioUnit.registerSubclass(FXAudioUnit.self, as: componentDescription, name: "Oblique: FX", version: 1)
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

  public override init(componentDescription: AudioComponentDescription, options: AudioComponentInstantiationOptions = []) throws {
    let kernel = KernelHandle(pointer: ob_fx_create())
    self.kernel = kernel
    buffers = ObliqueBuffersCreate(UInt32(Self.maxFrames))
    kernelRenderBlock = ObliqueMakeFXRenderBlock(kernel.pointer, buffers)
    let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
    inputBus = try AUAudioUnitBus(format: format)
    outputBus = try AUAudioUnitBus(format: format)
    try super.init(componentDescription: componentDescription, options: options)
    inputBus.maximumChannelCount = 2
    outputBus.maximumChannelCount = 2
    inputArray = AUAudioUnitBusArray(audioUnit: self, busType: .input, busses: [inputBus])
    outputArray = AUAudioUnitBusArray(audioUnit: self, busType: .output, busses: [outputBus])
    tree = KernelParameters.tree(
      count: ob_fx_param_count(),
      info: { ob_fx_param_info($0, $1) },
      get: { ob_fx_get_param(kernel.pointer, $0) },
      set: { ob_fx_set_param(kernel.pointer, $0, $1) }
    )
    maximumFramesToRender = 4096
  }

  deinit {
    ob_fx_destroy(kernel.pointer)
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
  public override var tailTime: TimeInterval { ob_fx_tail_seconds(kernel.pointer) }
  public override var latency: TimeInterval { Double(ob_fx_latency_frames(kernel.pointer)) / outputBus.format.sampleRate }
  public override var internalRenderBlock: AUInternalRenderBlock { kernelRenderBlock }

  public override func allocateRenderResources() throws {
    guard maximumFramesToRender <= Self.maxFrames else {
      throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioUnitErr_TooManyFramesToProcess))
    }
    try super.allocateRenderResources()
    ob_fx_prepare(kernel.pointer, outputBus.format.sampleRate, maximumFramesToRender)
  }

  public func panic() {
    ob_fx_panic(kernel.pointer)
  }

  /// Before the engine starts: the transport whose clock the FX follow.
  func attach(transport: KernelHandle) {
    ObliqueBuffersAttach(buffers, transport.pointer, nil)
  }
}
