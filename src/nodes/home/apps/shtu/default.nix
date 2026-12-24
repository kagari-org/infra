{
  infra.modules = [
    {
      type = "home";
      module = {config, ...}: {
        sops.secrets.shtu-genai-account = {
          sopsFile = ./secrets.yaml;
          restartUnits = ["container@shtu.service"];
        };

        infra.services.shtu = {
          mounts."/run/secrets" = {};
          config = {pkgs, ...}: {
            networking.firewall.allowedTCPPorts = [1080 1081 5000];

            systemd.services.zju-connect = {
              wantedBy = ["multi-user.target"];
              wants = ["network-online.target"];
              after = ["network-online.target"];
              path = [(pkgs.callPackage ./_pkgs/zju-connect.nix {})];
              serviceConfig = {
                Restart = "on-failure";
                RestartSec = "5s";
                StateDirectory = "zju-connect";
                WorkingDirectory = "/var/lib/zju-connect";
              };
              script = ''
                zju-connect -config ${(pkgs.formats.toml {}).generate "config.toml" {
                  protocol = "atrust";
                  server_address = "vpn.shanghaitech.edu.cn";
                  auth_type = "auth/cas";
                  login_domain = "Shanghaitech.edu.cn";
                  client_data_file = "client_data.json";
                }}
              '';
            };

            systemd.services.genai2openai = {
              wantedBy = ["multi-user.target"];
              wants = ["network-online.target" "zju-connect.service"];
              after = ["network-online.target" "zju-connect.service"];
              path = [(pkgs.callPackage ./_pkgs/genai2openai.nix {})];
              environment = {
                HTTP_PROXY = "http://127.0.0.1:1081";
                HTTPS_PROXY = "http://127.0.0.1:1081";
              };
              serviceConfig = {
                Restart = "always";
                RestartSec = "5s";
              };
              script = ''
                exec genai2openai --account "$(cat ${config.sops.secrets.shtu-genai-account.path})" --port 5000
              '';
            };
          };
        };
      };
    }
  ];
}
