<?php
/**
 * Exercise the integration plugin's site agent setup through the injectable-files and ability contracts.
 * This standalone harness substitutes WordPress and Data Machine, not a model.
 */

namespace AgentsAPI\Core\FilesRepository {
	class WP_Agent_Memory_Scope {
		public function __construct( public string $layer, public int $agent_id, public string $filename ) {}
	}
	class WP_Agent_Memory_Metadata {
		const FIELDS = array();
	}
	class WP_Agent_Memory_Read_Result {
		public function __construct( public bool $exists, public string $content = '', string $hash = '', int $bytes = 0, ?int $updated_at = null ) {}
		public static function not_found(): self {
			return new self( false );
		}
	}
	class WP_Agent_Memory_Write_Result {}
}

namespace DataMachine\Core\FilesRepository {
	use AgentsAPI\Core\FilesRepository\WP_Agent_Memory_Read_Result;
	use AgentsAPI\Core\FilesRepository\WP_Agent_Memory_Scope;

	class DiskAgentMemoryStore {
		public function read( WP_Agent_Memory_Scope $scope ): WP_Agent_Memory_Read_Result {
			$content = $GLOBALS['files'][ $scope->agent_id ][ $scope->filename ] ?? null;
			return null === $content ? WP_Agent_Memory_Read_Result::not_found() : new WP_Agent_Memory_Read_Result( true, $content );
		}
		public function exists( WP_Agent_Memory_Scope $scope ): bool {
			return $this->read( $scope )->exists;
		}
	}
	class AgentMemory {
		private WP_Agent_Memory_Scope $scope;
		private DiskAgentMemoryStore $store;
		public function __construct( int $user_id, int $agent_id, string $filename, string $layer = 'agent' ) {
			$this->scope = new WP_Agent_Memory_Scope( $layer, $agent_id, $filename );
			$this->store = apply_filters( 'wp_agent_memory_store', null, array( 'scope' => $this->scope ) ) ?? new DiskAgentMemoryStore();
		}
		public function read(): WP_Agent_Memory_Read_Result {
			return $this->store->read( $this->scope );
		}
		public function exists(): bool {
			return $this->store->exists( $this->scope );
		}
	}
}

namespace DataMachine\Core\Database\Agents {
	class Agents {
		public function get_agent( int $id ): ?array {
			return $GLOBALS['agents'][ $id ] ?? null;
		}
	}
}

namespace DataMachine\Abilities {
	class PermissionHelper {
		public static function can_manage(): bool {
			return $GLOBALS['can_manage'];
		}
		public static function get_acting_agent_id(): int {
			return $GLOBALS['acting_agent'];
		}
		public static function can_access_agent( int $id, string $role ): bool {
			return 1 === $id && 'admin' === $role;
		}
	}
}

namespace DataMachine\Engine\AI {
	class MemoryFileRegistry {
		const LAYER_USER = 'user';
		const INJECTION_USER_PROFILE = 'user_profile';
		public static array $files = array();
		public static function register( string $filename, int $priority, array $args ): void {
			self::$files[ $filename ] = $args;
		}
	}
}

namespace {
	use DataMachine\Core\FilesRepository\AgentMemory;
	use DataMachine\Engine\AI\MemoryFileRegistry;

	define( 'ABSPATH', __DIR__ );
	class WP_Agent_Memory_Registry {}
	class WP_Error {}

	function add_filter( string $hook, callable $fn, int $priority = 10, int $accepted = 1 ): void {
		$GLOBALS['hooks'][ $hook ][ $priority ][] = array( $fn, $accepted );
	}
	function add_action( ...$args ): void {
		add_filter( ...$args );
	}
	function hooks( string $hook ): array {
		$groups = $GLOBALS['hooks'][ $hook ] ?? array();
		ksort( $groups );
		return array_merge( array(), ...array_values( $groups ) );
	}
	function apply_filters( string $hook, $value, ...$args ) {
		foreach ( hooks( $hook ) as list( $fn, $accepted ) ) {
			$value = $fn( ...array_slice( array_merge( array( $value ), $args ), 0, $accepted ) );
		}
		return $value;
	}
	function do_action( string $hook ): void {
		foreach ( hooks( $hook ) as list( $fn ) ) {
			$fn();
		}
	}
	function get_site_option( string $key ): bool {
		return $GLOBALS['options'][ $key ] ?? false;
	}
	function update_site_option( string $key, bool $value ): bool {
		$GLOBALS['options'][ $key ] = $value;
		return true;
	}
	function wp_register_ability( string $slug, array $definition ): void {
		$GLOBALS['abilities'][ $slug ] = $definition;
	}
	function wp_has_ability( string $slug ): bool {
		return isset( $GLOBALS['abilities'][ $slug ] );
	}
	function wp_get_agent( string $slug ): object {
		return new class( $slug ) {
			public function __construct( private string $slug ) {}
			public function get_meta(): array {
				// The default site agent is registered in code with no meta; a packaged agent names its package.
				return 'package' === $this->slug ? array( 'source_package' => 'example' ) : array();
			}
		};
	}
	function datamachine_get_scaffold_defaults( string $name = '' ): array {
		return array( 'SOUL.md' => "# Agent Soul\n\nYou are {$name}, a site assistant.\n" );
	}

