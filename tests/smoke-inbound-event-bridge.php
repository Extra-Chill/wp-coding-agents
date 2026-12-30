<?php
declare( strict_types=1 );
define( 'ABSPATH', __DIR__ . '/' );
define( 'ARRAY_A', 'ARRAY_A' );
class WP_Error { public function __construct( public string $code = '', public string $message = '', public mixed $data = null ) {} }
function is_wp_error( mixed $value ): bool { return $value instanceof WP_Error; }
function wp_json_encode( mixed $value ): string|false { return json_encode( $value ); }
function current_time( string $type, bool $gmt = false ): string { return gmdate( 'Y-m-d H:i:s' ); }
function wp_generate_uuid4(): string { static $n = 0; return 'lease-' . ++$n; }
function rest_ensure_response( mixed $value ): mixed { return $value; }
$options = array(); $filters = array(); $actions = array(); $db_delta_calls = 0; $scheduled = array(); $schedule_calls = array(); $schedule_row_counts = array(); $schedule_fail = false; $spawn_calls = 0;
function get_option( string $key, mixed $default = false ): mixed { global $options; return $options[ $key ] ?? $default; }
function update_option( string $key, mixed $value, mixed $autoload = null ): bool { global $options; $options[ $key ] = $value; return true; }
function dbDelta( string $sql ): void { global $db_delta_calls, $wpdb; ++$db_delta_calls; if ( str_contains( $sql, 'UNIQUE KEY session_runtime (session_id,runtime_id)' ) ) { $wpdb->binding_indexes['session_runtime'] = array( 'session_id', 'runtime_id' ); } }
function add_action( string $hook, callable $callback, int $priority = 10, int $accepted = 1 ): void {}
function do_action( string $hook, mixed ...$args ): void { global $actions; $actions[] = array( $hook, $args ); }
function add_filter( string $hook, callable $callback, int $priority = 10, int $accepted = 1 ): void { global $filters; $filters[ $hook ][] = $callback; }
function apply_filters( string $hook, mixed $value, mixed ...$args ): mixed { global $filters; foreach ( $filters[ $hook ] ?? array() as $callback ) $value = $callback( $value, ...$args ); return $value; }
function wp_next_scheduled( string $hook, array $args = array() ): int|false { global $scheduled; foreach ( $scheduled as $event ) if ( $event['hook'] === $hook && $event['args'] === $args ) return $event['timestamp']; return false; }
function wp_schedule_single_event( int $timestamp, string $hook, array $args = array(), bool $wp_error = false ): bool|WP_Error { global $scheduled, $schedule_calls, $schedule_row_counts, $schedule_fail, $wpdb; $schedule_calls[] = array( $hook, $args ); $schedule_row_counts[] = count( $wpdb->rows ); if ( $schedule_fail ) return new WP_Error( 'schedule_failed' ); $scheduled[] = compact( 'timestamp', 'hook', 'args' ); return true; }
$http_calls = array(); $http_responses = array();
function wp_parse_url( string $url, int $component ): mixed { return parse_url( $url, $component ); }
function wp_remote_post( string $url, array $args ): array|WP_Error { global $http_calls, $http_responses; $http_calls[] = array( $url, $args ); $preempt = apply_filters( 'pre_http_request', false, $args, $url ); if ( false !== $preempt ) { return $preempt; } foreach ( $http_responses as $prefix => $queue ) if ( str_starts_with( $url, $prefix ) ) return array_shift( $http_responses[ $prefix ] ) ?? array( 'code' => 200, 'body' => '{"ok":true}' ); return array( 'code' => 200, 'body' => '{"ok":true}' ); }
function wp_remote_retrieve_response_code( array $response ): int { return $response['code']; }
function wp_remote_retrieve_body( array $response ): string { return $response['body']; }
function spawn_cron( int $timestamp = 0 ): bool { global $spawn_calls; ++$spawn_calls; return true; }
class WP_REST_Request implements ArrayAccess {
	public function __construct( private array $params, private array $headers, private string $body ) {}
	public function get_header( string $name ): string { return $this->headers[ strtolower( $name ) ] ?? ''; }
	public function get_body(): string { return $this->body; }
	public function offsetExists( mixed $offset ): bool { return isset( $this->params[ $offset ] ); }
	public function offsetGet( mixed $offset ): mixed { return $this->params[ $offset ] ?? null; }
	public function offsetSet( mixed $offset, mixed $value ): void {} public function offsetUnset( mixed $offset ): void {}
}

