<?php
/**
 * Install the locked site plugins and provision a site agent through WP-CLI.
 *
 * @package WpCodingAgents\Integration
 */

namespace WpCodingAgents\Integration;

use DataMachine\Abilities\AgentAbilities;
use DataMachine\Core\Database\Agents\Agents;
use WP_CLI;

if ( ! defined( 'ABSPATH' ) ) {
	exit;
}

final class SetupCommand {
	private const PLUGINS = array(
		'data-machine' => 'https://github.com/Extra-Chill/data-machine',
		'intelligence' => 'https://github.com/Automattic/intelligence',
	);
	private const OWNERSHIP_OPTION = 'wp_coding_agents_release_zip_plugins';

	/**
	 * Install and activate the locked plugins and ensure the site has an agent.
	 *
	 * ## OPTIONS
	 *
	 * [--agent=<slug>]
	 * : Ensure this slug exists even if the site already has another agent.
	 *
	 * [--name=<name>]
	 * : Name of a new agent. Defaults to the site name followed by " Agent".
	 *
	 * [--owner=<user>]
	 * : Owner ID, login or email. Defaults to the administrator with the lowest ID.
	 *
	 * [--preserve-unmanaged]
	 * : Keep git and externally managed copies at their current versions, and record release installs for the shell installer.
	 *
	 * @when after_wp_load
	 */
	public static function setup( array $args, array $options ): void {
		self::converge( $options, true );
	}

	/** One step in its own process: activates the next plugin, or ensures the agent once both are active. */
	public static function resume( array $args, array $options ): void {
		self::converge( $options, false );
	}

	private static function converge( array $options, bool $install ): void {
		require_once ABSPATH . 'wp-admin/includes/admin.php';
		require_once ABSPATH . 'wp-admin/includes/class-wp-upgrader.php';

		$lock      = PluginUpdates::lock();
		$preserve  = isset( $options['preserve-unmanaged'] );
		$owned     = preg_split( '/\s+/', (string) get_option( self::OWNERSHIP_OPTION, '' ), -1, PREG_SPLIT_NO_EMPTY );
		$installed = false;
		foreach ( self::PLUGINS as $slug => $uri ) {
			$file    = "$slug/$slug.php";
			$path    = WP_PLUGIN_DIR . '/' . $file;
			$version = is_file( $path ) ? get_plugin_data( $path, false, false )['Version'] : '';
			$release = $lock[ $uri ] ?? null;
			$git     = file_exists( dirname( $path ) . '/.git' );
			$keep    = $preserve && ( $git || ( is_dir( dirname( $path ) ) && ! in_array( $slug, $owned, true ) ) );

			if ( ! $keep && ! $release ) {
				WP_CLI::error( "The release lock for $slug is missing or invalid." );
			}
			if ( $keep || version_compare( $version, $release['version'], '>=' ) ) {
				if ( $install ) {
					WP_CLI::log( $keep ? "Kept the existing $slug files." : "$slug $version needs no update." );
				}
			} elseif ( $git ) {
				WP_CLI::error( "The $slug git checkout is below the locked version and was left untouched." );
			} elseif ( $install ) {
				self::install( $slug, $release, '' !== $version );
				$installed = true;
				if ( $preserve && ! in_array( $slug, $owned, true ) ) {
					$owned[] = $slug;
					if ( ! update_option( self::OWNERSHIP_OPTION, implode( ' ', $owned ) ) ) {
						WP_CLI::error( "Could not record the $slug release install." );
					}
				}
			} else {
				WP_CLI::error( "The installed $slug version is below the release lock." );
			}
		}

		$inactive = array_filter( array_keys( self::PLUGINS ), static fn( $slug ) => ! is_plugin_active( "$slug/$slug.php" ) );
		if ( $install && ( $installed || $inactive ) ) {
			// New code loads only in a new process. This one starts each in turn, one per activation and
			// one for the agent: nested, they would all be in memory together, and a small host kills them.
			for ( $steps = count( $inactive ) + 1; $steps > 0; --$steps ) {
				self::run_step( $options );
			}
			return;
		}
		if ( $inactive ) {
			$slug   = reset( $inactive );
			$file   = "$slug/$slug.php";
			$result = activate_plugin( $file );
			if ( is_wp_error( $result ) || ! is_plugin_active( $file ) ) {
				WP_CLI::error( "Could not activate $slug: " . ( is_wp_error( $result ) ? $result->get_error_message() : 'the plugin is still inactive.' ) );
			}
			WP_CLI::log( "Activated $slug." );
			return;
		}
		WP_CLI::log( 'Both plugins are active.' );
		self::ensure_agent( $options );
	}