	// Like list-injectable-memory-files: match the registry context, test store
	// existence, then read content through the same store as interactive chat.
	function injectable( int $id, array $contexts ): array {
		$result = array();
		foreach ( MemoryFileRegistry::$files as $filename => $meta ) {
			if ( ! array_intersect( $meta['injection_contexts'], $contexts ) ) {
				continue;
			}
			$file = new AgentMemory( 22, $id, $filename, $meta['layer'] );
			if ( $file->exists() ) {
				$result[ $filename ] = $file->read()->content;
			}
		}
		return $result;
	}
	function check( bool $ok, string $message ): void {
		if ( ! $ok ) {
			throw new RuntimeException( $message );
		}
	}

	$flows = array( 'agent_identity', 'agent_memory' );
	$chat  = array_merge( $flows, array( 'user_profile' ) );
	foreach ( array( 1 => 'site', 2 => 'custom', 3 => 'package', 4 => 'bundle', 5 => 'flow' ) as $id => $slug ) {
		$agents[ $id ] = array( 'agent_slug' => $slug, 'agent_name' => $slug, 'owner_id' => 22 );
		$files[ $id ]  = datamachine_get_scaffold_defaults( $slug );
	}
	$agents[4]['agent_config']['datamachine_bundle']                = array( 'bundle_slug' => 'example' );
	$agents[5]['agent_config']['wp_coding_agents_site_agent_setup'] = false;
	$files[2]['SOUL.md'] = '# My custom identity';
	$abilities         = array_fill_keys( array( 'datamachine/get-wordpress-post', 'datamachine/get-jobs-summary', 'datamachine/create-flow', 'datamachine/update-agent-memory' ), true );
	$can_manage        = true;
	$acting_agent      = 1;

	require __DIR__ . '/../carried-plugins/wp-coding-agents-integration/src/SiteAgentSetup.php';
	add_action( 'plugins_loaded', array( \WpCodingAgents\Integration\SiteAgentSetup::class, 'register_memory' ), 30 );
	add_action( 'wp_abilities_api_init', array( \WpCodingAgents\Integration\SiteAgentSetup::class, 'register_ability' ) );
	do_action( 'plugins_loaded' );
	do_action( 'wp_abilities_api_init' );

	$setup = injectable( 1, $chat )['SETUP.md'] ?? '';
	foreach ( array( 'Runs your site', 'Watches your business', "Works while you're away", 'Remembers you', 'datamachine/get-wordpress-post', 'datamachine/get-jobs-summary', 'datamachine/create-flow', 'datamachine/update-agent-memory', 'wp-coding-agents/complete-site-agent-setup' ) as $text ) {
		check( str_contains( $setup, $text ), "Default identity should receive setup guidance containing {$text}." );
	}
	check( ! str_contains( $setup, 'datamachine/google-analytics' ), 'Do not suggest an unregistered analytics ability.' );
	// A host that knows the site (here: brand new, run without wp-admin) reshapes the conversation.
	add_filter(
		'wp_coding_agents_site_agent_setup_content',
		static function ( array $content, int $agent_id ): array {
			$content['groups']  = array( 'Runs your store' => array( 'woocommerce/list-orders' => 'list orders', 'datamachine/get-wordpress-post' => 'edit a product page' ) );
			$content['context'] = "Agent {$agent_id} runs a brand-new site whose owner signed up to sell.";
			return $content;
		},
		10,
		2
	);
	$hosted = injectable( 1, $chat )['SETUP.md'] ?? '';
	check( str_contains( $hosted, 'Runs your store** — e.g. edit a product page' ) && str_contains( $hosted, 'Agent 1 runs a brand-new site whose owner signed up to sell.' ) && ! str_contains( $hosted, 'Remembers you' ), 'A host replaces the groups and supplies what it knows about the site.' );
	unset( $GLOBALS['hooks']['wp_coding_agents_site_agent_setup_content'] );
	check( array() === injectable( 1, $flows ), 'A pipeline run must not receive SETUP.md.' );
	foreach ( array( 2, 3, 4, 5 ) as $id ) {
		check( array() === injectable( $id, $chat ), "Agent {$id} should not receive setup guidance." );
	}

	$ability = $abilities['wp-coding-agents/complete-site-agent-setup'];
	$input   = array( 'agent_id' => 1 );
	check( ! $ability['permission_callback']( array( 'agent_id' => 2 ) ), 'Cannot mark a different agent complete.' );
	$files[1]['USER.md'] = '# Publish a weekly newsletter';
	$files[1]['SOUL.md'] = '# A site editor with a friendly voice';
	check( array() === injectable( 1, $chat ), 'Writing a custom identity removes setup immediately.' );
	check( $ability['permission_callback']( $input ) && array( 'success' => true ) === $ability['execute_callback']( $input ), 'Completion can be recorded after editing the identity.' );
	$files[1] = datamachine_get_scaffold_defaults( 'site' );
	$files[2] = datamachine_get_scaffold_defaults( 'custom' );
	check( array() === injectable( 1, $chat ) && isset( injectable( 2, $chat )['SETUP.md'] ), 'Completion survives a scaffold reset and is scoped to one agent.' );

	echo "site agent setup: PASS\n";
}
