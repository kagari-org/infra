{
  infra.modules = [
    {
      type = "cudy";
      module = {
        config,
        pkgs,
        lib,
        ...
      }: {
        systemd.services."container@access" = {
          wants = [
            "sys-subsystem-net-devices-wlan0.device"
            "sys-subsystem-net-devices-wlan1.device"
          ];
          after = [
            "sys-subsystem-net-devices-wlan0.device"
            "sys-subsystem-net-devices-wlan1.device"
          ];
        };
        services.resolved.settings.Resolve.DNSStubListenerExtra = ["10.192.0.1"];
        networking.firewall.trustedInterfaces = ["ve-access"];
        networking.nftables.tables.nixos-fw.content = lib.mkAfter ''
          chain access-masquerade {
            type nat hook postrouting priority srcnat; policy accept;
            iifname "ve-access" meta nfproto ipv4 masquerade
            iifname "ve-access" meta nfproto ipv6 ip6 daddr != fd11::/16 masquerade
          }
        '';
        services.bird.config = lib.mkAfter ''
          protocol static access_a {
            ipv6 { table igp_a; };
            route fd11:2::/64 via fd00:1::2 dev "ve-access" onlink;
          }
          protocol static access_b {
            ipv6 { table igp_b; };
            route fd11:2::/64 via fd00:1::2 dev "ve-access" onlink;
          }
        '';
        systemd.services.neigh = let
          neigh = pkgs.writeShellApplication {
            name = "neigh";
            runtimeInputs = with pkgs; [iproute2 jq knot-dns gawk gnugrep];
            text = ''
              neigh=$(ip --json -6 neigh | jq -r '.[] | select(.dst | startswith("fd11:2:")) | .dst')

              lookup() {
                local ip=$1 name
                name=$(kdig -x "$ip" +json +timeout=2 +retry=0 2>/dev/null | jq -r 'first(.answerRRs[]? | select(.TYPEname == "PTR") | .rdataPTR) // empty')
                [[ -n "$name" ]] || return 0

                cat <<EOF
              [[records]]
              name = "''${name}access.kn."
              type = "AAAA"
              value = "''$ip"
              EOF
              }

              for n in $neigh; do
                lookup "$n" &
              done

              wait
            '';
          };
        in {
          description = "Populate namae with access LAN neighbor records";
          after = ["container@access.service" "namae.service" "systemd-resolved.service"];
          path = [pkgs.nixos-container pkgs.coreutils config.systemd.package];
          serviceConfig = {
            Type = "oneshot";
          };
          script = ''
            install -d -m 0755 /run/namae.d
            tmp=$(mktemp /run/namae.d/.neigh.XXXXXX)
            trap 'rm -f "$tmp"' EXIT
            nixos-container run access -- ${neigh}/bin/neigh > "$tmp"
            chmod 0644 "$tmp"
            mv -f "$tmp" /run/namae.d/neigh.toml
            systemctl try-reload-or-restart namae.service
          '';
        };
        systemd.timers.neigh = {
          wantedBy = ["timers.target"];
          timerConfig = {
            OnCalendar = "*-*-* *:0/1:00";
            Unit = "neigh.service";
          };
        };
        containers.access = {
          autoStart = true;
          privateNetwork = true;
          localAddress = "10.192.0.2";
          hostAddress = "10.192.0.1";
          localAddress6 = "fd00:1::2";
          hostAddress6 = "fd00:1::1";
          interfaces = ["end1" "wlan-handoff"];
          config = {
            system.stateVersion = "25.05";
            networking.useNetworkd = true;
            networking.nftables.enable = true;
            networking.useHostResolvConf = false;
            services.resolved.enable = true;
            networking.nameservers = ["10.192.0.1"];
            networking.search = ["kn"];
            networking.firewall = {
              checkReversePath = false;
              trustedInterfaces = ["br-lan"];
            };
            networking.nat = {
              enable = true;
              enableIPv6 = false;
              internalInterfaces = ["br-lan"];
            };
            boot.kernel.sysctl = {
              "net.ipv4.ip_forward" = 1;
              "net.ipv4.conf.all.rp_filter" = 0;
              "net.ipv6.conf.all.forwarding" = 1;
              "net.ipv6.conf.default.forwarding" = 1;
            };
            systemd.network.netdevs."10-br-lan" = {
              netdevConfig = {
                Kind = "bridge";
                Name = "br-lan";
              };
            };
            systemd.network.networks."10-br-lan" = {
              matchConfig.Name = "br-lan";
              networkConfig.MulticastDNS = "resolve";
              address = ["192.168.2.1/24" "fd11:2::1/64"];
            };
            systemd.network.networks."10-end1" = {
              matchConfig.Name = "end1";
              linkConfig.RequiredForOnline = false;
              networkConfig = {
                Bridge = "br-lan";
                DHCP = "no";
                LinkLocalAddressing = "no";
                IPv6AcceptRA = false;
              };
            };
            systemd.network.networks."10-wlan0" = {
              matchConfig.Name = "wlan0";
              linkConfig.RequiredForOnline = false;
              networkConfig = {
                Bridge = "br-lan";
                DHCP = "no";
                LinkLocalAddressing = "no";
                IPv6AcceptRA = false;
              };
            };
            systemd.network.networks."10-wlan1" = {
              matchConfig.Name = "wlan1";
              linkConfig.RequiredForOnline = false;
              networkConfig = {
                Bridge = "br-lan";
                DHCP = "no";
                LinkLocalAddressing = "no";
                IPv6AcceptRA = false;
              };
            };
            systemd.network.networks."40-eth0".routes = [
              {
                Destination = "0.0.0.0/0";
                Gateway = "10.192.0.1";
                GatewayOnLink = true;
              }
              {
                Destination = "::/0";
                Gateway = "fd00:1::1";
                GatewayOnLink = true;
              }
            ];
            services.dnsmasq = {
              enable = true;
              resolveLocalQueries = false;
              settings = {
                interface = "br-lan";
                bind-dynamic = true;
                enable-ra = true;
                dhcp-option = ["option:domain-search,kn" "option6:domain-search,kn"];
                dhcp-range = [
                  "192.168.2.2,192.168.2.254,24h"
                  "fd11:2::,ra-stateless"
                ];
                server = [
                  "/kn/10.192.0.1#15353"
                  "/11.10.in-addr.arpa/10.192.0.1#15353"
                  "/1.1.d.f.ip6.arpa/10.192.0.1#15353"
                  "223.5.5.5"
                ];

                enable-tftp = true;
                tftp-root = "${pkgs.ipxe}";
                dhcp-userclass = "set:ipxe,iPXE";
                dhcp-boot = [
                  "tag:!ipxe,ipxe.efi"
                  "tag:ipxe,https://boot.netboot.xyz"
                ];
              };
            };
          };
        };
      };
    }
  ];
}
