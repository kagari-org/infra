{
  inputs,
  config,
  lib,
  modules,
  ...
}: {
  infra.metrics =
    lib.mapAttrsToList (_: node: {
      inherit (node) address;
      name = "node";
      port = 9101;
    })
    config.infra.nodes;

  infra.modules = [
    {
      type = "nixos";
      module = {
        lib,
        name,
        ...
      }: {
        imports =
          (modules "nix")
          ++ [inputs.sops-nix.nixosModules.sops];
        system.stateVersion = "25.05";
        # keeps secret generations for bind mounts of nixos containers
        sops.keepGenerations = 0;
        services.openssh.enable = true;
        networking.hostName = lib.mkDefault name;
        zramSwap.enable = true;
        services.prometheus.exporters.node = {
          enable = true;
          port = 9101;
        };
        nix.optimise.automatic = true;
        nix.gc = {
          automatic = true;
          dates = "weekly";
          options = "--delete-older-than 30d";
        };
        users = {
          mutableUsers = false;
          users.root = {
            hashedPassword = "$y$j9T$oNQT1.g7HSe/2/kjy8fw90$JVJwmgHoK3IutMkX4UMiH0TMpJfhz9maILb8NlFwZE6";
            openssh.authorizedKeys.keys = [
              "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJqu43h92/UcQLf+E7AnUqmjjdGLkcazB9Z9nNRferqD tablet"
              "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFyCo3ae+cHFFIuVZ8chegLq4Z0Zp8wH/6fVcsyDsJNg phone"
            ];
          };
        };

        # activate home manager
        systemd.services.home-manager = {
          wantedBy = ["multi-user.target"];
          wants = ["nix-daemon.socket"];
          after = ["nix-daemon.socket"];
          before = ["systemd-user-sessions.service"];
          unitConfig.RequiresMountsFor = "/root";
          script = ''
            PROFILE=/nix/var/nix/profiles/per-user/root/home-manager/activate
            if [ -x "$PROFILE" ]; then
              HOME=/root exec "$PROFILE"
            fi
          '';
        };
      };
    }
  ];
}
