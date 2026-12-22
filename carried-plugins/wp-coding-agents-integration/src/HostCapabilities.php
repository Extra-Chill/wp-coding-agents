<?php
/**
 * Host capability probes used by WordPress-resident integrations.
 *
 * @package WpCodingAgents\Integration
 */

declare(strict_types=1);

namespace WpCodingAgents\Integration;

if (!defined('ABSPATH')) {
	exit;
}

require_once __DIR__ . '/HostProcessProbe.php';

/**
 * Process and shell rules live in the probe shared with the CLI transport mu-plugin.
 */
final class HostCapabilities extends \WpCodingAgents_Host_Process_Probe {
	public static function has_writable_content_directory(): bool {
		// phpcs:ignore WordPress.WP.AlternativeFunctions.file_system_operations_is_writable -- Capability probe.
		return defined('WP_CONTENT_DIR') && is_writable(WP_CONTENT_DIR);
	}
}