class FakeDb {
	public string $prefix = 'wp_'; public int $insert_id = 0; public array $rows = array();
	public ?string $old_binding_column = 'runtime_conversation_id';
	public array $binding_indexes = array( 'session' => array( 'session_id' ) );
	public function esc_like( string $value ): string { return addcslashes( $value, '_%\\' ); }
	public function prepare( string $query, ...$args ): string { return json_encode( array( $query, $args ) ); }
	private function args( string $prepared ): array { return json_decode( $prepared, true )[1]; }
	public function query( string $prepared ): int|false {
		[$sql, $a] = json_decode( $prepared, true );
		if ( 'ALTER TABLE %i DROP INDEX %i' === $sql && isset( $this->binding_indexes['session_runtime'], $this->binding_indexes[ $a[1] ] ) ) { unset( $this->binding_indexes[ $a[1] ] ); return 0; }
		if ( 'ALTER TABLE %i DROP COLUMN %i' === $sql && $a[1] === $this->old_binding_column ) { $this->old_binding_column = null; return 0; }
		if ( str_starts_with( $sql, 'INSERT IGNORE' ) ) { foreach ( $this->rows as $r ) { if ( $r['source'] === $a[0] && $r['external_id'] === $a[1] ) return 0; } $this->insert_id = count( $this->rows ) + 1; $this->rows[] = array( 'id' => $this->insert_id, 'source' => $a[0], 'external_id' => $a[1], 'runtime_id' => $a[2], 'envelope' => $a[3], 'status' => 'queued', 'attempts' => 0, 'available_at' => $a[4], 'lease_token' => null, 'lease_expires_at' => null ); return 1; }
		if ( str_contains( $sql, 'SET runtime_id = %s' ) ) { foreach ( $this->rows as &$r ) if ( $r['id'] === (int) $a[1] && '' === $r['runtime_id'] ) { $r['runtime_id'] = $a[0]; return 1; } return 0; }
		if ( str_contains( $sql, "SET status = 'queued', lease_token = NULL, lease_expires_at = NULL, updated_at") && str_contains( $sql, "lease_expires_at <") ) { foreach ( $this->rows as &$r ) if ( $r['status'] === 'leased' && $r['lease_expires_at'] < $a[1] ) { $r['status'] = 'queued'; $r['lease_token'] = null; $r['lease_expires_at'] = null; } return 1; }
		if ( str_contains( $sql, "SET status = 'leased'" ) ) { preg_match( '/\["runtime_id = %s",\["([^"]+)"\]\]/', $sql, $owner ); foreach ( $this->rows as &$r ) if ( $r['id'] === (int) $a[3] && $r['status'] === 'queued' && ( empty( $owner[1] ) || $r['runtime_id'] === $owner[1] ) ) { $r['status'] = 'leased'; $r['lease_token'] = $a[0]; $r['lease_expires_at'] = $a[1]; ++$r['attempts']; return 1; } return 0; }
		if ( str_contains( $sql, "SET status = 'acked'" ) ) { foreach ( $this->rows as &$r ) if ( $r['id'] === (int) $a[1] && $r['status'] === 'leased' && $r['lease_token'] === $a[2] ) { $r['status'] = 'acked'; return 1; } return 0; }
		if ( str_contains( $sql, "SET status = 'queued', lease_token = NULL, lease_expires_at = NULL, available_at") ) { foreach ( $this->rows as &$r ) if ( $r['id'] === (int) $a[2] && $r['status'] === 'leased' && $r['lease_token'] === $a[3] ) { $r['status'] = 'queued'; $r['lease_token'] = null; $r['available_at'] = $a[0]; return 1; } return 0; }
		return 0;
	}
	public function get_var( string $prepared ): mixed { [$sql, $a] = json_decode( $prepared, true ); if ( str_starts_with( $sql, 'SHOW TABLES LIKE' ) ) return $a[0]; if ( str_starts_with( $sql, 'SHOW COLUMNS' ) ) return 'drain\\_user\\_id' === $a[1] ? 'drain_user_id' : $this->old_binding_column; foreach ( $this->rows as $r ) if ( $r['source'] === $a[0] && $r['external_id'] === $a[1] ) return $r['id']; return null; }
	public function get_row( string $prepared, mixed $format ): ?array { [$sql, $a] = json_decode( $prepared, true ); if ( str_contains( $sql, "WHERE") && str_contains( $sql, "status = 'queued'") ) { preg_match( '/\["runtime_id = %s",\["([^"]+)"\]\]/', $sql, $owner ); foreach ( $this->rows as $r ) if ( $r['status'] === 'queued' && $r['available_at'] <= $a[0] && '' !== $r['runtime_id'] && ( empty( $owner[1] ) || $r['runtime_id'] === $owner[1] ) ) return array( 'id' => $r['id'] ); } foreach ( $this->rows as $r ) if ( $r['id'] === (int) $a[0] && $r['lease_token'] === $a[1] ) return array( 'id' => $r['id'], 'envelope' => $r['envelope'], 'attempts' => $r['attempts'] ); return null; }
	public function get_results( string $sql, mixed $format ): array {
		if ( str_contains( $sql, 'SHOW INDEX' ) ) {
			$keys = array();
			foreach ( $this->binding_indexes as $key => $columns ) {
				foreach ( $columns as $position => $column ) { $keys[] = array( 'Key_name' => $key, 'Non_unique' => '0', 'Seq_in_index' => (string) ( $position + 1 ), 'Column_name' => $column ); }
			}
			return $keys;
		}
		if ( str_contains( $sql, 'wp_coding_agents_runtime_agents' ) ) { return array(); }
		return array_values( array_filter( $this->rows, static fn( $row ) => '' === $row['runtime_id'] ) );
	}
}
$wpdb = new FakeDb();
require __DIR__ . '/../carried-plugins/wp-coding-agents-integration/src/RuntimeBridge.php';
$failures = array(); $assert = static function( string $name, bool $ok ) use ( &$failures ): void { echo ($ok ? 'PASS' : 'FAIL') . ": $name\n"; if ( ! $ok ) $failures[] = $name; };
$event = array( 'source' => 'signed-source', 'external_id' => 'event-1', 'type' => 'message', 'conversation_id' => 'conversation-1', 'runtime_id' => 'runtime-opaque-1', 'message' => 'hello', 'attributes' => array() );
$normalized = WpCodingAgents_Inbound_Events::normalize( $event );
$assert( 'normalizes the minimal envelope', is_array( $normalized ) && $normalized === $event );
$with_auth = WpCodingAgents_Inbound_Events::normalize( $event + array( 'signature' => 'secret', 'authorization' => 'Bearer secret' ) );
$assert( 'normalization drops adapter authentication material', is_array( $with_auth ) && ! array_key_exists( 'signature', $with_auth ) && ! array_key_exists( 'authorization', $with_auth ) );
$attributes = WpCodingAgents_Inbound_Events::normalize( array_merge( $event, array( 'attributes' => array( 'provider_id' => 'verified', 'signature' => 'secret' ) ) ) );
$assert( 'attributes are bounded scalar strings and drop authentication material', is_array( $attributes ) && array( 'provider_id' => 'verified' ) === $attributes['attributes'] && is_wp_error( WpCodingAgents_Inbound_Events::normalize( array_merge( $event, array( 'attributes' => array( 'Bad-Key' => 'value' ) ) ) ) ) );
$assert( 'runtime ID is required and bounded', is_wp_error( WpCodingAgents_Inbound_Events::normalize( array_diff_key( $event, array( 'runtime_id' => true ) ) ) ) && is_wp_error( WpCodingAgents_Inbound_Events::normalize( array_merge( $event, array( 'runtime_id' => str_repeat( 'x', 192 ) ) ) ) ) );
$first = WpCodingAgents_Inbound_Events::enqueue( $event ); $second = WpCodingAgents_Inbound_Events::enqueue( $event );
$assert( 'durably deduplicates source and external ID', $first['new'] && ! $second['new'] && $first['id'] === $second['id'] );
$assert( 'queue record excludes adapter-only authentication material', ! str_contains( $wpdb->rows[0]['envelope'], 'signature' ) );
$claim = WpCodingAgents_Inbound_Events::claim();
$assert( 'claims an available event with a lease token', is_array( $claim ) && $claim['event'] === $event && '' !== $claim['lease_token'] );
$assert( 'second claimant cannot take an active lease', null === WpCodingAgents_Inbound_Events::claim() );
$assert( 'wrong lease token cannot acknowledge', ! WpCodingAgents_Inbound_Events::acknowledge( $claim['id'], 'wrong' ) );
$assert( 'lease owner can retry', WpCodingAgents_Inbound_Events::retry( $claim['id'], $claim['lease_token'] ) );
$retry = WpCodingAgents_Inbound_Events::claim();
$assert( 'retried event is claimable again', is_array( $retry ) && 2 === $wpdb->rows[0]['attempts'] );
$wpdb->rows[0]['lease_expires_at'] = '2000-01-01 00:00:00';
$recovered = WpCodingAgents_Inbound_Events::claim();
$assert( 'stale lease is recovered before a new claim', is_array( $recovered ) && 3 === $wpdb->rows[0]['attempts'] );
$assert( 'lease owner can acknowledge exactly once', WpCodingAgents_Inbound_Events::acknowledge( $recovered['id'], $recovered['lease_token'] ) && ! WpCodingAgents_Inbound_Events::acknowledge( $recovered['id'], $recovered['lease_token'] ) );
WpCodingAgents_Inbound_Events::install(); WpCodingAgents_Inbound_Events::install();
$assert( 'schema upgrade drops the old binding ID and is version-gated', null === $wpdb->old_binding_column && 3 === $db_delta_calls );
$assert( 'schema upgrade replaces session-only uniqueness with a composite unique key', array( 'session_runtime' => array( 'session_id', 'runtime_id' ) ) === $wpdb->binding_indexes );

