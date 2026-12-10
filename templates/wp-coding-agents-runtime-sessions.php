<?php
/**
 * Plugin Name: wp-coding-agents - runtime sessions
 * Description: Persists runtime session files in the site's Agents API conversation store. Managed by wp-coding-agents.
 *
 * `wp coding-agents session push <conversation>` reads the runtime's session
 * file on stdin and upserts it into one conversation session owned by the
 * current user and keyed by `<conversation>` in session metadata.
 * `wp coding-agents session pull <conversation>` writes the stored file back
 * to stdout, byte for byte, or exits with status 3 when there is none.
 *
 * The raw file is opaque: it is gzip-compressed, base64-encoded and kept in
 * session metadata with its SHA-256. Plain user and assistant text from Pi
 * JSONL message entries is projected into the store's `messages` so other
 * clients can read the history.
 *
 * The `wp-coding-agents/get-runtime-conversation` ability returns that text
 * for one of the current user's conversations, each message with the time Pi
 * recorded it, so a chat client elsewhere can show the history it doesn't keep.
 */

declare( strict_types = 1 );

use AgentsAPI\Core\Database\Chat\WP_Agent_Conversation_Sessions;
use AgentsAPI\Core\Database\Chat\WP_Agent_Conversation_Store;
use AgentsAPI\Core\Workspace\WP_Agent_Workspace_Scope;

defined( 'ABSPATH' ) || exit;

