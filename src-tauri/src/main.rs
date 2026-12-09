// Entry point delegates to the library so integration tests can reuse it.

/// True when the machine is a virtual machine (VMware, VirtualBox, QEMU/KVM), read
/// from the DMI data before the webview starts.
fn running_in_vm() -> bool {
    const MARKERS: [&str; 6] = ["vmware", "virtualbox", "innotek", "qemu", "kvm", "bochs"];
    ["/sys/class/dmi/id/sys_vendor", "/sys/class/dmi/id/product_name", "/sys/class/dmi/id/board_vendor"]
        .iter()
        .filter_map(|path| std::fs::read_to_string(path).ok())
        .any(|value| {
            let value = value.to_lowercase();
            MARKERS.iter().any(|marker| value.contains(marker))
        })
}

fn main() {
    // Privileged mode: pkexec starts this same program again, under the polkit
    // action of the package, to do what needs the administrator. It has to be
    // checked before Tauri starts, because it never opens a window.
    let args: Vec<String> = std::env::args().collect();
    if args.len() == 3 && args[1] == "--run-ops" {
        std::process::exit(soplos_kernel_installer_lib::run_ops_file(&args[2]));
    }

    // What apt runs after an update, as root and without a window: signs what
    // was left without a signature.
    if args.len() == 2 && args[1] == "--sign-boot" {
        std::process::exit(soplos_kernel_installer_lib::sign_boot());
    }

    // What the package runs after it is installed or updated, as root and
    // without a window: patches the sources of the NVIDIA driver.
    if args.len() == 2 && args[1] == "--patch-nvidia" {
        std::process::exit(soplos_kernel_installer_lib::patch_nvidia_after_install());
    }

    // WebKitGTK's DMA-BUF renderer can leave the window blank on virtual GPUs, and
    // turning it off makes WebKitGTK 2.54 draw only the parts that change, so the
    // window shows in pieces. In a virtual machine the renderer stays on and uses
    // shared memory instead of the GPU. On real hardware nothing is set: WebKitGTK
    // uses its own renderer, and forcing shared memory there left images black.
    if running_in_vm()
        && std::env::var_os("WEBKIT_DISABLE_DMABUF_RENDERER").is_none()
        && std::env::var_os("WEBKIT_DMABUF_RENDERER_FORCE_SHM").is_none()
    {
        std::env::set_var("WEBKIT_DMABUF_RENDERER_FORCE_SHM", "1");
    }

    soplos_kernel_installer_lib::run();
}