add_filter( 'wp_coding_agents_inbound_event_adapter_config', static function( array $config, string $adapter ): array { $config['slack'] = array( 'signing_secret' => 'test-signing-secret', 'runtime_id' => 'opaque-runtime-id', 'allowed_team_ids' => array( 'T123' ), 'allowed_channel_ids' => array( 'C123' ) ); return $config; } );
$payload = json_encode( array( 'type' => 'event_callback', 'team_id' => 'T123', 'event_id' => 'slack-event-1', 'event' => array( 'type' => 'message', 'user' => 'U123', 'channel' => 'C123', 'ts' => '1710000000.000001', 'text' => 'signed hello' ) ) );
$timestamp = (string) time(); $signature = 'v0=' . hash_hmac( 'sha256', 'v0:' . $timestamp . ':' . $payload, 'test-signing-secret' );
$request = new WP_REST_Request( array( 'adapter' => 'slack' ), array( 'x-slack-request-timestamp' => $timestamp, 'x-slack-signature' => $signature ), $payload );
$response = WpCodingAgents_Inbound_Events::ingress( $request );
$assert( 'signed Slack event is acknowledged after durable queue insertion', is_array( $response ) && true === $response['accepted'] && 2 === count( $wpdb->rows ) );
$assert( 'queue is durable before runtime wake scheduling', array( 2 ) === $schedule_row_counts && 1 === count( $schedule_calls ) );
$assert( 'ingress does not synchronously execute the runtime action', 1 === count( $actions ) && 'wp_coding_agents_inbound_event_queued' === $actions[0][0] && 1 === $spawn_calls );
$duplicate = WpCodingAgents_Inbound_Events::ingress( $request );
$assert( 'duplicate coalesces the pending runtime wake', is_array( $duplicate ) && true === $duplicate['duplicate'] && 1 === count( $schedule_calls ) && 1 === count( $actions ) );
$scheduled = array(); $schedule_fail = true;
$repair_payload = json_encode( array( 'type' => 'event_callback', 'team_id' => 'T123', 'event_id' => 'slack-event-repair', 'event' => array( 'type' => 'message', 'user' => 'U123', 'channel' => 'C123', 'ts' => '1710000001.000001', 'text' => 'repair wake' ) ) ); $repair_signature = 'v0=' . hash_hmac( 'sha256', 'v0:' . $timestamp . ':' . $repair_payload, 'test-signing-secret' ); $repair_request = new WP_REST_Request( array( 'adapter' => 'slack' ), array( 'x-slack-request-timestamp' => $timestamp, 'x-slack-signature' => $repair_signature ), $repair_payload );
$failed_wake = WpCodingAgents_Inbound_Events::ingress( $repair_request );
$assert( 'failed scheduling returns retryable error after durable queueing', is_wp_error( $failed_wake ) && 3 === count( $wpdb->rows ) && 2 === count( $schedule_calls ) );
$schedule_fail = false; $repaired_wake = WpCodingAgents_Inbound_Events::ingress( $repair_request );
$assert( 'duplicate repairs a missing pending runtime wake', is_array( $repaired_wake ) && true === $repaired_wake['duplicate'] && 3 === count( $schedule_calls ) && 1 === count( $scheduled ) );
WpCodingAgents_Inbound_Events::wake_runtime( 'opaque-runtime-id', 'inbound_event' );
$assert( 'runtime action executes only from the cron callback', 3 === count( $actions ) && 'wp_coding_agents_runtime_requested' === $actions[2][0] && array( 'opaque-runtime-id', 'inbound_event' ) === $actions[2][1] );
$assert( 'Slack queue envelope excludes request credentials and raw payload', ! str_contains( $wpdb->rows[1]['envelope'], 'test-signing-secret' ) && ! str_contains( $wpdb->rows[1]['envelope'], $signature ) && ! str_contains( $wpdb->rows[1]['envelope'], 'event_callback' ) );
$url_body = json_encode( array( 'type' => 'url_verification', 'challenge' => 'challenge-value' ) ); $url_signature = 'v0=' . hash_hmac( 'sha256', 'v0:' . $timestamp . ':' . $url_body, 'test-signing-secret' );
$url_response = WpCodingAgents_Inbound_Events::ingress( new WP_REST_Request( array( 'adapter' => 'slack' ), array( 'x-slack-request-timestamp' => $timestamp, 'x-slack-signature' => $url_signature ), $url_body ) );
$assert( 'Slack URL verification returns immediately without queueing', array( 'challenge' => 'challenge-value' ) === $url_response && 3 === count( $wpdb->rows ) );
$bad_signature = WpCodingAgents_Inbound_Events::ingress( new WP_REST_Request( array( 'adapter' => 'slack' ), array( 'x-slack-request-timestamp' => $timestamp, 'x-slack-signature' => 'v0=bad' ), $payload ) );
$assert( 'Slack rejects invalid signatures before queueing', is_wp_error( $bad_signature ) && 3 === count( $wpdb->rows ) );
$stale_timestamp = (string) ( time() - 301 ); $stale_signature = 'v0=' . hash_hmac( 'sha256', 'v0:' . $stale_timestamp . ':' . $payload, 'test-signing-secret' );
$stale = WpCodingAgents_Inbound_Events::ingress( new WP_REST_Request( array( 'adapter' => 'slack' ), array( 'x-slack-request-timestamp' => $stale_timestamp, 'x-slack-signature' => $stale_signature ), $payload ) );
$assert( 'Slack rejects stale timestamps before queueing', is_wp_error( $stale ) && 3 === count( $wpdb->rows ) );
$bot_payload = json_encode( array( 'type' => 'event_callback', 'team_id' => 'T123', 'event_id' => 'slack-event-bot', 'event' => array( 'type' => 'message', 'user' => 'U123', 'channel' => 'C123', 'ts' => '1710000002.000001', 'text' => 'ignore', 'bot_id' => 'B1' ) ) ); $bot_signature = 'v0=' . hash_hmac( 'sha256', 'v0:' . $timestamp . ':' . $bot_payload, 'test-signing-secret' );
$bot_response = WpCodingAgents_Inbound_Events::ingress( new WP_REST_Request( array( 'adapter' => 'slack' ), array( 'x-slack-request-timestamp' => $timestamp, 'x-slack-signature' => $bot_signature ), $bot_payload ) );
$assert( 'Slack bot events are acknowledged without queueing', is_array( $bot_response ) && true === $bot_response['accepted'] && 3 === count( $wpdb->rows ) );
$foreign_team_payload = json_encode( array( 'type' => 'event_callback', 'team_id' => 'T999', 'event_id' => 'slack-event-foreign', 'event' => array( 'type' => 'message', 'user' => 'U123', 'channel' => 'C123', 'ts' => '1710000004.000001', 'text' => 'ignore foreign team' ) ) ); $foreign_team_signature = 'v0=' . hash_hmac( 'sha256', 'v0:' . $timestamp . ':' . $foreign_team_payload, 'test-signing-secret' );
$foreign_team_response = WpCodingAgents_Inbound_Events::ingress( new WP_REST_Request( array( 'adapter' => 'slack' ), array( 'x-slack-request-timestamp' => $timestamp, 'x-slack-signature' => $foreign_team_signature ), $foreign_team_payload ) );
$assert( 'Slack events from a different team are acknowledged without queueing', is_array( $foreign_team_response ) && true === $foreign_team_response['accepted'] && 3 === count( $wpdb->rows ) );
$root = WpCodingAgents_Inbound_Events::slack( $request );
$reply_payload = json_encode( array( 'type' => 'event_callback', 'team_id' => 'T123', 'event_id' => 'slack-event-reply', 'event' => array( 'type' => 'app_mention', 'user' => 'W123', 'channel' => 'C123', 'ts' => '1710000003.000001', 'thread_ts' => '1710000000.000001', 'text' => 'thread reply' ) ) ); $reply_signature = 'v0=' . hash_hmac( 'sha256', 'v0:' . $timestamp . ':' . $reply_payload, 'test-signing-secret' );
$reply = WpCodingAgents_Inbound_Events::slack( new WP_REST_Request( array( 'adapter' => 'slack' ), array( 'x-slack-request-timestamp' => $timestamp, 'x-slack-signature' => $reply_signature ), $reply_payload ) );
$assert( 'Slack root and replies retain stable thread conversation identity', is_array( $root ) && is_array( $reply ) && 'C123:1710000000.000001' === $root['conversation_id'] && $root['conversation_id'] === $reply['conversation_id'] );
$assert( 'Slack preserves message and app mention event types', is_array( $root ) && is_array( $reply ) && 'message' === $root['type'] && 'app_mention' === $reply['type'] && 'W123' === $reply['attributes']['actor_id'] );
$assert( 'Slack envelope retains only reconstruction attributes', is_array( $root ) && array( 'team_id' => 'T123', 'channel_id' => 'C123', 'actor_id' => 'U123', 'message_ts' => '1710000000.000001', 'thread_ts' => '1710000000.000001' ) === $root['attributes'] );
$legacy = $event; $legacy['external_id'] = 'legacy-event'; $legacy['runtime_id'] = 'runtime-legacy'; $wpdb->rows[] = array( 'id' => 99, 'source' => $legacy['source'], 'external_id' => $legacy['external_id'], 'runtime_id' => '', 'envelope' => json_encode( $legacy ), 'status' => 'queued', 'attempts' => 0, 'available_at' => current_time( 'mysql', true ), 'lease_token' => null, 'lease_expires_at' => null ); $wpdb->rows[] = array( 'id' => 100, 'source' => 'legacy', 'external_id' => 'invalid-legacy', 'runtime_id' => '', 'envelope' => '{}', 'status' => 'queued', 'attempts' => 0, 'available_at' => current_time( 'mysql', true ), 'lease_token' => null, 'lease_expires_at' => null ); $options['wp_coding_agents_inbound_events_schema'] = 1; WpCodingAgents_Inbound_Events::install();
$assert( 'v1 migration backfills valid envelope owners and leaves invalid rows fail-closed', 4 <= $db_delta_calls && 'runtime-legacy' === $wpdb->rows[ count( $wpdb->rows ) - 2 ]['runtime_id'] && '' === $wpdb->rows[ count( $wpdb->rows ) - 1 ]['runtime_id'] );
$runtime_a = array_merge( $event, array( 'external_id' => 'runtime-a-event', 'runtime_id' => 'runtime-a' ) ); $runtime_b = array_merge( $event, array( 'external_id' => 'runtime-b-event', 'runtime_id' => 'runtime-b' ) ); WpCodingAgents_Inbound_Events::enqueue( $runtime_a ); WpCodingAgents_Inbound_Events::enqueue( $runtime_b ); $claimed_a = WpCodingAgents_Inbound_Events::claim( 'runtime-a' ); $claimed_b = WpCodingAgents_Inbound_Events::claim( 'runtime-b' );
$assert( 'runtime-filtered claims cannot cross-claim queued rows', is_array( $claimed_a ) && is_array( $claimed_b ) && 'runtime-a' === $claimed_a['event']['runtime_id'] && 'runtime-b' === $claimed_b['event']['runtime_id'] );

