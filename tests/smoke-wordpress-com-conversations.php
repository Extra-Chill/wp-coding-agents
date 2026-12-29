<?php
/** What the site does with each WordPress.com answer to a scheduled message: done, try again, or give up. */
declare( strict_types=1 );

namespace Automattic\Jetpack\Connection {
	class Client { public static function wpcom_json_api_request_as_user( ...$args ): array { $GLOBALS['token_user'] = \get_current_user_id(); return $GLOBALS['token_response']; } }
	class Manager { public function is_user_connected( int $id ): bool { return 7 === $id; } }
}

namespace WpCodingAgents\Integration {
	class HostCapabilities { public static bool $beside = false; public static function runs_beside_wordpress(): bool { return self::$beside; } }
}

namespace WpOrg\Requests {
	class Requests {
		public static array $batches = array();
		public static function request_multiple( array $requests, array $options ): array {
			self::$batches[] = $requests;
			$answer = $GLOBALS['answer'];
			return array_map( static fn(): object => $answer instanceof \WP_Error ? new \Exception( $answer->get_error_message() ) : (object) array( 'status_code' => $answer['code'], 'body' => $answer['body'] ), $requests );
		}
	}
}

namespace {
	const ABSPATH = __DIR__ . '/';
	const WPINC = 'wp-includes';
	const MINUTE_IN_SECONDS = 60;
	const DAY_IN_SECONDS = 86400;
	class WP_Error { public function __construct( private string $code = '', private string $message = '', public mixed $data = null ) {} public function get_error_data(): mixed { return $this->data; } public function get_error_code(): string { return $this->code; } public function get_error_message(): string { return $this->message; } }
	class Jetpack_Options { public static function get_option( string $name ): int { return 42; } }
	/** The queue itself is covered by smoke-inbound-event-bridge.php. */
	class WpCodingAgents_Inbound_Events {
		public static array $queued = array(); public static array $outcome = array(); public static int $recent = 0;
		public static function count_since( string $source, int $seconds ): int { return self::$recent; }
		public static function submit( array $event ): array { self::$queued[] = array( 'id' => 1, 'lease_token' => 'lease', 'attempts' => 1, 'event' => $event ); return array( 'id' => 1, 'new' => true ); }
		public static array $waiting = array(); public static int $started = 0;
		public static function claim( string $runtime, ...$only ): ?array { return array_shift( self::$queued ); }
		public static function site_started_turns( string $runtime ): array { return self::$waiting; }
		public static function count_site_started( int $seconds ): int { return self::$started; }
		public static function retry( int $id, string $lease, int $delay ): bool { self::$outcome[] = "retry in $delay"; return true; }
		public static function acknowledge( int $id, string $lease ): bool { self::$outcome[] = 'acknowledged'; return true; }
		public static function schedule_runtime_wake( string $runtime, int $delay, string $reason ): bool { self::$outcome[] = "wake in $delay"; return true; }
	}
	class WpCodingAgents_Runtime_Pull { public static function agents(): array { return array(); } }
	class WpCodingAgents_Runtime_Chat { public static array $replies = array(); public static function write_reply( array $event, string $text, string $status ): bool { self::$replies[] = array( $text, $status, get_current_user_id() ); return true; } }
	$options = array( 'wp_coding_agents_runtime_sessions_schema' => 3 ); $abilities = array();
	$user = 7; $logged = array(); $sent = array(); $answer = null;
	function is_wp_error( mixed $value ): bool { return $value instanceof WP_Error; }
	function get_option( string $name, mixed $default = false ): mixed { return $GLOBALS['options'][ $name ] ?? $default; }
	function update_option( string $name, mixed $value, ?bool $autoload = null ): bool { $GLOBALS['options'][ $name ] = $value; return true; }
	function wp_get_ability( string $name ): object { return new class( $name ) { public function __construct( private string $name ) {} public function execute( array $input ): array { $GLOBALS['abilities'][] = array( $this->name, $input, get_current_user_id() ); return array(); } }; }
	function wp_json_encode( mixed $value ): string { return json_encode( $value ); }
	function wp_generate_uuid4(): string { return '00000000-0000-4000-8000-000000000001'; }
	function add_filter( ...$args ): void {}
	function fastcgi_finish_request(): bool { return true; }
	function add_action( string $hook, callable $callback, ...$args ): bool { $GLOBALS['actions'][ $hook ] = $callback; return true; }
	function apply_filters( string $hook, mixed $value ): mixed { return $value; }
	function do_action( string $hook, mixed ...$args ): void { $GLOBALS['logged'][] = $args[1]; }
	function get_current_user_id(): int { return $GLOBALS['user']; }
	function wp_set_current_user( int $id ): void { $GLOBALS['user'] = $id; }
	function wp_get_current_user(): object { return (object) array( 'ID' => $GLOBALS['user'], 'user_login' => 'owner' ); }
	function wp_remote_post( string $url, array $args ): array|WP_Error { $GLOBALS['sent'][] = array( $url, $args ); return $GLOBALS['answer']; }
	function wp_remote_retrieve_response_code( array $response ): int { return $response['code']; }
	function wp_remote_retrieve_body( array $response ): string { return $response['body']; }

