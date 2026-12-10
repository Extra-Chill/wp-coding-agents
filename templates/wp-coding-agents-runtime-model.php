<?php
/**
 * Plugin Name: wp-coding-agents - runtime model
 * Description: Reports the agent's model with its injectable memory files, so a runtime learns both from one request. Managed by wp-coding-agents.
 *
 * A runtime reads its agent's context from Data Machine's
 * `datamachine/list-injectable-memory-files` ability when it starts. This adds
 * `model` to the agent in that result: the provider and model Data Machine
 * resolves for the agent in the `agent` mode, the model a runtime that calls
 * the agent uses unless it chooses its own. The agent's own setting wins, then
 * the site's, as Data Machine resolves every mode. The runtime decides which
 * models it can run.
 */

declare( strict_types = 1 );

defined( 'ABSPATH' ) || exit;

add_filter(
	'wp_ability_execute_result',
	static function ( $result, string $name ) {
		if ( 'datamachine/list-injectable-memory-files' !== $name || ! is_array( $result ) || ! is_array( $result['agent'] ?? null )
			|| ! class_exists( \DataMachine\Core\PluginSettings::class ) ) {
			return $result;
		}
		$result['agent']['model'] = \DataMachine\Core\PluginSettings::resolveModelForAgentMode( (int) $result['agent']['agent_id'], 'agent' );
		return $result;
	},
	10,
	2
);