// Adapter config option: an HTTP runtime configured only through the option is delivered to.
$options['wp_coding_agents_inbound_event_adapter_config'] = array( 'runtime-http' => array( 'runtimes' => array( 'option-runtime' => array( 'turn_url' => 'https://option-runtime.example/turn', 'bearer_token' => 'option-bearer' ) ) ), 'probe' => 'not-an-array' );
$http_calls = array(); WpCodingAgents_Inbound_Events::enqueue( array_merge( $event, array( 'external_id' => 'option-http', 'runtime_id' => 'option-runtime' ) ) ); WpCodingAgents_Runtime_Http::deliver( 'option-runtime', 'inbound_event' );
$assert( 'adapter config option configures an HTTP runtime without a filter', 'https://option-runtime.example/turn' === ( $http_calls[0][0] ?? null ) && 'Bearer option-bearer' === $http_calls[0][1]['headers']['Authorization'] && 'acked' === end( $wpdb->rows )['status'] && array() === WpCodingAgents_Inbound_Events::adapter_config( 'probe' ) );
unset( $options['wp_coding_agents_inbound_event_adapter_config'] );

// HTTP runtime delivery: the site claims a configured runtime's events, calls its turn URL, and replies in the Slack thread.
add_filter( 'wp_coding_agents_inbound_event_adapter_config', static function( array $config ): array { $config['slack']['bot_token'] = 'xoxb-test-bot'; $config['slack']['allowed_user_ids'] = array( 'U123' ); $config['slack']['bot_user_id'] = 'UBOT'; $config['runtime-http'] = array( 'runtimes' => array( 'http-runtime' => array( 'turn_url' => 'https://runtime.example/turn', 'bearer_token' => 'runtime-bearer' ) ) ); return $config; } );
$slack_event = static function( string $id, string $type, string $user, string $text ) use ( $timestamp ): WP_REST_Request { $body = json_encode( array( 'type' => 'event_callback', 'team_id' => 'T123', 'event_id' => $id, 'event' => array( 'type' => $type, 'user' => $user, 'channel' => 'C123', 'ts' => '1710000100.000001', 'thread_ts' => '1710000050.000001', 'text' => $text ) ) ); return new WP_REST_Request( array( 'adapter' => 'slack' ), array( 'x-slack-request-timestamp' => $timestamp, 'x-slack-signature' => 'v0=' . hash_hmac( 'sha256', 'v0:' . $timestamp . ':' . $body, 'test-signing-secret' ) ), $body ); };
$rows_before = count( $wpdb->rows );
WpCodingAgents_Inbound_Events::ingress( $slack_event( 'gate-stranger', 'app_mention', 'U999', '<@UBOT> hi' ) );
WpCodingAgents_Inbound_Events::ingress( $slack_event( 'gate-message-copy', 'message', 'U123', '<@UBOT> hi' ) );
$assert( 'Slack drops disallowed users and the message copy of a bot mention', $rows_before === count( $wpdb->rows ) );
$cases = array(
	'2xx reply is posted to the thread and acked' => array( array( array( 'code' => 200, 'body' => '{"status":"running","reply":{"text":"done"}}' ) ), 'acked', 'done' ),
	'503 is retried with backoff' => array( array( array( 'code' => 503, 'body' => '{}' ) ), 'queued', null ),
	'403 is not retried and posts a failure note' => array( array( array( 'code' => 403, 'body' => '{}' ) ), 'acked', 'The agent runtime did not answer (HTTP 403). Please try again.' ),
);
foreach ( $cases as $name => [ $responses, $status, $posted ] ) {
	foreach ( $wpdb->rows as &$row ) { if ( 'http-runtime' !== $row['runtime_id'] && 'queued' === $row['status'] ) { $row['status'] = 'acked'; } } unset( $row );
	$wpdb->rows = array_values( array_filter( $wpdb->rows, static fn( $r ) => 'http-runtime' !== $r['runtime_id'] ) );
	$http_calls = array(); $http_responses = array( 'https://runtime.example' => $responses ); $scheduled = array();
	WpCodingAgents_Inbound_Events::submit( array( 'source' => 'slack', 'external_id' => 'http-' . md5( $name ), 'type' => 'app_mention', 'conversation_id' => 'C123:1710000050.000001', 'runtime_id' => 'http-runtime', 'message' => '<@UBOT> do the thing', 'attributes' => array( 'channel_id' => 'C123', 'thread_ts' => '1710000050.000001' ) ) );
	WpCodingAgents_Runtime_Http::deliver( 'http-runtime', 'inbound_event' );
	$row = end( $wpdb->rows ); $turn = $http_calls[0] ?? null; $post = $http_calls[1] ?? null;
	$ok = $status === $row['status'] && is_array( $turn ) && 'https://runtime.example/turn' === $turn[0] && 'Bearer runtime-bearer' === $turn[1]['headers']['Authorization'] && '{"message":"do the thing"}' === $turn[1]['body'] && ! str_contains( $row['envelope'], 'runtime-bearer' ) && ! str_contains( $row['envelope'], 'xoxb' );
	$ok = $ok && ( null === $posted ? 1 === count( $http_calls ) && 1 === count( array_filter( $scheduled, static fn( $e ) => array( 'http-runtime', 'retry' ) === $e['args'] && $e['timestamp'] > time() ) ) : 'https://slack.com/api/chat.postMessage' === $post[0] && 'Bearer xoxb-test-bot' === $post[1]['headers']['Authorization'] && array( 'channel' => 'C123', 'thread_ts' => '1710000050.000001', 'text' => $posted ) === json_decode( $post[1]['body'], true ) );
	$assert( "HTTP runtime: $name", $ok );
}
$http_calls = array(); WpCodingAgents_Inbound_Events::enqueue( array_merge( $event, array( 'external_id' => 'unconfigured-http', 'runtime_id' => 'runtime-unconfigured' ) ) ); WpCodingAgents_Runtime_Http::deliver( 'runtime-unconfigured', 'inbound_event' );
$assert( 'HTTP runtime: unconfigured runtimes stay queued for their own consumer', array() === $http_calls && 'queued' === end( $wpdb->rows )['status'] );

