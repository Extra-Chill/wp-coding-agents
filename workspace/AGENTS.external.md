# AI Instructions

WordPress control: `{{WP_CLI_CMD}}`. Plain calls run in a WordPress that stays loaded, so they are fast; put global flags such as `--user=` before the command to keep them fast. Piping input into a command boots WordPress afresh, which is much slower, so pass content as an argument when the command accepts one. To run several WP-CLI commands in one call, pipe them into `{{WP_CLI_CMD}} --batch`, one per line without the leading `wp`; each command's output follows a `== wp <command> (exit <code>)` header. The batch shares one PHP process, so leave out commands that need a fresh process or read their own stdin.

### WordPress Site

{{WORDPRESS_SITE}}
