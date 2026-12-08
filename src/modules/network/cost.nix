{ withSystem, ... }: {
  infra.modules = [ {
    type = "nixos";
    module = withSystem "x86_64-linux" (_: { pkgs, ... }: {
      systemd.tmpfiles.rules = [ "d /run/mesh-cost.d 0755 root root -" ];

      systemd.services.mesh-cost = {
        after = [ "bird.service" ];
        serviceConfig.Type = "oneshot";
        path = [ pkgs.iputils pkgs.bird3 pkgs.gawk pkgs.gnused pkgs.coreutils pkgs.diffutils ];
        script = ''
          out=/run/mesh-cost.d/babel.conf
          tmp=$(mktemp)
          for iface in /sys/class/net/cn*; do
            [ -e "$iface" ] || continue
            name=''${iface##*/}
            result=$(ping -6 -q -L -c 50 -i 0.2 -s 1200 "ff02::1%$name" 2>/dev/null || true)
            loss=$(echo "$result" | sed -n 's/.* \([0-9]*\)% packet loss.*/\1/p')
            rtt=$(echo "$result" | sed -n 's|.*= [0-9.]*/\([0-9.]*\)/.*|\1|p')
            cost=$(echo | awk -v loss="''${loss:-100}" -v rtt="''${rtt:-0}" \
              '{ c = loss >= 100 ? 20000 : 1000 * loss / (100 - loss) + rtt; c = int(c / 10 + 0.5) * 10; print (c < 10 ? 10 : c > 20000 ? 20000 : c) }')
            printf 'interface "%s" { type wired; limit 4; rxcost %s; };\n' "$name" "$cost"
            echo "$name: loss $loss%, rtt $rtt ms, rxcost $cost" >&2
          done > "$tmp"
          chmod 0644 "$tmp"
          cmp -s "$tmp" "$out" || { mv "$tmp" "$out"; birdc configure; }
        '';
      };

      systemd.timers.mesh-cost = {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnBootSec = "1min";
          OnUnitActiveSec = "10min";
          RandomizedDelaySec = "2min";
        };
      };
    });
  } ];
}