// Dispatch transport: the public filter claims only the runtime channel and queues configured recipients.
add_filter( 'wp_coding_agents_inbound_event_adapter_config', static function( array $config ): array { $config['runtime-chat'] = array( 'agents' => array( 'chat-agent' => 'chat-runtime' ) ); return $config; } );
$dispatch = static function( array $input ): mixed { $handler = apply_filters( 'wp_agent_dispatch_message_handler', null, $input ); return is_callable( $handler ) ? $handler( $input ) : 'unclaimed'; };
$dispatch_cases = array(
	'configured HTTP recipient is queued and sent' => array( array( 'connector' => 'wp-coding-agents-runtime', 'recipient' => 'http-runtime', 'message' => 'dispatched', 'metadata' => array( 'idempotency_key' => 'dispatch-key-1' ) ), static fn( $r ) => is_array( $r ) && true === $r['sent'] && 'wp-coding-agents-runtime' === ( $r['connector'] ?? null ) && ! array_key_exists( 'channel', $r ) && 'http-runtime' === $r['recipient'] && $r['metadata']['event_id'] > 0 && false === $r['metadata']['duplicate'] && 'dispatch' === json_decode( end( $wpdb->rows )['envelope'], true )['conversation_id'] ),
	'idempotency_key resubmit is a duplicate' => array( array( 'connector' => 'wp-coding-agents-runtime', 'recipient' => 'http-runtime', 'message' => 'dispatched', 'metadata' => array( 'idempotency_key' => 'dispatch-key-1' ) ), static fn( $r ) => is_array( $r ) && true === $r['sent'] && true === $r['metadata']['duplicate'] ),
	'configured chat runtime recipient is queued' => array( array( 'connector' => 'wp-coding-agents-runtime', 'recipient' => 'chat-runtime', 'message' => 'hi', 'conversation_id' => 'conv-9' ), static fn( $r ) => is_array( $r ) && true === $r['sent'] && false === $r['metadata']['duplicate'] && 'conv-9' === json_decode( end( $wpdb->rows )['envelope'], true )['conversation_id'] ),
	'unconfigured recipient is rejected' => array( array( 'connector' => 'wp-coding-agents-runtime', 'recipient' => 'runtime-unknown', 'message' => 'hi' ), static fn( $r ) => is_wp_error( $r ) ),
	'another connector is not claimed' => array( array( 'connector' => 'other-connector', 'recipient' => 'http-runtime', 'message' => 'hi' ), static fn( $r ) => 'unclaimed' === $r ),
);
foreach ( $dispatch_cases as $name => [ $input, $check ] ) { $assert( "Dispatch: $name", $check( $dispatch( $input ) ) ); }

