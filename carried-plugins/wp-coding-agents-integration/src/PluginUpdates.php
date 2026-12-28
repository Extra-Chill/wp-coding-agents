<?php
/**
 * Offer and verify locked managed-plugin releases through core's update hooks.
 *
 * locks/plugins.json is written when the integration zip is packaged
 * (scripts/package-integration-plugin.sh). It maps each managed plugin's
 * Update URI to the locked version, release zip URL and that zip's SHA-256, so
 * sites make no GitHub API calls. Hosts that pin their own versions return
 * false from `wp_coding_agents_manage_plugin_updates`.
 *
 * @package WpCodingAgents\Integration
 */

declare(strict_types=1);

namespace WpCodingAgents\Integration;

if (!defined('ABSPATH')) {
	exit;
}

final class PluginUpdates {
	public const SELF_UPDATE_URI = 'https://github.com/Extra-Chill/wp-coding-agents';

	public static function register(): void {
		add_filter('update_plugins_github.com', array(self::class, 'offer_update'), 10, 3);
		add_filter('upgrader_pre_download', array(self::class, 'pre_download'), 10, 4);
	}

	/**
	 * Answer core's update check for a locked plugin or this plugin itself.
	 *
	 * Core offers the result only when its version is newer than the installed
	 * one, so a plugin above the lock is never downgraded.
	 *
	 * @param array|false $update      Update offered by an earlier filter.
	 * @param array       $plugin_data Plugin headers.
	 * @param string      $plugin_file Plugin basename.
	 * @return array|false
	 */
	public static function offer_update($update, $plugin_data, $plugin_file) {
		if (!self::enabled()) {
			return $update;
		}
		$uri = (string) ($plugin_data['UpdateURI'] ?? '');
		$release = self::lock()[$uri] ?? (self::SELF_UPDATE_URI === $uri ? self::latest_self_release() : null);
		if (null === $release) {
			return $update;
		}
		return array(
			'id' => $uri,
			'slug' => dirname((string) $plugin_file),
			'version' => $release['version'],
			'url' => $uri,
			'package' => $release['package'],
		);
	}

	/**
	 * Download only the locked zip for a locked plugin, and only if its SHA-256 matches.
	 *
	 * @param bool|string|\WP_Error $reply      Earlier filter result.
	 * @param string                $package    Package URL core is about to download.
	 * @param mixed                 $upgrader   Upgrader instance.
	 * @param array                 $hook_extra Upgrade context.
	 * @return bool|string|\WP_Error
	 */
	public static function pre_download($reply, $package, $upgrader = null, $hook_extra = array()) {
		unset($upgrader);
		$plugin = is_array($hook_extra) ? (string) ($hook_extra['plugin'] ?? '') : '';
		if ('' === $plugin || !self::enabled()) {
			return $reply;
		}
		$release = self::lock()[self::update_uri($plugin)] ?? null;
		if (null === $release) {
			return $reply;
		}
		if ($package !== $release['package']) {
			return new \WP_Error('wp_coding_agents_unlocked_package', sprintf('Refusing %s for %s: only the locked release %s may be installed.', $package, $plugin, $release['package']));
		}
		return self::download_locked($release);
	}

	/** @return string|\WP_Error */
	public static function download_locked(array $release) {
		$package = $release['package'];
		$file = download_url($package);
		if (is_wp_error($file)) {
			return $file;
		}
		if (!hash_equals($release['sha256'], (string) hash_file('sha256', $file))) {
			wp_delete_file($file);
			return new \WP_Error('wp_coding_agents_package_hash_mismatch', sprintf('Refusing %s: its SHA-256 does not match the lock.', $package));
		}
		return $file;
	}

	private static function enabled(): bool {
		return (bool) apply_filters('wp_coding_agents_manage_plugin_updates', true);
	}

	/**
	 * @return array<string, array{version: string, package: string, sha256: string}>
	 */
	public static function lock(): array {
		$file = dirname(__DIR__) . '/locks/plugins.json';
		$lock = is_readable($file) ? json_decode((string) file_get_contents($file), true) : null;
		return array_filter(
			is_array($lock) ? $lock : array(),
			static fn($entry): bool => is_array($entry)
				&& is_string($entry['version'] ?? null)
				&& 0 === strpos((string) ($entry['package'] ?? ''), 'https://')
				&& 1 === preg_match('/^[0-9a-f]{64}$/', (string) ($entry['sha256'] ?? ''))
		);
	}

	private static function update_uri(string $plugin): string {
		$file = WP_PLUGIN_DIR . '/' . $plugin;
		if (0 !== validate_file($plugin) || !is_file($file)) {
			return '';
		}
		if (!function_exists('get_plugin_data')) {
			require_once ABSPATH . 'wp-admin/includes/plugin.php';
		}
		return (string) get_plugin_data($file, false, false)['UpdateURI'];
	}

	/**
	 * Resolve the latest wp-coding-agents release from github.com's
	 * /releases/latest redirect (not the GitHub API), following a moved repository.
	 *
	 * No SHA-256 check applies to this self-update: the lock ships inside this
	 * plugin's own zip, so it cannot contain that zip's hash.
	 *
	 * @return array{version: string, package: string}|null
	 */
	private static function latest_self_release(): ?array {
		$url = self::SELF_UPDATE_URI . '/releases/latest';
		// A renamed or transferred repository redirects to its new address first.
		for ($hop = 0; $hop < 3; $hop++) {
			$response = wp_remote_head($url, array('redirection' => 0, 'timeout' => 10));
			$url = (string) wp_remote_retrieve_header($response, 'location');
			if (1 === preg_match('#^(https://github\.com/[^/]+/[^/]+)/releases/tag/v([0-9]+\.[0-9]+\.[0-9]+)$#', $url, $matches)) {
				return array(
					'version' => $matches[2],
					'package' => $matches[1] . '/releases/download/v' . $matches[2] . '/wp-coding-agents-integration.zip',
				);
			}
			if (1 !== preg_match('#^https://github\.com/[^/]+/[^/]+/releases/latest$#', $url)) {
				return null;
			}
		}
		return null;
	}
}
