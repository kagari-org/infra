{
  infra.modules = [
    {
      type = "home";
      module = {
        infra.services.trilium.config = {
          networking.firewall.allowedTCPPorts = [8080];
          services.trilium-server = {
            enable = true;
            host = "::";
          };
        };
      };
    }
  ];
}
