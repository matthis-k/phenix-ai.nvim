{
  schemaVersion = 1;
  system = "x86_64-linux";
  shardCount = 5;
  strategy = "generic";
  strategyOptions = { };
  checkHints = {
    provider-auth-ui.affinity = "default";
    p1-default-cutover.affinity = "default";
    p1-product.affinity = "default";
    fbp-real-launcher.affinity = "fbp";
    fbp-managed-product.affinity = "fbp";
    fbp-advanced-product.affinity = "fbp";
    fbp-review-product.affinity = "fbp";
    lua-syntax.affinity = "fast";
    workflow-pr.affinity = "fast";
    workflow-trusted.affinity = "fast";
    ui-fast.affinity = "fast";
  };
  prebuildTargets = [ ];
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
