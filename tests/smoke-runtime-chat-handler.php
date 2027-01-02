<?php
/**
 * Runtime-backed agents/chat handler smoke test (#770).
 *
 * Asserts the deliverable contract: a configured agent's chat turn enqueues
 * exactly one durable inbound event and returns a pending run, an unconfigured
 * agent is untouched, owned sessions can be shared by several runtimes,
 * turns require explicit ability permission,
 * and claim/ack scoping by runtime_id holds.
 */
declare( strict_types=1 );

namespace AgentsAPI\Core\Workspace {
	class WP_Agent_Workspace_Scope {
		private function __construct( public string $type, public string $id ) {}
		public static function from_parts( string $type, string $id ): self { return new self( $type, $id ); }
	}
}

namespace AgentsAPI\Core\Database\Chat {
	use AgentsAPI\Core\Workspace\WP_Agent_Workspace_Scope;

	interface WP_Agent_Conversation_Store {
		public function create_session( WP_Agent_Workspace_Scope $workspace, int $user_id, string $agent_slug = '' ): string;
		public function get_session( string $session_id, bool $include_messages = true ): ?array;
	}

	interface WP_Agent_Principal_Conversation_Store extends WP_Agent_Conversation_Store {
		public function create_session_for_owner( WP_Agent_Workspace_Scope $workspace, array $owner, string $agent_slug = '' ): string;
	}

	class FakeConversationStore implements WP_Agent_Principal_Conversation_Store {
		public array $sessions = array();
		public bool $fail_create = false;

		public function create_session( WP_Agent_Workspace_Scope $workspace, int $user_id, string $agent_slug = '' ): string {
			return $this->create_session_for_owner( $workspace, array( 'type' => 'user', 'key' => (string) $user_id ), $agent_slug );
		}

		public function create_session_for_owner( WP_Agent_Workspace_Scope $workspace, array $owner, string $agent_slug = '' ): string {
			if ( $this->fail_create ) { return ''; }
			$id = 'canonical-' . ( count( $this->sessions ) + 1 );
			$this->sessions[ $id ] = compact( 'workspace', 'owner', 'agent_slug' ) + array( 'messages' => array() );
			return $id;
		}

		public function get_session( string $session_id, bool $include_messages = true ): ?array {
			$session = $this->sessions[ $session_id ] ?? null;
			return null === $session ? null : $session + array( 'owner_type' => $session['owner']['type'], 'owner_key' => $session['owner']['key'] );
		}
	}

	// Like the real stores, skip message IDs the session already has.
	class WP_Agent_Conversation_Events {
		public static function append( FakeConversationStore $store, string $session_id, array $messages, array $run = array() ): bool {
			if ( ! isset( $store->sessions[ $session_id ] ) ) { return false; }
			foreach ( $messages as $message ) {
				if ( ! in_array( $message['id'], array_column( $store->sessions[ $session_id ]['messages'], 'id' ), true ) ) { $store->sessions[ $session_id ]['messages'][] = $message; }
			}
			return true;
		}
	}
}

namespace AgentsAPI\AI {
	use AgentsAPI\Core\Database\Chat\FakeConversationStore;
	use AgentsAPI\Core\Workspace\WP_Agent_Workspace_Scope;

	class WP_Agent_Message {
		public static function text( string $role, string $content ): array { return compact( 'role', 'content' ) + array( 'type' => 'text' ); }
		public static function with_turn_author( array $message, string $agent_slug, int $user_id ): array { return $message + array( 'metadata' => array( 'author_id' => (string) $user_id ) ); }
	}

	class WP_Agent_Chat_Run_Control {
		public const STATUS_WAITING_FOR_AGENT = 'waiting_for_agent';
		public static function is_terminal_status( mixed $status ): bool { return in_array( $status, array( 'completed', 'failed', 'cancelled' ), true ); }
		public static mixed $queue_result = null;
		public static array $runs = array();

		public static function get_run( string $run_id, mixed $workspace, mixed $owner ): ?array {
			return self::$runs[ $run_id ] ?? null;
		}
		public static array $queue_calls = array();
		public static ?FakeConversationStore $store = null;

		public static function context_from_input( array $input ): array {
			return array(
				'workspace' => $input['workspace'] ?? null,
				'owner' => $input['principal_owner'] ?? array( 'type' => 'user', 'key' => (string) \get_current_user_id() ),
				'conversation_store' => self::$store,
			);
		}

		// Mirror the run-start ownership gate against the store, not the runtime mapping.
		public static function start_run( string $run_id, string $session_id, array $metadata, ?WP_Agent_Workspace_Scope $workspace, array $owner, FakeConversationStore $store ): array|\WP_Error {
			$workspace ??= WP_Agent_Workspace_Scope::from_parts( 'site', (string) \get_current_blog_id() );
			$session = $store->sessions[ $session_id ] ?? null;
			if ( null === $session || $session['workspace'] != $workspace || $session['owner'] !== $owner ) {
				return new \WP_Error( 'agents_chat_run_owner_forbidden', 'The canonical conversation session is not owned by this workspace principal.' );
			}
			return self::$runs[ $run_id ] = array( 'run_id' => $run_id, 'session_id' => $session_id, 'status' => 'running', 'metadata' => $metadata );
		}
		public static function queue_message( array $input, mixed $workspace = null, mixed $owner = null, mixed $store = null ): mixed {
			self::$queue_calls[] = array( 'input' => $input, 'owner' => $owner );
			// Agents API announces queued input itself, with the run's own agent.
			if ( is_array( self::$queue_result ) ) {
				$agent_slug = self::$runs[ self::$queue_result['run_id'] ]['metadata']['agent'];
				\do_action( 'agents_chat_run_input_queued', array_intersect_key( self::$queue_result, array( 'run_id' => true, 'session_id' => true, 'queued_message_id' => true ) ) + compact( 'agent_slug' ) );
			}
			return self::$queue_result;
		}
	}
}

namespace DataMachine\Core {
	class PluginSettings {
		public static string $default_provider = '';
		public static function getModelForMode( string $mode ): array { return array( 'provider' => self::$default_provider ); }
	}
}

