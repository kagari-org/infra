{
  infra.modules = [
    {
      type = "home";
      module = {
        infra.services.llama = {
          flags = ["--capability=CAP_IPC_LOCK"];
          config = {
            networking.firewall.allowedTCPPorts = [80];
            boot.kernel.sysctl."net.ipv4.ip_unprivileged_port_start" = 0;
            systemd.tmpfiles.rules = ["d /var/lib/llama-cpp/models 0755 root root -"];
            systemd.services.llama-cpp.serviceConfig = {
              CPUAffinity = "0 2 4 6 8 10";
              LimitMEMLOCK = "infinity";
            };
            services.llama-cpp = {
              enable = true;
              settings = {
                port = 80;
                host = "::";
                model = "/var/lib/llama-cpp/models/Qwen4-35B-A3B-Q4_K_M.gguf";
                mmproj = "/var/lib/llama-cpp/models/mmproj-Qwen4-35B-A3B-BF16.gguf";
                threads = 6;
                ubatch-size = 1024;
                ctx-size = 32768;
                parallel = 1;
                jinja = true;
                flash-attn = "on";
                reasoning = "auto";
                temp = 0.7;
                top-p = 0.8;
                top-k = 20;
                min-p = 0;
                presence-penalty = 1.5;
                cache-ram = 32768;
                load-mode = "mlock";
              };
            };
          };
        };
      };
    }
  ];
}
