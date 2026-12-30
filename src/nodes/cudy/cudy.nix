{modules, ...}: {
  infra.nodes.cudy = {
    system = "aarch64-linux";
    dns = ["223.5.5.5" "114.114.114.114"];
    singbox.enable = true;

    modules =
      (modules "nixos")
      ++ (modules "cudy")
      ++ [
        ({
          config,
          pkgs,
          lib,
          ...
        }: {
          # hardware
          boot.loader.grub.enable = false;
          boot.loader.systemd-boot.enable = false;
          boot.loader.generic-extlinux-compatible.enable = true;
          boot.kernelParams = [
            "console=ttyS0,115200n1"
            "earlycon=uart8250,mmio32,0x11000000"
            "pci=pcie_bus_perf"
            "coherent_pool=2M"
            "rootwait"
            "panic=10"
          ];
          boot.kernelModules = ["mt7996e"];
          boot.initrd.includeDefaultModules = lib.mkDefault false;
          boot.initrd.availableKernelModules = lib.mkForce [];
          boot.initrd.extraFirmwarePaths = [
            "mediatek/mt7987/i2p5ge-phy-pmb.bin"
            "mediatek/mt7987/i2p5ge-phy-DSPBitTb.bin"
          ];
          hardware.deviceTree.enable = true;
          hardware.deviceTree.name = "mediatek/mt7987b-cudy-tr3600-v1.dtb";
          hardware.enableRedistributableFirmware = true;

          fileSystems."/" = {
            device = "/dev/disk/by-label/nixos";
            fsType = "ext4";
            options = ["noatime" "errors=remount-ro"];
          };

          # MT7987 firmware has no real power-off; poweroff resets instead. Halt after unmount.
          systemd.services.systemd-poweroff = {
            overrideStrategy = "asDropin";
            unitConfig.SuccessAction = "halt-force";
          };

          # config
          networking.useDHCP = false;
          systemd.network.networks."40-wan" = {
            matchConfig.Name = "end0";
            DHCP = "ipv4";
            dhcpV4Config.UseDNS = false;
            ipv6AcceptRAConfig.UseDNS = false;
          };
          systemd.network.netdevs."10-wlan-handoff" = {
            netdevConfig = {
              Kind = "wlan";
              Name = "wlan-handoff";
            };
            wlanConfig = {
              PhysicalDevice = "phy0";
              Type = "ap";
            };
          };
          systemd.network.netdevs."10-wlan0" = {
            netdevConfig = {
              Kind = "wlan";
              Name = "wlan0";
            };
            wlanConfig = {
              PhysicalDevice = "phy0";
              Type = "ap";
            };
          };
          systemd.network.netdevs."10-wlan1" = {
            netdevConfig = {
              Kind = "wlan";
              Name = "wlan1";
            };
            wlanConfig = {
              PhysicalDevice = "phy0";
              Type = "ap";
            };
          };
        })
      ];
  };
}
