{lib, ...}: {
  options.infra.metrics = lib.mkOption {
    type = with lib.types;
      listOf (submodule {
        options = {
          address = lib.mkOption {
            type = str;
            description = "scrape address, e.g. hk.kn";
          };
          name = lib.mkOption {
            type = str;
            description = "prometheus job name";
          };
          port = lib.mkOption {
            type = port;
            description = "prometheus scrape port";
          };
          path = lib.mkOption {
            type = str;
            default = "/metrics";
            description = "prometheus scrape path";
          };
        };
      });
    default = [];
    description = "prometheus endpoints scraped by the monitoring service";
  };
}
