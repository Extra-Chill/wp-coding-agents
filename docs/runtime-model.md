# Runtime model

A runtime that starts an agent reads the agent's context from Data Machine's
`datamachine/list-injectable-memory-files` ability. The
`wp-coding-agents-runtime-model.php` mu-plugin adds the agent's model to the
agent in that result, so the runtime learns which model to run from the same
request:

```json
"agent": { "agent_id": 1, "agent_slug": "franklin", "agent_name": "Franklin",
           "model": { "provider": "anthropic", "model": "claude-sonnet-5-5" } }
```

The model is what Data Machine resolves for the agent in its `agent` mode, the
default model for agents a runtime calls: the agent's own `mode_models.agent`,
then its `default_provider` / `default_model`, then the site's settings. Both
strings are empty when nothing is set. Set it with Data Machine's agent or site
settings, for example:

```sh
wp datamachine agents config <agent> --set='mode_models={"agent":{"provider":"anthropic","model":"claude-sonnet-5-5"}}'
```

The runtime decides which of these it can run and falls back to its own default
for anything else. The mu-plugin uses WordPress's `wp_ability_execute_result`
filter (WordPress 7.1), so it changes nothing on an older WordPress or a site
without Data Machine.

Setup and upgrade install it as they install
[runtime sessions](runtime-sessions.md): on colocated sites, and into
`<path>/wp-content/mu-plugins` for an `--external-wordpress` setup with
`--wordpress-mount <path>`. `tests/runtime-model.sh` checks the result over REST
on a real WordPress with the latest Data Machine release.
