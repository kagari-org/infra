{ inputs, ... }: {
  infra.modules = [{
    type = "home";
    module = { config, ... }: {
      sops.secrets = {
        dokploy-db-password.sopsFile = ./secrets.yaml;
        dokploy-auth-secret.sopsFile = ./secrets.yaml;
        dokploy-encryption-key.sopsFile = ./secrets.yaml;
      };
      boot.kernelModules = [ "ip_vs" "ip_vs_rr" "vxlan" ];

      services.namae.records = [
        { name = "*.dokploy.kn."; type = "CNAME"; value = "dokploy.kn."; }
      ];
      infra.services.dokploy = {
        flags = [ "--system-call-filter=seccomp" "--system-call-filter=bpf" ];
        mounts."/run/secrets" = { };

        config = {
          imports = [ inputs.nix-dokploy.nixosModules.default ];

          networking.firewall.allowedTCPPorts = [ 80 ];
          systemd.network.networks."05-lo" = {
            matchConfig.Name = "lo";
            address = [ "192.0.2.1/32" ];
          };

          virtualisation.docker.enable = true;
          systemd.services.dokploy-stack = {
            startLimitIntervalSec = 0;
            serviceConfig = {
              Restart = "on-failure";
              RestartSec = "5s";
            };
          };
          services.dokploy = {
            enable = true;
            database.passwordFile = config.sops.secrets.dokploy-db-password.path;
            auth.secretFile = config.sops.secrets.dokploy-auth-secret.path;
            encryption.keyFile = config.sops.secrets.dokploy-encryption-key.path;
            swarm.advertiseAddress.command = "printf '%s\\n' 192.0.2.1";
            traefik.dynamicConfig.panel = {
              http = {
                routers.panel = {
                  rule = "Host(`dokploy.kn`)";
                  service = "panel";
                  entryPoints = [ "web" ];
                };
                services.panel.loadBalancer.servers = [
                  { url = "http://dokploy:3000"; }
                ];
              };
            };
          };
        };
      };
    };
  }];
}
