<?php
/**
 * Boot installed mu-plugins, then optionally the integration plugin, as one site
 * would, and dispatch through a CLI channel.
 *
 *   php cli-transport-site.php <mu-plugins dir> <none|current|older>
 *
 * Prints "<sent|failed|no-handler> plugin-hooks=<yes|no>". SITE_DENY_PRIORITY adds
 * a denying capability filter before anything loads.
 */

namespace {
	define( 'ABSPATH', __DIR__ . '/' );

	$GLOBALS['hooks'] = array();
	function add_filter( $hook, $callback, $priority = 10, $accepted_args = 1 ) {
		$GLOBALS['hooks'][ $hook ][ $priority ][] = $callback;
	}
	function add_action( $hook, $callback, $priority = 10, $accepted_args = 1 ) {
		add_filter( $hook, $callback, $priority, $accepted_args );
	}
	function apply_filters( $hook, $value, ...$args ) {
		$callbacks = $GLOBALS['hooks'][ $hook ] ?? array();
		ksort( $callbacks );
		foreach ( array_merge( ...array_values( $callbacks ) ) as $callback ) {
			$value = $callback( $value, ...$args );
		}
		return $value;
	}

	if ( false !== getenv( 'SITE_DENY_PRIORITY' ) ) {
		add_filter( 'wp_coding_agents_host_can_execute_processes', static fn() => false, (int) getenv( 'SITE_DENY_PRIORITY' ) );
	}
	add_filter(
		'wp_coding_agents_cli_channels',
		static fn( $channels ) => $channels + array( 'fixture' => array( 'command' => PHP_BINARY, 'args' => array( '-r', 'exit(0);' ) ) )
	);

	// WordPress loads mu-plugins alphabetically, before any regular plugin.
	foreach ( glob( $argv[1] . '/*.php' ) as $mu_plugin ) {
		require $mu_plugin;
	}
}

// Plugin releases before the shared probe declared this class and provider unconditionally.
namespace WpCodingAgents\Integration {
	if ( 'older' === $argv[2] ) {
		eval(
			'namespace WpCodingAgents\Integration;
			final class HostCapabilities {
				public static function runs_beside_wordpress(): bool { return class_exists("WpCodingAgents_Cli_Channel_Transport", false); }
				public static function can_execute_processes(): bool { return function_exists("proc_open"); }
			}
			function provide_process_execution_capability(bool $available): bool {
				return HostCapabilities::runs_beside_wordpress() ? HostCapabilities::can_execute_processes() : $available;
			}'
		);
		\add_filter( 'wp_coding_agents_host_can_execute_processes', __NAMESPACE__ . '\provide_process_execution_capability' );
	} elseif ( 'current' === $argv[2] ) {
		require \dirname( __DIR__, 2 ) . '/carried-plugins/wp-coding-agents-integration/wp-coding-agents-integration.php';
	}
}

namespace {
	$input   = array( 'connector' => 'fixture', 'recipient' => 'r', 'message' => 'm' );
	$handler = apply_filters( 'wp_agent_dispatch_message_handler', null, $input );
	$result  = is_callable( $handler ) ? $handler( $input ) : null;
	$status  = null === $result ? 'no-handler' : ( is_array( $result ) && ! empty( $result['sent'] ) ? 'sent' : 'failed' );
	$plugin  = function_exists( 'WpCodingAgents\Integration\provide_process_execution_capability' ) || isset( $GLOBALS['hooks']['wp_abilities_api_init'] );
	echo $status . ' plugin-hooks=' . ( $plugin ? 'yes' : 'no' );
}
