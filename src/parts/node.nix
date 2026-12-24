{
  self,
  inputs,
  config,
  lib,
  withSystem,
  ...
}: let
  cfg = config.infra;
in {
  options.infra.nodes = lib.mkOption {
    type = with lib.types;
      attrsOf (submodule ({name, ...}: {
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
        options.system = lib.mkOption {
          type = lib.types.str;
          description = "NixOS system architecture";
          default = "x86_64-linux";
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
        options.ula-prefix = lib.mkOption {
          type = str;
          description = "cluster ULA prefix, e.g. fd11::";
          default = "fd11::";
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
        };
      }));
    description = "nixos definition";
  };
  config.perSystem = {system, ...}: {
    checks =
      cfg.nodes
      |> lib.filterAttrs (_: node: node.system == system)
      |> lib.mapAttrs' (name: _:
        lib.nameValuePair name self.nixosConfigurations.${name}.config.system.build.toplevel);
  };
  config.flake = {
    nixosConfigurations =
      cfg.nodes
      |> lib.mapAttrs (name: node:
        withSystem node.system ({
          inputs',
          system,
          ...
        }:
          inputs.nixpkgs.lib.nixosSystem {
            inherit system;
            inherit (node) modules;
            specialArgs = {
              inherit name node;
              inherit (cfg) nodes metrics;
              inputs' = inputs';
            };
          }));
    deploy.nodes =
      cfg.nodes
      |> lib.mapAttrs (name: node:
        withSystem node.system ({inputs', ...}: {
          sshUser = "root";
          hostname = node.address;
          profiles.system.path = inputs'.deploy.lib.activate.nixos self.nixosConfigurations.${name};
          inherit (node) sshOpts;
        }));
  };
}
