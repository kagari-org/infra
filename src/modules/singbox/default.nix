{
  config,
  lib,
  ...
}: {
  infra.metrics =
    lib.mapAttrsToList (_: node: {
      inherit (node) address;
      name = "singbox";
      port = 9102;
    })
    (lib.filterAttrs (_: node: node.singbox.enable) config.infra.nodes);
  infra.modules = [
    {
      type = "nixos";
      module = {
        inputs',
        config,
        pkgs,
        lib,
        node,
        name,
        nodes,
        ...
      }: let
        template = pkgs.writeText "sing-box-template.json" (lib.generators.toJSON {} {
          log.level = "warn";
          experimental.clash_api.external_controller = "127.0.0.1:9090";
          ntp = {
            enabled = true;
            # ntp.aliyun.com
            server = "203.107.6.88";
            interval = "5m";
            detour = "s_direct";
          };
          services = [
            {
              type = "api";
              tag = "s_api";
              listen = "127.0.0.1";
              listen_port = 9091;
            }
          ];

          route = {
            find_process = true;
            rule_set = [
              {
                type = "local";
                tag = "s_geoip-cn";
                format = "binary";
                path = "${pkgs.sing-geoip}/share/sing-box/rule-set/geoip-cn.srs";
              }
              {
                type = "local";
                tag = "s_geosite-cn";
                format = "binary";
                path = "${pkgs.sing-geosite}/share/sing-box/rule-set/geosite-geolocation-cn.srs";
              }
            ];

            rules = [
              {action = "sniff";}
              {
                action = "hijack-dns";
                protocol = "dns";
              }
              {
                domain_suffix = ["steamcontent.com" "steamcdn-a.akamaihd.net"];
                outbound = "s_direct";
              }
              {
                rule_set = "s_geoip-cn";
                outbound = "s_direct";
              }
              {
                rule_set = "s_geosite-cn";
                outbound = "s_direct";
              }
              {
                ip_is_private = true;
                outbound = "s_direct";
              }

              {
                domain = "la13-idrive.kagari.org";
                outbound = "s_direct";
              }
              {
                domain = "sg01-idrive.kagari.org";
                outbound = "s_direct";
              }
            ];
            final = "s_out";
            auto_detect_interface = true;
            # resolve domains of outbound addresses
            default_domain_resolver = "s_local";
          };

          dns = {
            servers = [
              {
                tag = "s_local";
                type = "udp";
                server = "223.5.5.5";
              }
              {
                tag = "s_cf";
                type = "https";
                server = "1.0.0.1";
                tls.server_name = "cloudflare-dns.com";
                detour = "s_out";
              }
              {
                tag = "s_cf2";
                type = "https";
                server = "1.1.1.1";
                tls.server_name = "cloudflare-dns.com";
                detour = "s_out";
              }
              {
                tag = "s_google";
                type = "https";
                server = "8.8.8.8";
                tls.server_name = "dns.google";
                detour = "s_out";
              }
              {
                tag = "s_quad9";
                type = "https";
                server = "9.9.9.9";
                tls.server_name = "dns.quad9.net";
                detour = "s_out";
              }
            ];
            rules = [
              {
                rule_set = "s_geosite-cn";
                action = "route";
                server = "s_local";
              }

              {
                domain_suffix = "kagari.org";
                action = "route";
                server = "s_local";
              }
              {
                domain_suffix = ["steamcontent.com" "steamcdn-a.akamaihd.net"];
                action = "route";
                server = "s_local";
              }

              # race
              {
                query_type = ["A" "AAAA"];
                action = "evaluate";
                server = "s_cf";
                tag = "r_cf";
              }
              {
                query_type = ["A" "AAAA"];
                action = "evaluate";
                server = "s_cf2";
                tag = "r_cf2";
              }
              {
                query_type = ["A" "AAAA"];
                action = "evaluate";
                server = "s_google";
                tag = "r_google";
              }
              {
                query_type = ["A" "AAAA"];
                action = "evaluate";
                server = "s_quad9";
                tag = "r_quad9";
              }

              {
                match_response = "r_cf";
                ip_accept_any = true;
                action = "respond";
                race = true;
              }
              {
                match_response = "r_cf2";
                ip_accept_any = true;
                action = "respond";
                race = true;
              }
              {
                match_response = "r_google";
                ip_accept_any = true;
                action = "respond";
                race = true;
              }
              {
                match_response = "r_quad9";
                ip_accept_any = true;
                action = "respond";
                race = true;
              }

              {
                action = "route";
                server = "s_cf";
              }
            ];
            final = "s_cf";
          };

          inbounds = [
            {
              type = "tproxy";
              tag = "s_tproxy-in";
              listen_port = 9898;
            }
            {
              type = "mixed";
              tag = "s_mmixed-in";
              listen_port = 7897;
            }
          ];
        });
      in {
        config = lib.mkIf node.singbox.enable {
          networking.firewall.extraInputRules = ''
            # accept packets redirected from prerouting
            meta mark ${toString node.singbox.mark} accept
          '';
          networking.nftables.tables.nixos-fw.content = lib.mkAfter ''
            define RESERVED_IP = {
                0.0.0.0/8,       # RFC 1122 'this' network
                10.0.0.0/8,      # RFC 1918 private space
                100.64.0.0/10,   # RFC 6598 Carrier grade nat space
                127.0.0.0/8,     # RFC 1122 localhost
                169.254.0.0/16,  # RFC 3927 link local
                172.16.0.0/12,   # RFC 1918 private space
                192.0.2.0/24,    # RFC 5737 TEST-NET-1
                192.88.99.0/24,  # RFC 7526 6to4 anycast relay
                192.168.0.0/16,  # RFC 1918 private space
                198.18.0.0/15,   # RFC 2544 benchmarking
                198.51.100.0/24, # RFC 5737 TEST-NET-2
                203.0.113.0/24,  # RFC 5737 TEST-NET-3
                224.0.0.0/4,     # multicast
                240.0.0.0/4,     # reserved
            }
            chain singbox-input {
              type filter hook input priority mangle + 100; policy accept;
              # mark new connection from outside
              # tproxy will redirect output packets to input
              # we need make real input packets goto machine self
              meta mark != ${toString node.singbox.mark} ct state new ct mark set ${toString node.singbox.direct}
            }
            chain singbox-output {
              type route hook output priority filter + 100; policy accept;
              # accept input connections
              ct mark ${toString node.singbox.direct} return
              # bypass reserved ips but dns queries
              ip daddr $RESERVED_IP udp dport != 53 return
              ip daddr $RESERVED_IP tcp dport != 53 return
              # lookup node.singbox.table, redirect to local
              ip protocol { tcp, udp } meta mark set ${toString node.singbox.mark}
            }
            chain singbox-prerouting {
              type filter hook prerouting priority mangle + 100; policy accept;
              ip daddr $RESERVED_IP return
              ip protocol { tcp, udp } meta mark set ${toString node.singbox.mark} tproxy ip to 127.0.0.1:9898
            }
          '';
          systemd.network.networks.loopback = {
            matchConfig.Name = "lo";
            routes = [
              {
                Destination = "0.0.0.0/0";
                Type = "local";
                Table = node.singbox.table;
              }
            ];
            routingPolicyRules = [
              {
                FirewallMark = node.singbox.mark;
                Table = node.singbox.table;
              }
            ];
          };

          services.sing-box.enable = true;
          systemd.services.sing-box.serviceConfig = {
            MemoryMin = "96M";
            MemoryLow = "160M";
          };
          systemd.services.singbox-exporter = {
            wantedBy = ["multi-user.target"];
            after = ["sing-box.service"];
            wants = ["sing-box.service"];
            serviceConfig = {
              ExecStart = "${pkgs.buildGoModule {
                pname = "singbox-exporter";
                version = "0.1.0";
                src = ./exporter;
                vendorHash = "sha256-iekFt0ljXU8JV4NMZlcyTizUDzCtDIt2pbSB7eKE7To=";
                doCheck = false;
              }}/bin/singbox-exporter --api http://127.0.0.1:9091 --listen 0.0.0.0:9102";
              Restart = "always";
              RestartSec = "3s";
              DynamicUser = true;
            };
          };
          sops.secrets.sing-portal-agent-env = {
            sopsFile = ./secrets.yaml;
            reloadUnits = ["sing-portal-agent.service"];
          };
          systemd.services.sing-portal-agent = {
            wantedBy = ["multi-user.target"];
            after = ["network-online.target"];
            before = ["sing-box.service"];
            wants = ["network-online.target"];
            path = [
              inputs'.sing-portal.packages.default
              config.systemd.package
            ];
            script = ''
              exec sing-portal-agent \
                --portal ${lib.escapeShellArg "ws://${nodes.home.address}:3016"} \
                --name ${lib.escapeShellArg name} \
                --template ${template} \
                --config /etc/sing-box/config.json \
                --state-dir /var/lib/sing-portal-agent \
                --api-url http://127.0.0.1:9091 \
                --restart-cmd ${lib.escapeShellArg "systemctl restart sing-box"}
            '';
            serviceConfig = {
              EnvironmentFile = config.sops.secrets.sing-portal-agent-env.path;
              StateDirectory = "sing-portal-agent";
              Restart = "always";
              RestartSec = "10s";
            };
          };
        };
      };
    }
  ];
}
