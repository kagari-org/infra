{
  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
  inputs.flake-parts.url = "github:hercules-ci/flake-parts";
  inputs.import-tree.url = "github:vic/import-tree";
  inputs.git-hooks-nix.url = "github:cachix/git-hooks.nix";
  inputs.deploy.url = "github:serokell/deploy-rs";
  inputs.sops-nix.url = "github:Mic92/sops-nix";
  inputs.cryonet-a.url = "github:kagari-org/cryonet";
  inputs.cryonet-b.url = "github:kagari-org/cryonet";
  inputs.stable-npm.url = "github:Anillc/stable-npm";
  inputs.substituter-api.url = "github:Anillc/substituter-api";
  inputs.nixbot.url = "github:Mic92/nixbot";
  inputs.sing-portal.url = "github:kagari-org/sing-portal";
  inputs.proxmox-nixos.url = "github:SaumonNet/proxmox-nixos";
  inputs.namae.url = "github:kagari-org/namae";
  inputs.kagi.url = "github:kagari-org/kagi";
  inputs.crossgram-qqnt.url = "github:xuuuuan/crossgram-qqnt";
  inputs.nix-dokploy.url = "github:el-kurto/nix-dokploy";

  outputs = inputs @ {
    self,
    nixpkgs,
    flake-parts,
    import-tree,
    ...
  }:
    flake-parts.lib.mkFlake {inherit inputs;} {
      imports = [
        inputs.git-hooks-nix.flakeModule
        (import-tree ./src)
      ];
      systems = ["x86_64-linux" "aarch64-linux"];
      transposition.lib = {};
      debug = true;
      perSystem = {
        config,
        pkgs,
        inputs',
        ...
      }: {
        pre-commit.settings.hooks.alejandra.enable = true;
        devShells.default = pkgs.mkShell {
          nativeBuildInputs = with pkgs;
            config.pre-commit.settings.enabledPackages
            ++ [
              sops
              age
              ssh-to-age
              nvfetcher
              openssl
              inputs'.deploy.packages.default
              inputs'.sops-nix.packages.default
            ];
          shellHook = config.pre-commit.shellHook;
        };
      };
    };
}
