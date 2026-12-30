{
  infra.modules = [
    {
      type = "cudy";
      module = {
        config,
        pkgs,
        ...
      }: {
        systemd.services.cudy-led = {
          description = "Cudy status LED";
          wantedBy = ["multi-user.target"];
          path = [pkgs.coreutils config.systemd.package];
          serviceConfig = {
            Restart = "always";
            RestartSec = 1;
          };
          script = ''
            blue=/sys/class/leds/blue:status
            red=/sys/class/leds/red:status
            for led in "$blue" "$red"; do
              echo none > "$led/trigger"
            done
            while :; do
              if [ "$(systemctl is-system-running 2>/dev/null || true)" = degraded ]; then
                echo 0 > "$blue/brightness"
                echo 1 > "$red/brightness"
              else
                echo 1 > "$blue/brightness"
                echo 0 > "$red/brightness"
              fi
              sleep 2
            done
          '';
        };
        systemd.shutdown.cudy-led-off = pkgs.writeShellScript "cudy-led-off" ''
          for led in blue:status red:status mt76-phy0; do
            [ -e "/sys/class/leds/$led" ] || continue
            echo none > "/sys/class/leds/$led/trigger"
            echo 0 > "/sys/class/leds/$led/brightness"
          done
        '';
      };
    }
  ];
}
