{
  schemaVersion = 1;
  system = "x86_64-linux";
  shardCount = 4;
  strategy = "generic";
  strategyOptions = { };
  checkHints = { };
  prebuildTargets = [
    ".#default"
    ".#phenix-ai-nvim-managed"
    ".#phenix-ai-nvim-openai-api"
    ".#phenix-ai-nvim-p1-auth"
    ".#phenix-ai-nvim-fbp-review"
    ".#phenix-ai-nvim-fbp-managed"
    ".#phenix-ai-nvim-fbp-advanced"
  ];
  cache = {
    keyPrefix = "phenix-ai-nvim-checks";
    keyFiles = [ "flake.lock" ];
  };
  ci = {
    trusted = {
      repository = "matthis-k/phenix-ai.nvim";
      branches = [ "main" ];
      backend = "nix-remote";
      remote = {
        transport = "tailscale";
        workers = 4;
        slotsPerWorker = 2;
        credentials = "oidc";
      };
      workflowDispatch = true;
    };
    pullRequest.backend = "nix-dag";
  };
}
