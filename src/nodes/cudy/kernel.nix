{
  infra.modules = [
    {
      type = "cudy";
      module = {
        pkgs,
        lib,
        ...
      }: {
        boot.kernelPackages = lib.mkDefault (
          pkgs.linuxPackagesFor (
            let
              version = "6.18.68";
              src = pkgs.fetchurl {
                url = "https://github.com/Anillc/tr3600-kernel/releases/download/kernel-fdde6a376c085ddb/tr3600-kernel-${version}.tar.zst";
                hash = "sha256-vJr4MxpVb81+eqQBHWxV8XLMb4o54SO6cFQQV8L8t7s=";
              };
            in
              pkgs.stdenvNoCC.mkDerivation (finalAttrs: {
                pname = "linux-tr3600";
                inherit version src;

                dontUnpack = true;
                nativeBuildInputs = [pkgs.zstd];
                outputs = ["out" "modules"];

                installPhase = ''
                  mkdir -p unpack
                  tar --zstd -xf $src -C unpack

                  mkdir -p $out
                  cp unpack/Image unpack/config $out/
                  [ -f unpack/System.map ] && cp unpack/System.map $out/ || true
                  cp -r unpack/dtbs $out/

                  mkdir -p $modules/lib/modules
                  cp -r unpack/lib/modules/${version} $modules/lib/modules/

                  runHook postInstall
                '';

                passthru = {
                  modDirVersion = version;

                  config = let
                    kernelConf = {CONFIG_MODULES = "y";};
                  in {
                    isSet = a: kernelConf ? ${"CONFIG_${a}"};
                    getValue = a: kernelConf.${"CONFIG_${a}"} or null;
                    isYes = a: (kernelConf.${"CONFIG_${a}"} or null) == "y";
                    isNo = a: (kernelConf.${"CONFIG_${a}"} or null) == "n";
                    isModule = a: (kernelConf.${"CONFIG_${a}"} or null) == "m";
                    isEnabled = a:
                      (kernelConf.${"CONFIG_${a}"} or null)
                      == "m"
                      || (kernelConf.${"CONFIG_${a}"} or null) == "y";
                    isDisabled = a:
                      !(kernelConf ? ${"CONFIG_${a}"})
                      || (kernelConf.${"CONFIG_${a}"} or null) == "n";
                  };

                  configfile =
                    pkgs.runCommand "tr3600-kernel-config" {
                      nativeBuildInputs = [pkgs.zstd];
                    } ''
                      tar --zstd -xOf ${src} ./config > $out
                    '';

                  stdenv = pkgs.stdenvNoCC;
                  isLTS = false;
                  isZen = false;
                  buildDTBs = false;
                  commonMakeFlags = [];
                  target = "Image";
                  features = {};
                  kernelOlder = v: lib.versionOlder version v;
                  kernelAtLeast = v: lib.versionAtLeast version v;
                  override = _: finalAttrs.finalPackage;
                };
              })
          )
        );
      };
    }
  ];
}