// Unfinished A2A tasks without a task ID can't be asked about: send them again on the same lease budget.
$options['wp_coding_agents_inbound_event_adapter_config']['runtime-a2a']['runtimes']['a2a-long'] = array(
	'endpoint' => 'https://remote.example/a2a',
	'auth' => array( 'username' => 'remote-user', 'application_password' => 'app password' ),
	'timeout' => 999,
);
$tasks = array_map( static fn( string $state ): array => array( 'status' => array( 'state' => $state, 'message' => array( 'parts' => array( array( 'text' => 'status text' ) ) ) ) ), array( 'TASK_STATE_SUBMITTED', 'TASK_STATE_WORKING', 'TASK_STATE_COMPLETED', 'TASK_STATE_INPUT_REQUIRED', 'TASK_STATE_REJECTED' ) );
add_filter( 'pre_http_request', static function( mixed $preempt, array $args, string $url ) use ( &$tasks ): mixed {
	if ( 'https://remote.example/a2a' !== $url ) { return $preempt; }
	$request = json_decode( $args['body'], true );
	return array( 'code' => 200, 'body' => wp_json_encode( array( 'jsonrpc' => '2.0', 'id' => $request['id'], 'result' => array( 'task' => array_shift( $tasks ) ) ) ) );
}, 10, 3 );
$http_calls = array();
WpCodingAgents_Inbound_Events::submit( array_merge( $event, array(
	'source' => 'agents-chat', 'external_id' => 'turn-long', 'type' => 'chat_message', 'runtime_id' => 'a2a-long',
	'attributes' => array( 'run_id' => 'long', 'claim_token' => 'local-only' ),
) ) );
foreach ( array( 1, 2 ) as $attempt ) {
	$key = array_key_last( $wpdb->rows );
	$wpdb->rows[ $key ]['available_at'] = current_time( 'mysql', true );
	WpCodingAgents_Runtime_Http::deliver( 'a2a-long' );
	$assert( 'A2A unfinished task releases its lease and backs off without posting a reply', 'queued' === $wpdb->rows[ $key ]['status'] && $attempt === $wpdb->rows[ $key ]['attempts'] && $wpdb->rows[ $key ]['available_at'] > current_time( 'mysql', true ) && false !== wp_next_scheduled( 'wp_coding_agents_runtime_wake', array( 'a2a-long', 'retry' ) ) && 'wp_coding_agents_inbound_event_queued' === end( $actions )[0] );
}
$assert( 'A2A retries keep the same turn ID, cap the timeout, and use application passwords only in the header', 2 === count( $http_calls ) && $http_calls[0][1]['body'] === $http_calls[1][1]['body'] && WpCodingAgents_Inbound_Events::lease_seconds() - 30 === $http_calls[0][1]['timeout'] && 'Basic ' . base64_encode( 'remote-user:apppassword' ) === $http_calls[0][1]['headers']['Authorization'] && ! str_contains( $wpdb->rows[ $key ]['envelope'], 'app password' ) && ! str_contains( $http_calls[0][1]['body'], 'local-only' ) );

