{
  infra.modules = [
    {
      type = "home";
      module = {
        config,
        lib,
        metrics,
        ...
      }: {
        sops.secrets.grafana-admin = {
          sopsFile = ./secrets.yaml;
          restartUnits = ["container@monitoring.service"];
        };

        sops.secrets.grafana-secret-key = {
          sopsFile = ./secrets.yaml;
          restartUnits = ["container@monitoring.service"];
        };

        infra.services.monitoring = {
          filter = false;
          mounts."/run/secrets" = {};
          config = {
            networking.firewall.allowedTCPPorts = [3000];

            services.prometheus = {
              enable = true;
              scrapeConfigs =
                [
                  {
                    job_name = "prometheus";
                    static_configs = [{targets = ["127.0.0.1:9090"];}];
                  }
                  {
                    job_name = "grafana";
                    static_configs = [{targets = ["127.0.0.1:3000"];}];
                  }
                ]
                ++ lib.concatMap (name:
                  map (m: {
                    job_name =
                      if m.name == null
                      then name
                      else "${name}-${m.name}";
                    metrics_path = m.path;
                    static_configs = [{targets = ["${name}.kn:${toString m.port}"];}];
                  })
                  config.infra.services.${name}.metrics) (lib.attrNames config.infra.services)
                ++ lib.mapAttrsToList (job: ms: {
                  job_name = job;
                  metrics_path = (builtins.head ms).path;
                  static_configs = [{targets = map (m: "${m.address}:${toString m.port}") ms;}];
                }) (lib.groupBy (m: m.name) metrics);
            };

            systemd.services.grafana.serviceConfig.LoadCredential = [
              "grafana-admin:${config.sops.secrets.grafana-admin.path}"
              "grafana-secret-key:${config.sops.secrets.grafana-secret-key.path}"
            ];
            services.grafana = {
              enable = true;
              settings = {
                server = {
                  http_addr = "::";
                  root_url = "https://dash.kagari.org/";
                };
                security = {
                  admin_user = "Anillc";
                  admin_password = "$__file{/run/credentials/grafana.service/grafana-admin}";
                  secret_key = "$__file{/run/credentials/grafana.service/grafana-secret-key}";
                };
                analytics.reporting_enabled = false;
              };
              provision.datasources.settings.datasources = [
                {
                  name = "Prometheus";
                  type = "prometheus";
                  url = "http://127.0.0.1:9090";
                  isDefault = true;
                }
              ];
            };
          };
        };
      };
    }
  ];
}
