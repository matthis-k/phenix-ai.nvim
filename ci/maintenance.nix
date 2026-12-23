# Source checks and the CI declaration; see
# https://github.com/matthis-k/phenix-flake-ci/blob/dev/docs/ci.md
#
# Every build and test is a flake check. The CI build layer builds them all;
# `maintenance test` runs the same set locally.
{
  pkgs,
  system,
  phenix-flake-ci,
  pinPolicy,
}:
let
  maintenanceLib = phenix-flake-ci.lib;
  repositoryRoot = ''
    repo_root="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
    cd "$repo_root"
  '';
  sourceCi = {
    enable = true;
    stage = "source";
    name = "Source";
    timeoutMinutes = 30;
  };

  maintenance = maintenanceLib.mkMaintenance {
    name = "maintenance";
    description = "Phenix AI Neovim client maintenance";
    ci.github = {
      enable = true;
      outputName = "phenix-maintenance";
      repository = "matthis-k/phenix-ai.nvim";
      branches = [
        "dev"
        "main"
      ];
      libraryRef = phenix-flake-ci.rev;
      build = {
        config = "ci/flake-check-config.nix";
        backend = "remote";
      };
    };

    commands = {
      all = {
        description = "Run the complete validation graph";
        exec = ''
          "$0" check
          "$0" test
        '';
      };

      check = {
        description = "Run source validation";
        order = [
          "nix-format"
          "statix"
          "deadnix"
          "actionlint"
          "workflow-sync"
          "pin-policy"
        ];
        commands = {
          pin-policy = maintenanceLib.mkPinPolicyCommand pinPolicy;

          nix-format = {
            description = "Nix formatting";
            ci = sourceCi // {
              stepName = "Nix formatting";
            };
            runtimeInputs = pkgs: [
              pkgs.findutils
              pkgs.git
              pkgs.nixfmt
            ];
            exec = ''
              ${repositoryRoot}
              git ls-files -z '*.nix' | xargs -0 -r nixfmt --check
            '';
          };

          statix = {
            description = "Nix static analysis";
            ci = sourceCi // {
              stepName = "Statix";
            };
            runtimeInputs = pkgs: [
              pkgs.git
              pkgs.statix
            ];
            exec = ''
              ${repositoryRoot}
              statix check --ignore '.git/**'
            '';
          };

          deadnix = {
            description = "Unused Nix code";
            ci = sourceCi // {
              stepName = "Deadnix";
            };
            runtimeInputs = pkgs: [
              pkgs.deadnix
              pkgs.git
            ];
            exec = ''
              ${repositoryRoot}
              deadnix --fail --no-lambda-arg --no-lambda-pattern-names
            '';
          };

          actionlint = {
            description = "GitHub Actions syntax";
            ci = sourceCi // {
              stepName = "Actionlint";
            };
            runtimeInputs = pkgs: [
              pkgs.actionlint
              pkgs.findutils
              pkgs.git
            ];
            exec = ''
              ${repositoryRoot}
              find .github/workflows -type f \
                \( -name '*.yml' -o -name '*.yaml' \) -print0 |
                xargs -0 -r actionlint
            '';
          };

          workflow-sync = {
            description = "Committed workflow matches the maintenance declaration";
            ci = sourceCi // {
              stepName = "Generated workflow";
            };
            runtimeInputs = pkgs: [
              pkgs.diffutils
              pkgs.git
              pkgs.nix
            ];
            exec = ''
              ${repositoryRoot}
              generated="$(mktemp)"
              trap 'rm -f "$generated"' EXIT
              nix eval --raw \
                ".#packages.${system}.phenix-maintenance.phenixMaintenance.ci.github.workflow" \
                > "$generated"
              diff -u .github/workflows/ci.yml "$generated"
            '';
          };
        };
      };

      test = {
        description = "Build and run every flake check, as CI does";
        runtimeInputs = pkgs: [
          pkgs.git
          pkgs.nix
        ];
        exec = ''
          ${repositoryRoot}
          nix flake check --print-build-logs
        '';
      };

      fix = {
        description = "Apply deterministic Nix normalization";
        runtimeInputs = pkgs: [
          pkgs.deadnix
          pkgs.git
          pkgs.nixfmt
          pkgs.statix
        ];
        exec = ''
          ${repositoryRoot}
          statix fix
          deadnix --edit --no-lambda-arg --no-lambda-pattern-names
          git ls-files -z '*.nix' | xargs -0 -r nixfmt
        '';
      };
    };
  };
in
maintenanceLib.mkMaintenanceOutputs {
  inherit maintenance;
  systems = [ system ];
  pkgsFor = _: pkgs;
  outputName = "phenix-maintenance";
}