	require __DIR__ . '/../carried-plugins/wp-coding-agents-integration/src/WordPressComConversations.php';
	use WpCodingAgents\Integration\HostCapabilities;
	use WpCodingAgents\Integration\WordPressComConversations as Conversations;
	use WpCodingAgents_Inbound_Events as Queue;

	$failures = 0;
	$assert   = static function ( string $name, bool $ok ) use ( &$failures ): void { echo ( $ok ? 'PASS' : 'FAIL' ) . ": $name\n"; $failures += $ok ? 0 : 1; };
	$input    = array( 'connector' => 'wordpress-com', 'recipient' => 'owner', 'message' => 'Count the posts.', 'conversation_id' => 'chat-1' );
	$task     = static fn( string $state, array $parts = array() ): array => array( 'code' => 200, 'body' => json_encode( array( 'result' => array( 'task' => array( 'status' => array( 'state' => $state, 'message' => array( 'parts' => $parts ) ) ) ) ) ) );
	$token    = array( 'code' => 200, 'body' => '{"token":"jwt"}' );

	$assert( 'claims only its own connector', null === Conversations::maybe_claim( null, array( 'connector' => 'slack' ) ) && is_callable( Conversations::maybe_claim( null, $input ) ) );
	HostCapabilities::$beside = true;
	$assert( 'leaves a site that runs its own agent alone', null === Conversations::maybe_claim( null, $input ) );
	HostCapabilities::$beside = false;
	$schema  = $options;
	$options = array();
	$assert( 'leaves a site no runtime saves sessions to alone', null === Conversations::maybe_claim( null, $input ) );
	$options = $schema;
	$assert( 'refuses another user\'s conversation', 'wp_coding_agents_conversation_recipient' === Conversations::queue( array( 'recipient' => 'someone' ) + $input )->get_error_code() );
	Queue::$recent = Conversations::DAILY_LIMIT;
	$assert( 'refuses past the daily limit', 'wp_coding_agents_conversation_limit' === Conversations::queue( $input )->get_error_code() );
	Queue::$recent = 0;

	// Each answer, the attempt it came on, and what the site does next.
	$busy = $task( 'TASK_STATE_FAILED', array( array( 'text' => 'Busy.' ), array( 'data' => array( 'code' => 'agent_runtime_busy' ) ) ) );
	foreach ( array(
		'an answered message is done'                => array( $task( 'TASK_STATE_COMPLETED' ), 1, array( 'acknowledged' ), 0 ),
		'a long turn goes on without the site'       => array( new WP_Error( 'http', 'cURL error 28: Operation timed out after 30000 milliseconds' ), 1, array( 'acknowledged' ), 0 ),
		'a busy conversation is tried again'         => array( $busy, 2, array( 'retry in 120', 'wake in 120' ), 0 ),
		'a failed connection is tried again'         => array( new WP_Error( 'http', 'cURL error 28: Connection timed out after 10000 milliseconds' ), 1, array( 'retry in 60', 'wake in 60' ), 0 ),
		'a rate limit is tried again'                => array( array( 'code' => 429, 'body' => '' ), 1, array( 'retry in 60', 'wake in 60' ), 0 ),
		'a message still refused at the end is logged' => array( $busy, Conversations::MAX_ATTEMPTS, array( 'acknowledged' ), 1 ),
		'a turn that failed is never repeated'       => array( $task( 'TASK_STATE_FAILED', array( array( 'text' => 'Broke.' ) ) ), 1, array( 'acknowledged' ), 1 ),
		'a gateway error is never repeated'          => array( array( 'code' => 504, 'body' => '' ), 1, array( 'acknowledged' ), 1 ),
	) as $name => list( $answer, $attempt, $outcome, $errors ) ) {
		$token_response = $token;
		Queue::$outcome = $logged = array();
		Conversations::queue( $input );
		Queue::$queued[0]['attempts'] = $attempt;
		wp_set_current_user( 0 );
		Conversations::deliver( 'wordpress-com' );
		$assert( $name, $outcome === Queue::$outcome && $errors === count( $logged ) && 7 === $token_user && 0 === $user );
		wp_set_current_user( 7 );
	}
	$message = json_decode( $sent[0][1]['body'], true )['params']['message'];
	$assert( 'sends to the conversation as the user, marked as automation', str_ends_with( $sent[0][0], '/sites/42/ai/agent/site-agent' ) && 'Bearer jwt' === $sent[0][1]['headers']['Authorization'] && 'chat-1' === $message['contextId'] && "Count the posts.\n\n" . Conversations::NOTICE === $message['parts'][0]['text'] );

