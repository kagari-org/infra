{modules, ...}: {
  infra.modules = [
    {
      type = "home";
      module = {
        config,
        lib,
        ...
      }: {
        options.infra.agents = lib.mkOption {
          type = with lib.types;
            attrsOf (submodule {
              options.modules = lib.mkOption {
                type = listOf raw;
                default = [];
                description = "extra nixos modules imported into the agent container";
              };
            });
          default = {};
          description = "multica agent containers";
        };

        config = {
          sops.secrets.agents-multica-key = {
            sopsFile = ./secrets.yaml;
            restartUnits = map (name: "container@${name}.service") (lib.attrNames config.infra.agents);
          };
          sops.secrets.agents-llm-key = {
            sopsFile = ./secrets.yaml;
            restartUnits = map (name: "container@${name}.service") (lib.attrNames config.infra.agents);
          };
          sops.secrets.agents-dokploy-token = {
            sopsFile = ./secrets.yaml;
            restartUnits = map (name: "container@${name}.service") (lib.attrNames config.infra.agents);
          };

          infra.services =
            lib.mapAttrs (_: agent: {
              allow = [
                {
                  domain = "dokploy.kn";
                  port = 80;
                }
              ];
              mounts."/run/secrets" = {};
              config = {pkgs, ...} @ args: {
                imports = (modules "multica") ++ (modules "dokploy") ++ agent.modules;
                infra.dokploy.secretFile = config.sops.secrets.agents-dokploy-token.path;
                nix = {
                  nixPath = ["nixpkgs=${pkgs.path}"];
                  registry.p.to = {
                    type = "path";
                    path = "${pkgs.path}";
                  };
                  settings.experimental-features = ["nix-command" "flakes"];
                };
                environment.systemPackages = [
                  args.config.services.multica.package.cli
                  pkgs.git
                  pkgs.gh
                  pkgs.jq
                  pkgs.ripgrep
                  pkgs.curl
                  pkgs.omp
                ];
                systemd.tmpfiles.rules = [
                  "d /root/.omp/agent 0700 root root -"
                  "L+ /root/.omp/agent/models.yml - - - - ${pkgs.writeText "omp-models.yml" ''
                    providers:
                      llm:
                        baseUrl: https://llm.ani.llc/v1
                        apiKey: "!cat /run/secrets/agents-llm-key"
                        api: openai-responses
                        compat:
                          sessionHeader: x-opencode-session
                        discovery:
                          type: openai-models-list
                  ''}"
                ];
                systemd.services.multica = {
                  wantedBy = ["multi-user.target"];
                  wants = ["network-online.target"];
                  after = ["network-online.target"];
                  startLimitIntervalSec = 0;
                  path = [args.config.services.multica.package.cli pkgs.git pkgs.gh pkgs.omp];
                  serviceConfig = {
                    Restart = "always";
                    RestartSec = 10;
                  };
                  script = ''
                    export HOME=/root
                    multica config set server_url https://multica.ani.llc
                    multica config set app_url https://multica.ani.llc
                    cat /run/secrets/agents-multica-key | xargs multica login --token
                    multica daemon start --foreground
                  '';
                };
              };
            })
            config.infra.agents;
        };
      };
    }
  ];
}
