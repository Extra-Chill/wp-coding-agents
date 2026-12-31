<?php
/**
 * Plugin Name: WP Coding Agents Integration
 * Plugin URI: https://github.com/Extra-Chill/wp-coding-agents
 * Description: Focused WordPress runtime contracts for wp-coding-agents consumers.
 * Requires at least: 6.9
 * Requires PHP: 7.4
 * Version: 0.1.0
 * Author: Extra Chill
 * License: GPL-2.0-or-later
 * License URI: https://spdx.org/licenses/GPL-2.0-or-later.html
 * Update URI: https://github.com/Extra-Chill/wp-coding-agents
 * Text Domain: wp-coding-agents-integration
 *
 * @package WpCodingAgents\Integration
 */

declare(strict_types=1);

namespace WpCodingAgents\Integration;

if (!defined('ABSPATH')) {
	exit;
}

require_once __DIR__ . '/src/HostCapabilities.php';
require_once __DIR__ . '/src/PluginUpdates.php';
require_once __DIR__ . '/src/SiteAgentSetup.php';
require_once __DIR__ . '/src/Onboarding.php';
require_once __DIR__ . '/src/AgentTurnTools.php';
require_once __DIR__ . '/src/WordPressComConversations.php';
require_once __DIR__ . '/src/WordPressComApprovals.php';

// A leftover mu-plugin copy of the runtime bridge loads first; skip ours entirely so old and new code never mix.
if (!\class_exists('WpCodingAgents_Inbound_Events', false)) {
	require_once __DIR__ . '/src/PrivateTurn.php';
	require_once __DIR__ . '/src/RuntimeBridge.php';
	PrivateTurn::register();
}

// Likewise for a leftover mu-plugin copy of runtime sessions, which registered itself.
if (!\class_exists('WpCodingAgents_Runtime_Sessions', false)) {
	require_once __DIR__ . '/src/RuntimeSessions.php';
	\WpCodingAgents_Runtime_Sessions::register();
}

/**
 * Declare child-process support only after the installed host probe succeeds.
 */
function provide_process_execution_capability(bool $available): bool {
	return HostCapabilities::answer_process_execution($available);
}

/**
 * Declare the local process workspace only when the installed host can write it.
 */
function provide_writable_process_workspace_capability(bool $available): bool {
	return $available || (HostCapabilities::runs_beside_wordpress() && HostCapabilities::has_writable_content_directory());
}

/**
 * Supply shell availability through Intelligence's provider-neutral contract.
 */
function provide_intelligence_shell_capability(bool $available): bool {
	return $available || (HostCapabilities::runs_beside_wordpress() && HostCapabilities::has_shell());
}

/**
 * Supply writable content-directory availability through Intelligence's contract.
 */
function provide_intelligence_writable_content_capability(bool $available): bool {
	return $available || apply_filters('wp_coding_agents_host_has_writable_process_workspace', false);
}

add_filter('wp_coding_agents_host_can_execute_processes', __NAMESPACE__ . '\\provide_process_execution_capability');
add_filter('wp_coding_agents_host_has_writable_process_workspace', __NAMESPACE__ . '\\provide_writable_process_workspace_capability');
add_filter('intelligence_host_has_shell', __NAMESPACE__ . '\\provide_intelligence_shell_capability');
add_filter('intelligence_host_has_writable_content_directory', __NAMESPACE__ . '\\provide_intelligence_writable_content_capability');

PluginUpdates::register();

if (defined('WP_CLI') && WP_CLI) {
	require_once __DIR__ . '/src/SetupCommand.php';
	\WP_CLI::add_command('coding-agents setup', array(SetupCommand::class, 'setup'));
	\WP_CLI::add_command('coding-agents setup-resume', array(SetupCommand::class, 'resume'));
}

add_action('plugins_loaded', array(SiteAgentSetup::class, 'register_memory'), 30);
add_action('wp_abilities_api_init', array(SiteAgentSetup::class, 'register_ability'));
Onboarding::register();
AgentTurnTools::register();
WordPressComConversations::register();
WordPressComApprovals::register();