$a2a = WpCodingAgents_Runtime_A2a::runtime( 'a2a-long' );
foreach ( array( 'completed task without artifacts' => 'completed', 'agent question' => 'completed', 'rejected task' => 'failed' ) as $name => $status ) {
	$assert( "A2A $name ends the turn as $status with the status text", array( 'text' => 'status text', 'status' => $status, 'retry' => false ) === WpCodingAgents_Runtime_A2a::send( $a2a, json_decode( $wpdb->rows[ $key ]['envelope'], true ) ) );
}
$saved_http_filters = $filters['pre_http_request'];
$filters['pre_http_request'] = array( static fn( mixed $preempt, array $args ): array => array( 'code' => 200, 'body' => wp_json_encode( array( 'jsonrpc' => '2.0', 'id' => json_decode( $args['body'], true )['id'], 'error' => array( 'code' => -32001, 'message' => 'Task not found' ) ) ) ) );
$http_calls = array();
$gone = WpCodingAgents_Runtime_A2a::send( $a2a, json_decode( $wpdb->rows[ $key ]['envelope'], true ), 'gone-task' );
$assert( 'A2A task the agent no longer knows ends the turn as failed after one GetTask', 'failed' === $gone['status'] && false === $gone['retry'] && ! isset( $gone['task_id'] ) && array( 'GetTask' ) === array_map( static fn( array $call ): string => json_decode( $call[1]['body'], true )['method'], $http_calls ) );
$filters['pre_http_request'] = $saved_http_filters;
$allowed = array_filter( array( 'http://localhost:9000/a2a', 'http://127.0.0.1/a2a', 'http://[::1]:9000/a2a', 'http://remote.example/a2a', 'http://localhost.example/a2a', 'http://localhost@remote.example/a2a', 'ftp://localhost/a2a' ), static function( string $endpoint ) use ( &$options ): bool {
	$options['wp_coding_agents_inbound_event_adapter_config']['runtime-a2a']['runtimes']['a2a-local'] = array( 'endpoint' => $endpoint, 'auth' => array( 'bearer_token' => 'local' ) );
	return null !== WpCodingAgents_Runtime_A2a::runtime( 'a2a-local' );
} );
$assert( 'A2A allows http:// only for an agent on the same computer', array( 0, 1, 2 ) === array_keys( $allowed ) );