	$count          = count( $sent );
	$token_response = array( 'code' => 500, 'body' => '' );
	Queue::$outcome = array();
	Conversations::queue( $input );
	Conversations::deliver( 'wordpress-com' );
	$assert( 'without a token nothing is sent and it is tried again', $count === count( $sent ) && 'retry in 60' === Queue::$outcome[0] );

	Conversations::register();
	$token_response = $token;
	$answer         = $task( 'TASK_STATE_COMPLETED' );
	Queue::$queued  = Queue::$outcome = array();
	Conversations::queue( $input );
	$actions['action_scheduler_run_queue']();
	$assert( 'a message whose wake was lost goes out with the next scheduler run', array( 'acknowledged' ) === Queue::$outcome );

	// What the user reads in the conversation when a scheduled message gets no answer.
	$refused = static fn( string $code, string $text, string $session = 'chat-1' ): array => array( 'code' => 200, 'body' => json_encode( array( 'result' => array( 'task' => array( 'contextId' => $session, 'status' => array( 'state' => 'TASK_STATE_FAILED', 'message' => array( 'parts' => array( array( 'text' => $text ), array( 'data' => array( 'code' => $code ) ) ) ) ) ) ) ) ) );
	$run     = static function ( mixed $wpcom, ?string $conversation = 'chat-1' ) use ( $input, &$answer, &$abilities ): array {
		$answer        = $wpcom;
		$abilities     = array();
		Queue::$queued = array();
		Conversations::queue( array( 'conversation_id' => $conversation ) + $input );
		wp_set_current_user( 0 );
		Conversations::deliver( 'wordpress-com' );
		wp_set_current_user( 7 );
		return $abilities;
	};
	$notices = static fn( array $calls ): array => array_column( array_filter( $calls, static fn( $call ) => 'agents/append-conversation-session' === $call[0] ), 1 );
	$out     = $refused( 'ai_credit_allowance_exhausted', 'No credits until January 1.' );
	$done    = $task( 'TASK_STATE_COMPLETED' );
	$options = array( 'wp_coding_agents_runtime_sessions_schema' => 3 );

	$first = $run( $out );
	$text  = $notices( $first )[0]['messages'][0]['content'] ?? '';
	$assert( 'a job refused for credits says so in its conversation, as its user', 'chat-1' === $notices( $first )[0]['session_id'] && 7 === $first[0][2] && str_contains( $text, 'Count the posts.' ) && str_contains( $text, 'No credits until January 1.' ) );
	$assert( 'the next refused run adds nothing', array() === $run( $out ) );
	$assert( 'another conversation hears it too', 1 === count( $notices( $run( $refused( 'ai_credit_allowance_exhausted', 'None.', 'chat-2' ), 'chat-2' ) ) ) );
	$run( $done, 'chat-2' );
	$assert( 'once credits are back, the next time they run out is said again', 1 === count( $notices( $run( $out ) ) ) );

	$assert( 'a job that starts a conversation each run says so in the first', 'new-1' === $notices( $run( $refused( 'ai_credit_allowance_exhausted', 'None.', 'new-1' ), null ) )[0]['session_id'] );
	$again = $run( $refused( 'ai_credit_allowance_exhausted', 'None.', 'new-2' ), null );
	$assert( 'and leaves no empty conversation for the later ones', 1 === count( $again ) && array( 'agents/delete-conversation-session', array( 'session_id' => 'new-2' ) ) === array_slice( $again[0], 0, 2 ) );

	$run( $done );
	$assert( 'another failure is said too', str_contains( $notices( $run( $refused( 'agent_runtime_turn_failed', 'It broke.' ) ) )[0]['messages'][0]['content'], 'It broke.' ) );
	$assert( 'a lost connection says nothing, because the agent may still answer', array() === $run( array( 'code' => 504, 'body' => '' ) ) );

