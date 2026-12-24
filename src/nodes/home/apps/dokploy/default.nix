{inputs, ...}: {
  infra.modules = [
    {
      type = "home";
      module = {
        config,
        pkgs,
        ...
      }: {
        sops.secrets = {
          dokploy-db-password = {
            sopsFile = ./secrets.yaml;
            restartUnits = ["container@dokploy.service"];
          };
          dokploy-auth-secret = {
            sopsFile = ./secrets.yaml;
            restartUnits = ["container@dokploy.service"];
          };
          dokploy-encryption-key = {
            sopsFile = ./secrets.yaml;
            restartUnits = ["container@dokploy.service"];
          };
        };
        boot.kernelModules = ["ip_vs" "ip_vs_rr" "vxlan"];

        services.namae.records = [
          {
            name = "*.dokploy.kn.";
            type = "CNAME";
            value = "dokploy.kn.";
          }
        ];
        infra.services.dokploy = {
          metrics = [
            {
              name = "cadvisor";
              port = 8081;
            }
          ];
          flags = ["--system-call-filter=seccomp" "--system-call-filter=bpf"];
          mounts."/run/secrets" = {};

          config = {pkgs, ...}: {
            imports = [inputs.nix-dokploy.nixosModules.default];

            networking.firewall.allowedTCPPorts = [80 8081];

            services.cadvisor = {
              enable = true;
              listenAddress = "0.0.0.0";
              port = 8081;
              extraOptions = [
                "--docker_only"
                "--containerd=/run/docker/containerd/containerd.sock"
                "--housekeeping_interval=30s"
                "--store_container_labels=false"
              ];
            };

            systemd.network.networks."05-lo" = {
              matchConfig.Name = "lo";
              address = ["192.0.2.1/32"];
            };

            virtualisation.docker.enable = true;
            systemd.services.dokploy-stack = {
              startLimitIntervalSec = 0;
              # TODO: remove this preStart block, patch/ and environment.NODE_OPTIONS
              # once https://github.com/Dokploy/dokploy/pull/6033 is released.
              preStart = ''
                ${pkgs.coreutils}/bin/mkdir -p /var/lib/dokploy/patch
                ${pkgs.coreutils}/bin/install -m 0644 ${./patch/preload.cjs} /var/lib/dokploy/patch/preload.cjs
              '';
              serviceConfig = {
                Restart = "on-failure";
                RestartSec = "5s";
              };
            };
            services.dokploy = {
              enable = true;
              # TODO: remove with patch/ once
              # https://github.com/Dokploy/dokploy/pull/6033 is released.
              environment.NODE_OPTIONS = "--require=/etc/dokploy/patch/preload.cjs";
              database.passwordFile = config.sops.secrets.dokploy-db-password.path;
              auth.secretFile = config.sops.secrets.dokploy-auth-secret.path;
              encryption.keyFile = config.sops.secrets.dokploy-encryption-key.path;
              swarm.advertiseAddress.command = "printf '%s\\n' 192.0.2.1";
              traefik.dynamicConfig.panel = {
                http = {
                  routers.panel = {
                    rule = "Host(`dokploy.kn`)";
                    service = "panel";
                    entryPoints = ["web"];
                  };
                  services.panel.loadBalancer.servers = [
                    {url = "http://dokploy:3000";}
                  ];
                };
              };
            };
          };
        };
      };
    }
  ];
}
