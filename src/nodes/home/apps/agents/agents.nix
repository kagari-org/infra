{
  infra.modules = [
    {
      type = "home";
      module = {
        infra.agents.agents-1 = {};
        infra.agents.agents-2 = {};
      };
    }
  ];
}
