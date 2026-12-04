{ self, inputs, config, lib, withSystem, ... }: let
  cfg = config.infra;
in {
  options.infra.nodes = lib.mkOption {
    type = with lib.types; attrsOf (submodule ({ config, name, ... }: {
      options.id = lib.mkOption {
        type = number;
        description = "id";
      };
      options.address = lib.mkOption {
        type = str;
        description = "address";
        default = "${name}.kn";
      };
      options.sshOpts = lib.mkOption {
        type = listOf str;
        description = "sshOpts";
        default = [];
      };
      options.modules = lib.mkOption {
        type = listOf raw;
        description = "modules";
      };
      options.dns = lib.mkOption {
        type = listOf str;
        description = "dns servers";
      };
      options.cryonet.bootstrap = lib.mkOption {
        type = nullOr str;
        description = "public hostname of the cryonet bootstrap endpoint";
        default = null;
      };
      options.igp-v4 = lib.mkOption {
        type = str;
        description = "igp v4";
        default = "10.11.0.${toString config.id}";
      };
      options.ula-prefix = lib.mkOption {
        type = str;
        description = "cluster ULA prefix, e.g. fd11::";
        default = "fd11::";
      };
      options.igp-v6 = lib.mkOption {
        type = str;
        description = "igp v6";
        default = "${config.ula-prefix}${toString config.id}";
      };
      options.singbox = {
        enable = lib.mkOption {
          type = bool;
          description = "enable singbox";
          default = false;
        };
        mark = lib.mkOption {
          type = number;
          description = "fwmark";
          default = 233;
        };
        direct = lib.mkOption {
          type = number;
          description = "direct mark";
          default = 234;
        };
        table = lib.mkOption {
          type = number;
          description = "table";
          default = 233;
        };
        /* pod-bypass-cidr = lib.mkOption {
          type = str;
          description = "pod bypass cidr";
          default = "10.42.128.0/17";
        }; */
      };
    }));
    description = "nixos definition";
  };
  config.flake = withSystem "x86_64-linux" ({ inputs', system, ... }: {
    nixosConfigurations = cfg.nodes
      |> lib.mapAttrs (name: node: inputs.nixpkgs.lib.nixosSystem {
        inherit system;
        inherit (node) modules;
        specialArgs = {
          inherit name node;
          nodes = cfg.nodes;
        };
      });
    deploy.nodes = cfg.nodes
      |> lib.mapAttrs (name: value: {
        sshUser = "root";
        hostname = value.address;
        profiles.system.path = inputs'.deploy.lib.activate.nixos self.nixosConfigurations.${name};
        inherit (value) sshOpts;
      });
  });
}
