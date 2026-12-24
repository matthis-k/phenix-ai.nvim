{
  description = "Phenix AI Neovim client";

  inputs = {
    # Retain the existing runtime until FBP restores the ACP package contract.
    phenix-ai.url = "github:matthis-k/phenix-ai/f3f5e67998390a0f579b600283efe9f15914a3f7";
    # Opt-in preview only: ordinary Basic and Auth stay on their accepted runtime.
    phenix-ai-fbp = {
      url = "github:matthis-k/phenix-ai/f7cae3bc5db01f5c4f5f065536e83314674eb703";
      inputs.phenix-flake-ci.follows = "phenix-flake-ci";
    };
    nixpkgs.follows = "phenix-ai/nixpkgs";
    phenix-flake-ci.url = "github:matthis-k/phenix-flake-ci";
  };

  outputs =
    {
      self,
      nixpkgs,
      phenix-ai,
      phenix-ai-fbp,
      phenix-flake-ci,
      ...
    }:
    let
      systems = [
        "x86_64-linux"
        "aarch64-linux"
      ];
      forAllSystems = nixpkgs.lib.genAttrs systems;
      # Lifecycle pin check. Report-only until this flake takes nixpkgs from
      # phenix-pins (rule 4); see phenix-flake-ci docs/lifecycle.md.
      maintenance = forAllSystems (
        system:
        import ./ci/maintenance.nix {
          inherit system phenix-flake-ci;
          pkgs = nixpkgs.legacyPackages.${system};
          pinPolicy = {
            owner = "matthis-k";
            repoPattern = "^phenix";
            checks = [
              "branch"
              "shared"
            ];
            mode = "report";
            sharedInput = "phenix-pins";
          };
        }
      );
      hasFbp =
        system: phenix-ai-fbp.packages ? ${system} && phenix-ai-fbp.packages.${system} ? phenix-agent;
    in
    {
      apps = forAllSystems (system: maintenance.${system}.apps.${system});
      packages = forAllSystems (
        system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
          source = pkgs.lib.cleanSource ./.;
          basicAcp = phenix-ai.packages.${system}.phenix-basic-acp;
          # The managed host exists only once its runtime implementation is
          # accepted and pinned. Do not alter the default Basic composition.
          hasManaged = builtins.hasAttr "phenix-basic-managed-acp" phenix-ai.packages.${system};
          # No change to default Basic: expose this only when the pinned
          # runtime actually provides the independently authorized preset.
          hasOpenAiApi = builtins.hasAttr "phenix-basic-openai-api-acp" phenix-ai.packages.${system};
          hasP1Auth = builtins.hasAttr "phenix-basic-p1-auth-acp" phenix-ai.packages.${system};
          realAcp = phenix-ai.packages.${system}.phenix-basic-http-acp;
          # Package each P1 composition with the same Neovim client.
          # No native oldmain Lua module is installed in either product.
          mkPlugin =
            pname: acpPackage: executable: runtimeRev:
            pkgs.vimUtils.buildVimPlugin {
              inherit pname;
              version = "0";
              src = source;
              postInstall = ''
                substituteInPlace "$out/lua/phenix_nvim/config.lua" \
                  --replace-fail 'command = "phenix-basic-acp"' \
                  'command = "${acpPackage}/bin/${executable}"'
                mkdir -p "$out/share/phenix-ai.nvim"
                install -Dm644 ${source}/tests/p1_live_prompt.lua "$out/share/phenix-ai.nvim/p1_live_prompt.lua"
                install -Dm644 ${source}/tests/fbp_review_product.lua "$out/share/phenix-ai.nvim/fbp_review_product.lua"
                install -Dm644 ${source}/tests/tree_driver.lua "$out/share/phenix-ai.nvim/tree_driver.lua"
                install -Dm644 ${source}/tests/fbp_openrouter.lua "$out/share/phenix-ai.nvim/fbp_openrouter.lua"
                install -Dm644 ${source}/tests/fbp_advanced_live.lua "$out/share/phenix-ai.nvim/fbp_advanced_live.lua"
                install -Dm644 ${source}/tests/fbp_managed_live.lua "$out/share/phenix-ai.nvim/fbp_managed_live.lua"
                install -Dm644 ${source}/tests/fbp_live_product.lua "$out/share/phenix-ai.nvim/fbp_live_product.lua"
                printf '%s\n' ${pkgs.lib.escapeShellArg runtimeRev} \
                  > "$out/share/phenix-ai.nvim/phenix-ai-revision"
              '';
            };
          mkP1Plugin =
            pname: acpPackage: executable:
            mkPlugin pname acpPackage executable (phenix-ai.rev or "dirty");
          # The preview launcher composes the scripted ACP host and an isolated
          # state directory. Lua still receives only the ordinary ACP process.
          fbpLauncher = pkgs.writeShellApplication {
            name = "phenix-fbp-review-acp";
            text = ''
              umask 077
              root="''${PHENIX_FBP_REVIEW_STATE:-''${XDG_STATE_HOME:-$HOME/.local/state}/phenix/fbp-review}"
              mkdir -p -- "$root"
              exec ${phenix-ai-fbp.packages.${system}.phenix-agent}/bin/phenix-agent run \
                --frontend acp --profile local --provider fake --session-root "$root"
            '';
          };
          fbpPlugin = mkPlugin "phenix-ai.nvim-fbp-review" fbpLauncher "phenix-fbp-review-acp" (
            phenix-ai-fbp.rev or "dirty"
          );
          # Explicit host configuration; the editor forwards ACP and does not
          # own provider auth, protocol selection or resource grants.
          fbpRealLauncher = pkgs.writeShellApplication {
            name = "phenix-fbp-acp";
            text = ''
              umask 077
              : "''${PHENIX_FBP_PROVIDER:?select a real provider}"
              : "''${PHENIX_FBP_CONNECTION:?select a provider connection}"
              : "''${PHENIX_FBP_PROTOCOL:?select a model protocol}"
              : "''${PHENIX_FBP_MODEL:?select a model}"
              : "''${PHENIX_FBP_CREDENTIAL:?select a credential source, not a secret}"
              : "''${PHENIX_FBP_STATE:?select a private session root for this binding}"
              if [ "$PHENIX_FBP_PROVIDER" = fake ]; then
                echo "Use the separate FBP review package for fake inference." >&2
                exit 2
              fi
              mkdir -p -- "$PHENIX_FBP_STATE"
              exec ${phenix-ai-fbp.packages.${system}.phenix-agent}/bin/phenix-agent run \
                --frontend acp --profile local \
                --provider "$PHENIX_FBP_PROVIDER" --connection "$PHENIX_FBP_CONNECTION" \
                --protocol "$PHENIX_FBP_PROTOCOL" --model "$PHENIX_FBP_MODEL" \
                --credential "$PHENIX_FBP_CREDENTIAL" --session-root "$PHENIX_FBP_STATE"
            '';
          };
          fbpRealPlugin = mkPlugin "phenix-ai.nvim-fbp" fbpRealLauncher "phenix-fbp-acp" (
            phenix-ai-fbp.rev or "dirty"
          );
          # Both profiles share every account grant. Advanced adds project access.
          mkFbpLauncher =
            profile: grants:
            pkgs.writeShellApplication {
              name = "phenix-fbp-${profile}-acp";
              text = ''
                umask 077
                root="''${XDG_STATE_HOME:-$HOME/.local/state}/phenix/fbp-managed"
                mkdir -p -- "$root"
                exec ${phenix-ai-fbp.packages.${system}.phenix-agent}/bin/phenix-agent run \
                  --frontend acp --profile ${profile} ${grants} --credential-store auto \
                  --grant-provider openrouter/api --grant-provider openai/api \
                  --grant-provider openai/chatgpt --session-root "$root" \
                  --grant-anonymous-model ovhcloud-anonymous/api/chat-completions/Olala-v1.0-mini-7A1B \
                  --grant-anonymous-model claude-code/local/claude-code/sonnet \
                  --grant-anonymous-model claude-code/local/claude-code/opus \
                  --grant-anonymous-model claude-code/local/claude-code/haiku \
                  --provider-timeout-seconds 120
              '';
            };
          fbpManagedLauncher = mkFbpLauncher "managed" "";
          fbpAdvancedLauncher = mkFbpLauncher "advanced" ''--workspace "$(pwd -P)" --max-tool-calls 8'';
          fbpAdvancedPlugin =
            mkPlugin "phenix-ai.nvim-fbp-advanced" fbpAdvancedLauncher "phenix-fbp-advanced-acp"
              (phenix-ai-fbp.rev or "dirty");
          fbpManagedPlugin =
            mkPlugin "phenix-ai.nvim-fbp-managed" fbpManagedLauncher "phenix-fbp-managed-acp"
              (phenix-ai-fbp.rev or "dirty");
          p1Plugin = mkP1Plugin "phenix-ai.nvim-basic" basicAcp "phenix-basic-acp";
          managedPlugin =
            mkP1Plugin "phenix-ai.nvim-managed" phenix-ai.packages.${system}.phenix-basic-managed-acp
              "phenix-basic-managed-acp";
          realPlugin = mkP1Plugin "phenix-ai.nvim-live" realAcp "phenix-basic-http-acp";
          openAiApiPlugin =
            mkP1Plugin "phenix-ai.nvim-openai-api" phenix-ai.packages.${system}.phenix-basic-openai-api-acp
              "phenix-basic-openai-api-acp";
          p1AuthPlugin =
            mkP1Plugin "phenix-ai.nvim-p1-auth" phenix-ai.packages.${system}.phenix-basic-p1-auth-acp
              "phenix-basic-p1-auth-acp";
          realPrompt = pkgs.writeShellApplication {
            name = "phenix-p1-live-prompt";
            runtimeInputs = [ pkgs.neovim ];
            text = ''
              if [ "$#" -eq 0 ]; then
                echo "Usage: phenix-p1-live-prompt PROMPT..." >&2
                echo "Set OPENAI_API_KEY or PHENIX_MODEL_HTTP_API_KEY in the environment." >&2
                exit 2
              fi
              export PHENIX_P1_PROMPT="$*"
              exec nvim --headless -u NONE \
                --cmd ${pkgs.lib.escapeShellArg "set rtp^=${realPlugin}"} \
                -l ${realPlugin}/share/phenix-ai.nvim/p1_live_prompt.lua
            '';
          };
        in
        maintenance.${system}.packages.${system}
        // {
          default = p1Plugin;
          phenix-ai-nvim = p1Plugin;
          phenix-ai-nvim-basic = p1Plugin;
        }
        // pkgs.lib.optionalAttrs (hasFbp system) {
          phenix-ai-nvim-fbp-review = fbpPlugin;
          phenix-ai-nvim-fbp = fbpRealPlugin;
          phenix-ai-nvim-fbp-managed = fbpManagedPlugin;
          phenix-ai-nvim-fbp-advanced = fbpAdvancedPlugin;
        }
        // pkgs.lib.optionalAttrs hasManaged {
          phenix-ai-nvim-managed = managedPlugin;
        }
        // pkgs.lib.optionalAttrs hasOpenAiApi {
          phenix-ai-nvim-openai-api = openAiApiPlugin;
        }
        // pkgs.lib.optionalAttrs hasP1Auth {
          phenix-ai-nvim-p1-auth = p1AuthPlugin;
        }
        // pkgs.lib.optionalAttrs (builtins.hasAttr "phenix-basic-http-acp" phenix-ai.packages.${system}) {
          phenix-ai-nvim-live = realPlugin;
          phenix-ai-nvim-live-prompt = realPrompt;
        }
      );

      checks = forAllSystems (
        system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
          source = pkgs.lib.cleanSource ./.;
          p1Plugin = self.packages.${system}.default;
          basicAcpBin = "${phenix-ai.packages.${system}.phenix-basic-acp}/bin/phenix-basic-acp";
        in
        {
          # Lua SDK and ACP transport contracts, with no Basic runtime.
          lua-client = pkgs.runCommand "phenix-ai-nvim-lua-client" { nativeBuildInputs = [ pkgs.neovim ]; } ''
            set -euo pipefail
            export HOME="$TMPDIR/home"
            export XDG_STATE_HOME="$TMPDIR/state"
            mkdir -p "$HOME" "$XDG_STATE_HOME"
            for test in client_sdk p1_client_close p1_client_transport p1_model_picker commands provider_auth_model_ux p1_permission p1_transcript p1_transcript_tail p1_transcript_updates p1_transcript_disclosure p1_ui_runtime; do
              nvim --headless -u NONE \
                --cmd ${pkgs.lib.escapeShellArg "set rtp^=${source}"} \
                -l "${source}/tests/$test.lua"
            done
            touch "$out"
          '';
          # Fast syntax-only gate, independent of Basic runtime/Cargo products.
          # Run first on PRs so malformed Lua tests do not fail only after a
          # costly full Nix integration build.
          lua-syntax = pkgs.runCommand "phenix-ai-nvim-lua-syntax" { nativeBuildInputs = [ pkgs.luajit ]; } ''
            set -euo pipefail
            while IFS= read -r -d "" file; do
              luajit -b "$file" /dev/null
            done < <(find ${source}/lua ${source}/tests -type f -name '*.lua' -print0)
            touch "$out"
          '';
          # Run UI-only regressions before building the Basic ACP binary.
          ui-fast = pkgs.runCommand "phenix-ai-nvim-ui-fast" { nativeBuildInputs = [ pkgs.neovim ]; } ''
            set -euo pipefail
            export HOME="$TMPDIR/home"
            export XDG_STATE_HOME="$TMPDIR/state"
            mkdir -p "$HOME" "$XDG_STATE_HOME"
            for test in p1_transcript p1_transcript_tail p1_transcript_updates p1_model_picker provider_auth_model_ux p1_native_auth_ui p1_auth_cancel p1_auth_env_source p1_oauth_ux_journey n5_submission_lifecycle n5_editor_context_isolation n5_client_tool_admission queue_lifecycle p1_runtime_generation p1_provider_catalog p1_provider_read_queries fbp_managed_selection managed_model_command usage_limits p1_credential_revoke p1_scoped_credential_ui session_titles transcript_prompt_focus; do
              nvim --headless -u NONE \
                --cmd ${pkgs.lib.escapeShellArg "set rtp^=${source}"} \
                -l "${source}/tests/$test.lua"
            done
            touch "$out"
          '';
          provider-auth-ui =
            pkgs.runCommand "phenix-ai-nvim-provider-auth-ui" { nativeBuildInputs = [ pkgs.neovim ]; }
              ''
                set -euo pipefail
                export HOME="$TMPDIR/home"
                export XDG_STATE_HOME="$TMPDIR/state"
                mkdir -p "$HOME" "$XDG_STATE_HOME"
                nvim --headless -u NONE \
                  --cmd ${pkgs.lib.escapeShellArg "set rtp^=${p1Plugin}"} \
                  -l ${source}/tests/commands.lua
                nvim --headless -u NONE \
                  --cmd ${pkgs.lib.escapeShellArg "set rtp^=${p1Plugin}"} \
                  -l ${source}/tests/provider_auth_model_ux.lua
                nvim --headless -u NONE \
                  --cmd ${pkgs.lib.escapeShellArg "set rtp^=${p1Plugin}"} \
                  -l ${source}/tests/p1_oauth_ux_journey.lua
                nvim --headless -u NONE \
                  --cmd ${pkgs.lib.escapeShellArg "set rtp^=${p1Plugin}"} \
                  -l ${source}/tests/p1_native_auth_ui.lua
                nvim --headless -u NONE \
                  --cmd ${pkgs.lib.escapeShellArg "set rtp^=${p1Plugin}"} \
                  -l ${source}/tests/p1_auth_cancel.lua
                nvim --headless -u NONE \
                  --cmd ${pkgs.lib.escapeShellArg "set rtp^=${p1Plugin}"} \
                  -l ${source}/tests/p1_auth_env_source.lua
                nvim --headless -u NONE \
                  --cmd ${pkgs.lib.escapeShellArg "set rtp^=${p1Plugin}"} \
                  -l ${source}/tests/p1_credential_revoke.lua
                nvim --headless -u NONE \
                  --cmd ${pkgs.lib.escapeShellArg "set rtp^=${p1Plugin}"} \
                  -l ${source}/tests/p1_scoped_credential_ui.lua
                nvim --headless -u NONE \
                  --cmd ${pkgs.lib.escapeShellArg "set rtp^=${p1Plugin}"} \
                  -l ${source}/tests/p1_model_config.lua
                touch "$out"
              '';
          p1-default-cutover =
            pkgs.runCommand "phenix-ai-nvim-p1-default-cutover" { nativeBuildInputs = [ pkgs.neovim ]; }
              ''
                set -euo pipefail
                defaultPlugin="${self.packages.${system}.default}"
                test ! -e "$defaultPlugin/lua/phenix.so"
                export PHENIX_P1_BIN="${basicAcpBin}"
                export HOME="$TMPDIR/home"
                export XDG_STATE_HOME="$TMPDIR/state"
                mkdir -p "$HOME" "$XDG_STATE_HOME"
                nvim --headless -u NONE \
                  --cmd ${pkgs.lib.escapeShellArg "set rtp^=${self.packages.${system}.default}"} \
                  -l ${source}/tests/p1_package_default.lua
                # Local display-only projections; not an ACP extension or
                # an agent-facing A2UI protocol. Verify in the installed plugin.
                nvim --headless -u NONE \
                  --cmd ${pkgs.lib.escapeShellArg "set rtp^=${self.packages.${system}.default}"} \
                  -l ${source}/tests/structured_ui.lua
                nvim --headless -u NONE \
                  --cmd ${pkgs.lib.escapeShellArg "set rtp^=${self.packages.${system}.default}"} \
                  -l ${source}/tests/p1_transcript_disclosure.lua
                nvim --headless -u NONE \
                  --cmd ${pkgs.lib.escapeShellArg "set rtp^=${self.packages.${system}.default}"} \
                  -l ${source}/tests/p1_transcript_tail.lua
                nvim --headless -u NONE \
                  --cmd ${pkgs.lib.escapeShellArg "set rtp^=${self.packages.${system}.default}"} \
                  -l ${source}/tests/p1_transcript_updates.lua
                # Presentation-only queue: runtime admission is owned by #891.
                nvim --headless -u NONE \
                  --cmd ${pkgs.lib.escapeShellArg "set rtp^=${self.packages.${system}.default}"} \
                  -l ${source}/tests/queue_lifecycle.lua
                # Editor callback lifecycle regressions use a deterministic
                # transport fake against the installed Lua presentation.
                nvim --headless -u NONE \
                  --cmd ${pkgs.lib.escapeShellArg "set rtp^=${self.packages.${system}.default}"} \
                  -l ${source}/tests/n5_submission_lifecycle.lua
                # Client-only editor buffers are not model-visible context.
                nvim --headless -u NONE \
                  --cmd ${pkgs.lib.escapeShellArg "set rtp^=${self.packages.${system}.default}"} \
                  -l ${source}/tests/n5_editor_context_isolation.lua
                # Missing negotiated client-tool admission must fail explicitly.
                nvim --headless -u NONE \
                  --cmd ${pkgs.lib.escapeShellArg "set rtp^=${self.packages.${system}.default}"} \
                  -l ${source}/tests/n5_client_tool_admission.lua
                nvim --headless -u NONE \
                  --cmd ${pkgs.lib.escapeShellArg "set rtp^=${self.packages.${system}.default}"} \
                  -l ${source}/tests/p1_provider_catalog.lua
                nvim --headless -u NONE \
                  --cmd ${pkgs.lib.escapeShellArg "set rtp^=${self.packages.${system}.default}"} \
                  -l ${source}/tests/p1_provider_read_queries.lua
                # Exercise delayed callbacks after disconnect without launching
                # an ACP process. This must pass for the installed P1 package.
                nvim --headless -u NONE \
                  --cmd ${pkgs.lib.escapeShellArg "set rtp^=${self.packages.${system}.default}"} \
                  -l ${source}/tests/p1_runtime_generation.lua
                touch "$out"
              '';
          p1-product =
            pkgs.runCommand "phenix-ai-nvim-p1-product-check"
              {
                nativeBuildInputs = [ pkgs.neovim ];
              }
              ''
                set -euo pipefail
                export HOME="$TMPDIR/home"
                export XDG_STATE_HOME="$TMPDIR/state"
                export XDG_CACHE_HOME="$TMPDIR/cache"
                export XDG_CONFIG_HOME="$TMPDIR/config"
                mkdir -p "$HOME" "$XDG_STATE_HOME" "$XDG_CACHE_HOME" "$XDG_CONFIG_HOME"
                export PHENIX_BASIC_SQLITE_PATH="$TMPDIR/basic.sqlite"
                export PHENIX_P1_BIN="${basicAcpBin}"
                test -x "$PHENIX_P1_BIN"
                test ! -e "${p1Plugin}/lua/phenix.so"
                test "$(cat ${p1Plugin}/share/phenix-ai.nvim/phenix-ai-revision)" = \
                  ${pkgs.lib.escapeShellArg (phenix-ai.rev or "dirty")}
                nvim --headless -u NONE \
                  --cmd ${pkgs.lib.escapeShellArg "set rtp^=${p1Plugin}"} \
                  -l ${source}/tests/p1_package_default.lua
                nvim --headless -u NONE \
                  --cmd ${pkgs.lib.escapeShellArg "set rtp^=${p1Plugin}"} \
                  -l ${source}/tests/p1_client_product.lua
                nvim --headless -u NONE \
                  --cmd ${pkgs.lib.escapeShellArg "set rtp^=${p1Plugin}"} \
                  -l ${source}/tests/p1_ui_product.lua
                nvim --headless -u NONE \
                  --cmd ${pkgs.lib.escapeShellArg "set rtp^=${p1Plugin}"} \
                  -l ${source}/tests/p1_startup_recovery.lua
                test -s "$PHENIX_BASIC_SQLITE_PATH"
                touch "$out"
              '';
        }
        //
          pkgs.lib.optionalAttrs (builtins.hasAttr "phenix-basic-openai-api-acp" phenix-ai.packages.${system})
            {
              p1-openai-api-client =
                pkgs.runCommand "phenix-ai-nvim-openai-api-client" { nativeBuildInputs = [ pkgs.neovim ]; }
                  ''
                    set -euo pipefail
                    plugin="${self.packages.${system}.phenix-ai-nvim-openai-api}"
                    runtime="${
                      phenix-ai.packages.${system}.phenix-basic-openai-api-acp
                    }/bin/phenix-basic-openai-api-acp"
                    test -x "$runtime"
                    test ! -e "$plugin/lua/phenix.so"
                    grep -F "$runtime" "$plugin/lua/phenix_nvim/config.lua"
                    test "$(cat "$plugin/share/phenix-ai.nvim/phenix-ai-revision")" = \
                      ${pkgs.lib.escapeShellArg (phenix-ai.rev or "dirty")}
                    export HOME="$TMPDIR/home"
                    export XDG_STATE_HOME="$TMPDIR/state"
                    mkdir -p "$HOME" "$XDG_STATE_HOME"
                    nvim --headless -u NONE \
                      --cmd ${pkgs.lib.escapeShellArg "set rtp^=${self.packages.${system}.phenix-ai-nvim-openai-api}"} \
                      -l ${source}/tests/p1_scoped_credential_ui.lua
                    # Exercise the packaged native provider, not only mocked Lua dialogs.
                    # The deterministic HTTP streaming product remains in phenix-ai CI.
                    export PHENIX_BASIC_SQLITE_PATH="$TMPDIR/native-openai-api.sqlite"
                    export PHENIX_CREDENTIAL_FILE_CONSENT=1
                    export PHENIX_CREDENTIAL_FILE_DIRECTORY="$TMPDIR/provider-credentials"
                    export PHENIX_P1_OPENAI_API_BIN="$runtime"
                    mkdir -p "$PHENIX_CREDENTIAL_FILE_DIRECTORY"
                    nvim --headless -u NONE \
                      --cmd ${pkgs.lib.escapeShellArg "set rtp^=${self.packages.${system}.phenix-ai-nvim-openai-api}"} \
                      -l ${source}/tests/p1_openai_api_package_product.lua
                    touch "$out"
                  '';
            }
        //
          pkgs.lib.optionalAttrs (builtins.hasAttr "phenix-basic-p1-auth-acp" phenix-ai.packages.${system})
            {
              p1-combined-auth-client =
                pkgs.runCommand "phenix-ai-nvim-p1-auth-auth-client" { nativeBuildInputs = [ pkgs.neovim ]; }
                  ''
                    set -euo pipefail
                    plugin="${self.packages.${system}.phenix-ai-nvim-p1-auth}"
                    runtime="${phenix-ai.packages.${system}.phenix-basic-p1-auth-acp}/bin/phenix-basic-p1-auth-acp"
                    test -x "$runtime"
                    test ! -e "$plugin/lua/phenix.so"
                    grep -F "$runtime" "$plugin/lua/phenix_nvim/config.lua"
                    test "$(cat "$plugin/share/phenix-ai.nvim/phenix-ai-revision")" = \
                      ${pkgs.lib.escapeShellArg (phenix-ai.rev or "dirty")}
                    export HOME="$TMPDIR/home"
                    export XDG_STATE_HOME="$TMPDIR/state"
                    mkdir -p "$HOME" "$XDG_STATE_HOME"
                    nvim --headless -u NONE \
                      --cmd ${pkgs.lib.escapeShellArg "set rtp^=${self.packages.${system}.phenix-ai-nvim-p1-auth}"} \
                      -l ${source}/tests/p1_oauth_ux_journey.lua
                    export PHENIX_CREDENTIAL_FILE_CONSENT=1
                    export PHENIX_CREDENTIAL_FILE_DIRECTORY="$TMPDIR/oauth-vault"
                    export PHENIX_BASIC_SQLITE_PATH="$TMPDIR/chatgpt.sqlite"
                    export PHENIX_P1_CHATGPT_BIN="$runtime"
                    mkdir -p "$PHENIX_CREDENTIAL_FILE_DIRECTORY"
                    # The credential-files backend deliberately rejects directories
                    # with group/other access; mkdir's default 0755 is not safe.
                    chmod 0700 "$PHENIX_CREDENTIAL_FILE_DIRECTORY"
                    nvim --headless -u NONE \
                      --cmd ${pkgs.lib.escapeShellArg "set rtp^=${self.packages.${system}.phenix-ai-nvim-p1-auth}"} \
                      -l ${source}/tests/p1_chatgpt_native_auth_product.lua
                    # Exercise the exact user command through the installed native
                    # ACP process, not merely the lower-level provider requests.
                    nvim --headless -u NONE \
                      --cmd ${pkgs.lib.escapeShellArg "set rtp^=${self.packages.${system}.phenix-ai-nvim-p1-auth}"} \
                      -l ${source}/tests/p1_installed_auth_command_product.lua
                    touch "$out"
                  '';
            }
        // pkgs.lib.optionalAttrs (hasFbp system) {
          fbp-real-launcher = pkgs.runCommand "phenix-ai-nvim-fbp-real-launcher" { } ''
            plugin="${self.packages.${system}.phenix-ai-nvim-fbp}"
            test "$(cat "$plugin/share/phenix-ai.nvim/phenix-ai-revision")" = ${
              pkgs.lib.escapeShellArg (phenix-ai-fbp.rev or "dirty")
            }
            launcher="$(sed -n 's/.*command = "\(.*\/bin\/phenix-fbp-acp\)".*/\1/p' "$plugin/lua/phenix_nvim/config.lua")"
            test -x "$launcher"
            # Without explicit configuration the real launcher must refuse,
            # rather than silently start a fixture or read a default key.
            if env -i PATH="$PATH" "$launcher" </dev/null >"$TMPDIR/output" 2>"$TMPDIR/error"; then
              echo "unconfigured real launcher unexpectedly succeeded" >&2
              exit 1
            fi
            grep -F 'select a real provider' "$TMPDIR/error"
            test ! -s "$TMPDIR/output"
            touch "$out"
          '';
          fbp-managed-product =
            pkgs.runCommand "phenix-ai-nvim-fbp-managed-product" { nativeBuildInputs = [ pkgs.neovim ]; }
              ''
                export HOME="$TMPDIR/home"
                export XDG_STATE_HOME="$TMPDIR/state"
                export XDG_CACHE_HOME="$TMPDIR/cache"
                export XDG_CONFIG_HOME="$TMPDIR/config"
                mkdir -p "$HOME" "$XDG_STATE_HOME" "$XDG_CACHE_HOME" "$XDG_CONFIG_HOME"
                unset OPENROUTER_API_KEY PHENIX_FBP_PROVIDER PHENIX_FBP_CONNECTION PHENIX_FBP_PROTOCOL PHENIX_FBP_MODEL PHENIX_FBP_CREDENTIAL PHENIX_FBP_STATE
                plugin="${self.packages.${system}.phenix-ai-nvim-fbp-managed}"
                test "$(cat "$plugin/share/phenix-ai.nvim/phenix-ai-revision")" = ${
                  pkgs.lib.escapeShellArg (phenix-ai-fbp.rev or "dirty")
                }
                nvim --headless -u NONE --cmd "set rtp^=$plugin" \
                  --cmd "runtime plugin/phenix.lua" \
                  -l ${source}/tests/fbp_managed_product.lua
                touch "$out"
              '';
          fbp-advanced-product =
            pkgs.runCommand "phenix-ai-nvim-fbp-advanced-product" { nativeBuildInputs = [ pkgs.neovim ]; }
              ''
                export HOME="$TMPDIR/home"
                export XDG_STATE_HOME="$TMPDIR/state"
                export XDG_CACHE_HOME="$TMPDIR/cache"
                export XDG_CONFIG_HOME="$TMPDIR/config"
                mkdir -p "$HOME" "$XDG_STATE_HOME" "$XDG_CACHE_HOME" "$XDG_CONFIG_HOME"
                unset OPENROUTER_API_KEY PHENIX_FBP_PROVIDER PHENIX_FBP_CONNECTION PHENIX_FBP_PROTOCOL PHENIX_FBP_MODEL PHENIX_FBP_CREDENTIAL PHENIX_FBP_STATE
                plugin="${self.packages.${system}.phenix-ai-nvim-fbp-advanced}"
                test "$(cat "$plugin/share/phenix-ai.nvim/phenix-ai-revision")" = ${
                  pkgs.lib.escapeShellArg (phenix-ai-fbp.rev or "dirty")
                }
                nvim --headless -u NONE --cmd "set rtp^=$plugin" \
                  --cmd "runtime plugin/phenix.lua" \
                  -l ${source}/tests/fbp_managed_product.lua
                mkdir "$TMPDIR/project"
                cd "$TMPDIR/project"
                printf %s synthetic-file-data > sample.txt
                nvim --headless -u NONE --cmd "set rtp^=$plugin" \
                  --cmd "runtime plugin/phenix.lua" \
                  -l ${source}/tests/fbp_advanced_tools.lua ${
                    phenix-ai-fbp.packages.${system}.phenix-agent
                  }/bin/phenix-agent
                touch "$out"
              '';
          fbp-review-product =
            pkgs.runCommand "phenix-ai-nvim-fbp-review-product" { nativeBuildInputs = [ pkgs.neovim ]; }
              ''
                set -euo pipefail
                unset PHENIX_FBP_TEST_BIN PHENIX_FBP_REVIEW_STATE
                export PHENIX_BASIC_SQLITE_PATH="$TMPDIR/basic-must-not-be-created.sqlite"
                export HOME="$TMPDIR/home"
                export XDG_STATE_HOME="$TMPDIR/state"
                export XDG_CACHE_HOME="$TMPDIR/cache"
                export XDG_CONFIG_HOME="$TMPDIR/config"
                mkdir -p "$HOME" "$XDG_STATE_HOME" "$XDG_CACHE_HOME" "$XDG_CONFIG_HOME" "$TMPDIR/project"
                cd "$TMPDIR/project"
                plugin="${self.packages.${system}.phenix-ai-nvim-fbp-review}"
                test "$(cat "$plugin/share/phenix-ai.nvim/phenix-ai-revision")" = ${
                  pkgs.lib.escapeShellArg (phenix-ai-fbp.rev or "dirty")
                }
                nvim --headless -u NONE \
                  --cmd "set rtp^=$plugin" \
                  --cmd "runtime plugin/phenix.lua" \
                  -l "$plugin/share/phenix-ai.nvim/fbp_review_product.lua"
                touch "$out"
              '';
        }
        //
          pkgs.lib.optionalAttrs (builtins.hasAttr "phenix-basic-managed-acp" phenix-ai.packages.${system})
            {
              p1-managed-provider-product =
                pkgs.runCommand "phenix-ai-nvim-managed-provider-product" { nativeBuildInputs = [ pkgs.neovim ]; }
                  ''
                    set -euo pipefail
                    export HOME="$TMPDIR/home"
                    export XDG_STATE_HOME="$TMPDIR/state"
                    export XDG_CACHE_HOME="$TMPDIR/cache"
                    export XDG_CONFIG_HOME="$TMPDIR/config"
                    mkdir -p "$HOME" "$XDG_STATE_HOME" "$XDG_CACHE_HOME" "$XDG_CONFIG_HOME"
                    export PHENIX_BASIC_SQLITE_PATH="$TMPDIR/managed-basic.sqlite"
                    export PHENIX_P1_MANAGED_BIN="${
                      phenix-ai.packages.${system}.phenix-basic-managed-acp
                    }/bin/phenix-basic-managed-acp"
                    managedPlugin="${self.packages.${system}.phenix-ai-nvim-managed}"
                    test -x "$PHENIX_P1_MANAGED_BIN"
                    test "$(cat "$managedPlugin/share/phenix-ai.nvim/phenix-ai-revision")" = \
                      ${pkgs.lib.escapeShellArg (phenix-ai.rev or "dirty")}
                    grep -F '/bin/phenix-basic-managed-acp' "$managedPlugin/lua/phenix_nvim/config.lua"
                    nvim --headless -u NONE \
                      --cmd ${pkgs.lib.escapeShellArg "set rtp^=${self.packages.${system}.phenix-ai-nvim-managed}"} \
                      -l ${source}/tests/p1_managed_provider_product.lua
                    test -s "$PHENIX_BASIC_SQLITE_PATH"
                    touch "$out"
                  '';
            }
      );
    };
}
