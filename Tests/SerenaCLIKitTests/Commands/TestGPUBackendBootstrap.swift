import SerenaGPU

internal func ensureTestGPUBackendRegistered() {
  SerenaGPUBackend.registerAsDefaultPipelineBackend()
}