	// Turns the site has WordPress.com answer: each answer it gives, how long the turn has waited, and what happens to it.
	$runtime = 'user-7-wordpress-com';
	$turn    = array( 'conversation_id' => 'room-1', 'attributes' => array( 'actor_user_id' => '7', 'run_id' => 'run-1', 'request_id' => 'run-1', 'site_started' => '1' ) );
	$assert( 'starts only the runtime WordPress.com registered', Conversations::starts( false, $runtime ) && !Conversations::starts( false, 'user-7-laptop' ) );
	foreach ( array(
		'a turn WordPress.com took is left to it'     => array( array( 'code' => 200, 'body' => '{"answered":1}' ), 0, array(), array() ),
		'a long turn goes on after the site hangs up' => array( new WP_Error( 'http', 'cURL error 28: Operation timed out after 10000 milliseconds' ), 0, array(), array() ),
		'a turn it can not take yet is asked for again' => array( array( 'code' => 503, 'body' => '' ), 0, array( 'wake in 60' ), array() ),
		'a turn it never took ends with the reason'   => array( array( 'code' => 503, 'body' => '{"message":"Down."}' ), Conversations::START_SECONDS, array( 'acknowledged' ), array( array( 'Down.', 'failed', 7 ) ) ),
		'a refused turn ends with the reason'         => array( array( 'code' => 403, 'body' => '{"message":"Not allowed."}' ), 0, array( 'acknowledged' ), array( array( 'Not allowed.', 'failed', 7 ) ) ),
	) as $name => list( $answer, $age, $outcome, $replies ) ) {
		Queue::$outcome = WpCodingAgents_Runtime_Chat::$replies = array();
		Queue::$waiting = array( array( 'age' => $age, 'event' => $turn ) );
		Queue::$queued  = array( array( 'id' => 1, 'lease_token' => 'lease', 'event' => $turn ) );
		wp_set_current_user( 0 );
		Conversations::start_turns( $runtime );
		$assert( $name, $outcome === Queue::$outcome && $replies === WpCodingAgents_Runtime_Chat::$replies && 0 === $user && 7 === $token_user );
		wp_set_current_user( 7 );
	}
	$beside = $turn;
	unset( $beside['attributes']['site_started'] );
	Queue::$outcome = array();
	Queue::$waiting = array( array( 'age' => 0, 'event' => $beside ) );
	Queue::$queued  = array( array( 'id' => 1, 'lease_token' => 'lease', 'event' => $beside ) );
	Conversations::start_turns( $runtime );
	$assert( 'a refused turn that its sender also asks for is left to the sender', array() === Queue::$outcome && 1 === count( Queue::$queued ) );
	$request = end( WpOrg\Requests\Requests::$batches )[0];
	$assert( 'asks for the turn by conversation and request', str_ends_with( $request['url'], '/sites/42/ai/agent/site-agent/waiting-turns' ) && array( 'conversation_id' => 'room-1', 'request_id' => 'run-1' ) === json_decode( $request['data'], true ) );
	Queue::$waiting = array_fill( 0, 3, array( 'age' => 0, 'event' => $beside ) );
	WpOrg\Requests\Requests::$batches = array();
	Conversations::start_turns( $runtime );
	$assert( 'turns that wait together are asked for together', array( 3 ) === array_map( 'count', WpOrg\Requests\Requests::$batches ) );
	WpOrg\Requests\Requests::$batches = array();
	unset( $actions['shutdown'] );
	Conversations::start_after_request( array( 'runtime_id' => $runtime, 'attributes' => array() ) );
	$assert( 'a turn that its sender runs is left alone', ! isset( $actions['shutdown'] ) );
	Conversations::start_after_request( array( 'runtime_id' => $runtime, 'attributes' => array( 'alongside' => '1' ) ) );
	$assert( 'the request that queues a turn for the site gets its answer first', array() === WpOrg\Requests\Requests::$batches );
	$actions['shutdown']();
	$assert( 'then it asks for the turn, without the scheduler', 1 === count( WpOrg\Requests\Requests::$batches ) );
	Queue::$started = Conversations::DAILY_LIMIT;
	$assert( 'refuses a turn past the daily limit', 'wp_coding_agents_conversation_limit' === Conversations::turn_refusal( null )->get_error_code() );
	exit( $failures ? 1 : 0 );
}