// This test has no Agents API that knows `waiting_for_agent` (#1118): a runtime that is away uses up five attempts, as before.
$http_responses = array( 'https://runtime.example' => array_fill( 0, 5, array( 'code' => 530, 'body' => '' ) ) );
$scheduled = array();
WpCodingAgents_Inbound_Events::submit( array_merge( $event, array( 'source' => 'agents-chat', 'external_id' => 'turn-away', 'type' => 'chat_message', 'runtime_id' => 'http-runtime', 'attributes' => array( 'run_id' => 'away', 'claim_token' => 'local-only' ) ) ) );
$key = array_key_last( $wpdb->rows );
$envelope = $wpdb->rows[ $key ]['envelope'];
$tries = array();
for ( $i = 0; $i < 5; ++$i ) {
	$wpdb->rows[ $key ]['available_at'] = current_time( 'mysql', true );
	WpCodingAgents_Runtime_Http::deliver( 'http-runtime' );
	$tries[] = $wpdb->rows[ $key ]['status'];
}
$assert( 'without the waiting status a turn fails after five attempts', array( 'queued', 'queued', 'queued', 'queued', 'acked' ) === $tries && $envelope === $wpdb->rows[ $key ]['envelope'] && array( 'inbound_event', 'retry' ) === array_column( array_column( $scheduled, 'args' ), 1 ) );

// The constant replaces the option per adapter (defined last so earlier cases stay constant-free).
$options['wp_coding_agents_inbound_event_adapter_config'] = array( 'probe' => array( 'from' => 'option' ), 'probe-option' => array( 'from' => 'option' ) );
define( 'WP_CODING_AGENTS_INBOUND_EVENT_ADAPTER_CONFIG', array( 'probe' => array( 'from' => 'constant' ) ) );
$assert( 'adapter config constant overrides the option per adapter', array( 'from' => 'constant' ) === WpCodingAgents_Inbound_Events::adapter_config( 'probe' ) && array( 'from' => 'option' ) === WpCodingAgents_Inbound_Events::adapter_config( 'probe-option' ) );
exit( $failures ? 1 : 0 );
