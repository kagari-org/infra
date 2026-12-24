{
  infra.modules = [
    {
      type = "dokploy";
      module = {
        config,
        lib,
        pkgs,
        ...
      }: {
        options.infra.dokploy = {
          secretFile = lib.mkOption {
            type = lib.types.path;
            description = "Path to the file containing the Dokploy API token";
          };
          package = lib.mkOption {
            type = lib.types.package;
            readOnly = true;
            default = pkgs.symlinkJoin {
              name = "dokploy";
              paths = [
                (pkgs.stdenvNoCC.mkDerivation (finalAttrs: {
                  pname = "dokploy-cli";
                  version = "0.30.7";

                  src = pkgs.fetchFromGitHub {
                    owner = "Dokploy";
                    repo = "cli";
                    tag = "v${finalAttrs.version}";
                    hash = "sha256-TyggMj0AFLqDV0feC2giNCXb8/wJxgPwIzppNW12Quc=";
                  };

                  patches = [
                    (pkgs.fetchpatch {
                      url = "https://github.com/Dokploy/cli/commit/712ca90671de23244a4a0afa235bb1ada4135653.patch";
                      hash = "sha256-8fTOL3eg/GpLTo3dpkM/9mogpY3lXi3FpfJc1fsSqMw=";
                    })
                  ];

                  pnpmDeps = pkgs.fetchPnpmDeps {
                    inherit (finalAttrs) pname version src;
                    pnpm = pkgs.pnpm_10;
                    fetcherVersion = 5;
                    hash = "sha256-UHCigUZSeDW7yqPMDSexyxl0uJ0kPtqDZzrf/czp9BA=";
                  };

                  nativeBuildInputs = with pkgs; [nodejs pnpm_10 pnpmConfigHook makeWrapper];

                  buildPhase = ''
                    pnpm run generate
                    pnpm exec tsc --build --force
                  '';

                  installPhase = ''
                    mkdir -p $out/lib/dokploy-cli $out/bin
                    cp -r dist package.json pnpm-lock.yaml $out/lib/dokploy-cli/
                    pnpm --dir $out/lib/dokploy-cli install \
                      --offline --prod --ignore-scripts --frozen-lockfile --store-dir "$STORE_PATH"
                    makeWrapper ${lib.getExe pkgs.nodejs} $out/bin/dokploy \
                      --add-flags $out/lib/dokploy-cli/dist/index.js
                  '';
                }))

                (pkgs.writeShellApplication {
                  name = "dokploy-deploy";
                  runtimeInputs = with pkgs; [coreutils gnused jq curl zip git];
                  text = builtins.readFile ./dokploy-deploy.sh;
                })
              ];
            };
            description = "Dokploy CLI and deploy script package";
          };
        };

        config = {
          environment.systemPackages = [config.infra.dokploy.package];

          system.activationScripts.dokploy-config = {
            deps = ["specialfs"];
            text = ''
              install -d -m 0700 /root/.config/dokploy
              cat > /root/.config/dokploy/config.json <<EOF
              {
                "url": "http://dokploy.kn",
                "token": "$(cat ${lib.escapeShellArg config.infra.dokploy.secretFile})"
              }
              EOF
              chmod 600 /root/.config/dokploy/config.json
            '';
          };
        };
      };
    }
  ];
}
