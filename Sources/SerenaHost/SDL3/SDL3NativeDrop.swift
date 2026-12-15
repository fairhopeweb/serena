package import SerenaHostSPI
import Synchronization

extension SDL3WindowHost {
  package func installNativeDropBridge(_ bridge: any NativeDropBridge) {
    state.withLock { $0.nativeDropBridge = bridge }
    setNativeMacDropBridgeActive(true)
  }

  package func setNativeMacDropBridgeActive(_ active: Bool) {
    state.withLock { current in
      current.translator.resetDropBatch()
      current.translator.nativeMacDropBridgeActive = active
    }
  }
}
