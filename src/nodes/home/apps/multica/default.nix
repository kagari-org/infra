{modules, ...}: {
  infra.modules = [
    {
      type = "home";
      module = {config, ...}: {
        sops.secrets.multica-env = {
          sopsFile = ./secrets.yaml;
          restartUnits = ["container@multica.service"];
        };

        infra.services.multica = {
          metrics = [
            {
              name = "postgres";
              port = 9187;
            }
          ];
          mounts."/run/secrets" = {};
          config = {
            pkgs,
            lib,
            ...
          }: {
            imports = modules "multica";
            services.prometheus.exporters.postgres = {
              enable = true;
              runAsLocalSuperUser = true;
            };
            networking.firewall.allowedTCPPorts = [3000 9187];
            services.multica = {
              enable = true;
              environmentFile = config.sops.secrets.multica-env.path;
              frontend = {
                listenAddress = "::";
                publicUrl = "https://multica.ani.llc";
              };
              backend.publicUrl = "https://multica.ani.llc";
            };
            services.postgresql = {
              package = pkgs.postgresql_18;
              extensions = ps: [ps.pgvector];
            };
          };
        };
      };
    }
  ];
}
