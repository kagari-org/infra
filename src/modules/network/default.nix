{ config, lib, withSystem, ... }: let
  inherit (config) infra;
  # cryonet update: update inactive input, updating = true, deploy, switch slot, deploy, updating = false, deploy.
  slot = "a";
  updating = false;
in {
  infra.metrics = lib.concatMap (node:
    lib.optional (node.cryonet.bootstrap != null) { inherit (node) address; name = "caddy"; port = 9180; }
    ++ [
      { inherit (node) address; name = "bird"; port = 9324; }
      { inherit (node) address; name = "namae"; port = 9300; }
      { inherit (node) address; name = "cryonet"; port = if slot == "a" then 9301 else 9302; }
    ]) (lib.attrValues infra.nodes);

  infra.modules = [
    {
      type = "nixos";
      module = { lib, ... }: {
        options.infra.cryonet = {
          slot = lib.mkOption {
            type = lib.types.enum [ "a" "b" ];
          };
          updating = lib.mkOption {
            type = lib.types.bool;
          };
        };
        config.infra.cryonet = { inherit slot updating; };
      };
    }
    {
      type = "nixos";
      module = withSystem "x86_64-linux" ({ inputs', ... }: { config, pkgs, lib, node, name, ... }: let
        slot = config.infra.cryonet.slot;
        updating = config.infra.cryonet.updating;
      in {
        networking.useNetworkd = true;
        networking.resolvconf.enable = false;
        networking.nameservers = node.dns;
        services.resolved.enable = true;

        systemd.network.networks."99-ethernet-default-dhcp" = lib.mkIf config.networking.useDHCP {
          dhcpV4Config.UseDNS = false;
          dhcpV6Config.UseDNS = false;
          ipv6AcceptRAConfig.UseDNS = false;
        };
        systemd.network.networks."99-wireless-client-dhcp" = lib.mkIf config.networking.useDHCP {
          dhcpV4Config.UseDNS = false;
          dhcpV6Config.UseDNS = false;
          ipv6AcceptRAConfig.UseDNS = false;
        };
        # https://github.com/NixOS/nixpkgs/issues/69414
        systemd.network.networks."80-container-ve".enable = false;
        systemd.network.networks."40-container-ve" = {
          matchConfig = { Kind = "veth"; Name = "ve-*"; };
          linkConfig.RequiredForOnline = false;
          networkConfig = {
            DHCP = "no";
            LinkLocalAddressing = "ipv6";
            IPv6AcceptRA = false;
          };
        };

        networking.nftables.enable = true;
        networking.nftables.checkRuleset = false;
        networking.firewall.checkReversePath = false;
        networking.firewall.trustedInterfaces = [ "ca*" "cb*" ];
        networking.getaddrinfo.precedence."::ffff:0:0/96" = 100;

        boot.kernel.sysctl = {
          "net.ipv4.ip_forward" = 1;
          "net.ipv4.conf.all.rp_filter" = 0;
          "net.ipv6.conf.all.forwarding" = 1;
          "net.core.default_qdisc" = "fq";
          "net.ipv4.tcp_congestion_control" = "bbr";
        };

        # allow udp ports from cryonet
        networking.nftables.tables.nixos-fw.content = lib.mkBefore ''
          set cryonet-ports {
            type inet_service;
            flags dynamic;
            timeout 1d;
          }
          chain cryonet-output {
            type route hook output priority mangle; policy accept;
            socket cgroupv2 level 1 "cryonet.slice" add @cryonet-ports { udp sport }
            ${lib.optionalString node.singbox.enable ''
              socket cgroupv2 level 1 "cryonet.slice" ct mark set ${toString node.singbox.direct}
            ''}
          }
        '';
        networking.firewall.extraInputRules = ''
          udp dport @cryonet-ports accept
        '';

        services.namae.records = [
          {
            inherit name;
            type = "AAAA";
            from-interface = "re:^c[ab][0-9a-z]+$";
          }
        ];

        sops.secrets.cryonet-env = {
          sopsFile = ./secrets.yaml;
          restartUnits = if updating then [ "cryonet-a.service" "cryonet-b.service" ] else [ "cryonet-${slot}.service" ];
        };
        systemd.slices.cryonet.wantedBy = [ "nftables.service" ];
        environment.systemPackages = [
          (if slot == "a" then inputs'.cryonet-a.packages.default else inputs'.cryonet-b.packages.default)
          (pkgs.writeShellScriptBin "cryoc-a" ''
            CTL_PATH=/run/cryonet-a/cryonet-a.ctl exec ${inputs'.cryonet-a.packages.default}/bin/cryoc "$@"
          '')
          (pkgs.writeShellScriptBin "cryoc-b" ''
            CTL_PATH=/run/cryonet-b/cryonet-b.ctl exec ${inputs'.cryonet-b.packages.default}/bin/cryoc "$@"
          '')
        ];
        environment.variables.CTL_PATH = if slot == "a" then "/run/cryonet-a/cryonet-a.ctl" else "/run/cryonet-b/cryonet-b.ctl";
        systemd.services = {
          cryonet-a = {
            enable = slot == "a" || updating;
            wantedBy = [ "multi-user.target" ];
            after = [ "network.target" ];
            environment = {
              NODE_NAME = name;
              IPV6_PREFIX = "${node.ula-prefix}/64";
              SERVERS = infra.nodes
                |> lib.filterAttrs (n: x: n != name && x.cryonet.bootstrap != null)
                |> lib.attrValues
                |> lib.map (x: "wss://${x.cryonet.bootstrap}:16808")
                |> lib.concatStringsSep ",";
              CANDIDATE_FILTER_PREFIXES = "${node.ula-prefix}/64";
              CTL_PATH = "/run/cryonet-a/cryonet-a.ctl";
              INTERFACE_PREFIX = "ca";
              LISTEN = "0.0.0.0:2333";
              PERSIST_ID = "true";
              PERSIST_ID_FILE = "/run/cryonet-id";
              STUN_SERVERS = "stun:turn.s.kagari.org";
              METRICS_LISTEN = "[::]:9301";
            };
            serviceConfig = {
              Restart = "always";
              EnvironmentFile = config.sops.secrets.cryonet-env.path;
              ExecStart = "${inputs'.cryonet-a.packages.default}/bin/cryonet";
              Slice = "cryonet.slice";
              RuntimeDirectory = "cryonet-a";
            };
          };
          cryonet-b = {
            enable = slot == "b" || updating;
            wantedBy = [ "multi-user.target" ];
            after = [ "network.target" ];
            environment = {
              NODE_NAME = name;
              IPV6_PREFIX = "${node.ula-prefix}/64";
              SERVERS = infra.nodes
                |> lib.filterAttrs (n: x: n != name && x.cryonet.bootstrap != null)
                |> lib.attrValues
                |> lib.map (x: "wss://${x.cryonet.bootstrap}:16809")
                |> lib.concatStringsSep ",";
              CANDIDATE_FILTER_PREFIXES = "${node.ula-prefix}/64";
              CTL_PATH = "/run/cryonet-b/cryonet-b.ctl";
              INTERFACE_PREFIX = "cb";
              LISTEN = "0.0.0.0:2334";
              PERSIST_ID = "true";
              PERSIST_ID_FILE = "/run/cryonet-id";
              STUN_SERVERS = "stun:turn.s.kagari.org";
              METRICS_LISTEN = "[::]:9302";
            };
            serviceConfig = {
              Restart = "always";
              EnvironmentFile = config.sops.secrets.cryonet-env.path;
              ExecStart = "${inputs'.cryonet-b.packages.default}/bin/cryonet";
              Slice = "cryonet.slice";
              RuntimeDirectory = "cryonet-b";
            };
          };
          bird = {
            wants = [ "network-online.target" ];
            after = [ "network-online.target" ];
            startLimitIntervalSec = 0;
            serviceConfig.RestartSec = "5s";
          };
        };

        networking.firewall.allowedTCPPorts = lib.mkIf (node.cryonet.bootstrap != null) [ 16808 16809 ];
        sops.secrets.caddy-env = lib.mkIf (node.cryonet.bootstrap != null) {
          sopsFile = ./secrets.yaml;
          owner = "caddy";
          group = "caddy";
          restartUnits = [ "caddy.service" ];
        };
        services.caddy = lib.mkIf (node.cryonet.bootstrap != null) {
          enable = true;
          email = "void@anil.lc";
          package = pkgs.caddy.withPlugins {
            plugins = [ "github.com/caddy-dns/cloudflare@v0.2.4" ];
            hash = "sha256-5a5cpFl90pEWt0lUC4ZJQ7g+1//ZvsRhee64Dt9vh5o=";
          };
          environmentFile = config.sops.secrets.caddy-env.path;
          virtualHosts = lib.mkMerge [
            {
              # the admin API already serves prometheus metrics on 2019
              metrics = {
                hostName = ":9180";
                logFormat = null;
                extraConfig = ''
                  handle /metrics {
                    reverse_proxy 127.0.0.1:2019 {
                      header_up Host 127.0.0.1:2019
                    }
                  }
                '';
              };
            }
            (lib.mkIf (slot == "a" || updating) {
              cryonet-a = {
                hostName = "${node.cryonet.bootstrap}:16808";
                extraConfig = ''
                  reverse_proxy 127.0.0.1:2333
                  tls {
                    alpn http/1.1
                    dns cloudflare {$CLOUDFLARE_API_TOKEN}
                  }
                '';
              };
            })
            (lib.mkIf (slot == "b" || updating) {
              cryonet-b = {
                hostName = "${node.cryonet.bootstrap}:16809";
                extraConfig = ''
                  reverse_proxy 127.0.0.1:2334
                  tls {
                    alpn http/1.1
                    dns cloudflare {$CLOUDFLARE_API_TOKEN}
                  }
                '';
              };
            })
          ];
        };

        services.prometheus.exporters.bird.enable = true;
        services.bird = {
          enable = true;
          checkConfig = false;
          config = ''
            ipv6 table igp_a;
            ipv6 table igp_b;
            protocol device {}
            protocol kernel kernel6 {
                ipv6 {
                    import all;
                    export all;
                };
            }
            protocol pipe pipe6 {
                table igp_${slot};
                peer table master6;
                import none;
                export all;
            }

            ${lib.optionalString (slot == "a" || updating) ''
              protocol direct direct_a {
                interface "ca*";
                ipv6 {
                  table igp_a;
                  import filter {
                    if net ~ [ ${node.ula-prefix}/64+ ] then accept;
                    reject;
                  };
                };
              }

              protocol babel babel_a {
                randomize router id yes;
                include "/run/mesh-cost.d/a.conf";
                interface "ca*" {
                  type wired;
                  limit 4;
                  rxcost 30000;
                };
                ipv6 {
                  table igp_a;
                  import all;
                  export all;
                };
              }
            ''}
            ${lib.optionalString (slot == "b" || updating) ''
              protocol direct direct_b {
                interface "cb*";
                ipv6 {
                  table igp_b;
                  import filter {
                    if net ~ [ ${node.ula-prefix}/64+ ] then accept;
                    reject;
                  };
                };
              }

              protocol babel babel_b {
                randomize router id yes;
                include "/run/mesh-cost.d/b.conf";
                interface "cb*" {
                  type wired;
                  limit 4;
                  rxcost 30000;
                };
                ipv6 {
                  table igp_b;
                  import all;
                  export all;
                };
              }
            ''}
            include "/run/bird-services.d/*.conf";
          '';
        };
      });
    }
  ];
}
