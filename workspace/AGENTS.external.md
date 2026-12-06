# AI Instructions

WordPress control: `{{WP_CLI_CMD}}`. To run several WP-CLI commands in one WordPress boot, pipe them into `{{WP_CLI_CMD}} --batch`, one per line without the leading `wp`; each command's output follows a `== wp <command> (exit <code>)` header. The batch shares one PHP process, so leave out commands that need a fresh process or read their own stdin.

### WordPress Site

{{WORDPRESS_SITE}}
