//! Native Metal offscreen GPU context and synchronous frame submission helper.

use rune::render::{Gpu, OFFSCREEN_FORMAT, Offscreen, Renderer};
use rune::{Runtime, wgpu};

pub struct MetalOffscreen {
    pub gpu: Gpu,
    pub renderer: Renderer,
    pub target: Offscreen,
    pub backend_desc: String,
}

impl MetalOffscreen {
    /// Initializes a fresh headless Metal `Gpu`, `Renderer`, and GPU-resident offscreen
    /// texture (without CPU staging readback overhead).
    pub fn new(width_px: u32, height_px: u32) -> Self {
        let gpu = Gpu::headless();
        let info = gpu.adapter.get_info();
        assert_ne!(
            info.device_type,
            wgpu::DeviceType::Cpu,
            "expected hardware Metal GPU, got CPU adapter {:?}",
            info.name
        );
        let backend_desc = rune::describe_gpu(&gpu.device);
        let renderer = Renderer::new(&gpu.device, OFFSCREEN_FORMAT);
        let texture = gpu.device.create_texture(&wgpu::TextureDescriptor {
            label: Some("rune-fw-bench-offscreen"),
            size: wgpu::Extent3d {
                width: width_px,
                height: height_px,
                depth_or_array_layers: 1,
            },
            mip_level_count: 1,
            sample_count: 1,
            dimension: wgpu::TextureDimension::D2,
            format: OFFSCREEN_FORMAT,
            usage: wgpu::TextureUsages::RENDER_ATTACHMENT,
            view_formats: &[],
        });
        let target = Offscreen::from_texture(texture);
        Self { gpu, renderer, target, backend_desc }
    }

    /// Uploads dirty GPU resources, encodes the full offscreen Metal pass, submits the
    /// command buffer, and waits for real Metal GPU completion (`waitUntilCompleted`).
    #[inline]
    pub fn render_sync<S: 'static>(&mut self, rt: &mut Runtime<S>) {
        self.renderer.render_runtime_to_offscreen(
            &self.gpu.device,
            &self.gpu.queue,
            &self.target,
            rt,
        );
        self.gpu
            .device
            .poll(wgpu::PollType::wait_indefinitely())
            .expect("Metal GPU device poll failed");
    }
}
