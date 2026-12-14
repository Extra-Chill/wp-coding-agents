#!/bin/bash
# guidance/wordpress-source.workspace.sh — installed WordPress source, workspace mode.
#
# Same purpose as the managed variant: CAPABILITY. The agent should be an expert
# on its own runtime by reading the WordPress actually installed here rather
# than relying on training data. The read-only boundary is a qualifier, not the
# point — see the header of wordpress-source.managed.sh and #322.
#
# What differs from managed is only where changes land: engineering routes them
# through configured repositories so they are tracked in git and reviewed.

guidance_id() { printf 'wordpress-source'; }
guidance_priority() { printf '1'; }
guidance_label() { printf 'WordPress Source'; }
guidance_description() { printf 'Points the agent at the installed WordPress source as read-only reference.'; }
guidance_freshness() { printf 'static'; }
guidance_conditions() { printf 'Registered by wp-coding-agents on workspace-mode installations.'; }

guidance_render() {
  cat <<'MD'
## WordPress Source (Direct Reference, Read-Only)

The WordPress running this site is on disk underneath you. Read it to verify core APIs, hooks, conventions, and runtime behavior. Base claims about this site on the installed source:

- `wp-includes/` — core internals: the hook system, query, HTTP, database, and template APIs.
- `wp-admin/` — the other half of core: admin screens, list tables, media and upgrade routines.
- `wp-content/plugins/` and `wp-content/themes/` — every extension installed here.

Grep and read these freely. They are the ground truth for how this site actually behaves.

These paths are **read-only reference** for reading APIs and verifying behavior. Make code changes in the configured repository checkout.

Use `wp-config.php` as read-only reference by default. Edit it directly when
the operator has explicitly opted in with `--owned-writable wp-config.php`;
those edits stay outside the configured repositories.
MD

  local repository
  while IFS= read -r repository; do
    [ -n "$repository" ] || continue
    printf '%s\n' "- \`$repository\`"
  done < <(source_policy_workspace_repositories)
}
