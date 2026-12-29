{
  modules,
  config,
  ...
}: {
  infra.metrics = [
    {
      address = config.infra.nodes.turn.address;
      name = "coturn";
      port = 9641;
    }
  ];

  infra.nodes.turn = {
    dns = ["223.5.5.5" "119.29.29.29"];

    modules =
      (modules "nixos")
      ++ (modules "turn")
      ++ [
        ({
          config,
          modulesPath,
          pkgs,
          ...
        }: {
          # hardware
          imports = [(modulesPath + "/profiles/qemu-guest.nix")];
          boot.initrd.availableKernelModules = ["ata_piix" "uhci_hcd" "xen_blkfront" "vmw_pvscsi"];
          boot.initrd.kernelModules = ["nvme"];
          boot.loader = {
            efi = {
              efiSysMountPoint = "/boot/efi";
              canTouchEfiVariables = true;
            };
            grub = {
              enable = true;
              efiSupport = true;
              device = "nodev";
            };
          };
          fileSystems."/" = {
            device = "/dev/vda3";
            fsType = "ext4";
          };
          fileSystems."/boot/efi" = {
            device = "/dev/disk/by-uuid/0420-D9F6";
            fsType = "vfat";
          };

          # config
          networking.firewall = let
            port = config.services.coturn.listening-port;
            range = {
              from = config.services.coturn.min-port;
              to = config.services.coturn.max-port;
            };
          in {
            allowedUDPPortRanges = [range];
            allowedUDPPorts = [port];
            allowedTCPPortRanges = [range];
            allowedTCPPorts = [
              port
              222
              4430 # mtproto
            ];
          };
          sops.secrets.coturn-user = {
            sopsFile = ./secrets.yaml;
            owner = "turnserver";
            group = "turnserver";
            restartUnits = ["coturn.service"];
          };
          systemd.services.coturn.preStart = ''
            cat ${config.sops.secrets.coturn-user.path} >> "/run/coturn/turnserver.cfg"
          '';
          services.coturn = {
            enable = true;
            no-cli = true;
            lt-cred-mech = true;
            extraConfig = ''
              external-ip=47.107.121.218
              prometheus
              no-rfc5780
              no-stun-backward-compatibility
              response-origin-only-with-rfc5780
            '';
          };

          systemd.services.kagi-ssh = {
            wantedBy = ["multi-user.target"];
            wants = ["network-online.target"];
            after = ["network-online.target"];
            path = [pkgs.socat];
            serviceConfig.Restart = "always";
            script = "exec socat TCP-LISTEN:222,fork,reuseaddr TCP:kagi.kn:22";
          };

          systemd.services.xgram-mtproto = {
            wantedBy = ["multi-user.target"];
            wants = ["network-online.target"];
            after = ["network-online.target"];
            path = [pkgs.socat];
            serviceConfig.Restart = "always";
            script = "exec socat TCP-LISTEN:4430,fork,reuseaddr TCP:xgram.kn:4430";
          };
        })
      ];
  };
}
