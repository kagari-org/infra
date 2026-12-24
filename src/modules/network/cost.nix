{
  infra.modules = [
    {
      type = "nixos";
      module = {pkgs, ...}: {
        systemd.tmpfiles.rules = [
          "d /run/mesh-cost.d 0755 root root -"
          "f /run/mesh-cost.d/a.conf 0644 root root -"
          "f /run/mesh-cost.d/b.conf 0644 root root -"
        ];

        systemd.services.mesh-cost = {
          after = ["bird.service"];
          serviceConfig.Type = "oneshot";
          path = [pkgs.iputils pkgs.bird3 pkgs.gawk pkgs.gnused pkgs.coreutils pkgs.diffutils];
          script = ''
            out_a=/run/mesh-cost.d/a.conf
            out_b=/run/mesh-cost.d/b.conf
            tmp_a=$(mktemp)
            tmp_b=$(mktemp)
            trap 'rm -f "$tmp_a" "$tmp_b"' EXIT
            for iface in /sys/class/net/ca* /sys/class/net/cb*; do
              [ -e "$iface" ] || continue
              name=''${iface##*/}
              case "$name" in
                ca*) tmp="$tmp_a" ;;
                cb*) tmp="$tmp_b" ;;
                *) continue ;;
              esac
              result=$(ping -6 -q -L -c 50 -i 0.2 -s 1200 "ff02::1%$name" 2>/dev/null || true)
              loss=$(echo "$result" | sed -n 's/.* \([0-9]*\)% packet loss.*/\1/p')
              rtt=$(echo "$result" | sed -n 's|.*= [0-9.]*/\([0-9.]*\)/.*|\1|p')
              cost=$(echo | awk -v loss="''${loss:-100}" -v rtt="''${rtt:-0}" \
                '{ c = loss >= 100 ? 20000 : 1000 * loss / (100 - loss) + rtt; c = int(c / 10 + 0.5) * 10; print (c < 10 ? 10 : c > 20000 ? 20000 : c) }')
              printf 'interface "%s" { type wired; limit 4; rxcost %s; };\n' "$name" "$cost" >> "$tmp"
              echo "$name: loss $loss%, rtt $rtt ms, rxcost $cost" >&2
            done
            chmod 0644 "$tmp_a" "$tmp_b"
            changed=0
            cmp -s "$tmp_a" "$out_a" || { mv "$tmp_a" "$out_a"; changed=1; }
            cmp -s "$tmp_b" "$out_b" || { mv "$tmp_b" "$out_b"; changed=1; }
            if [ "$changed" = 1 ]; then
              birdc configure
            fi
          '';
        };

        systemd.timers.mesh-cost = {
          wantedBy = ["timers.target"];
          timerConfig = {
            OnBootSec = "1min";
            OnUnitActiveSec = "10min";
            RandomizedDelaySec = "2min";
          };
        };
      };
    }
  ];
}