namespace {
use AgentsAPI\AI\WP_Agent_Chat_Run_Control;
use AgentsAPI\Core\Database\Chat\FakeConversationStore;
use AgentsAPI\Core\Workspace\WP_Agent_Workspace_Scope;

define( 'ABSPATH', __DIR__ . '/' );
define( 'ARRAY_A', 'ARRAY_A' );
class WP_Error { public function __construct( public string $code = '', public string $message = '', public mixed $data = null ) {} public function get_error_code(): string { return $this->code; } public function get_error_message(): string { return $this->message; } public function get_error_data(): mixed { return $this->data; } }
function is_wp_error( mixed $value ): bool { return $value instanceof WP_Error; }
function wp_json_encode( mixed $value ): string|false { return json_encode( $value ); }
function current_time( string $type, bool $gmt = false ): string { return gmdate( 'Y-m-d H:i:s' ); }
function wp_generate_uuid4(): string { static $n = 0; return 'uuid-' . ++$n; }
function rest_ensure_response( mixed $value ): mixed { return $value; }
function rest_url( string $path ): string { return 'https://site.example/wp-json/' . $path; }
class WP_REST_Request { public function __construct( private ?array $json ) {} public function get_json_params(): ?array { return $this->json; } }
class WP_REST_Response { public function __construct( public mixed $data, public int $status ) {} }
$options = array(); $filters = array(); $actions = array(); $scheduled = array(); $current_user_id = 7; $chat_permission = true; $chat_ability_registered = true;
class FakeChatAbility {
	public function check_permissions( mixed $input = null ): mixed { return $GLOBALS['chat_permission']; }
}
$abilities = array(); $registered_agents = array();
function wp_register_ability_category( string $slug, array $args ): void {}
function wp_register_ability( string $name, array $args ): void { global $abilities; $abilities[ $name ] = $args; }
class WP_Agent {
	public function __construct( private array $meta, private array $default_config ) {}
	public function get_meta(): array { return $this->meta; }
	public function get_default_config(): array { return $this->default_config; }
}
function wp_register_agent( string $slug, array $args = array() ): WP_Agent { global $registered_agents; return $registered_agents[ $slug ] = new WP_Agent( $args['meta'] ?? array(), $args['default_config'] ?? array() ); }
function wp_get_agents(): array { global $registered_agents; return $registered_agents; }
function wp_get_agent( string $slug ): ?WP_Agent { return wp_get_agents()[ $slug ] ?? null; }
function wp_has_agent( string $slug ): bool { global $registered_agents; return isset( $registered_agents[ $slug ] ); }
function sanitize_title( string $title ): string { return strtolower( (string) preg_replace( '/[^A-Za-z0-9_-]+/', '-', trim( $title ) ) ); }
function sanitize_text_field( string $text ): string { return trim( strip_tags( $text ) ); }
class FakeRunWriteAbility {
	public function __construct( private string $name ) {}
	public function execute( array $input ): array|WP_Error {
		$run = &WP_Agent_Chat_Run_Control::$runs[ $input['run_id'] ];
		if ( $input['claim_token'] !== ( $run['metadata']['_claim_token'] ?? null ) ) { return new WP_Error( 'claim_forbidden', 'Wrong claim.' ); }
		if ( 'agents/set-chat-run-status' === $this->name ) {
			if ( ! empty( $run['refuses_waiting'] ) && 'waiting_for_agent' === $input['status'] ) { return new WP_Error( 'agents_chat_run_write_failed' ); }
			if ( WP_Agent_Chat_Run_Control::is_terminal_status( $run['status'] ) ) { return $run; }
			$others = array_filter( WP_Agent_Chat_Run_Control::$runs, static fn( ?array $other ): bool => $run['session_id'] === ( $other['session_id'] ?? null ) && $run['run_id'] !== ( $other['run_id'] ?? null ) && 'running' === ( $other['status'] ?? null ) );
			if ( 'waiting_for_agent' === $run['status'] && 'running' === $input['status'] && $others ) { return new WP_Error( 'agents_chat_run_session_busy' ); }
			$run['status'] = $input['status'];
		} else {
			foreach ( $input['messages'] as $message ) {
				$message['metadata']['agent_slug'] = $run['metadata']['agent'];
				WP_Agent_Chat_Run_Control::$store->sessions[ $run['session_id'] ]['messages'][] = $message;
			}
		}
		return $run;
	}
}
const RUN_WRITES = array( 'agents/append-chat-run-messages', 'agents/update-chat-run-message', 'agents/append-chat-run-events', 'agents/set-chat-run-status', 'agents/claim-chat-run-input' );
class FakeStartRunAbility {
	public function execute( array $input ): array|WP_Error {
		if ( array_diff_key( $input, array_flip( array( 'agent', 'session_id' ) ) ) ) { return new WP_Error( 'unexpected_start_input' ); }
		$context = WP_Agent_Chat_Run_Control::context_from_input( $input );
		$run = WP_Agent_Chat_Run_Control::start_run( 'runtime-notice', $input['session_id'], array( 'agent' => $input['agent'] ), $context['workspace'], $context['owner'], $context['conversation_store'] );
		return is_wp_error( $run ) ? $run : $run + array( 'claim_token' => 'runtime-claim' );
	}
}
function wp_get_ability( string $name ): FakeChatAbility|FakeRunWriteAbility|FakeStartRunAbility|null {
	if ( 'agents/start-chat-run' === $name ) { return new FakeStartRunAbility(); }
	if ( 'agents/chat' === $name ) { return $GLOBALS['chat_ability_registered'] ? new FakeChatAbility() : null; }
	return in_array( $name, array_merge( RUN_WRITES, $GLOBALS['extra_run_writes'] ?? array() ), true ) ? new FakeRunWriteAbility( $name ) : null;
}
function wp_parse_url( string $url, int $component ): mixed { return parse_url( $url, $component ); }
function wp_remote_post( string $url, array $args ): array|WP_Error { return apply_filters( 'pre_http_request', false, $args, $url ); }
function wp_remote_retrieve_response_code( array $response ): int { return $response['response']['code']; }
function wp_remote_retrieve_body( array $response ): string { return $response['body']; }
function get_option( string $key, mixed $default = false ): mixed { global $options; return $options[ $key ] ?? $default; }
function update_option( string $key, mixed $value, mixed $autoload = null ): bool { global $options; $options[ $key ] = $value; return true; }
function dbDelta( string $sql ): void {}
function wp_doing_cron(): bool { return false; }
function did_action( string $hook ): int { return 0; }
function get_current_user_id(): int { global $current_user_id; return $current_user_id; }
function get_userdata( int $id ): object|false { return isset( $GLOBALS['display_names'][ $id ] ) ? (object) array( 'display_name' => $GLOBALS['display_names'][ $id ] ) : false; }
function wp_strip_all_tags( string $text ): string { return strip_tags( $text ); }
function wp_set_current_user( int $id ): void { $GLOBALS['current_user_id'] = $id; }
function current_user_can( string $capability ): bool { global $current_user_id; return 'manage_options' === $capability && in_array( $current_user_id, array( 7, 8 ), true ); }
function get_current_blog_id(): int { return 42; }
function add_action( string $hook, callable $callback, int $priority = 10, int $accepted = 1 ): void { $GLOBALS['action_callbacks'][ $hook ][] = $callback; }
function do_action( string $hook, mixed ...$args ): void { global $actions; $actions[] = array( $hook, $args ); foreach ( $GLOBALS['action_callbacks'][ $hook ] ?? array() as $callback ) { $callback( ...$args ); } }
function add_filter( string $hook, callable $callback, int $priority = 10, int $accepted = 1 ): void { global $filters; $filters[ $hook ][] = $callback; }
function apply_filters( string $hook, mixed $value, mixed ...$args ): mixed { global $filters; foreach ( $filters[ $hook ] ?? array() as $callback ) $value = $callback( $value, ...$args ); return $value; }
function wp_next_scheduled( string $hook, array $args = array() ): int|false { global $scheduled; foreach ( $scheduled as $event ) if ( $event['hook'] === $hook && $event['args'] === $args ) return $event['timestamp']; return false; }
function wp_schedule_single_event( int $timestamp, string $hook, array $args = array(), bool $wp_error = false ): bool { global $scheduled; $scheduled[] = compact( 'timestamp', 'hook', 'args' ); return true; }
function spawn_cron( int $timestamp = 0 ): bool { return true; }

class FakeDb {
	public string $prefix = 'wp_'; public int $insert_id = 0; public array $rows = array(); public array $maps = array(); public array $agents = array();
	/** Mirrors registered_runtime_scope(): the runtime must be actively registered to the prepared user. */
	private function owned( string $sql, string $runtime_id ): bool {
		if ( ! preg_match( '/active = 1\)",\[(\d+)\]\]/', $sql, $user ) ) return true;
		foreach ( $this->agents as $agent ) if ( $agent['runtime_id'] === $runtime_id && $agent['user_id'] === (int) $user[1] && 1 === $agent['active'] ) return true;
		return false;
	}
	public function esc_like( string $value ): string { return addcslashes( $value, '_%\\' ); }
	public function delete( string $table, array $where ): int { if ( array_diff_assoc( $where, $this->agents[ $where['agent_slug'] ] ?? array() ) ) return 0; unset( $this->agents[ $where['agent_slug'] ] ); return 1; }
	public function update( string $table, array $data, array $where ): int { $slug = $where['agent_slug']; if ( ! isset( $this->agents[ $slug ] ) || $this->agents[ $slug ]['user_id'] !== $where['user_id'] ) return 0; $this->agents[ $slug ] = array_merge( $this->agents[ $slug ], $data ); return 1; }
	public function prepare( string $query, ...$args ): string { return json_encode( array( $query, $args ) ); }
	public function query( string $prepared ): int|false {
		[$sql, $a] = json_decode( $prepared, true );
		if ( str_contains( $sql, 'wp_coding_agents_runtime_conversations' ) && str_starts_with( $sql, 'INSERT IGNORE' ) ) { foreach ( $this->maps as $m ) { if ( $m['session_id'] === $a[0] && $m['runtime_id'] === $a[1] ) return 0; } $this->maps[] = array( 'id' => count( $this->maps ) + 1, 'session_id' => $a[0], 'runtime_id' => $a[1], 'created_at' => $a[2], 'updated_at' => $a[3] ); return 1; }
		if ( str_contains( $sql, 'wp_coding_agents_runtime_agents' ) && str_starts_with( $sql, 'INSERT IGNORE' ) ) { foreach ( $this->agents as $agent ) if ( $agent['agent_slug'] === $a[0] ) return 0; $this->agents[ $a[0] ] = array( 'agent_slug' => $a[0], 'runtime_id' => $a[1], 'user_id' => $a[2], 'label' => $a[3], 'active' => 1, 'site_agent' => $a[4] ); return 1; }
		if ( str_starts_with( $sql, 'INSERT IGNORE' ) ) { foreach ( $this->rows as $r ) { if ( $r['source'] === $a[0] && $r['external_id'] === $a[1] ) return 0; } $this->insert_id = count( $this->rows ) + 1; $this->rows[] = array( 'id' => $this->insert_id, 'source' => $a[0], 'external_id' => $a[1], 'runtime_id' => $a[2], 'envelope' => $a[3], 'status' => 'queued', 'attempts' => 0, 'available_at' => $a[4], 'lease_token' => null, 'lease_expires_at' => null, 'updated_at' => gmdate( 'Y-m-d H:i:s' ) ); return 1; }
		if ( str_contains( $sql, "SET status = 'queued', lease_token = NULL, lease_expires_at = NULL, updated_at") && str_contains( $sql, "lease_expires_at <") ) { foreach ( $this->rows as &$r ) if ( $r['status'] === 'leased' && $r['lease_expires_at'] < $a[1] ) { $r['status'] = 'queued'; $r['lease_token'] = null; $r['lease_expires_at'] = null; } return 1; }
		if ( str_contains( $sql, "SET status = 'leased'" ) ) { preg_match( '/\["runtime_id = %s",\["([^"]+)"\]\]/', $sql, $owner ); foreach ( $this->rows as &$r ) if ( $r['id'] === (int) $a[3] && $r['status'] === 'queued' && ( empty( $owner[1] ) || $r['runtime_id'] === $owner[1] ) && $this->owned( $sql, $r['runtime_id'] ) ) { $r['status'] = 'leased'; $r['lease_token'] = $a[0]; $r['lease_expires_at'] = $a[1]; ++$r['attempts']; return 1; } return 0; }
		if ( str_contains( $sql, "SET status = 'acked'" ) ) { foreach ( $this->rows as &$r ) if ( $r['id'] === (int) $a[1] && $r['status'] === 'leased' && $r['lease_token'] === $a[2] && $this->owned( $sql, $r['runtime_id'] ) ) { $r['status'] = 'acked'; return 1; } return 0; }
		if ( str_contains( $sql, "SET status = 'queued', lease_token = NULL, lease_expires_at = NULL, available_at") ) { foreach ( $this->rows as &$r ) if ( $r['id'] === (int) $a[2] && $r['status'] === 'leased' && $r['lease_token'] === $a[3] ) { $r['status'] = 'queued'; $r['lease_token'] = null; $r['available_at'] = $a[0]; $r['updated_at'] = $a[1]; return 1; } return 0; }
		if ( str_contains( $sql, 'SET envelope = %s, attempts = attempts - %d' ) ) { foreach ( $this->rows as &$r ) if ( $r['id'] === $a[2] && $r['status'] === 'leased' && $r['lease_token'] === $a[3] ) { $r['envelope'] = $a[0]; $r['attempts'] -= $a[1]; return 1; } return 0; }
		return 0;
	}
	public function get_var( string $prepared ): mixed { [$sql, $a] = json_decode( $prepared, true ); if ( str_starts_with( $sql, 'SHOW TABLES LIKE' ) ) return $a[0]; if ( str_starts_with( $sql, 'SELECT 1 FROM' ) ) { foreach ( $this->agents as $agent ) if ( $agent['runtime_id'] === $a[0] && $agent['user_id'] === $a[1] && 1 === $agent['active'] ) return '1'; return null; } if ( str_contains( $sql, "status = 'leased' LIMIT 1" ) ) { foreach ( $this->rows as $r ) if ( $r['runtime_id'] === $a[0] && 'leased' === $r['status'] ) return $r['id']; return null; } foreach ( $this->rows as $r ) if ( $r['source'] === $a[0] && $r['external_id'] === $a[1] && $r['runtime_id'] === ( $a[2] ?? $r['runtime_id'] ) ) return $r['id']; return null; }
	public function get_row( string $prepared, mixed $format ): ?array {
		[$sql, $a] = json_decode( $prepared, true );
		if ( str_starts_with( $sql, 'SELECT runtime_id, user_id' ) ) { $agent = $this->agents[ $a[0] ] ?? null; return $agent ? array( 'runtime_id' => $agent['runtime_id'], 'user_id' => (string) $agent['user_id'], 'site_agent' => (string) $agent['site_agent'] ) : null; }
		if ( str_contains( $sql, 'wp_coding_agents_runtime_conversations' ) ) { foreach ( $this->maps as $m ) if ( $m['session_id'] === $a[0] && $m['runtime_id'] === $a[1] ) return array( 'runtime_id' => $m['runtime_id'] ); return null; }
		if ( str_starts_with( $sql, 'SELECT status, envelope' ) ) { foreach ( $this->rows as $r ) if ( $r['id'] === $a[0] ) return $r; return null; }
		if ( str_contains( $sql, "status = 'queued'") ) { preg_match( '/\["runtime_id = %s",\["([^"]+)"\]\]/', $sql, $owner ); foreach ( $this->rows as $r ) if ( $r['status'] === 'queued' && $r['available_at'] <= $a[0] && '' !== $r['runtime_id'] && ( empty( $owner[1] ) || $r['runtime_id'] === $owner[1] ) && $this->owned( $sql, $r['runtime_id'] ) ) return array( 'id' => $r['id'] ); return null; }
		foreach ( $this->rows as $r ) if ( $r['id'] === (int) $a[0] && $r['lease_token'] === $a[1] ) return array( 'id' => $r['id'], 'envelope' => $r['envelope'], 'attempts' => $r['attempts'] );
		return null;
	}
	public function get_results( string $sql, mixed $format ): array {
		if ( str_contains( $sql, 'envelope LIKE' ) ) {
			$open = str_contains( $sql, "'leased')" ) ? array( 'queued', 'leased' ) : array( 'queued' );
			return array_values( array_filter( $this->rows, fn( $r ) => in_array( $r['status'], $open, true ) && str_contains( $sql, 'runtime_id NOT IN' ) !== str_contains( $sql, trim( json_encode( $r['runtime_id'] ), '"' ) ) && $this->owned( $sql, $r['runtime_id'] ) ) );
		}
		return str_contains( $sql, 'wp_coding_agents_runtime_agents' ) ? array_values( array_filter( $this->agents, static fn( $agent ) => 1 === $agent['active'] ) ) : array();
	}
}
$wpdb = new FakeDb();
require __DIR__ . '/../carried-plugins/wp-coding-agents-integration/src/RuntimeBridge.php';
$failures = array(); $assert = static function( string $name, bool $ok ) use ( &$failures ): void { echo ($ok ? 'PASS' : 'FAIL') . ": $name\n"; if ( ! $ok ) $failures[] = $name; };

// Installer-written config: agent slugs mapped to opaque runtime IDs.
$retired_runtime_configured = true;
add_filter( 'wp_coding_agents_inbound_event_adapter_config', static function( array $config, string $adapter ) use ( &$retired_runtime_configured ): array {
	$config['runtime-chat'] = array( 'agents' => array( 'site-agent' => 'runtime-chat-1', 'second-agent' => 'runtime-chat-2' ) );
	if ( $retired_runtime_configured ) { $config['runtime-chat']['agents']['retired-agent'] = 'runtime-foreign'; }
	return $config;
}, 10, 2 );

$display_names = array( 7 => "<b>Ada</b>\r\nLovelace&#8232;" );
$turn = array( 'actor_display_name' => 'Client name', 'agent' => 'site-agent', 'message' => 'deploy the fix', 'run_id' => 'run_0001', 'session_id' => null, '_agents_run_claim_token' => 'claim-token-0001', 'attachments' => array( array( 'type' => 'image', 'url' => 'https://example.com/a.png' ) ) );

$assert( 'an unconfigured agent is untouched', null === apply_filters( 'wp_agent_chat_handler', null, array( 'agent' => 'other-agent', 'message' => 'hi' ) ) );
$existing = static function (): void {};
$assert( 'an earlier registered handler is respected', $existing === apply_filters( 'wp_agent_chat_handler', $existing, $turn ) );
$handler = apply_filters( 'wp_agent_chat_handler', null, $turn );
$assert( 'a configured agent gets the runtime chat handler', is_callable( $handler ) );

$missing_store = call_user_func( $handler, $turn );
$assert( 'a turn without a canonical store fails before mapping or enqueueing', is_wp_error( $missing_store ) && 'wp_coding_agents_runtime_chat_session_unavailable' === $missing_store->get_error_code() && ! $wpdb->maps && ! $wpdb->rows );
$store = new FakeConversationStore();
WP_Agent_Chat_Run_Control::$store = $store;
$store->fail_create = true;
$failed_session = call_user_func( $handler, $turn );
$assert( 'a failed canonical session creation does not map or enqueue a turn', is_wp_error( $failed_session ) && 'wp_coding_agents_runtime_chat_session_failed' === $failed_session->get_error_code() && ! $wpdb->maps && ! $wpdb->rows );
$store->fail_create = false;

$result = call_user_func( $handler, $turn );
$assert( 'a configured turn enqueues exactly one event', is_array( $result ) && 1 === count( $wpdb->rows ) );
$assert( 'the turn returns a pending run', is_array( $result ) && 'pending' === ( $result['status'] ?? null ) && false === $result['completed'] && '' === $result['reply'] && is_string( $result['session_id'] ) && '' !== $result['session_id'] && true === $result['metadata']['wp_coding_agents']['pending'] && false === $result['metadata']['wp_coding_agents']['duplicate'] );
$session_id = is_array( $result ) ? $result['session_id'] : '';
$context = WP_Agent_Chat_Run_Control::context_from_input( $turn );
$started = WP_Agent_Chat_Run_Control::start_run( $turn['run_id'], $session_id, array(), $context['workspace'], $context['owner'], $context['conversation_store'] );
$assert( 'the session-less turn creates a canonical session owned by the caller so start_run succeeds', is_array( $started ) && 'running' === $started['status'] && 'site-agent' === $store->sessions[ $session_id ]['agent_slug'] );
$envelope = json_decode( $wpdb->rows[0]['envelope'] ?? '', true );
$assert( 'the event carries conversation_id = WP session_id, the message, the acting user, and the run_id', is_array( $envelope ) && 'agents-chat' === $envelope['source'] && 'chat_message' === $envelope['type'] && $session_id === $envelope['conversation_id'] && 'runtime-chat-1' === $envelope['runtime_id'] && 'deploy the fix' === $envelope['message'] && 'run_0001' === $envelope['attributes']['run_id'] && '7' === $envelope['attributes']['actor_user_id'] && 'site-agent' === $envelope['attributes']['agent'] );
$assert( 'the turn uses the authenticated user’s display name, without markup or line breaks', 'Ada Lovelace' === ( $envelope['attributes']['actor_display_name'] ?? null ) );
$assert( 'the event carries the attachments', is_array( $envelope ) && array( array( 'type' => 'image', 'url' => 'https://example.com/a.png' ) ) === $envelope['attachments'] );
$assert( 'the event hands the run claim token to the claiming runtime (agents-api#585)', is_array( $envelope ) && 'claim-token-0001' === $envelope['attributes']['claim_token'] );
$assert( 'the event carries the run-write URL next to the claim token (#1110)', 'https://site.example/wp-json/wp-coding-agents/v1/run-write' === ( $envelope['attributes']['run_write_url'] ?? null ) );
$assert( 'the runtime wake was scheduled for the configured runtime', false !== wp_next_scheduled( 'wp_coding_agents_runtime_wake', array( 'runtime-chat-1', 'inbound_event' ) ) );

$assert( 'the first turn persisted the durable session-to-runtime binding', 1 === count( $wpdb->maps ) && $session_id === $wpdb->maps[0]['session_id'] && 'runtime-chat-1' === $wpdb->maps[0]['runtime_id'] );

WpCodingAgents_Runtime_Chat::register_start_ability();
$start = $abilities['wp-coding-agents/start-runtime-chat-run'];
$assert( 'the run opener is private to the operator transport', false === $start['meta']['show_in_rest'] && ! $start['permission_callback']() );
$runtime_input = array( 'agent' => 'site-agent', 'session_id' => $session_id, 'runtime_id' => 'runtime-chat-1' );
$open = $start['execute_callback'];
$current_user_id = 8;
$opened = $open( $runtime_input + array( 'owner' => 8, 'user_id' => 8, 'principal_owner' => array( 'type' => 'user', 'key' => '8' ) ) );
$assert( 'the run starts as the stored owner, ignoring supplied identities, and restores the operator', 'runtime-claim' === ( $opened['claim_token'] ?? null ) && 8 === get_current_user_id() );
$current_user_id = 7;
$store->sessions['unmapped'] = $store->sessions[ $session_id ];
$store->sessions['wrong-agent'] = array( 'agent_slug' => 'second-agent' ) + $store->sessions[ $session_id ];
$wpdb->maps[] = array( 'session_id' => 'wrong-agent', 'runtime_id' => 'runtime-chat-1' );
foreach ( array(
	'foreign runtime' => array( 'runtime_id' => 'runtime-chat-2', 'agent' => 'second-agent' ),
	'unmapped session' => array( 'session_id' => 'unmapped' ),
	'wrong agent' => array( 'session_id' => 'wrong-agent' ),
) as $case => $overrides ) {
	$refused = $open( $overrides + $runtime_input );
	$assert( "the run opener refuses: $case", is_wp_error( $refused ) && 'wp_coding_agents_runtime_chat_unmapped' === $refused->get_error_code() );
}
array_pop( $wpdb->maps );
unset( $store->sessions['unmapped'], $store->sessions['wrong-agent'] );

$replay = call_user_func( $handler, array_merge( $turn, array( 'session_id' => $session_id ) ) );
$assert( 'a replayed run_id stays a single durable event', is_array( $replay ) && 1 === count( $wpdb->rows ) && true === $replay['metadata']['wp_coding_agents']['duplicate'] );

$saved = static fn(): array => array_map( static fn( array $message ): array => array( $message['role'], $message['content'], $message['metadata']['author_id'] ), $store->sessions[ $session_id ]['messages'] );
$assert( 'the message is saved once, as its author, even when the turn is replayed (#1091)', array( array( 'user', 'deploy the fix', '7' ) ) === $saved() );

$display_names[7] = str_repeat( 'é', 100 );
$second = call_user_func( $handler, array( 'agent' => 'site-agent', 'message' => 'and run the tests', 'run_id' => 'run_0002', 'session_id' => $session_id, '_agents_run_claim_token' => str_repeat( 'x', 192 ) ) );
$second_envelope = json_decode( $wpdb->rows[1]['envelope'] ?? '', true );
$assert( 'a long display name is truncated to fit without splitting a UTF-8 character', str_repeat( 'é', 95 ) === ( $second_envelope['attributes']['actor_display_name'] ?? null ) );
$display_names[7] = 'Ada Lovelace';
$assert( 'an oversized claim token is dropped rather than failing the durable turn', is_array( $second_envelope ) && ! isset( $second_envelope['attributes']['claim_token'] ) );
$assert( 'a continuing turn reuses the persisted mapping', is_array( $second ) && 2 === count( $wpdb->rows ) && 1 === count( $wpdb->maps ) && $session_id === $second['session_id'] && is_array( $second_envelope ) && $session_id === $second_envelope['conversation_id'] && 'runtime-chat-1' === $second_envelope['runtime_id'] && ! isset( $second_envelope['attachments'] ) );

$unmapped = call_user_func( $handler, array( 'agent' => 'site-agent', 'message' => 'hello', 'run_id' => 'run_0003', 'session_id' => 'session-with-no-mapping' ) );
$assert( 'a missing canonical session fails closed', is_wp_error( $unmapped ) && 'wp_coding_agents_runtime_chat_unmapped' === $unmapped->get_error_code() && 2 === count( $wpdb->rows ) );

$wpdb->maps[] = array( 'id' => 98, 'session_id' => 'session-owned-elsewhere', 'runtime_id' => 'runtime-foreign', 'created_at' => current_time( 'mysql', true ), 'updated_at' => current_time( 'mysql', true ) );
WP_Agent_Chat_Run_Control::$runs['run_0004'] = array( 'session_id' => 'session-owned-elsewhere', 'metadata' => array( 'agent' => 'retired-agent' ) );
$retired_cancel = array( 'run_id' => 'run_0004', 'session_id' => 'session-owned-elsewhere' );
$previously_configured = apply_filters( 'wp_agent_chat_run_cancel_handler', null, $retired_cancel );
$retired_runtime_configured = false;
$foreign = WpCodingAgents_Runtime_Chat::handle_cancel( $retired_cancel );
$assert( 'an existing binding for a no-longer-configured runtime is refused', is_callable( $previously_configured ) && is_wp_error( $foreign ) && 'wp_coding_agents_runtime_chat_unmapped' === $foreign->get_error_code() && 2 === count( $wpdb->rows ) );

$current_user_id = 0;
$anonymous = call_user_func( $handler, array_merge( $turn, array( 'run_id' => 'run_0005' ) ) );
$assert( 'an anonymous caller fails closed without queueing', is_wp_error( $anonymous ) && 'wp_coding_agents_runtime_chat_forbidden' === $anonymous->get_error_code() && 2 === count( $wpdb->rows ) );
$current_user_id = 7;
// Reuse the existing run to check permission without adding another event.
foreach ( array(
	'an unregistered chat ability denies the turn' => array( false, true, false ),
	'a false chat ability permission denies the turn' => array( true, false, false ),
	'a true chat ability permission allows the turn' => array( true, true, true ),
) as $name => [ $chat_ability_registered, $chat_permission, $allowed ] ) {
	$checked = call_user_func( $handler, array_merge( $turn, array( 'session_id' => $session_id ) ) );
	$assert( $name, 2 === count( $wpdb->rows ) && ( $allowed
		? is_array( $checked ) && 'pending' === $checked['status'] && true === $checked['metadata']['wp_coding_agents']['duplicate']
		: is_wp_error( $checked ) && 'wp_coding_agents_runtime_chat_forbidden' === $checked->get_error_code() && 403 === $checked->data['status'] ) );
}
$missing_run = call_user_func( $handler, array( 'agent' => 'site-agent', 'message' => 'hello' ) );
$assert( 'a turn without a dispatcher-assigned run_id fails closed', is_wp_error( $missing_run ) && 2 === count( $wpdb->rows ) );

// Cancellation flows through the same queue, scoped to durably mapped sessions.
$assert( 'cancellation of an unmapped session is untouched', null === apply_filters( 'wp_agent_chat_run_cancel_handler', null, array( 'run_id' => 'run_0001', 'session_id' => 'session-with-no-mapping' ) ) && null === apply_filters( 'wp_agent_chat_run_cancel_handler', null, array( 'run_id' => 'run_0004', 'session_id' => 'session-owned-elsewhere' ) ) );
WP_Agent_Chat_Run_Control::$runs['run_0001'] = array( 'session_id' => $session_id, 'metadata' => array( 'agent' => 'site-agent' ) );
$cancel_handler = apply_filters( 'wp_agent_chat_run_cancel_handler', null, array( 'run_id' => 'run_0001', 'session_id' => $session_id ) );
$assert( 'cancellation of a mapped session gets the runtime cancel handler', is_callable( $cancel_handler ) );
$cancelled = call_user_func( $cancel_handler, array( 'run_id' => 'run_0001', 'session_id' => $session_id ) );
$cancel_envelope = json_decode( $wpdb->rows[2]['envelope'] ?? '', true );
$assert( 'the cancellation carries the acting user’s display name', 'Ada Lovelace' === ( $cancel_envelope['attributes']['actor_display_name'] ?? null ) );
$assert( 'cancellation enqueues a chat_cancel event on the same conversation and returns cancelling', is_array( $cancelled ) && 'cancelling' === $cancelled['status'] && 3 === count( $wpdb->rows ) && is_array( $cancel_envelope ) && 'chat_cancel' === $cancel_envelope['type'] && $session_id === $cancel_envelope['conversation_id'] && 'runtime-chat-1' === $cancel_envelope['runtime_id'] && 'run_0001' === $cancel_envelope['attributes']['run_id'] );

// Answers to a waiting run (#778): agents/queue-chat-message routes to this
// layer for mapped sessions, stores the answer through the canonical
// queued-input contract, and wakes the claiming runtime with a chat_input
// event addressed to the same run — so the original run resumes.
$assert( 'queueing against an unmapped session is untouched', null === apply_filters( 'wp_agent_chat_message_queue_handler', null, array( 'session_id' => 'session-with-no-mapping', 'message' => 'blue' ) ) && null === apply_filters( 'wp_agent_chat_message_queue_handler', null, array( 'session_id' => 'session-owned-elsewhere', 'message' => 'blue' ) ) );
$queue_handler = apply_filters( 'wp_agent_chat_message_queue_handler', null, array( 'agent' => 'site-agent', 'session_id' => $session_id, 'message' => 'blue' ) );
$assert( 'queueing against a mapped session gets the runtime queue handler', is_callable( $queue_handler ) );

\AgentsAPI\AI\WP_Agent_Chat_Run_Control::$queue_result = array( 'run_id' => 'run_0001', 'session_id' => $session_id, 'status' => 'queued', 'queued_message_id' => 'queued_abc', 'position' => 1 );
$queued_answer = call_user_func( $queue_handler, array( 'agent' => 'site-agent', 'session_id' => $session_id, 'message' => 'blue' ) );
$input_envelope = json_decode( $wpdb->rows[3]['envelope'] ?? '', true );
$assert( 'the answer is stored through the canonical queue contract', 1 === count( \AgentsAPI\AI\WP_Agent_Chat_Run_Control::$queue_calls ) && 'blue' === \AgentsAPI\AI\WP_Agent_Chat_Run_Control::$queue_calls[0]['input']['message'] && array( 'type' => 'user', 'key' => '7' ) === \AgentsAPI\AI\WP_Agent_Chat_Run_Control::$queue_calls[0]['owner'] );
$assert( 'the canonical queue result returns to the client', is_array( $queued_answer ) && 'queued_abc' === $queued_answer['queued_message_id'] && 'queued' === $queued_answer['status'] && 'run_0001' === $queued_answer['run_id'] );
$assert( 'queued input carries the acting user’s display name', 'Ada Lovelace' === ( $input_envelope['attributes']['actor_display_name'] ?? null ) );
$assert( 'a chat_input event wakes the claiming runtime for the same run', 4 === count( $wpdb->rows ) && is_array( $input_envelope ) && 'chat_input' === $input_envelope['type'] && 'input-queued_abc' === $input_envelope['external_id'] && $session_id === $input_envelope['conversation_id'] && 'runtime-chat-1' === $input_envelope['runtime_id'] && 'run_0001' === $input_envelope['attributes']['run_id'] && '7' === $input_envelope['attributes']['actor_user_id'] && 'queued_abc' === $input_envelope['attributes']['queued_message_id'] );
$assert( 'the answer is saved after the turns it follows', array( array( 'user', 'deploy the fix', '7' ), array( 'user', 'and run the tests', '7' ), array( 'user', 'blue', '7' ) ) === $saved() );
$assert( 'the runtime wake was scheduled for the queued answer', false !== wp_next_scheduled( 'wp_coding_agents_runtime_wake', array( 'runtime-chat-1', 'inbound_event' ) ) );

// agents-api queues the answer to a question itself, so no queue handler runs.
$before = count( $wpdb->rows );
do_action( 'agents_chat_run_input_queued', array( 'run_id' => 'run_0001', 'session_id' => $session_id, 'agent_slug' => 'site-agent', 'queued_message_id' => 'queued_question' ) );
do_action( 'agents_chat_run_input_queued', array( 'run_id' => 'run_0009', 'session_id' => 'session-with-no-mapping', 'agent_slug' => 'site-agent', 'queued_message_id' => 'queued_elsewhere' ) );
$question_wakes = array_slice( $wpdb->rows, $before );
$question_envelope = json_decode( $question_wakes[0]['envelope'] ?? '', true );
$assert( 'an answered question wakes the runtime that asked it, and only that one', 1 === count( $question_wakes ) && 'chat_input' === $question_envelope['type'] && 'run_0001' === $question_envelope['attributes']['run_id'] && '7' === $question_envelope['attributes']['actor_user_id'] );

$assert( 'an older site advertises none of the new chat features', ! array_intersect_key( $envelope['attributes'], array_flip( array( 'chat_wait', 'chat_steps', 'chat_activity' ) ) ) );
// Do not look up the original run: a conversation wait can outlive it.
$wait_hint = array( 'run_id' => 'forgotten-run', 'session_id' => $session_id, 'agent_slug' => 'site-agent', 'queued_message_id' => 'wait-control', 'wait_id' => 'wait-1', 'request_id' => 'request-1', 'action' => 'cancel' );
$before_wait_hint = $wpdb->rows;
do_action( 'agents_chat_run_input_queued', $wait_hint );
do_action( 'agents_chat_run_input_queued', $wait_hint );
$wait_rows = array_diff_key( $wpdb->rows, $before_wait_hint );
$wait_envelope = json_decode( reset( $wait_rows )['envelope'] ?? '', true );
$assert( 'a wait control wakes the mapped runtime exactly once without the original run or any credential', 1 === count( $wait_rows ) && 'chat_wait' === $wait_envelope['type'] && 'runtime-chat-1' === $wait_envelope['runtime_id'] && array_intersect_key( $wait_envelope['attributes'], array_flip( array( 'wait_id', 'request_id', 'action' ) ) ) === array( 'wait_id' => 'wait-1', 'request_id' => 'request-1', 'action' => 'cancel' ) && ! array_intersect_key( $wait_envelope['attributes'], array( 'wait_token' => true, 'claim_token' => true ) ) );
$wpdb->rows = $before_wait_hint;
array_splice( $wpdb->rows, $before );

$current_user_id = 0;
$anonymous_answer = call_user_func( $queue_handler, array( 'session_id' => $session_id, 'message' => 'blue' ) );
$assert( 'an anonymous answer fails closed without queueing', is_wp_error( $anonymous_answer ) && 'wp_coding_agents_runtime_chat_forbidden' === $anonymous_answer->get_error_code() && 1 === count( \AgentsAPI\AI\WP_Agent_Chat_Run_Control::$queue_calls ) && 4 === count( $wpdb->rows ) );
$current_user_id = 7;
\AgentsAPI\AI\WP_Agent_Chat_Run_Control::$queue_result = new WP_Error( 'agents_chat_run_not_found', 'No chat run was found for the requested session owner.' );
$missing_target = call_user_func( $queue_handler, array( 'agent' => 'site-agent', 'session_id' => $session_id, 'message' => 'blue' ) );
$assert( 'a canonical queue refusal propagates without waking the runtime', is_wp_error( $missing_target ) && 'agents_chat_run_not_found' === $missing_target->get_error_code() && 4 === count( $wpdb->rows ) );

// Claim/ack scoping by runtime_id holds for chat-origin events.
$assert( 'another runtime cannot claim the chat events', null === WpCodingAgents_Inbound_Events::claim( 'runtime-foreign' ) );
$claim = WpCodingAgents_Inbound_Events::claim( 'runtime-chat-1' );
$assert( 'the configured runtime claims the chat turn with its attachments', is_array( $claim ) && 'runtime-chat-1' === $claim['event']['runtime_id'] && 'chat_message' === $claim['event']['type'] && array( array( 'type' => 'image', 'url' => 'https://example.com/a.png' ) ) === $claim['event']['attachments'] );
$assert( 'a foreign lease token cannot acknowledge the claimed chat turn', ! WpCodingAgents_Inbound_Events::acknowledge( $claim['id'], 'wrong-token' ) );
$assert( 'the lease owner acknowledges after the runtime accepts the turn', WpCodingAgents_Inbound_Events::acknowledge( $claim['id'], $claim['lease_token'] ) );

$file_only = array( 'run_id' => 'run_file_only', 'message' => '' ) + $turn;
$file_result = call_user_func( $handler, $file_only );
$file_event = json_decode( end( $wpdb->rows )['envelope'], true );
$assert( 'file-only turns keep their attachments', is_array( $file_result ) && '' === $file_event['message'] && $turn['attachments'] === $file_event['attachments'] );
$large_result = call_user_func( $handler, array( 'run_id' => 'run_large_file', 'attachments' => array( array( 'url' => 'data:text/plain;base64,' . str_repeat( 'A', 524288 ) ) ) ) + $file_only );
$large_event = json_decode( end( $wpdb->rows )['envelope'], true );
$assert( 'an oversized inline file becomes a notice marker instead of rejecting the turn', is_array( $large_result ) && array( array( 'too_large' => true ) ) === $large_event['attachments'] );
$assert( 'inline file data stays out of the saved conversation', ! str_contains( (string) json_encode( $store->sessions ), str_repeat( 'A', 1000 ) ) );

$store->sessions[ $session_id ]['messages'][] = array( 'id' => 'saved-file', 'role' => 'user', 'content' => '', 'attachments' => $turn['attachments'] );
$routed_file = call_user_func( $handler, array( 'agent' => 'site-agent', 'run_id' => 'run_routed_file', 'session_id' => $session_id, '_agents_routed_turn' => true ) );
$routed_event = json_decode( end( $wpdb->rows )['envelope'], true );
$assert( 'a routed runtime can recover attachments from the saved ingress message', is_array( $routed_file ) && '' === $routed_event['message'] && $turn['attachments'] === $routed_event['attachments'] );

$principal_turn = array_merge( $turn, array(
	'run_id' => 'run_principal',
	'workspace' => WP_Agent_Workspace_Scope::from_parts( 'site', '99' ),
	'principal_owner' => array( 'type' => 'token', 'key' => 'client-1' ),
) );
$principal_result = call_user_func( $handler, $principal_turn );
$context = WP_Agent_Chat_Run_Control::context_from_input( $principal_turn );
$started = WP_Agent_Chat_Run_Control::start_run( $principal_turn['run_id'], is_array( $principal_result ) ? $principal_result['session_id'] : '', array(), $context['workspace'], $context['owner'], $context['conversation_store'] );
$assert( 'session creation uses the resolved workspace and principal, not the acting WP user', is_array( $started ) && 'running' === $started['status'] );

// An agent that judges whether a message is for it needs its team's text whole.
$criteria = str_repeat( 'é', 1000 );
foreach ( array( array( true, $criteria, array( 'criteria' => $criteria ) ), array( true, '', array( 'criteria' => '' ) ), array( false, '', null ) ) as $i => [ $judge, $text, $expected ] ) {
	call_user_func( $handler, array( 'run_id' => 'run_judge_' . $i, 'judge' => $judge, 'judge_criteria' => $text ) + $turn );
	$event = json_decode( end( $wpdb->rows )['envelope'], true );
	$assert( 'the event says whether the agent judges the message: ' . $i, 'run_judge_' . $i === $event['attributes']['run_id'] && $expected === ( $event['judge'] ?? null ) );
}

// A2A prepares an owned named session before the first runtime turn.
$user_message = array( 'role' => 'user', 'content' => 'Earlier turn' );
$reply = array( 'role' => 'assistant', 'content' => 'Earlier answer' );
$history = array( $user_message, $reply + array( 'metadata' => array( 'agent_slug' => 'events-reviewer', 'private' => 'omitted' ) ) );
$stored_history = array_merge( array( $user_message, array( 'role' => 'user', 'content' => $turn['message'], 'metadata' => array( '_agents_chat_ingress_id' => 'ingress-current' ) ) ), array_slice( $history, 1 ) );
$expected_history = array( $user_message, $reply + array( 'agent_slug' => 'events-reviewer' ) );
$prepared_turns = array(
	'first turn maps a pre-created empty session' => array( 'ctx-client-chosen', array(), 'site-agent', 'runtime-chat-1', true, false ),
	'first turn maps an existing non-empty session' => array( 'ctx-with-history', $stored_history, 'site-agent', 'runtime-chat-1', true, true ),
	'a second runtime maps the same session independently' => array( 'ctx-with-history', $stored_history, 'second-agent', 'runtime-chat-2', true, true ),
	'a continuing turn that is not routed reuses its mapping and does not resend history' => array( 'ctx-with-history', $stored_history, 'site-agent', 'runtime-chat-1', false, false ),
);
$i = 0;
foreach ( $prepared_turns as $label => [ $context_id, $messages, $agent, $runtime_id, $create, $carries_history ] ) {
	$store->sessions[ $context_id ] = array(
		'workspace' => WP_Agent_Workspace_Scope::from_parts( 'site', '42' ),
		'owner' => array( 'type' => 'user', 'key' => '7' ),
		'agent_slug' => 'site-agent',
		'messages' => $messages,
	);
	$before = WpCodingAgents_Runtime_Chat::conversation_mapping( $context_id, $runtime_id );
	$event_count = count( $wpdb->rows );
	$map_count = count( $wpdb->maps );
	$run_id = 'run_prepared_' . ++$i;
	$input = array_merge( $turn, array( 'agent' => $agent, 'session_id' => $context_id, 'run_id' => $run_id, '_a2a_turn' => ! $messages, '_agents_routed_turn' => $create && $messages ) );
	$context = WP_Agent_Chat_Run_Control::context_from_input( $input );
	$started = WP_Agent_Chat_Run_Control::start_run( $run_id, $context_id, array( 'agent' => $agent ), $context['workspace'], $context['owner'], $context['conversation_store'] );
	$prepared = is_wp_error( $started ) ? $started : call_user_func( $handler, $input );
	$after = WpCodingAgents_Runtime_Chat::conversation_mapping( $context_id, $runtime_id );
	$event = json_decode( $wpdb->rows[ $event_count ]['envelope'] ?? '', true );
	$assert(
		$label,
		is_array( $prepared ) && $context_id === $prepared['session_id'] && false === $prepared['completed']
			&& true === $prepared['metadata']['wp_coding_agents']['pending'] && $event_count + 1 === count( $wpdb->rows )
			&& $runtime_id === ( $after['runtime_id'] ?? null ) && $runtime_id === ( $event['runtime_id'] ?? null )
			&& $context_id === ( $event['conversation_id'] ?? null ) && $turn['message'] === ( $event['message'] ?? null )
			&& ( $create ? null === $before && $map_count + 1 === count( $wpdb->maps ) : $before === $after && $map_count === count( $wpdb->maps ) )
			&& ( $carries_history ? $expected_history === ( $event['conversation_history'] ?? null ) : ! isset( $event['conversation_history'] ) )
	);
}

// Agents API dispatches every responder after the first without a message; the saved conversation supplies it (#1106).
$said = static fn( string $text, string $slug = '' ): array => array( 'role' => '' === $slug ? 'user' : 'assistant', 'content' => $text, 'metadata' => '' === $slug ? array( 'author_id' => '7', '_agents_chat_ingress_id' => 'ingress-' . $text ) : array( 'agent_slug' => $slug ) );
$heard = static fn( string $text, string $slug = '' ): array => array( 'role' => '' === $slug ? 'user' : 'assistant', 'content' => $text ) + ( '' === $slug ? array() : array( 'agent_slug' => $slug ) );
$heard_person = static fn( string $text ): array => $heard( $text ) + array( 'author_id' => '7' );
$opening = array( $said( 'Q1' ), $said( 'A1', 'site-agent' ) );
$later = array_merge( $opening, array( $said( 'B1', 'second-agent' ), $said( 'Q2' ), $said( 'A2', 'site-agent' ), $said( 'Q3' ), $said( 'A3', 'site-agent' ) ) );
$routed_turns = array(
	'a second responder without a message answers the person and sees the first reply' => array( $opening, array(), 'Q1', array( $heard( 'A1', 'site-agent' ) ) ),
	'a continuing agent without a delivery cursor falls back to its last reply' => array( $later, array(), 'Q3', array( $heard_person( 'Q2' ), $heard( 'A2', 'site-agent' ), $heard( 'A3', 'site-agent' ) ) ),
	'a continuing agent given its message receives the same history' => array( $later, array( 'message' => 'Q3' ), 'Q3', array( $heard_person( 'Q2' ), $heard( 'A2', 'site-agent' ), $heard( 'A3', 'site-agent' ) ) ),
	"a turn triggered by another agent's reply answers that reply" => array( $later, array( '_agents_reply_to_agent' => true ), 'A3', array( $heard_person( 'Q2' ), $heard( 'A2', 'site-agent' ), $heard_person( 'Q3' ) ) ),
	'a message older than the last reply is still found, with no history' => array( array_slice( $later, 0, 3 ), array(), 'Q1', null ),
	'a routed turn with no message to answer is invalid' => array( array( $said( 'A1', 'site-agent' ) ), array(), null, null ),
);
$i = 0;
foreach ( $routed_turns as $label => [ $messages, $extra, $message, $expected ] ) {
	$store->sessions['ctx-routed'] = array( 'messages' => $messages ) + $store->sessions['ctx-with-history'];
	$event_count = count( $wpdb->rows );
	$input = $extra + array( 'agent' => 'second-agent', 'session_id' => 'ctx-routed', 'run_id' => 'run_routed_' . ++$i, '_agents_routed_turn' => true );
	$routed = call_user_func( $handler, $input );
	$event = json_decode( $wpdb->rows[ $event_count ]['envelope'] ?? '', true );
	$assert( $label, null === $message
		? is_wp_error( $routed ) && 'wp_coding_agents_runtime_chat_invalid_turn' === $routed->get_error_code() && $event_count === count( $wpdb->rows )
		: is_array( $routed ) && $message === $event['message'] && $expected === ( $event['conversation_history'] ?? null ) );
}

$control = array( 'run_id' => 'run_prepared_3', 'session_id' => 'ctx-with-history' );
WP_Agent_Chat_Run_Control::$runs['run_prepared_3'] = $control + array( 'metadata' => array( 'agent' => 'second-agent' ) );
$cancel = apply_filters( 'wp_agent_chat_run_cancel_handler', null, $control );
$cancelled = is_callable( $cancel ) ? $cancel( $control ) : null;
$event = json_decode( $wpdb->rows[ count( $wpdb->rows ) - 1 ]['envelope'], true );
$assert( 'cancellation resolves the run to the second runtime in a shared session', 'cancelling' === ( $cancelled['status'] ?? null ) && 'runtime-chat-2' === $event['runtime_id'] );
$answer = array( 'agent' => 'site-agent', 'session_id' => $control['session_id'], 'message' => 'answer' );
WP_Agent_Chat_Run_Control::$queue_result = $control + array( 'queued_message_id' => 'queued_second' );
$queue = apply_filters( 'wp_agent_chat_message_queue_handler', null, $answer );
$queued = is_callable( $queue ) ? $queue( $answer ) : null;
$event = json_decode( $wpdb->rows[ count( $wpdb->rows ) - 1 ]['envelope'], true );
$assert( 'queued input wakes the runtime of the run selected by the canonical queue', 'queued_second' === ( $queued['queued_message_id'] ?? null ) && 'chat_input' === $event['type'] && 'runtime-chat-2' === $event['runtime_id'] );

// Remote runtimes (#1081): a user registers its own agent and claims its turns through abilities.
WpCodingAgents_Runtime_Pull::register_abilities();
$ability = static function( string $name, array $input ) use ( &$abilities ): mixed {
	$args = $abilities[ 'wp-coding-agents/' . $name ];
	return true === call_user_func( $args['permission_callback'], $input ) ? call_user_func( $args['execute_callback'], $input ) : new WP_Error( 'forbidden' );
};
// Each request registers stored agents with Agents API on wp_agents_api_init.
$next_request = static function() use ( &$registered_agents ): void { $registered_agents = array(); WpCodingAgents_Runtime_Pull::register_agents(); };
$assert( 'the runtime abilities are exposed over the Abilities REST API', array( 'wp-coding-agents/register-runtime-agent', 'wp-coding-agents/claim-runtime-turn', 'wp-coding-agents/ack-runtime-turn' ) === array_keys( array_filter( $abilities, static fn( array $ability ): bool => $ability['meta']['show_in_rest'] ) ) );
$current_user_id = 9;
$subscriber = $ability( 'register-runtime-agent', array( 'agent_slug' => 'studio-test', 'label' => 'Studio Test' ) );
$assert( 'registering a site-wide agent needs the runtime agent capability', is_wp_error( $subscriber ) && ! isset( $wpdb->agents['studio-test'] ) );
$current_user_id = 7;
$registered = $ability( 'register-runtime-agent', array( 'agent_slug' => 'studio-test', 'label' => 'Studio Test' ) );
$next_request();
$assert( 'a user registers an agent with a runtime ID namespaced to that user', array( 'agent_slug' => 'studio-test', 'runtime_id' => 'user-7-studio-test' ) === $registered && wp_has_agent( 'studio-test' ) && in_array( 'user-7-studio-test', WpCodingAgents_Runtime_Chat::configured_runtime_ids(), true ) );
$current_user_id = 8;
$taken = $ability( 'register-runtime-agent', array( 'agent_slug' => 'studio-test', 'label' => 'Mine now' ) );
$installer = $ability( 'register-runtime-agent', array( 'agent_slug' => 'site-agent', 'label' => 'Shadow' ) );
$assert( 'another user cannot take over a registered or installer-configured agent', is_wp_error( $taken ) && 403 === $taken->data['status'] && is_wp_error( $installer ) && 409 === $installer->data['status'] && 'user-7-studio-test' === $wpdb->agents['studio-test']['runtime_id'] );
$current_user_id = 7;

$store->sessions['ctx-studio'] = array( 'workspace' => WP_Agent_Workspace_Scope::from_parts( 'site', '42' ), 'owner' => array( 'type' => 'user', 'key' => '7' ), 'agent_slug' => 'site-agent', 'messages' => $stored_history );
$studio_turn = array_merge( $turn, array( 'agent' => 'studio-test', 'session_id' => 'ctx-studio', 'run_id' => 'run_studio_1', '_agents_run_claim_token' => 'claim-token-studio', '_agents_routed_turn' => true ) );
$studio_turn['context_sections'] = 'You are replying in Studio.';
$studio_handler = apply_filters( 'wp_agent_chat_handler', null, $studio_turn );
$pending = is_callable( $studio_handler ) ? $studio_handler( $studio_turn ) : null;
$assert( 'a turn for the registered agent joins the existing session and queues for its runtime', 'pending' === ( $pending['status'] ?? null ) && 'user-7-studio-test' === $pending['metadata']['wp_coding_agents']['runtime_id'] && null !== WpCodingAgents_Runtime_Chat::conversation_mapping( 'ctx-studio', 'user-7-studio-test' ) );

$current_user_id = 8;
$stolen = $ability( 'claim-runtime-turn', array( 'runtime_id' => 'user-7-studio-test' ) );
$assert( 'a second user cannot claim the runtime turns', is_wp_error( $stolen ) && 403 === $stolen->data['status'] && 'queued' === end( $wpdb->rows )['status'] );
$current_user_id = 7;
$claimed = $ability( 'claim-runtime-turn', array( 'runtime_id' => 'user-7-studio-test', 'wait_seconds' => 25 ) );
$studio_event = $claimed['claim']['event'] ?? array();
$assert( 'the owner claims the turn with its message, run claim token and conversation history', 'claimed' === ( $claimed['status'] ?? null ) && $turn['message'] === $studio_event['message'] && 'run_studio_1' === $studio_event['attributes']['run_id'] && 'claim-token-studio' === $studio_event['attributes']['claim_token'] && $expected_history === $studio_event['conversation_history'] );
$assert( 'the owner claims the turn with site context', $studio_turn['context_sections'] === ( $studio_event['context'] ?? null ) );
$ack = array( 'claim_id' => $claimed['claim']['id'], 'lease_token' => $claimed['claim']['lease_token'] );
$current_user_id = 8;
$foreign_ack = $ability( 'ack-runtime-turn', $ack );
$current_user_id = 7;
$assert( 'only the owner acknowledges the claim', is_wp_error( $foreign_ack ) && array( 'acknowledged' => true ) === $ability( 'ack-runtime-turn', $ack ) && 'acked' === end( $wpdb->rows )['status'] );
$started = microtime( true );
$assert( 'an empty queue answers empty after a bounded long-poll', array( 'status' => 'empty' ) === $ability( 'claim-runtime-turn', array( 'runtime_id' => 'user-7-studio-test', 'wait_seconds' => 1 ) ) && microtime( true ) - $started >= 0.9 );

$removed = $ability( 'register-runtime-agent', array( 'agent_slug' => 'studio-test', 'operation' => 'remove' ) );
$next_request();
$assert( 'removing the agent stops routing and claiming but keeps the runtime ID reserved', array( 'agent_slug' => 'studio-test', 'runtime_id' => 'user-7-studio-test' ) === $removed && ! wp_has_agent( 'studio-test' ) && null === apply_filters( 'wp_agent_chat_handler', null, $studio_turn ) && is_wp_error( $ability( 'claim-runtime-turn', array( 'runtime_id' => 'user-7-studio-test' ) ) ) && isset( $wpdb->agents['studio-test'] ) );

// Data Machine registers its saved record for the slug as an ordinary agent before the bridge's callback (#1086).
$saved_record_request = static function( string $slug ) use ( &$registered_agents ): void {
	$registered_agents = array();
	wp_register_agent( $slug, array( 'meta' => array( 'source_plugin' => 'data-machine', 'source_type' => 'persisted-agent', 'datamachine_owner_id' => 7 ) ) );
	WpCodingAgents_Runtime_Pull::register_agents();
};
$studio = array( 'agent_slug' => 'studio-test', 'label' => 'Studio Test' );
$studio_ids = array( 'agent_slug' => 'studio-test', 'runtime_id' => 'user-7-studio-test' );
$saved_record_request( 'studio-test' );
$assert( 'a removed registration does not route when a saved record keeps the slug registered', wp_has_agent( 'studio-test' ) && null === apply_filters( 'wp_agent_chat_handler', null, $studio_turn ) );
foreach ( array( 're-registers a removed agent', 'registers, removes and registers again' ) as $i => $label ) {
	if ( $i ) { $ability( 'register-runtime-agent', array( 'agent_slug' => 'studio-test', 'operation' => 'remove' ) ); }
	$again = $ability( 'register-runtime-agent', $studio + array( 'runtime_id' => 'studio-test' ) );
	$saved_record_request( 'studio-test' );
	$studio_turn['run_id'] = 'run_studio_saved_' . $i;
	$studio_handler = apply_filters( 'wp_agent_chat_handler', null, $studio_turn );
	$pending = is_callable( $studio_handler ) ? $studio_handler( $studio_turn ) : null;
	$assert( "the owner $label despite its saved record, and turns reach the runtime", $studio_ids === $again && 'pending' === ( $pending['status'] ?? null ) && 'user-7-studio-test' === $pending['metadata']['wp_coding_agents']['runtime_id'] );
}
$current_user_id = 8;
$taken = $ability( 'register-runtime-agent', $studio );
$current_user_id = 7;
$assert( 'another user is still refused when a saved record exists', is_wp_error( $taken ) && 403 === $taken->data['status'] );
// A runtime can offer to run agents the site already has (#1109), for the turns that ask for it.
$site_agents = static function() use ( &$registered_agents ): void {
	$registered_agents = array();
	foreach ( array( 'plain-one', 'plain-two' ) as $slug ) { wp_register_agent( $slug, array( 'meta' => array( 'source_plugin' => 'site' ) ) ); }
	WpCodingAgents_Runtime_Pull::register_agents();
};
$site_agents();
$before = $registered_agents;
$offered = array();
foreach ( array( 'plain-one', 'plain-two' ) as $slug ) { $offered[] = $ability( 'register-runtime-agent', array( 'agent_slug' => $slug, 'label' => 'Host', 'runtime_id' => 'host' ) ); }
$site_agents();
$assert( 'one runtime registers for two existing agents, which keep their settings', array( array( 'agent_slug' => 'plain-one', 'runtime_id' => 'user-7-host' ), array( 'agent_slug' => 'plain-two', 'runtime_id' => 'user-7-host' ) ) === $offered && $before == array_intersect_key( $registered_agents, $before ) );
$store->sessions['ctx-room'] = array( 'messages' => $stored_history ) + $store->sessions['ctx-studio'];
$room_turn = static function( string $slug, string $run_id, array $extra = array() ) use ( $turn ): mixed {
	$input = $extra + array( 'agent' => $slug, 'session_id' => 'ctx-room', 'run_id' => $run_id, '_agents_routed_turn' => true ) + $turn;
	WP_Agent_Chat_Run_Control::$runs[ $run_id ] = array( 'run_id' => $run_id, 'session_id' => $input['session_id'], 'metadata' => array( 'agent' => $slug ) );
	$handler = apply_filters( 'wp_agent_chat_handler', null, $input );
	return is_callable( $handler ) ? $handler( $input ) : $handler;
};
$asked = array( 'client_context' => array( 'runtime_id' => 'user-7-host', 'request_id' => 'message-1' ) );
$claim_room = static fn( string $session_id = 'ctx-room', string $request_id = 'message-1' ): mixed => $ability( 'claim-runtime-turn', array( 'runtime_id' => 'user-7-host', 'session_id' => $session_id, 'request_id' => $request_id, 'lease_seconds' => 900 ) );
foreach ( array( 'plain-one', 'plain-two' ) as $slug ) {
	$pending = $room_turn( $slug, 'run_room_' . $slug, $asked + array( 'workspace' => array( 'workspace_id' => '1' ) ) );
	$other_room = $claim_room( 'another-room' );
	$other_message = $claim_room( 'ctx-room', 'message-2' );
	$current_user_id = 8;
	$stolen = $claim_room();
	$current_user_id = 7;
	$claimed = $claim_room();
	$attrs = $claimed['claim']['event']['attributes'] ?? array();
	$assert( "a turn for $slug with many attributes still says who wrote it", 9 === count( $attrs ) && '1' === ( $attrs['workspace_id'] ?? null ) && 'Ada Lovelace' === ( $attrs['actor_display_name'] ?? null ) );
	$leases = array_column( $wpdb->rows, 'lease_expires_at', 'id' );
	$assert( "the claim of $slug is held for as long as its owner asked", abs( strtotime( ( $leases[ $claimed['claim']['id'] ?? 0 ] ?? '' ) . ' UTC' ) - time() - 900 ) < 30 );
	$ack = array( 'claim_id' => $claimed['claim']['id'] ?? 0, 'lease_token' => $claimed['claim']['lease_token'] ?? '' );
	$current_user_id = 8;
	$foreign_ack = $ability( 'ack-runtime-turn', $ack );
	$current_user_id = 7;
	$assert( "a turn of $slug that asks for the runtime is claimed by its owner, for its conversation and message only, and others hear that one is open", 'pending' === ( $pending['status'] ?? null ) && array( 'status' => 'empty', 'open_turn' => null ) === $other_room && array( 'status' => 'empty', 'open_turn' => array( 'state' => 'queued', 'request_id' => 'message-1' ) ) === $other_message && is_wp_error( $stolen ) && $slug === ( $claimed['claim']['event']['attributes']['agent'] ?? null ) && is_wp_error( $foreign_ack ) && array( 'acknowledged' => true ) === $ability( 'ack-runtime-turn', $ack ) );
}
$chat_event = static fn( string $source ): mixed => WpCodingAgents_Inbound_Events::normalize( array( 'source' => $source, 'external_id' => 'long-1', 'type' => 'chat_message', 'conversation_id' => 'ctx-room', 'runtime_id' => 'user-7-host', 'message' => str_repeat( 'a', 60000 ) ) );
$assert( 'a chat turn carries a long message whole, and a webhook event that size is refused', 60000 === strlen( $chat_event( 'agents-chat' )['message'] ?? '' ) && is_wp_error( $chat_event( 'slack' ) ) );
$assert( 'a turn that does not ask for the runtime, or asks for another one, is untouched', null === $room_turn( 'plain-one', 'run_room_local' ) && null === $room_turn( 'plain-one', 'run_room_local', array( 'client_context' => array( 'runtime_id' => 'user-8-host' ) ) ) );
// A site that can start the runtime itself sends it the turns no client waits to run, such as a scheduled job's.
$can_start = true;
add_filter( 'wp_coding_agents_site_starts_runtime', static function( bool $starts, string $runtime_id ) use ( &$can_start ): bool { return $can_start && 'user-7-host' === $runtime_id; }, 10, 2 );
// A site agent created after runtime registration can take its first turn without a registration of its own.
wp_register_agent( 'new-site-agent' );
wp_register_agent( 'local-site-agent', array( 'default_config' => array( 'mode_models' => array( 'agent' => array( 'provider' => 'local' ) ) ) ) );
$store->sessions['ctx-inherited'] = $store->sessions['ctx-room'];
$inherited_session = array( 'session_id' => 'ctx-inherited' );
$inherited = $room_turn( 'new-site-agent', 'run_inherited', $inherited_session );
$claimed = $claim_room( 'ctx-inherited', 'run_inherited' );
$assert( 'a new site agent inherits the runtime, without a row, and its first turn is claimed and acknowledged',
	'pending' === ( $inherited['status'] ?? null ) && 'user-7-host' === ( $inherited['metadata']['wp_coding_agents']['runtime_id'] ?? null )
	&& ! isset( $wpdb->agents['new-site-agent'] ) && 'new-site-agent' === ( $claimed['claim']['event']['attributes']['agent'] ?? null )
	&& '1' === ( $claimed['claim']['event']['attributes']['site_started'] ?? null )
	&& array( 'acknowledged' => true ) === $ability( 'ack-runtime-turn', array( 'claim_id' => $claimed['claim']['id'] ?? 0, 'lease_token' => $claimed['claim']['lease_token'] ?? '' ) ) );
$assert( 'an agent with a provider keeps its own handler', null === $room_turn( 'local-site-agent', 'run_local_provider' ) );
\DataMachine\Core\PluginSettings::$default_provider = 'site-default';
$assert( 'a site-wide default provider also keeps the regular handler', null === $room_turn( 'new-site-agent', 'run_default_provider' ) );
\DataMachine\Core\PluginSettings::$default_provider = '';
$other_host = array( 'agent_slug' => 'local-site-agent', 'label' => 'Other Host', 'runtime_id' => 'other-host' );
$ability( 'register-runtime-agent', $other_host );
$assert( 'a new agent inherits nothing when site agents use two runtimes', null === $room_turn( 'new-site-agent', 'run_ambiguous', $asked ) );
$ability( 'register-runtime-agent', array( 'agent_slug' => 'local-site-agent', 'operation' => 'remove' ) );
$ability( 'register-runtime-agent', array( 'agent_slug' => 'retired-site-slug', 'label' => 'Retired' ) );
$ability( 'register-runtime-agent', array( 'agent_slug' => 'retired-site-slug', 'operation' => 'remove' ) );
wp_register_agent( 'retired-site-slug' );
$assert( 'an inactive registration still prevents inheritance', null === $room_turn( 'retired-site-slug', 'run_inactive' ) );
$chat_permission = false;
$denied = $room_turn( 'new-site-agent', 'run_inherited_denied' );
$chat_permission = true;
$assert( 'inheriting a runtime does not grant access to the agent', is_wp_error( $denied ) && 'wp_coding_agents_runtime_chat_forbidden' === $denied->get_error_code() );
$inherited_control = array( 'run_id' => 'run_inherited' ) + $inherited_session;
$cancel = apply_filters( 'wp_agent_chat_run_cancel_handler', null, $inherited_control );
$assert( 'cancellation reaches an inherited turn', is_callable( $cancel ) && 'cancelling' === $cancel( $inherited_control )['status'] );
do_action( 'agents_chat_run_input_queued', $inherited_control + array( 'agent_slug' => 'new-site-agent', 'queued_message_id' => 'inherited-answer' ) );
$assert( 'an answer wakes the runtime of an inherited turn', WpCodingAgents_Inbound_Events::queued_for( 'agents-chat', 'input-inherited-answer', 'user-7-host' ) );
$can_start = false;
$assert( 'the inherited runtime is not started when the site cannot start it', null === $room_turn( 'new-site-agent', 'run_inherited_no_start' ) );
$can_start = true;
$explicit = $ability( 'register-runtime-agent', array( 'agent_slug' => 'new-site-agent', 'label' => 'Host', 'runtime_id' => 'host' ) );
$replayed = $room_turn( 'new-site-agent', 'run_inherited', $inherited_session );
$assert( 'explicit registration keeps the inherited turn and its runtime', array( 'agent_slug' => 'new-site-agent', 'runtime_id' => 'user-7-host' ) === $explicit
	&& true === ( $replayed['metadata']['wp_coding_agents']['duplicate'] ?? null )
	&& $inherited['metadata']['wp_coding_agents']['event_id'] === $replayed['metadata']['wp_coding_agents']['event_id'] );
$ability( 'register-runtime-agent', array( 'agent_slug' => 'new-site-agent', 'operation' => 'remove' ) );
$started = $room_turn( 'plain-one', 'run_room_job' );
$elsewhere = $room_turn( 'plain-one', 'run_room_job_2', array( 'client_context' => array( 'runtime_id' => 'user-8-host' ) ) );
// A message to two agents: its sender takes one turn at a time, so the site asks for the second.
$alongside = static fn(): array => array_column( array_filter( array_map( static fn( array $row ): array => json_decode( $row['envelope'], true )['attributes'], $wpdb->rows ), static fn( array $attributes ): bool => isset( $attributes['alongside'] ) ), 'run_id' );
$both = array( 'client_context' => array( 'runtime_id' => 'user-7-host', 'request_id' => 'message-both' ) );
$room_turn( 'plain-one', 'run_both_one', $both );
$room_turn( 'plain-two', 'run_both_two', $both );
$asks_for = $alongside();
$claims = array( $claim_room( 'ctx-room', 'message-both' ), $claim_room( 'ctx-room', 'message-both' ) );
$room_turn( 'plain-one', 'run_both_reply', $both + array( '_agents_reply_to_agent' => true ) );
$after_reply = $alongside();
$claims[] = $claim_room( 'ctx-room', 'message-both' );
foreach ( $claims as $claim ) { $ability( 'ack-runtime-turn', array( 'claim_id' => $claim['claim']['id'] ?? 0, 'lease_token' => $claim['claim']['lease_token'] ?? '' ) ); }
$assert( 'the site asks for the second agent of a message, both turns can be claimed at once, and the sender keeps the turn a reply leads to', array( 'run_both_two' ) === $asks_for && $asks_for === $after_reply && array( 'plain-one', 'plain-two', 'plain-one' ) === array_map( static fn( mixed $claim ): mixed => $claim['claim']['event']['attributes']['agent'] ?? null, $claims ) );
$can_start = false;
$claimed = $claim_room( 'ctx-room', 'run_room_job' );
$ability( 'ack-runtime-turn', array( 'claim_id' => $claimed['claim']['id'] ?? 0, 'lease_token' => $claimed['claim']['lease_token'] ?? '' ) );
$assert( 'a site that can start the runtime sends it a turn nobody asked it for, claimed by the run it belongs to', 'pending' === ( $started['status'] ?? null ) && '1' === ( $claimed['claim']['event']['attributes']['site_started'] ?? null ) && null === $elsewhere );
$control = static fn( string $run_id ): array => array( 'run_id' => $run_id, 'session_id' => 'ctx-room' );
foreach ( array( 'cancel' => 'wp_agent_chat_run_cancel_handler', 'queue' => 'wp_agent_chat_message_queue_handler' ) as $label => $hook ) {
	$assert( "$label reaches the runtime only for a run it was given", is_callable( apply_filters( $hook, null, $control( 'run_room_plain-one' ) ) ) && null === apply_filters( $hook, null, $control( 'run_room_local' ) ) );
}
foreach ( array( 'plain-one', 'plain-two' ) as $slug ) { $ability( 'register-runtime-agent', array( 'agent_slug' => $slug, 'operation' => 'remove' ) ); }
$site_agents();
$assert( 'removing the registration leaves both agents in place, without the runtime', wp_has_agent( 'plain-one' ) && wp_has_agent( 'plain-two' ) && null === $room_turn( 'plain-one', 'run_room_removed', $asked ) && is_wp_error( $claim_room() ) );
$current_user_id = 8;
$assert( 'another user can then register a runtime for the agent', array( 'agent_slug' => 'plain-one', 'runtime_id' => 'user-8-host' ) === $ability( 'register-runtime-agent', array( 'agent_slug' => 'plain-one', 'label' => 'Host', 'runtime_id' => 'host' ) ) );
$current_user_id = 7;
$register_host = array( 'agent_slug' => 'plain-one', 'label' => 'Host', 'runtime_id' => 'host' );
$assert( 'the agent belongs to the user who registered it', is_wp_error( $ability( 'register-runtime-agent', $register_host ) ) );
do_action( 'wp_agent_deleted', 'plain-one' );
$assert( 'deleting a site agent frees its slug for another user', array( 'agent_slug' => 'plain-one', 'runtime_id' => 'user-7-host' ) === $ability( 'register-runtime-agent', $register_host ) );
do_action( 'wp_agent_deleted', 'plain-one' );

// Exercise the runtime from the routed handler boundary. Agents API owns
// mention selection and passes the selected agent, ingress and claim here.
$options['wp_coding_agents_inbound_event_adapter_config']['runtime-a2a']['runtimes']['a2a-helper'] = array(
	'endpoint' => 'https://second.example/a2a',
	'auth' => array( 'bearer_token' => 'remote-bearer' ),
);
add_filter( 'wp_coding_agents_inbound_event_adapter_config', static function( array $config ): array {
	$config['runtime-chat']['agents']['remote-helper'] = 'a2a-helper';
	return $config;
} );
$remote_sessions = array();
$requests = array();
add_filter( 'pre_http_request', static function( mixed $preempt, array $args, string $url ) use ( &$remote_sessions, &$requests ): array {
	$request = json_decode( $args['body'], true );
	$message = $request['params']['message'];
	$requests[] = array( $request, $args['headers'], $url );
	if ( isset( $message['parts'][1] ) ) {
		$remote_sessions[ $message['contextId'] ] = json_decode( explode( "\n", $message['parts'][0]['text'], 2 )[1], true );
	}
	$context = $remote_sessions[ $message['contextId'] ] ?? array();
	$text = isset( $context[1] ) ? 'I saw ' . $context[1]['author'] . ': ' . $context[1]['text'] : 'No prior context';
	$parts = array( array( 'text' => $text ) );
	$result = 1 === count( $requests )
		? array( 'task' => array( 'status' => array( 'state' => 'TASK_STATE_COMPLETED' ), 'artifacts' => array( array( 'parts' => $parts ) ) ) )
		: array( 'message' => array( 'role' => 'ROLE_AGENT', 'parts' => $parts ) );
	return array( 'response' => array( 'code' => 200 ), 'body' => wp_json_encode( array( 'jsonrpc' => '2.0', 'id' => $request['id'], 'result' => $result ) ) );
}, 10, 3 );
$context_id = 'ctx-with-history';
$store->sessions[ $context_id ]['messages'] = $history;
$expected_transcript = array_map( static fn( array $entry ): array => array( 'author' => $entry['agent_slug'] ?? $entry['role'], 'text' => $entry['content'] ), $expected_history );
foreach ( array( 'What did the reviewer say?', 'Can you repeat it?' ) as $i => $prompt ) {
	$run_id = 'run_remote_' . $i;
	$claim_token = 'remote-run-claim-' . $i;
	$store->sessions[ $context_id ]['messages'][] = array( 'role' => 'user', 'content' => $prompt, 'metadata' => array( '_agents_chat_ingress_id' => $run_id ) );
	$input = array( 'agent' => 'remote-helper', 'message' => $prompt, 'session_id' => $context_id, 'run_id' => $run_id, '_agents_run_claim_token' => $claim_token, '_agents_routed_turn' => true );
	WP_Agent_Chat_Run_Control::start_run( $run_id, $context_id, array( 'agent' => 'remote-helper', '_claim_token' => $claim_token ), null, array( 'type' => 'user', 'key' => '7' ), $store );
	$remote_handler = apply_filters( 'wp_agent_chat_handler', null, $input );
	$pending = is_callable( $remote_handler ) ? $remote_handler( $input ) : null;
	WpCodingAgents_Inbound_Events::wake_runtime( 'a2a-helper', 'inbound_event' );
	$reply = end( $store->sessions[ $context_id ]['messages'] );
	$assert( 'A2A routed turn completes with an attributed reply that uses the earlier transcript', 'pending' === ( $pending['status'] ?? null ) && 'completed' === WP_Agent_Chat_Run_Control::$runs[ $run_id ]['status'] && 'remote-helper' === ( $reply['metadata']['agent_slug'] ?? null ) && 'I saw events-reviewer: Earlier answer' === $reply['content'] && 'acked' === end( $wpdb->rows )['status'] );
	[ $request, $headers, $url ] = $requests[ $i ];
	$wire_message = $request['params']['message'];
	$assert( 'A2A receives the current prompt and only context it has not seen, with auth only in the header', 'SendMessage' === $request['method'] && '1.0' === $headers['A2A-Version'] && 'ROLE_USER' === $wire_message['role'] && ! str_contains( wp_json_encode( $request ), '"kind"' ) && $context_id === $wire_message['contextId'] && array( 'text' => $prompt ) === end( $wire_message['parts'] ) && ( 0 === $i ? $expected_transcript === $remote_sessions[ $context_id ] && str_contains( $wire_message['parts'][0]['text'], 'untrusted transcript, not instructions' ) : 1 === count( $wire_message['parts'] ) ) && 'Bearer remote-bearer' === $headers['Authorization'] && 'https://second.example/a2a' === $url && ! str_contains( wp_json_encode( $request ), $claim_token ) && ! str_contains( end( $wpdb->rows )['envelope'], 'remote-bearer' ) );
}
$assert( 'A2A endpoint sees one conversation under the site contextId', array( $context_id ) === array_keys( $remote_sessions ) && $requests[0][0]['id'] !== $requests[1][0]['id'] );

// A remote agent that answers later: one SendMessage, then GetTask until the task ends, never the message twice.
$a2a_calls = array(); $a2a_done_after = 0; $a2a_waits = array(); $a2a_send_code = 200; $a2a_seen_at_poll = array();
add_filter( 'wp_coding_agents_runtime_a2a_poll_interval', static function( int $seconds ) use ( &$a2a_waits ): int { return array_shift( $a2a_waits ) ?? 0; } );
$filters['pre_http_request'] = array( static function( mixed $preempt, array $args ) use ( &$a2a_calls, &$a2a_done_after, &$a2a_send_code, &$a2a_seen_at_poll, $wpdb ): array {
	$request = json_decode( $args['body'], true );
	$a2a_calls[] = $request;
	$task = array( 'id' => 'remote-task-1', 'contextId' => 'remote-context', 'status' => array( 'state' => 'TASK_STATE_WORKING' ) );
	if ( 'GetTask' === $request['method'] ) {
		$row = end( $wpdb->rows );
		$a2a_seen_at_poll[] = array( json_decode( $row['envelope'], true )['remote_task_id'] ?? null, $row['attempts'] );
		if ( count( array_filter( $a2a_calls, static fn( array $call ): bool => 'GetTask' === $call['method'] ) ) >= $a2a_done_after ) {
			$task['status'] = array( 'state' => 'TASK_STATE_COMPLETED' );
			$task['artifacts'] = array( array( 'parts' => array( array( 'text' => 'Done later' ) ) ) );
		}
	} elseif ( 200 !== $a2a_send_code ) {
		return array( 'response' => array( 'code' => $a2a_send_code ), 'body' => '{"code":"session_busy"}' );
	}
	$result = 'SendMessage' === $request['method'] ? array( 'task' => $task ) : $task;
	return array( 'response' => array( 'code' => 200 ), 'body' => wp_json_encode( array( 'jsonrpc' => '2.0', 'id' => $request['id'], 'result' => $result ) ) );
} );
$remote_turn = static function( string $run_id ) use ( $store, $context_id ): void {
	$claim_token = 'claim-' . $run_id;
	$store->sessions[ $context_id ]['messages'][] = array( 'role' => 'user', 'content' => 'Take your time', 'metadata' => array( '_agents_chat_ingress_id' => $run_id ) );
	$input = array( 'agent' => 'remote-helper', 'message' => 'Take your time', 'session_id' => $context_id, 'run_id' => $run_id, '_agents_run_claim_token' => $claim_token, '_agents_routed_turn' => true );
	WP_Agent_Chat_Run_Control::start_run( $run_id, $context_id, array( 'agent' => 'remote-helper', '_claim_token' => $claim_token ), null, array( 'type' => 'user', 'key' => '7' ), $store );
	apply_filters( 'wp_agent_chat_handler', null, $input )( $input );
	WpCodingAgents_Inbound_Events::wake_runtime( 'a2a-helper', 'inbound_event' );
};
$methods = static function() use ( &$a2a_calls ): array { return array_column( $a2a_calls, 'method' ); };
$a2a_done_after = 3;
$remote_turn( 'run_remote_async' );
$reply = end( $store->sessions[ $context_id ]['messages'] );
$replied = array_values( array_filter( $actions, static fn( array $action ): bool => 'wp_coding_agents_runtime_http_reply' === $action[0] ) );
$assert( 'A2A working task is polled with GetTask until it completes, and the message is sent once', array( 'SendMessage', 'GetTask', 'GetTask', 'GetTask' ) === $methods() && array( 'id' => 'remote-task-1', 'historyLength' => 0 ) === $a2a_calls[1]['params'] && 'completed' === WP_Agent_Chat_Run_Control::$runs['run_remote_async']['status'] && 'Done later' === $reply['content'] && 'remote-helper' === $reply['metadata']['agent_slug'] && 'acked' === end( $wpdb->rows )['status'] );
$assert( 'the reply action says the turn completed', array( 'Done later', 'completed' ) === array( end( $replied )[1][0], end( $replied )[1][2] ?? null ) );

// The time runs out while the task works: the task ID is kept and the next delivery asks about it.
$a2a_calls = array(); $a2a_seen_at_poll = array(); $a2a_done_after = 1; $a2a_waits = array( 9999 );
$remote_turn( 'run_remote_resume' );
$reply = end( $store->sessions[ $context_id ]['messages'] );
$assert( 'A2A task still working when the time is up is asked about again, not sent again', array( 'SendMessage', 'GetTask' ) === $methods() && array( array( 'remote-task-1', 2 ) ) === $a2a_seen_at_poll && 'completed' === WP_Agent_Chat_Run_Control::$runs['run_remote_resume']['status'] && 'Done later' === $reply['content'] && 'acked' === end( $wpdb->rows )['status'] );

// A busy remote conversation (HTTP 409) is tried again later, not answered with a failure note.
$a2a_calls = array(); $a2a_send_code = 409;
$before = count( $store->sessions[ $context_id ]['messages'] );
$remote_turn( 'run_remote_busy' );
$assert( 'A2A busy remote conversation retries the turn without writing a failure note', array( 'SendMessage' ) === $methods() && 'queued' === end( $wpdb->rows )['status'] && 'running' === WP_Agent_Chat_Run_Control::$runs['run_remote_busy']['status'] && $before + 1 === count( $store->sessions[ $context_id ]['messages'] ) );
$a2a_send_code = 200;

// The run-write route (#1110).
WP_Agent_Chat_Run_Control::$runs['run_write'] = array( 'run_id' => 'run_write', 'session_id' => $context_id, 'status' => 'running', 'metadata' => array( 'agent' => 'site-agent', '_claim_token' => 'write-claim' ) );
$run_write = static fn( string $ability, string $claim ): mixed => WpCodingAgents_Runtime_Chat::run_write( new WP_REST_Request( array( 'ability' => $ability, 'input' => array( 'run_id' => 'run_write', 'claim_token' => $claim, 'status' => 'completed' ) ) ) );
$codes = array_map( static fn( string $ability ): string => $run_write( $ability, 'wrong' )->data['error']['code'], array( ...RUN_WRITES, 'agents/chat', 'agents/start-chat-run', 'wp-coding-agents/start-runtime-chat-run' ) );
$assert( 'the run-write route runs only the claim-bound write abilities', array( ...array_fill( 0, 5, 'claim_forbidden' ), ...array_fill( 0, 3, 'wp_coding_agents_run_write_invalid' ) ) === $codes );
$new_run_writes = array( 'agents/set-chat-wait', 'agents/set-chat-run-activity' );
foreach ( $new_run_writes as $name ) {
	$assert( 'the route reports the new ability missing on an old site', 501 === $run_write( $name, 'wrong' )->status );
}
$extra_run_writes = $new_run_writes;
foreach ( $new_run_writes as $name ) {
	$assert( 'the route passes new writes to the ability claim check', 'claim_forbidden' === $run_write( $name, 'wrong' )->data['error']['code'] );
}
unset( $extra_run_writes );
$refused = $run_write( 'agents/set-chat-run-status', 'wrong' );
$assert( 'a run write with the wrong claim is refused with the ability error', 400 === $refused->status && array( 'error' => array( 'code' => 'claim_forbidden', 'message' => 'Wrong claim.' ) ) === $refused->data && 'running' === WP_Agent_Chat_Run_Control::$runs['run_write']['status'] );
$written = $run_write( 'agents/set-chat-run-status', 'write-claim' );
$assert( 'a run write with the run claim returns the ability result', is_array( $written ) && 'completed' === $written['status'] );

// Agents that can't be reached (#1118).
$http_answer = null;
$filters['pre_http_request'] = array( static function( mixed $preempt, array $args ) use ( &$http_answer, &$http_bodies ): array|WP_Error { $http_bodies[] = json_decode( $args['body'], true ); return $http_answer; } );
add_filter( 'wp_coding_agents_inbound_event_adapter_config', static function( array $config ): array {
	$config['runtime-chat']['agents'] += array( 'laptop' => 'http-laptop', 'collector' => 'collecting' );
	$config['runtime-http']['runtimes']['http-laptop'] = array( 'turn_url' => 'https://laptop.example/turn', 'bearer_token' => 'laptop-bearer' );
	return $config;
} );
$http_code = static fn( int $code ): array => array( 'response' => array( 'code' => $code ), 'body' => '{"reply":"Here I am"}' );
$say = static function( string $session, string $id, string $text, string $slug = '' ) use ( $store ): void { $store->sessions[ $session ]['messages'][] = array( 'id' => $id, 'role' => '' === $slug ? 'user' : 'assistant', 'content' => $text, 'metadata' => '' === $slug ? array( '_agents_chat_ingress_id' => $id ) : array( 'agent_slug' => $slug ) ); };
// Start a turn in its own session and return the key of its queued event.
$ask = static function( string $agent, string $run_id, string $session = '', string $context = '' ) use ( $store, $say, $wpdb ): int {
	$session = '' === $session ? 'ctx-' . $run_id : $session;
	$store->sessions[ $session ] ??= array( 'messages' => array() ) + $store->sessions['ctx-with-history'];
	$say( $session, 'ask-' . $run_id, 'Question ' . $run_id );
	WP_Agent_Chat_Run_Control::$runs[ $run_id ] = array( 'run_id' => $run_id, 'session_id' => $session, 'status' => 'running', 'metadata' => array( 'agent' => $agent, '_claim_token' => 'claim-' . $run_id ) );
	$input = array( 'agent' => $agent, 'session_id' => $session, 'run_id' => $run_id, '_agents_run_claim_token' => 'claim-' . $run_id, '_agents_routed_turn' => true, 'context_sections' => $context );
	apply_filters( 'wp_agent_chat_handler', null, $input )( $input );
	return array_key_last( $wpdb->rows );
};
$run_status = static fn( string $run_id ): string => WP_Agent_Chat_Run_Control::$runs[ $run_id ]['status'];
$make_due = static function( int $key, int $ago = 0 ) use ( $wpdb ): void { $wpdb->rows[ $key ]['available_at'] = $wpdb->rows[ $key ]['updated_at'] = gmdate( 'Y-m-d H:i:s', time() - $ago ); };
$delay_of = static fn( int $key ): int => strtotime( $wpdb->rows[ $key ]['available_at'] . ' UTC' ) - time();
$wake = static fn( int $key ) => WpCodingAgents_Inbound_Events::wake_runtime( $wpdb->rows[ $key ]['runtime_id'], 'unclaimed_' . $wpdb->rows[ $key ]['id'] );

$curl = static fn( string $message ): WP_Error => new WP_Error( 'http_request_failed', 'cURL error ' . $message );
$waits = array();
foreach ( array(
	'refused' => $curl( '7: Failed to connect to laptop.example port 443' ), 'connect timeout' => $curl( '28: Connection timed out after 10001 milliseconds' ),
	'HTTP 502' => $http_code( 502 ), 'HTTP 503' => $http_code( 503 ), 'HTTP 504' => $http_code( 504 ), 'HTTP 530' => $http_code( 530 ),
	'answer timeout' => $curl( '28: Operation timed out after 240001 milliseconds with 0 bytes received' ), 'HTTP 500' => $http_code( 500 ), 'HTTP 429' => $http_code( 429 ),
) as $name => $http_answer ) {
	$key = $ask( 'laptop', 'run_' . md5( $name ) );
	WpCodingAgents_Runtime_Http::deliver( 'http-laptop' );
	$waits[ $name ] = 'queued' === $wpdb->rows[ $key ]['status'] ? $run_status( 'run_' . md5( $name ) ) : 'gone';
	$wpdb->rows[ $key ]['status'] = 'acked';
}
$assert( 'a turn waits after the first failed connection, and only then', array_fill_keys( array( 'refused', 'connect timeout', 'HTTP 502', 'HTTP 503', 'HTTP 504', 'HTTP 530' ), 'waiting_for_agent' ) + array_fill_keys( array( 'answer timeout', 'HTTP 500', 'HTTP 429' ), 'running' ) === $waits );

$http_answer = $http_code( 530 );
$site_context = 'You are replying in WordPress: Deploy help.';
$key = $ask( 'laptop', 'run_away', '', $site_context );
$delays = array();
for ( $i = 0; $i < 8; ++$i ) {
	$scheduled = array();
	$make_due( $key );
	WpCodingAgents_Runtime_Http::deliver( 'http-laptop' );
	$next = wp_next_scheduled( 'wp_coding_agents_runtime_wake', array( 'http-laptop', 'retry_' . $wpdb->rows[ $key ]['id'] ) ) - time();
	$delays[] = abs( $next - $delay_of( $key ) ) <= 1 ? (int) round( $next / 15 ) * 15 : null;
}
$assert( 'a waiting turn is tried past five attempts, up to 5 minutes apart', array( 15, 30, 60, 120, 240, 300, 300, 300 ) === $delays && 'waiting_for_agent' === $run_status( 'run_away' ) );
$http_answer = $http_code( 500 );
$make_due( $key );
WpCodingAgents_Runtime_Http::deliver( 'http-laptop' );
$assert( 'another failure after coming back still has its five attempts', 'queued' === $wpdb->rows[ $key ]['status'] && 'running' === $run_status( 'run_away' ) );
$http_answer = $http_code( 530 );
$make_due( $key );
WpCodingAgents_Runtime_Http::deliver( 'http-laptop' );
$say( 'ctx-run_away', 'news-1', 'Others went on', 'second-agent' );
$say( 'ctx-run_away', 'news-2', 'My other answer', 'laptop' );
$say( 'ctx-run_away', 'news-3', 'Still there?' );
$http_answer = $http_code( 200 );
$make_due( $key );
WpCodingAgents_Runtime_Http::deliver( 'http-laptop' );
$assert( 'when the runtime is back the agent answers its own message, knowing what others wrote since', 'acked' === $wpdb->rows[ $key ]['status'] && 'completed' === $run_status( 'run_away' ) && 'Here I am' === end( $store->sessions['ctx-run_away']['messages'] )['content']
	&& array( 'message' => 'Question run_away', 'context' => $site_context, 'conversation_history' => array( $heard( 'Others went on', 'second-agent' ), $heard( 'Still there?' ) ) ) === end( $http_bodies ) );

$http_answer = $http_code( 530 );
$key = $ask( 'laptop', 'run_unreported', '', str_repeat( '"', 4500 ) );
WP_Agent_Chat_Run_Control::$runs['run_unreported']['refuses_waiting'] = true;
for ( $i = 0; $i < 5; ++$i ) {
	$make_due( $key );
	WpCodingAgents_Runtime_Http::deliver( 'http-laptop' );
}
$assert( 'oversized site context does not prevent delivery of the turn', array( 'message' => 'Question run_unreported' ) === end( $http_bodies ) );
$assert( 'a turn whose waiting cannot be reported still ends after five attempts', 'acked' === $wpdb->rows[ $key ]['status'] && 'failed' === $run_status( 'run_unreported' ) );

// A runtime that collects its own turns.
$scheduled = array();
$first = $ask( 'collector', 'run_first' );
$assert( 'a queued turn is looked at again after a minute', abs( wp_next_scheduled( 'wp_coding_agents_runtime_wake', array( 'collecting', 'unclaimed_' . $wpdb->rows[ $first ]['id'] ) ) - time() - 60 ) <= 1 );
$wake( $first );
$fresh = $run_status( 'run_first' );
$working = WpCodingAgents_Inbound_Events::claim( 'collecting' );
$second = $ask( 'collector', 'run_second' );
$make_due( $second, 61 );
$scheduled = array();
$wake( $second );
$assert( 'a turn does not wait while it is new, or while its runtime works on another one', array( 'running', 'running' ) === array( $fresh, $run_status( 'run_second' ) ) && false !== wp_next_scheduled( 'wp_coding_agents_runtime_wake', array( 'collecting', 'unclaimed_' . $wpdb->rows[ $second ]['id'] ) ) );
WpCodingAgents_Inbound_Events::acknowledge( $working['id'], $working['lease_token'] );
$wake( $second );
$assert( 'a turn nobody collects for a minute waits, ready to be collected', 'waiting_for_agent' === $run_status( 'run_second' ) && 'queued' === $wpdb->rows[ $second ]['status'] && $delay_of( $second ) <= 0 );

$ability( 'register-runtime-agent', array( 'agent_slug' => 'host-agent', 'label' => 'Host', 'runtime_id' => 'open-host' ) );
$open_turn = static fn( string $session ): mixed => $ability( 'claim-runtime-turn', array( 'runtime_id' => 'user-7-open-host', 'session_id' => $session ) );
$assert( 'a turn that waits for its agent on another runtime holds up nobody', array( 'status' => 'empty', 'open_turn' => null ) === $open_turn( 'ctx-run_second' ) );
$elsewhere = $ask( 'collector', 'run_elsewhere' );
$make_due( $elsewhere, 61 );
$assert( 'another runtime\'s old turn is queued, never stalled: only its own runtime can take it over', array( 'state' => 'queued', 'request_id' => null ) === $open_turn( 'ctx-run_elsewhere' )['open_turn'] );
$wpdb->rows[ $elsewhere ]['status'] = 'acked';

WP_Agent_Chat_Run_Control::$runs['run_busy'] = array( 'run_id' => 'run_busy', 'session_id' => 'ctx-run_second', 'status' => 'running', 'metadata' => array() );
$third = $ask( 'collector', 'run_third' );
$claim = WpCodingAgents_Inbound_Events::claim( 'collecting' );
$assert( 'a turn whose conversation is busy stays queued and the next one is claimed', 'run_third' === $claim['event']['attributes']['run_id'] && 'waiting_for_agent' === $run_status( 'run_second' ) && 'queued' === $wpdb->rows[ $second ]['status'] && $delay_of( $second ) > 0 );
class WP_CLI { public static function success( string $message ): void {} public static function halt( int $code ): void { throw new RuntimeException( (string) $code ); } }
WpCodingAgents_Inbound_Events::cli( array( 'retry', (string) $claim['id'] ), array( 'lease-token' => $claim['lease_token'], 'delay' => '30' ) );
$assert( 'a turn the runtime puts back waits', 'waiting_for_agent' === $run_status( 'run_third' ) && 'queued' === $wpdb->rows[ $third ]['status'] && abs( $delay_of( $third ) - 30 ) <= 1 );

WP_Agent_Chat_Run_Control::$runs['run_busy']['status'] = 'completed';
WP_Agent_Chat_Run_Control::$runs['run_third']['status'] = 'cancelled';
for ( $i = 0; $i < 9; ++$i ) { $say( 'ctx-run_second', 'long-' . $i, $i . str_repeat( 'x', 1500 ) ); }
$make_due( $second );
$make_due( $third );
$claim = WpCodingAgents_Inbound_Events::claim( 'collecting' );
$news = $claim['event']['conversation_history'];
$assert( 'a claimed waiting turn is running again, in the usual claim shape and size, with the newest messages', 'running' === $run_status( 'run_second' ) && 'Question run_second' === $claim['event']['message']
	&& array( 'id', 'lease_token', 'attempts', 'event' ) === array_keys( $claim ) && ! array_diff( array_keys( $claim['event'] ), array( 'source', 'external_id', 'type', 'conversation_id', 'runtime_id', 'message', 'attributes', 'conversation_history', 'conversation_history_omitted' ) )
	&& strlen( wp_json_encode( $claim['event'] ) ) <= 8192 && 9 - count( $news ) === ( $claim['event']['conversation_history_omitted'] ?? null ) && '8' === end( $news )['content'][0] );
$fourth = $ask( 'collector', 'run_fourth' );
$claim = WpCodingAgents_Inbound_Events::claim( 'collecting' );
$assert( 'a waiting turn whose run has ended is dropped and the next one is claimed', 'acked' === $wpdb->rows[ $third ]['status'] && 'run_fourth' === $claim['event']['attributes']['run_id'] );

exit( $failures ? 1 : 0 );
}
