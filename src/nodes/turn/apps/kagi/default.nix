{
  infra.modules = [
    {
      type = "turn";
      module = {
        inputs',
        config,
        lib,
        ...
      }: {
        services.bird.config = lib.mkAfter ''
          protocol static socks_ingress_a {
            ipv6 { table igp_a; };
            route fd11:2::/64 via fe80::2 dev "svc-kagi";
          }
          protocol static socks_ingress_b {
            ipv6 { table igp_b; };
            route fd11:2::/64 via fe80::2 dev "svc-kagi";
          }
        '';

        infra.services.kagi = {
          filter = false;
          config = {pkgs, ...}: {
            boot.kernel.sysctl."net.ipv4.ip_unprivileged_port_start" = 0;
            networking.firewall.enable = false;

            networking.nftables.enable = true;
            networking.nftables.tables.socks-ingress = {
              family = "ip6";
              content = ''
                chain prerouting {
                  type filter hook prerouting priority mangle; policy accept;
                  meta l4proto tcp ip6 daddr fd11:2::/64 tproxy ip6 to :2080 meta mark set 1 accept
                }

                chain input {
                  type filter hook input priority filter; policy accept;
                  meta l4proto tcp tcp dport 2080 meta mark != 1 drop
                }
              '';
            };

            systemd.network.networks."40-svc-kagi" = {
              routes = [
                {
                  Destination = "::/0";
                  Type = "local";
                  Table = 100;
                }
              ];
              routingPolicyRules = [
                {
                  Priority = 1000;
                  Family = "ipv6";
                  FirewallMark = 1;
                  Table = 100;
                }
              ];
            };

            environment.etc."kagi/kagi.toml".source = (pkgs.formats.toml {}).generate "kagi.toml" {
              server.host_key = "/var/lib/kagi/host_ed25519";
              server.allow_remote_forward = true;
              users.guest = {
                skip_key_check = true;
                rules = [
                  {
                    action = "allow";
                    forward = "listen";
                    host = "*";
                    port = "0";
                  }
                ];
              };
              users."anillc|root" = {
                match = "regex";
                keys =
                  config.users.users.root.openssh.authorizedKeys.keys
                  ++ [
                    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMMHicZBRpWbhs4RIcVtl4utGQklweb+WspOApyDgpo4 kagi"
                  ];
                admin = true;
                stream_buffer_bytes = 512 * 1024 * 1024;
                rules = [
                  {
                    action = "allow";
                    cidr = "0.0.0.0/0";
                    port = "*";
                  }
                  {
                    action = "allow";
                    cidr = "::/0";
                    port = "*";
                  }
                  {
                    action = "allow";
                    forward = "listen";
                    host = "*";
                    port = "*";
                  }
                ];
              };
            };

            systemd.services.kagi = {
              wantedBy = ["multi-user.target"];
              after = ["network-online.target"];
              wants = ["network-online.target"];
              serviceConfig = {
                DynamicUser = true;
                StateDirectory = "kagi";
                ExecStart = "${inputs'.kagi.packages.default}/bin/kagi serve -c /etc/kagi/kagi.toml";
                Restart = "on-failure";
                RestartSec = "5s";
              };
            };

            systemd.services.socks-ingress = let
              socks-ingress =
                pkgs.runCommand "socks-ingress" {
                  nativeBuildInputs = [pkgs.go];
                } ''
                  export CGO_ENABLED=0
                  export GOCACHE=$TMPDIR/go-cache
                  export HOME=$TMPDIR
                  go build -trimpath -o socks-ingress ${./socks-ingress.go}
                  install -Dm755 socks-ingress "$out/bin/socks-ingress"
                '';
            in {
              wantedBy = ["multi-user.target"];
              after = ["network-online.target" "nftables.service"];
              wants = ["network-online.target" "nftables.service"];
              serviceConfig = {
                DynamicUser = true;
                ExecStart = "${socks-ingress}/bin/socks-ingress -listen-port 2080";
                AmbientCapabilities = ["CAP_NET_ADMIN"];
                CapabilityBoundingSet = ["CAP_NET_ADMIN"];
                Restart = "on-failure";
                RestartSec = "5s";
              };
            };
          };
        };
      };
    }
  ];
}
