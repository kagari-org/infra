{
  infra.modules = [
    {
      type = "home";
      module = {
        infra.services.atuin = {
          metrics = [
            {
              name = "postgres";
              port = 9187;
            }
          ];
          config = {
            pkgs,
            lib,
            ...
          }: {
            services.postgresql.package = pkgs.postgresql_18;
            services.prometheus.exporters.postgres = {
              enable = true;
              runAsLocalSuperUser = true;
            };
            networking.firewall.allowedTCPPorts = [9187];
            services.atuin = {
              enable = true;
              host = "::";
              openFirewall = true;
            };
          };
        };
      };
    }
  ];
}
