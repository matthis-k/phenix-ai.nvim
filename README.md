# Phenix AI.nvim

Neovim frontend for the [Phenix AI](https://github.com/matthis-k/phenix-ai) M1/P1 Basic agent. The supported Nix default is the real ACP client; no oldmain native Lua binding, agent loop or compatibility backend is packaged.

## Packages

- `phenix-ai-nvim` (also `default` and `phenix-ai-nvim-basic`): installed Basic ACP client, with the runtime's scripted Model for deterministic use.
- `phenix-ai-nvim-live`: the same Neovim UI connected to the runtime's HTTP Model.
- `phenix-ai-nvim-openai-api` (opt-in): verified OpenAI API-key login through the runtime-owned credential store, provider catalog, and account-scoped HTTP model selection.
- `phenix-ai-nvim-p1-auth` (opt-in): one native ACP client for OpenAI API keys (masked input or named environment source) and ChatGPT browser OAuth with provider-owned logout.
- `phenix-ai-nvim-live-prompt`: headless real-model prompt runner (answer on stdout; diagnostics on stderr).

All outputs use the same `phenix_client` Lua SDK, Neovim UI and ACP v1 transport. The flake lock pins the matching Phenix M1 runtime; the distribution must follow this client/runtime pair.

## Interactive use

Install the plugin into Neovim and configure the normal frontend:

```lua
require("phenix_nvim").setup({ auto_connect = true })
```

The Basic package supplies its exact ACP executable without needing a PATH lookup. Editor presentation overrides such as `side`, `width` and `compose_height` are permitted. The client must not configure Phenix's credentials, process environment, state store, graph, logging policy or execution limits.

Use `:Phenix new` to open a chat, write into the compose window, and press Enter in normal mode or write the buffer to submit. The transcript, tool activity, multiple Neovim chat surfaces and status projection are rendered by the existing client UI. `:Phenix session load` or `:Phenix session select` opens a picker of saved session titles (currently `session 1`, `session 2`, and so on) and restores the selected durable session from the runtime's journal. Session identifiers stay internal to the client. `:Phenix cancel` requests cancellation, and `:Phenix capabilities` displays capabilities advertised by the connected runtime.

Model identity is read from ACP session configuration; `:Phenix model` selects from currently authorized runtime choices. The opt-in OpenAI API preset supports `:Phenix auth` for the specifically admitted profile. The default Basic preset remains scripted and its provider management can be metadata-only. Session listing is partial (sessions known to this connection). The combined P1 auth package provides a separately authorized ChatGPT OAuth connection; this does not establish a particular ChatGPT subscription entitlement. Full cross-provider routing, arbitrary account switching, client-side tool admission, logs, and image prompts remain unsupported and must not fall back to a legacy client. Text and resource-link prompts are supported.

## Usage limits

The window bar shows, next to the model, the limit that this model reaches first:
how much is left and when it resets. It turns to a warning at 20% left and to an
error when the limit is reached. A narrow window shortens the text and drops it
first, unless the limit is close or reached. `:Phenix usage` lists every limit.

Only providers that report their usage appear here: Claude Code (plan limits) and
OpenRouter (budgets of the key). ChatGPT offers no such report, so the bar shows
only "usage limit reached" after ChatGPT refuses a prompt, without a reset time.
Phenix reads the numbers when a chat opens and after an answer, at most once a
minute.

## Opt-in verified OpenAI API authentication

Use the `phenix-ai-nvim-openai-api` package (or distribution
`nvim-nix-openai-api`). Create a private credential directory outside the Nix
store and explicitly enable the file backend in the runtime environment:

```sh
mkdir -p "$HOME/.local/state/phenix/openai-api-credentials"
chmod 700 "$HOME/.local/state/phenix/openai-api-credentials"
export PHENIX_CREDENTIAL_FILE_DIRECTORY="$HOME/.local/state/phenix/openai-api-credentials"
export PHENIX_CREDENTIAL_FILE_CONSENT=1
```

Inside Neovim use `:Phenix auth`, enter the OpenAI API key through masked
input for the authorized `openai/api/personal` profile, then create a session
with `:Phenix new`, select an authorized model with `:Phenix model`, and
send a prompt. Credential import never means authenticated: the provider must
check its models endpoint and report the current `Authenticated` status.
`:Phenix auth revoke openai api personal` revokes this profile; session
restart and revoked selected models must not reuse it. Secrets are not
embedded in Nix source, history, ACP model selections, or frontend catalogs.

The opt-in file backend is protected by filesystem permissions but is not
encrypted at rest. Model discovery is not a guarantee of inference quota.
This API-only preset does not implement ChatGPT OAuth. Use the separate
`phenix-ai-nvim-p1-auth` composition for the combined authorized API and
ChatGPT browser sign-in paths.

## Opt-in combined OpenAI API and ChatGPT OAuth authentication

Install `phenix-ai-nvim-p1-auth` or use the corresponding distribution
package `nvim-nix-p1-auth`. Give the runtime an explicitly opted-in private
credential directory outside the Nix store:

```sh
mkdir -p "$HOME/.local/state/phenix/p1-auth-credentials"
chmod 700 "$HOME/.local/state/phenix/p1-auth-credentials"
export PHENIX_CREDENTIAL_FILE_DIRECTORY="$HOME/.local/state/phenix/p1-auth-credentials"
export PHENIX_CREDENTIAL_FILE_CONSENT=1
nix run 'github:matthis-k/phenix-nvim#nvim-nix-p1-auth'
```

Inside Neovim, `:Phenix auth` selects between the runtime-advertised
OpenAI API-key route and ChatGPT browser OAuth. The API key can be entered
through masked input or referenced by an environment-variable name; for
ChatGPT follow the browser challenge and complete its callback. Esc/q cancels
the browser flow. Then use `:Phenix new`, `:Phenix model`, and a prompt.
Sign out the explicit ChatGPT account with
`:Phenix auth revoke openai chatgpt personal` and confirmation.
If remote revocation cannot be confirmed, the UI warns that credentials
were removed locally and **does not claim server-side sign-out**. The
filesystem-protected credential backend is not encrypted at rest.

The combined editor and local deterministic product tests are verified in CI;
external-account eligibility, real inference, refresh and issuer-side
revocation still require a separate live acceptance test. See the
[distribution acceptance checklist](https://github.com/matthis-k/phenix-nvim/blob/main/docs/auth-ux-test.md).

## Live HTTP Model

Supply credentials only to the runtime's process environment:

```sh
export OPENAI_API_KEY="..."  # alternatively PHENIX_MODEL_HTTP_API_KEY
export PHENIX_MODEL_HTTP_MODEL="gpt-4.1-mini"
nix run .#phenix-ai-nvim-live-prompt -- "Describe your available tools"
```

Set `PHENIX_MODEL_HTTP_ENDPOINT` for another OpenAI-compatible chat-completions endpoint. The default product does not incur an API charge: the live Model is opt-in. CI uses a local HTTP streaming fixture, not provider credentials.

## Contracts and verification

The runtime exclusively owns sessions, graph execution, model/provider catalogs, permissions, storage and durable history. `phenix_client` forwards ACP requests and subscribes to events. `phenix_nvim.runtime` projects those responses into the existing sidebar/transcript/compose controls, never a second authoritative state store.

`nix flake check -L` validates the installed P1 default and Basic ACP product. The product acceptance covers real Neovim chat, two turns with tool calls, resource links, failure/retry of a missing ACP executable and replay of SQLite-journal history. Unit tests cover request/permission validation and callback lifetime. No oldmain code path is exercised or shipped.

See [the client roadmap](spec/p1-p2-client-roadmap.md), [P1 SDK contract](spec/p1-client-sdk.md) and [runtime management issue #891](https://github.com/matthis-k/phenix-ai/issues/891). Advanced agent, MCP client-contributed capabilities and A2UI negotiation are additive later work, not alternative P1 backends.

## Isolated FBP editor preview

On x86_64 Linux the optional `phenix-ai-nvim-fbp-review` artifact exercises the
real FBP ACP executable with a deterministic local provider. It does not replace
Basic or the existing authenticated product. Use the usual `:Phenix new`,
compose/send, and `:Phenix session load` flow. Restart/replay uses the same
project directory. The default preview state lives under
`$XDG_STATE_HOME/phenix/fbp-review` (or `~/.local/state/phenix/fbp-review`);
use a distinct `PHENIX_FBP_REVIEW_STATE` per simultaneous preview process.

This is for validating the editor/runtime boundary without network credentials or
workspace writes. The preview does not claim model switching, session discovery,
or the old interactive Auth and OAuth workflows.

### Real FBP inference

The separately packaged `phenix-ai-nvim-fbp` client starts the same FBP runtime
with an explicitly configured provider, connection, protocol, model, credential
source and private session root. For anonymous access:

```sh
export PHENIX_FBP_PROVIDER=ovhcloud-anonymous
export PHENIX_FBP_CONNECTION=api
export PHENIX_FBP_PROTOCOL=chat-completions
export PHENIX_FBP_MODEL=Olala-v1.0-mini-7A1B
export PHENIX_FBP_CREDENTIAL=anonymous
export PHENIX_FBP_STATE="$HOME/.local/state/phenix/fbp-ovhcloud"
```

For OpenRouter, select `openrouter`, an exact compatible model and
`PHENIX_FBP_CREDENTIAL=env:OPENROUTER_API_KEY`; export the actual key separately.
Use a distinct private state directory for each binding. The credential
variable holds a source specifier, never a secret. The installed real launcher
refuses missing configuration and never selects a mock. No tool grants are
implicit. In-editor provider selection, login and model switching still require
the FBP ACP capability contracts; this launch configuration is not that UI.


### Managed FBP conversations

The `phenix-ai-nvim-fbp-managed` package needs no provider environment
variables. Use `:Phenix new`, enter a prompt, then run `:Phenix send`.
The picker opens on the first send. Run `:Phenix model` to choose before you
write, or to continue the current chat with another model. The new model gets
the chat history, so its provider receives that text too.

The picker works like a file browser. Each provider is a folder of models.
Providers that you can use come first, then those that need a sign-in:

| Key | Action |
| --- | --- |
| `j` `k` | Move |
| `Enter` `l` | Open a folder, choose a model |
| `h` `Backspace` | Go back |
| `/` | Filter; at the top this searches all folders |
| `r` | Load again |
| `q` `Esc` | Close and keep your draft |

- **ChatGPT**: open the folder, choose **Sign in with ChatGPT**, and finish in
  the browser on the same machine. The models of your plan then appear. The
  launcher supports one ChatGPT registration per account directory.
- **Claude Code** uses your installed Claude Code. Run
  `claude` in a terminal and sign in first; a Claude subscription works. Phenix
  does not see that sign-in. If `ANTHROPIC_API_KEY` is set where Neovim starts,
  Claude Code bills that key instead. In the Advanced package
  Claude can ask to read project files; you approve each call.
- **OpenAI API** and **OpenRouter**: open the folder and enter a key.
  Your provider can charge for inference.
- **OVHcloud** offers the remote Olala model without a key.
  The provider receives your prompt and chat history. Use non-sensitive text.

Phenix stores sign-ins and keys in your desktop keyring. Unlock it first. Without
a keyring, it stores them in private files that are not encrypted, under
`~/.local/state/phenix/fbp-managed/.credentials/`. A keyring is recommended.

Run `:Phenix session new` to start an empty chat. It asks for a model on the
first send.
The launcher grants no local tools. Run `:Phenix session select` in the
same project to open a saved conversation from the session-title picker.
Phenix checks the project and model before replay.
Replacing or clearing a key prevents loading chats from the previous
enrollment. Re-enter keys from earlier previews. Old unbound journals
cannot be resumed.

The launcher keeps plaintext chats in `$XDG_STATE_HOME/phenix/fbp-managed`
or `~/.local/state/phenix/fbp-managed`. Only one process can own this
directory at a time. Both FBP presets share this account registry. The older
default launcher has separate credentials.

### Advanced FBP on Linux

Select `phenix-ai-nvim-fbp-advanced` for the P2 harness. Start Neovim in
the project directory. Follow the same authentication and chat steps as
managed FBP. Select a model that supports function calls. Try asking it to
read a specific file and summarize it.

- Check the provider, root and file before choosing **Allow once**. Enter
  defaults to **Deny**. Closing a request also declines it.
- Approved file contents and listings go to the provider and remain in
  plaintext chat history. Each new read needs a fresh decision.
- The model sees 12 recent completed turns, can search this chat's older
  messages and gets up to eight tool calls per turn. It has no write or
  command grant. Review interrupted reads before continuing.
- Use `:Phenix capabilities` for the active harness and `:Phenix usage` for
  the account's usage limits and the last completed live turn. Token counts are
  the last provider report, with `?` for missing values. Replay clears the turn.

Managed and Advanced share account storage and the launcher lock. Each
preset lists and reopens only its own conversations.
