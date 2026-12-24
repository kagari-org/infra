{modules, ...}: {
  infra.nodes.pi = {
    system = "aarch64-linux";
    dns = ["223.5.5.5" "114.114.114.114"];
    # singbox.enable = true;

    modules =
      (modules "nixos")
      ++ [
        ({modulesPath, ...}: {
          # hardware
          imports = [
            (modulesPath + "/installer/scan/not-detected.nix")
          ];
          boot.initrd.availableKernelModules = ["xhci_pci" "usbhid"];
          boot.initrd.kernelModules = [];
          boot.kernelModules = [];
          boot.extraModulePackages = [];
          boot.loader.grub.enable = false;
          boot.loader.generic-extlinux-compatible.enable = true;
          fileSystems."/" = {
            device = "/dev/disk/by-uuid/44444444-4444-4444-8888-888888888888";
            fsType = "ext4";
          };
          networking.networkmanager.enable = true;
          systemd.network.wait-online.enable = false;
        })
      ];
  };
}
