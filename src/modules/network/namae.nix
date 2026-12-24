{
  infra.modules = [
    {
      type = "nixos";
      module = {
        inputs',
        config,
        pkgs,
        lib,
        ...
      }: {
        options.services.namae.records = lib.mkOption {
          type = with lib.types;
            listOf (submodule {
              options.name = lib.mkOption {
                type = str;
                description = "record name";
              };
              options.type = lib.mkOption {
                type = enum ["A" "AAAA" "CNAME" "TXT"];
                description = "record type";
              };
              options.value = lib.mkOption {
                type = nullOr str;
                default = null;
                description = "static value";
              };
              options.from-interface = lib.mkOption {
                type = nullOr str;
                default = null;
                description = "interface to publish addresses from (A and AAAA only)";
              };
              options.ttl = lib.mkOption {
                type = nullOr (ints.between 0 4294967295);
                default = null;
                description = "record ttl";
              };
              options.priority = lib.mkOption {
                type = ints.unsigned;
                default = 100;
                description = "conflict priority";
              };
              options.publish = lib.mkOption {
                type = bool;
                default = true;
                description = "gossip to peers";
              };
              options.rdns = lib.mkOption {
                type = bool;
                default = true;
                description = "publish PTR records for A and AAAA records";
              };
            });
          default = [];
          description = "records";
        };

        config = {
          sops.secrets.namae-secret = {
            sopsFile = ./secrets.yaml;
            reloadUnits = ["namae.service"];
          };

          environment.etc."namae.toml".source = (pkgs.formats.toml {}).generate "namae.toml" {
            zone = "kn.";
            dns_listen = ["0.0.0.0:15353"];
            metrics_listen = ["[::]:9300"];
            secret_file = config.sops.secrets.namae-secret.path;
            records =
              map (record: (
                {inherit (record) name type;}
                // lib.optionalAttrs (record.value != null) {value = record.value;}
                // lib.optionalAttrs (record.from-interface != null) {from_interface = record.from-interface;}
                // lib.optionalAttrs (record.ttl != null) {ttl = record.ttl;}
                // lib.optionalAttrs (record.priority != 100) {priority = record.priority;}
                // lib.optionalAttrs (!record.publish) {publish = record.publish;}
                // lib.optionalAttrs (!record.rdns) {rdns = record.rdns;}
              ))
              config.services.namae.records;
          };

          environment.systemPackages = [inputs'.namae.packages.default];

          services.resolved.dnsDelegates.namae.Delegate = {
            DNS = ["127.0.0.1:15353"];
            Domains = "kn. ~1.1.d.f.ip6.arpa.";
          };

          systemd.services.namae = {
            wantedBy = ["multi-user.target"];
            after = ["network.target" "bird.service" "sops-install-secrets.service"];
            wants = ["sops-install-secrets.service"];
            reloadTriggers = [config.environment.etc."namae.toml".source];
            serviceConfig = {
              ExecReload = "${inputs'.namae.packages.default}/bin/namae ctl reload";
              Restart = "on-failure";
              RestartSec = "5s";
            };
            script = ''
              exec ${inputs'.namae.packages.default}/bin/namae daemon \
                --config /etc/namae.toml \
                --config-dir /run/namae.d
            '';
          };
        };
      };
    }
  ];
}
