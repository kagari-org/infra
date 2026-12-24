{
  infra.modules = [
    {
      type = "nix";
      module = {pkgs, ...}: {
        nix = {
          nixPath = ["nixpkgs=${pkgs.path}"];
          registry.p.to = {
            type = "path";
            path = "${pkgs.path}";
          };
          settings.experimental-features = ["nix-command" "flakes" "pipe-operators"];
        };
      };
    }
  ];
}
