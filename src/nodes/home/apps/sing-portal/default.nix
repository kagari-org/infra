{
  infra.modules = [
    {
      type = "home";
      module = {
        inputs',
        lib,
        nodes,
        config,
        ...
      }: {
        networking.nftables.tables.nixos-fw.content = lib.mkAfter ''
          chain sing-portal-output {
            type route hook output priority mangle; policy accept;
            socket cgroupv2 level 1 "singportal.slice" ct mark set ${toString nodes.home.singbox.direct}
          }
        '';
        sops.secrets.sing-portal-server-env = {
          sopsFile = ./secrets.yaml;
          reloadUnits = ["sing-portal.service"];
        };
        systemd.slices.singportal.wantedBy = ["nftables.service"];
        systemd.services.sing-portal = {
          wantedBy = ["multi-user.target"];
          after = ["network-online.target"];
          wants = ["network-online.target"];
          path = [inputs'.sing-portal.packages.default];
          script = ''
            exec sing-portal-server \
              --listen [::]:3015 \
              --agent-listen [::]:3016 \
              --db "$STATE_DIRECTORY/portal.db"
          '';
          serviceConfig = {
            Slice = "singportal.slice";
            EnvironmentFile = config.sops.secrets.sing-portal-server-env.path;
            StateDirectory = "sing-portal";
            Restart = "on-failure";
            RestartSec = "5s";
          };
        };
      };
    }
  ];
}