if ( ! class_exists( 'WpCodingAgents_Runtime_Sessions', false ) ) {
	class WpCodingAgents_Runtime_Sessions {
		public const META_KEY = 'wp_coding_agents_runtime';
		public const HISTORY_ABILITY = 'wp-coding-agents/get-runtime-conversation';
		/** User meta naming the store session of each of the user's conversations, so a lookup reads one row. */
		public const INDEX_META_KEY = 'wp_coding_agents_runtime_sessions';
		public const EXIT_NOT_FOUND = 3;
		/** Encoded payload cap; keeps one metadata write under MariaDB's default 16 MiB packet. */
		public const MAX_ENCODED_BYTES = 12582912;
		private const PAGE_SIZE = 50;

		private static bool $resolving_host_store = false;

		public static function register(): void {
			add_filter( 'agents_api_enable_default_conversation_store', array( self::class, 'enable_default_store' ) );
			add_action( 'wp_abilities_api_init', array( self::class, 'register_ability' ) );
			if ( defined( 'WP_CLI' ) && WP_CLI ) {
				$conversation = array( 'type' => 'positional', 'name' => 'conversation', 'description' => 'Runtime conversation ID.' );
				WP_CLI::add_command( 'coding-agents session push', array( self::class, 'cli_push' ), array(
					'shortdesc' => 'Store the runtime session file read from stdin.',
					'synopsis'  => array( $conversation, array( 'type' => 'flag', 'name' => 'porcelain', 'optional' => true, 'description' => 'Print only the session ID.' ) ),
				) );
				WP_CLI::add_command( 'coding-agents session pull', array( self::class, 'cli_pull' ), array(
					'shortdesc' => 'Write the stored runtime session file to stdout; exit 3 when none is stored.',
					'synopsis'  => array( $conversation ),
				) );
				WP_CLI::add_command( 'coding-agents session list', array( self::class, 'cli_list' ), array(
					'shortdesc' => 'Print the ID of each conversation with a stored runtime session, one per line.',
				) );
			}
		}

		/** Select the Agents API table store unless a backend is already chosen or the host provides a store. */
		public static function enable_default_store( mixed $backend ): mixed {
			if ( ( is_string( $backend ) && '' !== $backend ) || self::$resolving_host_store ) { return $backend; }
			self::$resolving_host_store = true;
			try {
				$host = apply_filters( 'wp_agent_conversation_store', null, array() );
			} finally {
				self::$resolving_host_store = false;
			}
			return $host instanceof WP_Agent_Conversation_Store ? $backend : 'table';
		}

		public static function register_ability(): void {
			if ( ! function_exists( 'wp_register_ability' ) || wp_has_ability( self::HISTORY_ABILITY ) ) { return; }
			$message = array(
				'type'       => 'object',
				'properties' => array(
					'role'     => array( 'type' => 'string', 'enum' => array( 'user', 'assistant' ) ),
					'content'  => array( 'type' => 'string' ),
					'metadata' => array( 'type' => 'object', 'properties' => array( 'timestamp' => array( 'type' => 'string' ) ) ),
				),
			);
			wp_register_ability( self::HISTORY_ABILITY, array(
				'label'               => 'Get Runtime Conversation',
				'description'         => 'Returns the user and assistant text of one of the current user\'s runtime conversations, each message with the ISO 8601 time it was recorded. Input: conversation, the runtime conversation ID. Output: messages, oldest first; an unknown conversation returns none.',
				'category'            => 'agents-api',
				'input_schema'        => array(
					'type'       => 'object',
					'required'   => array( 'conversation' ),
					'properties' => array( 'conversation' => array( 'type' => 'string' ) ),
				),
				'output_schema'       => array(
					'type'       => 'object',
					'properties' => array( 'messages' => array( 'type' => 'array', 'items' => $message ) ),
				),
				'execute_callback'    => array( self::class, 'history' ),
				'permission_callback' => static fn(): bool => is_user_logged_in(),
				'meta'                => array(
					'show_in_rest' => true,
					'annotations'  => array( 'readonly' => true, 'idempotent' => true ),
				),
			) );
		}

		/** @return array{messages:list<array<string,mixed>>}|WP_Error */
		public static function history( array $input ) {
			$conversation = (string) ( $input['conversation'] ?? '' );
			$context = self::context( $conversation );
			if ( is_wp_error( $context ) ) { return $context; }
			[ $store, $scope, $user_id ] = $context;
			// Push stores the projected text with the raw session, so the raw session stays packed.
			$session = self::find( $store, $scope, $user_id, $conversation );
			return array( 'messages' => is_array( $session['messages'] ?? null ) ? array_values( $session['messages'] ) : array() );
		}

		public static function cli_push( array $args, array $assoc ): void {
			$raw = stream_get_contents( STDIN );
			$result = self::push( (string) ( $args[0] ?? '' ), false === $raw ? '' : $raw );
			if ( is_wp_error( $result ) ) { WP_CLI::error( $result->get_error_message() ); }
			if ( ! empty( $assoc['porcelain'] ) ) { WP_CLI::line( $result['session_id'] ); return; }
			WP_CLI::success( sprintf( '%s session %s for conversation %s.', $result['created'] ? 'Created' : 'Updated', $result['session_id'], $args[0] ) );
		}

		public static function cli_pull( array $args ): void {
			$raw = self::pull( (string) ( $args[0] ?? '' ) );
			if ( is_wp_error( $raw ) ) {
				if ( 'wp_coding_agents_session_not_found' !== $raw->get_error_code() ) { WP_CLI::error( $raw->get_error_message() ); }
				fwrite( STDERR, 'Error: ' . $raw->get_error_message() . "\n" );
				WP_CLI::halt( self::EXIT_NOT_FOUND );
			}
			fwrite( STDOUT, $raw );
		}

		public static function cli_list(): void {
			$conversations = self::conversations();
			if ( is_wp_error( $conversations ) ) { WP_CLI::error( $conversations->get_error_message() ); }
			foreach ( $conversations as $conversation ) { WP_CLI::line( $conversation ); }
		}

		/** @return array{session_id:string,created:bool}|WP_Error */
		public static function push( string $conversation, string $raw ) {
			$context = self::context( $conversation );
			if ( is_wp_error( $context ) ) { return $context; }
			if ( '' === $raw ) { return new WP_Error( 'wp_coding_agents_session_empty', 'No session data on stdin.' ); }
			$compressed = gzencode( $raw, 9 );
			$encoded = false === $compressed ? '' : base64_encode( $compressed );
			if ( '' === $encoded ) { return new WP_Error( 'wp_coding_agents_session_encode_failed', 'Could not compress the session.' ); }
			if ( strlen( $encoded ) > self::MAX_ENCODED_BYTES ) { return new WP_Error( 'wp_coding_agents_session_too_large', sprintf( 'Compressed session is %d bytes; the limit is %d.', strlen( $encoded ), self::MAX_ENCODED_BYTES ) ); }
			[ $store, $scope, $user_id ] = $context;
			$session = self::find( $store, $scope, $user_id, $conversation );
			$metadata = is_array( $session['metadata'] ?? null ) ? $session['metadata'] : array();
			$metadata[ self::META_KEY ] = array(
				'conversation' => $conversation,
				'encoding'     => 'gzip+base64',
				'bytes'        => strlen( $raw ),
				'sha256'       => hash( 'sha256', $raw ),
				'session'      => $encoded,
			);
			$messages = self::project( $raw );
			$created = null === $session;
			$session_id = $created ? $store->create_session( $scope, $user_id, '', $metadata ) : (string) $session['session_id'];
			if ( '' === $session_id || ! $store->update_session( $session_id, $messages, $metadata ) ) {
				return new WP_Error( 'wp_coding_agents_session_write_failed', 'The conversation store did not save the session.' );
			}
			if ( $created && array() !== $messages ) { $store->update_title( $session_id, mb_substr( $messages[0]['content'], 0, 80 ) ); }
			return array( 'session_id' => $session_id, 'created' => $created );
		}

		/** @return string|WP_Error */
		public static function pull( string $conversation ) {
			$context = self::context( $conversation );
			if ( is_wp_error( $context ) ) { return $context; }
			[ $store, $scope, $user_id ] = $context;
			$session = self::find( $store, $scope, $user_id, $conversation );
			$stored = $session['metadata'][ self::META_KEY ] ?? null;
			if ( ! is_array( $stored ) || ! is_string( $stored['session'] ?? null ) ) {
				return new WP_Error( 'wp_coding_agents_session_not_found', sprintf( 'No stored session for conversation %s.', $conversation ) );
			}
			$compressed = base64_decode( $stored['session'], true );
			$raw = false === $compressed ? false : gzdecode( $compressed );
			if ( false === $raw || ! hash_equals( (string) ( $stored['sha256'] ?? '' ), hash( 'sha256', $raw ) ) ) {
				return new WP_Error( 'wp_coding_agents_session_corrupt', sprintf( 'Stored session for conversation %s failed its integrity check.', $conversation ) );
			}
			return $raw;
		}

		/**
		 * The current user's conversations with a stored session.
		 *
		 * @return list<string>|WP_Error
		 */
		public static function conversations() {
			$context = self::context();
			if ( is_wp_error( $context ) ) { return $context; }
			[ $store, $scope, $user_id ] = $context;
			$conversations = array();
			foreach ( self::sessions( $store, $scope, $user_id ) as $session ) {
				$stored = $session['metadata'][ self::META_KEY ] ?? null;
				if ( is_array( $stored ) && is_string( $stored['conversation'] ?? null ) && is_string( $stored['session'] ?? null ) ) { $conversations[] = $stored['conversation']; }
			}
			return $conversations;
		}

		/**
		 * Plain user and assistant text from Pi JSONL `message` entries, in file
		 * order, each with the entry's timestamp when it has one. Tool calls, tool
		 * results, thinking and non-message entries stay only in the raw session.
		 *
		 * @return list<array{role:string,content:string,metadata?:array{timestamp:string}}>
		 */
		public static function project( string $raw ): array {
			$messages = array();
			foreach ( preg_split( '/\R/', $raw ) ?: array() as $line ) {
				$entry = json_decode( $line, true );
				$message = is_array( $entry ) && 'message' === ( $entry['type'] ?? null ) ? $entry['message'] ?? null : null;
				if ( ! is_array( $message ) || ! in_array( $message['role'] ?? null, array( 'user', 'assistant' ), true ) ) { continue; }
				$content = $message['content'] ?? '';
				if ( is_array( $content ) ) {
					$parts = array();
					foreach ( $content as $part ) {
						if ( is_array( $part ) && 'text' === ( $part['type'] ?? null ) && is_string( $part['text'] ?? null ) ) { $parts[] = $part['text']; }
					}
					$content = implode( "\n", $parts );
				}
				if ( ! is_string( $content ) || '' === trim( $content ) ) { continue; }
				$projected = array( 'role' => $message['role'], 'content' => $content );
				if ( is_string( $entry['timestamp'] ?? null ) && '' !== $entry['timestamp'] ) { $projected['metadata'] = array( 'timestamp' => $entry['timestamp'] ); }
				$messages[] = $projected;
			}
			return $messages;
		}

		/** @return array{0:WP_Agent_Conversation_Store,1:WP_Agent_Workspace_Scope,2:int}|WP_Error */
		private static function context( ?string $conversation = null ) {
			if ( null !== $conversation && ! preg_match( '/^[A-Za-z0-9][A-Za-z0-9._:-]{0,190}$/', $conversation ) ) {
				return new WP_Error( 'wp_coding_agents_session_invalid_conversation', 'Conversation ID must be 1-191 characters of letters, digits, ".", "_", ":" or "-".' );
			}
			$user_id = get_current_user_id();
			if ( $user_id <= 0 ) { return new WP_Error( 'wp_coding_agents_session_no_user', 'Run as the owning user (--user=<user>).' ); }
			if ( ! class_exists( WP_Agent_Conversation_Sessions::class ) ) { return new WP_Error( 'wp_coding_agents_session_no_agents_api', 'Agents API is not loaded on this site.' ); }
			$store = WP_Agent_Conversation_Sessions::get_store();
			if ( ! $store instanceof WP_Agent_Conversation_Store ) { return new WP_Error( 'wp_coding_agents_session_no_store', 'No Agents API conversation store is registered on this site.' ); }
			return array( $store, WP_Agent_Workspace_Scope::from_parts( 'site', (string) get_current_blog_id() ), $user_id );
		}

		/** @return array<string,mixed>|null */
		private static function find( WP_Agent_Conversation_Store $store, WP_Agent_Workspace_Scope $scope, int $user_id, string $conversation ): ?array {
			$index = get_user_meta( $user_id, self::INDEX_META_KEY, true );
			$known = is_array( $index ) && is_string( $index[ $conversation ] ?? null ) ? $store->get_session( $index[ $conversation ] ) : null;
			if ( null !== $known && self::is_session_for( $known, $scope, $user_id, $conversation ) ) { return $known; }
			// The first lookup of a conversation scans once, then remembers its session.
			foreach ( self::sessions( $store, $scope, $user_id ) as $session ) {
				if ( $conversation === ( $session['metadata'][ self::META_KEY ]['conversation'] ?? null ) ) {
					self::remember( $user_id, $conversation, (string) $session['session_id'] );
					return $store->get_session( (string) $session['session_id'] ) ?? $session;
				}
			}
			return null;
		}

		/** Whether a stored session is the user's session for the conversation in this scope. */
		private static function is_session_for( array $session, WP_Agent_Workspace_Scope $scope, int $user_id, string $conversation ): bool {
			return $user_id === (int) ( $session['user_id'] ?? 0 )
				&& $scope->workspace_type === ( $session['workspace_type'] ?? null )
				&& $scope->workspace_id === ( $session['workspace_id'] ?? null )
				&& $conversation === ( $session['metadata'][ self::META_KEY ]['conversation'] ?? null );
		}

		private static function remember( int $user_id, string $conversation, string $session_id ): void {
			$index = get_user_meta( $user_id, self::INDEX_META_KEY, true );
			$index = is_array( $index ) ? $index : array();
			$index[ $conversation ] = $session_id;
			update_user_meta( $user_id, self::INDEX_META_KEY, $index );
		}

		/** @return Generator<array<string,mixed>> Each of the user's sessions in the scope, a page at a time. */
		private static function sessions( WP_Agent_Conversation_Store $store, WP_Agent_Workspace_Scope $scope, int $user_id ): Generator {
			for ( $offset = 0; ; $offset += self::PAGE_SIZE ) {
				$sessions = $store->list_sessions( $scope, $user_id, array( 'limit' => self::PAGE_SIZE, 'offset' => $offset ) );
				yield from $sessions;
				if ( count( $sessions ) < self::PAGE_SIZE ) { return; }
			}
		}
	}
}

WpCodingAgents_Runtime_Sessions::register();
