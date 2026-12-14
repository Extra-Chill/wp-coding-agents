# AI Instructions

WordPress control: `{{WP_CLI_CMD}}`. Plain calls run in a WordPress that stays loaded, so they are fast; put global flags such as `--user=` before the command to keep them fast. Piping input into a command boots WordPress afresh, which is much slower, so pass content as an argument when the command accepts one. To run several WP-CLI commands in one call, pipe them into `{{WP_CLI_CMD}} --batch`, one per line starting with the subcommand or its global flags, for example `option get siteurl`; each command's output follows a `== wp <command> (exit <code>)` header. Use the batch for commands that can share one PHP process and receive any required input as arguments. Run commands that need a fresh process or their own stdin in separate calls.

### WordPress Site

{{WORDPRESS_SITE}}