	private static function install( string $slug, array $release, bool $replace ): void {
		$package = PluginUpdates::download_locked( $release );
		if ( is_wp_error( $package ) ) {
			WP_CLI::error( $package->get_error_message() );
		}

		$skin = new \WP_Ajax_Upgrader_Skin();
		// Like other CLI file operations, use the invoking user's filesystem access.
		// Core would otherwise ask for FTP credentials when that user doesn't own core.
		$method = static fn( $current ) => defined( 'FS_METHOD' ) ? $current : 'direct';
		add_filter( 'filesystem_method', $method );
		try {
			$result = ( new \Plugin_Upgrader( $skin ) )->install( $package, array( 'overwrite_package' => $replace ) );
		} finally {
			remove_filter( 'filesystem_method', $method );
			wp_delete_file( $package );
		}
		if ( true !== $result ) {
			$message = is_wp_error( $result ) ? $result->get_error_message() : $skin->get_errors()->get_error_message();
			WP_CLI::error( "Could not install $slug: " . ( $message ?: 'the plugin upgrader did not complete.' ) );
		}
		$action = $replace ? 'Updated' : 'Installed';
		WP_CLI::log( "$action $slug {$release['version']} from the release lock." );
	}

	private static function run_step( array $options ): void {
		// WP-CLI forwards its global flags (including --path, --url and --allow-root).
		$options = array_intersect_key( $options, array_flip( array( 'agent', 'name', 'owner', 'preserve-unmanaged' ) ) );
		$result = WP_CLI::runcommand(
			'coding-agents setup-resume' . \WP_CLI\Utils\assoc_args_to_str( $options ),
			array( 'exit_error' => false, 'return' => 'all' )
		);
		if ( '' !== $result->stdout ) {
			WP_CLI::line( rtrim( $result->stdout, "\r\n" ) );
		}
		if ( 0 !== $result->return_code ) {
			$stderr = preg_replace( '/\x1b\[[0-9;]*m/', '', $result->stderr );
			preg_match_all( '/^Error: (.+)$/m', $stderr, $errors );
			WP_CLI::error( end( $errors[1] ) ?: 'The WordPress setup subprocess failed.' );
		}
	}

	private static function ensure_agent( array $options ): void {
		if ( ! class_exists( Agents::class ) || ! class_exists( AgentAbilities::class ) ) {
			WP_CLI::error( 'Data Machine did not load its agent API.' );
		}
		$slug = sanitize_title( $options['agent'] ?? 'site-agent' );
		if ( '' === $slug ) {
			WP_CLI::error( 'The agent slug is empty after sanitization.' );
		}
		$repo = new Agents();
		foreach ( $repo->get_all( array( 'site_id' => get_current_blog_id() ) ) as $agent ) {
			if ( ! isset( $options['agent'] ) || $slug === $agent['agent_slug'] ) {
				WP_CLI::log( "Agent {$agent['agent_slug']} already exists." );
				return;
			}
		}

		if ( isset( $options['owner'] ) ) {
			$value = (string) $options['owner'];
			$user  = get_user_by( ctype_digit( $value ) ? 'id' : ( is_email( $value ) ? 'email' : 'login' ), $value );
			if ( ! $user ) {
				WP_CLI::error( 'The specified agent owner does not exist.' );
			}
			$owner = (int) $user->ID;
		} else {
			$admins = get_users( array( 'role' => 'administrator', 'orderby' => 'ID', 'order' => 'ASC', 'number' => 1, 'fields' => 'ID' ) );
			if ( ! $admins ) {
				WP_CLI::error( 'This site has no administrator to own the agent.' );
			}
			$owner = (int) $admins[0];
		}

		$title  = trim( wp_strip_all_tags( html_entity_decode( (string) get_option( 'blogname' ), ENT_QUOTES | ENT_HTML5, 'UTF-8' ) ) );
		$result = AgentAbilities::createAgent( array(
			'agent_slug' => $slug,
			'agent_name' => $options['name'] ?? ( '' === $title ? 'Site Agent' : "$title Agent" ),
			'owner_id'   => $owner,
		) );
		if ( is_wp_error( $result ) || empty( $result['success'] ) ) {
			WP_CLI::error( is_wp_error( $result ) ? $result->get_error_message() : 'Data Machine could not create the agent.' );
		}
		WP_CLI::log( "Created agent $slug (owner ID $owner)." );
	}
}
