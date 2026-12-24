{
  infra.modules = [
    {
      type = "home";
      module = {
        infra.services.immich = {
          metrics = [
            {
              name = "postgres";
              port = 9187;
            }
            {
              name = "redis";
              port = 9121;
            }
          ];
          mounts."/data/immich" = {isReadOnly = false;};
          config = {pkgs, ...}: {
            services.postgresql.package = pkgs.postgresql_18;
            services.prometheus.exporters.postgres = {
              enable = true;
              runAsLocalSuperUser = true;
            };
            services.prometheus.exporters.redis.enable = true;
            networking.firewall.allowedTCPPorts = [9187 9121];
            services.immich = {
              enable = true;
              host = "::";
              mediaLocation = "/data/immich";
              openFirewall = true;
              machine-learning.enable = true;
              redis = {
                host = "127.0.0.1";
                port = 6379;
              };
            };
          };
        };
      };
    }
  ];
}
