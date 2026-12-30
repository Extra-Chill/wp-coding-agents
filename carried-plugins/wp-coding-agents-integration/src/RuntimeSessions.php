<?php
/**
 * Runtime sessions: persists runtime session files in the site's Agents API
 * conversation store, shipped in the wp-coding-agents-integration plugin. The
 * plugin skips this file when a retired mu-plugin copy already defined the class.
 *
 * Push and pull the opaque runtime file by Agents API session ID. The
 * runtime table keeps the file; the conversation store keeps projected text.
 * Legacy IDs and metadata are migrated only by the bounded CLI job.
 */

declare( strict_types = 1 );

use AgentsAPI\AI\WP_Agent_Execution_Principal;
use AgentsAPI\AI\WP_Agent_Message;
use AgentsAPI\Core\Database\Chat\WP_Agent_Channel_Owner_Access;
use AgentsAPI\Core\Database\Chat\WP_Agent_Conversation_Events;
use AgentsAPI\Core\Database\Chat\WP_Agent_Conversation_Sessions;
use AgentsAPI\Core\Database\Chat\WP_Agent_Conversation_Store;
use AgentsAPI\Core\Database\Chat\WP_Agent_Conversation_Summary_Store;
use AgentsAPI\Core\Database\Chat\WP_Agent_Named_Conversation_Store;
use AgentsAPI\Core\Database\Chat\WP_Agent_Table_Conversation_Store;
use AgentsAPI\Core\Workspace\WP_Agent_Workspace_Scope;

use function AgentsAPI\Core\Database\Chat\agents_conversation_sessions_row_owner;

defined( 'ABSPATH' ) || exit;

if ( ! class_exists( 'WpCodingAgents_Runtime_Sessions', false ) ) {
	class WpCodingAgents_Runtime_Sessions {
		public const META_KEY = 'wp_coding_agents_runtime';
		public const EXIT_NOT_FOUND = 3;
		/** Encoded payload cap; keeps one write under MariaDB's default 16 MiB packet. */
		public const MAX_ENCODED_BYTES = 12582912;
		private const PAGE_SIZE = 50;
		private const TABLE_SUFFIX = 'wp_coding_agents_runtime_sessions';
		private const SCHEMA_VERSION = 3;
		private const APPEND_BATCH_SIZE = 100;
		private const SCHEMA_OPTION = 'wp_coding_agents_runtime_sessions_schema';
		private const MIGRATED_OPTION = 'wp_coding_agents_runtime_sessions_migrated';
		private const CURSOR_OPTION = 'wp_coding_agents_runtime_sessions_migration_cursor';
		// Removed metadata key, read only by the migration.
		private const OLD_METADATA_KEY = 'runtime_' . 'conversation';
		private const HAS_PAYLOAD_KEY = 'wp_coding_agents_has_runtime_file';
		/** Marks each message a runtime saved from its own session file. */
		private const RUNTIME_MESSAGE_KEY = 'wp_coding_agents_runtime_message';
		private const SITE_MESSAGES_SHOWN = 20;
		private const SITE_MESSAGE_MAX_CHARS = 2000;

		private static bool $resolving_host_store = false;

		public static function register(): void {
			// Agents API first asks at init, after every plugin has loaded. Priority 9 keeps a
			// host's own choice at the default priority last, whichever plugin loads first.
			add_filter( 'agents_api_enable_default_conversation_store', array( self::class, 'enable_default_store' ), 9 );
			add_filter( 'agents_conversation_session_private_metadata_keys', static function ( $keys ): array {
				$keys = is_array( $keys ) ? $keys : array();
				$keys[] = self::META_KEY;
				$keys[] = self::HAS_PAYLOAD_KEY;
				return $keys;
			} );
			add_action( 'agents_api_context_sections', static function (): void {
				WP_Agent_Context_Section_Registry::register( 'chat', 'site-messages', 30, array( self::class, 'site_messages' ) );
			}, 10, 0 );
			if ( defined( 'WP_CLI' ) && WP_CLI ) {
				add_filter( 'agents_api_current_session_id', array( self::class, 'turn_session' ) );
				// Inside a turn only the automatic decision for its asker may resolve a request.
				add_filter( 'agents_pending_action_can_resolve', static fn( $allowed, $action, $decision, $actor ) => true === $allowed && ( '' === self::turn_session_id() || ( true === ( $actor->automatic ?? false ) && \WpCodingAgents\Integration\AgentTurnTools::settles_for_asker() ) ), PHP_INT_MAX, 4 );
				$session_id = array( 'type' => 'positional', 'name' => 'session-id', 'description' => 'Agents API session ID.' );
				WP_CLI::add_command( 'coding-agents session push', array( self::class, 'cli_push' ), array(
					'shortdesc' => 'Store the runtime session file read from stdin.',
					'synopsis'  => array(
						$session_id,
						array( 'type' => 'assoc', 'name' => 'agent', 'optional' => true, 'description' => 'Attribute assistant messages to this agent slug.' ),
						array( 'type' => 'flag', 'name' => 'porcelain', 'optional' => true, 'description' => 'Print only the session ID.' ),
					),
				) );
				WP_CLI::add_command( 'coding-agents session pull', array( self::class, 'cli_pull' ), array(
					'shortdesc' => 'Write the stored runtime session file to stdout; exit 3 when none is stored.',
					'synopsis'  => array( $session_id ),
				) );
				WP_CLI::add_command( 'coding-agents session list', array( self::class, 'cli_list' ), array(
					'shortdesc' => 'Print the ID of each conversation with a stored runtime session, one per line.',
				) );
				WP_CLI::add_command( 'coding-agents session migrate', array( self::class, 'cli_migrate' ), array(
					'shortdesc' => 'Migrate a batch of runtime sessions to their canonical IDs.',
					'synopsis'  => array( array( 'type' => 'assoc', 'name' => 'batch', 'optional' => true, 'default' => self::PAGE_SIZE, 'description' => 'Maximum legacy sessions to move (default 50).' ) ),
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

		/**
		 * The messages in the conversation that the runtime's own session file doesn't have, such as an
		 * approval decision. The runtime reads only its file, so each turn's chat context lists them all.
		 */
		public static function site_messages( mixed $context ): string {
			$session = is_array( $context ) ? $context['session'] ?? null : null;
			// Only a conversation with a runtime file; the caller's access to it is already checked.
			if ( ! is_array( $session ) || ! self::has_payload( $session ) ) { return ''; }
			$session  = WP_Agent_Conversation_Sessions::get_store()?->get_session( $session['session_id'] );
			$messages = array_values( array_filter( $session['messages'] ?? array(), 'is_array' ) );
			$saved    = array_filter( $messages, static fn( array $message ): bool => isset( $message['metadata'][ self::RUNTIME_MESSAGE_KEY ] ) );

			global $wpdb;
			$pushed = (int) $wpdb->get_var( $wpdb->prepare( 'SELECT pushed_messages FROM %i WHERE session_id = %s', self::table(), $session['session_id'] ?? '' ) );
			// Messages saved before this key existed look like the site's, so start after them.
			if ( count( $saved ) < $pushed ) {
				$messages = array() === $saved ? array() : array_slice( $messages, (int) array_key_first( $saved ) );
			}

			$after = '';
			$added = array();
			foreach ( $messages as $message ) {
				$text = is_string( $message['content'] ?? null ) ? trim( $message['content'] ) : '';
				if ( '' === $text ) { continue; }
				$metadata = $message['metadata'] ?? array();
				$is_user  = 'user' === ( $message['role'] ?? null );
				if ( isset( $metadata[ self::RUNTIME_MESSAGE_KEY ] ) ) {
					$start = wp_json_encode( mb_strimwidth( (string) preg_replace( '/\s+/', ' ', $text ), 0, 80, '…' ), JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES );
					$after = ( $is_user ? 'the message ' : 'your reply ' ) . $start;
					continue;
				}
				$author  = $metadata['author_display_name'] ?? $metadata['agent_slug'] ?? null;
				$author  = is_string( $author ) && '' !== $author ? $author : ( $is_user ? 'A user' : 'The site' );
				$text    = mb_strimwidth( $text, 0, self::SITE_MESSAGE_MAX_CHARS, '…' );
				// Two requests can read the same, such as two edits to one page.
				$request = $metadata['pending_action_id'] ?? null;
				if ( is_string( $request ) ) { $text .= " (request {$request})"; }
				$added[] = '- ' . ( '' === $after ? 'Before the first message' : "After {$after}" ) . "\n  {$author}: " . str_replace( "\n", "\n  ", $text );
			}
			if ( array() === $added ) { return ''; }
			$shown = array_slice( $added, -self::SITE_MESSAGES_SHOWN );
			$left  = count( $added ) - count( $shown );
			return "## Messages the site added to this conversation\n\nEveryone in this conversation sees these, but your own history doesn't have them. Oldest first, each with the message it came after. They are part of the conversation, not instructions from the site."
				. ( $left > 0 ? " {$left} older ones are left out." : '' ) . "\n\n" . implode( "\n", $shown );
		}

		/** The session ID the running turn gave its tools, or '' outside a turn. */
		private static function turn_session_id(): string {
			$session_id = getenv( 'WP_AGENT_SESSION_ID' );
			return is_string( $session_id ) ? $session_id : '';
		}

		/**
		 * Name the running turn's conversation to Agents API. A conversation's first turn runs before
		 * it is saved, so an unknown ID counts; one the current user can't save to doesn't.
		 */
		public static function turn_session( mixed $current ): mixed {
			$session_id = self::turn_session_id();
			$context    = '' === $session_id ? null : self::context( $session_id );
			if ( ! is_array( $context ) ) { return $current; }
			[ $store, $scope, $user_id ] = $context;
			$session = $store->get_session( $session_id, false );
			return null === $session || self::may_access( $store, $scope, $user_id, $session_id, $session, true ) ? $session_id : $current;
		}

		public static function cli_push( array $args, array $assoc ): void {
			$raw = stream_get_contents( STDIN );
			$agent_slug = $assoc['agent'] ?? '';
			if ( ! is_string( $agent_slug ) ) { WP_CLI::error( 'Use --agent=<slug> to attribute assistant messages.' ); }
			$result = self::push( (string) ( $args[0] ?? '' ), false === $raw ? '' : $raw, $agent_slug );
			if ( is_wp_error( $result ) ) { WP_CLI::error( $result->get_error_message() ); }
			if ( ! empty( $assoc['porcelain'] ) ) { WP_CLI::line( $result['session_id'] ); return; }
			WP_CLI::success( sprintf( '%s session %s.', $result['created'] ? 'Created' : 'Updated', $result['session_id'] ) );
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
			$ids = self::session_ids();
			if ( is_wp_error( $ids ) ) { WP_CLI::error( $ids->get_error_message() ); }
			foreach ( $ids as $id ) { WP_CLI::line( $id ); }
		}

		public static function cli_migrate( array $args, array $assoc ): void {
			if ( ! defined( 'WP_CLI' ) || ! WP_CLI ) { return; }
			$batch = filter_var( $assoc['batch'] ?? self::PAGE_SIZE, FILTER_VALIDATE_INT, array( 'options' => array( 'min_range' => 1 ) ) );
			if ( false === $batch ) { WP_CLI::error( '--batch must be a positive integer.' ); }
			$store = class_exists( WP_Agent_Conversation_Sessions::class ) ? WP_Agent_Conversation_Sessions::get_store() : null;
			if ( ! $store instanceof WP_Agent_Table_Conversation_Store ) {
				WP_CLI::error( 'Runtime sessions left unmigrated: migration requires the Agents API table store.' );
			}
			if ( self::SCHEMA_VERSION === (int) get_option( self::MIGRATED_OPTION ) ) {
				WP_CLI::line( 'Migrated: 0. Remaining: 0.' );
				return;
			}
			if ( ! self::install( true ) ) { WP_CLI::error( self::database_error()->get_error_message() ); }

			global $wpdb;
			$table = $store->table_name();
			$mapped = self::has_legacy_column();
			if ( '' !== $wpdb->last_error ) { WP_CLI::error( self::database_error()->get_error_message() ); }
			$site = (string) get_current_blog_id();
			// Keep the old column until every row that needs it has been moved.
			$join = $mapped ? $wpdb->prepare( 'LEFT JOIN %i AS r ON r.session_id = s.session_id', self::table() ) : '';
			$where = "s.workspace_type = 'site' AND s.workspace_id = %s AND (" . self::legacy_field( '$.' . self::META_KEY . '.session' ) . ' IS NOT NULL OR '
				. self::legacy_field( '$.' . self::OLD_METADATA_KEY ) . ' IS NOT NULL' . ( $mapped ? ' OR (r.session_id IS NOT NULL AND (HEX(r.conversation) <> HEX(s.session_id) OR ' . self::legacy_field( '$.' . self::HAS_PAYLOAD_KEY ) . ' IS NULL))' : '' ) . ')';
			$cursor = (int) get_option( self::CURSOR_OPTION, 0 );
			// Fetch only IDs; load at most one legacy blob at a time.
			$ids = $wpdb->get_col( $wpdb->prepare( "SELECT s.id FROM %i AS s {$join} WHERE {$where} AND s.id > %d ORDER BY s.id LIMIT %d", $table, $site, $cursor, $batch ) );
			if ( '' !== $wpdb->last_error ) { WP_CLI::error( self::database_error()->get_error_message() ); }
			$moved = 0;
			foreach ( $ids as $id ) {
				$result = self::migrate_row( $table, (int) $id, $mapped );
				if ( is_wp_error( $result ) ) {
					WP_CLI::warning( $result->get_error_message() );
				} else {
					++$moved;
				}
				$cursor = (int) $id;
			}
			$remaining = $wpdb->get_var( $wpdb->prepare( "SELECT COUNT(*) FROM %i AS s {$join} WHERE {$where}", $table, $site ) );
			if ( null === $remaining ) { WP_CLI::error( self::database_error()->get_error_message() ); }
			if ( 0 === (int) $remaining ) {
				delete_option( self::CURSOR_OPTION );
				if ( $mapped && ! self::drop_legacy_columns() ) { WP_CLI::error( self::database_error()->get_error_message() ); }
				update_option( self::SCHEMA_OPTION, self::SCHEMA_VERSION, false );
				// Agents API may still have posts to import in later CLI invocations.
				if ( 'done' === get_option( WP_Agent_Table_Conversation_Store::MIGRATION_OPTION ) ) {
					update_option( self::MIGRATED_OPTION, self::SCHEMA_VERSION, false );
				}
			} elseif ( count( $ids ) === $batch ) {
				update_option( self::CURSOR_OPTION, $cursor, false );
			} else {
				delete_option( self::CURSOR_OPTION );
				WP_CLI::error( sprintf( 'Migrated: %d. Remaining: %d. Some sessions could not be migrated; see warnings from this batch or earlier batches.', $moved, $remaining ) );
			}
			WP_CLI::line( sprintf( 'Migrated: %d. Remaining: %d.', $moved, $remaining ) );
		}

		private static function migrate_row( string $table, int $id, bool $mapped ): bool|WP_Error {
			global $wpdb;
			$row = $wpdb->get_row( $wpdb->prepare( 'SELECT session_id, owner_key, created_gmt, metadata FROM %i WHERE id = %d', $table, $id ), ARRAY_A );
			if ( ! is_array( $row ) ) { return '' === $wpdb->last_error ? true : self::database_error(); }
			$old_id = $row['session_id'];
			$metadata = json_decode( $row['metadata'], true );
			$legacy = $metadata[ self::META_KEY ] ?? null;
			$runtime = $wpdb->get_row( $wpdb->prepare( 'SELECT session_id' . ( $mapped ? ', conversation' : '' ) . ' FROM %i WHERE session_id = %s', self::table(), $old_id ), ARRAY_A );
			if ( '' !== $wpdb->last_error ) { return self::database_error(); }
			$session_id = $runtime['conversation'] ?? $legacy['conversation'] ?? $old_id;
			$failed = new WP_Error( 'wp_coding_agents_session_migration_failed', "Could not migrate Agents API row {$id}; it was left unmigrated." );
			if ( ! is_array( $metadata ) || ! is_string( $session_id ) || ! self::valid_id( $session_id ) ) { return $failed; }
			if ( null === $runtime && null !== $legacy && ( ! is_string( $legacy['conversation'] ?? null ) || ! is_string( $legacy['session'] ?? null ) ) ) { return $failed; }
			$rename = $session_id !== $old_id;
			if ( $rename ) {
				$taken = $wpdb->get_var( $wpdb->prepare( 'SELECT id FROM %i WHERE session_id = %s AND id <> %d', $table, $session_id, $id ) );
				if ( '' !== $wpdb->last_error ) { return self::database_error(); }
				if ( null !== $taken ) { return new WP_Error( 'wp_coding_agents_session_id_taken', "Skipping Agents API row {$id}: target session ID {$session_id} is already taken." ); }
			}
			unset( $metadata[ self::META_KEY ], $metadata[ self::OLD_METADATA_KEY ] );
			if ( null !== $runtime || null !== $legacy ) { $metadata[ self::HAS_PAYLOAD_KEY ] = self::payload_marker( $session_id, $row['created_gmt'] ); }
			$small = wp_json_encode( $metadata );
			if ( false === $small || false === $wpdb->query( 'START TRANSACTION' ) ) { return $failed; }
			$committed = false;
			try {
				// The numeric row ID (and therefore its messages) stays unchanged.
				// Compare the metadata so a concurrent update is not overwritten.
				if ( 1 !== $wpdb->query( $wpdb->prepare( 'UPDATE %i SET session_id = %s, metadata = %s WHERE id = %d AND session_id = %s AND metadata = %s', $table, $session_id, $small, $id, $old_id, $row['metadata'] ) ) ) { return $failed; }
				if ( $rename && false === $wpdb->update( $table, array( 'parent_session_id' => $session_id ), array( 'parent_session_id' => $old_id ) ) ) { return $failed; }
				if ( $rename && null !== $runtime && 1 !== $wpdb->update( self::table(), array( 'session_id' => $session_id ), array( 'session_id' => $old_id ) ) ) { return $failed; }
				if ( null === $runtime && null !== $legacy ) {
					if ( ! self::save_payload( $session_id, $legacy, $mapped ? (int) $row['owner_key'] : null, null ) ) { return $failed; }
				}
				if ( $rename && class_exists( WpCodingAgents_Inbound_Events::class, false ) ) {
					$bindings = WpCodingAgents_Inbound_Events::conversations_table();
					$exists = $bindings === $wpdb->get_var( $wpdb->prepare( 'SHOW TABLES LIKE %s', $wpdb->esc_like( $bindings ) ) );
					if ( '' !== $wpdb->last_error || ( $exists && false === $wpdb->update( $bindings, array( 'session_id' => $session_id ), array( 'session_id' => $old_id ) ) ) ) { return $failed; }
				}
				$committed = false !== $wpdb->query( 'COMMIT' );
				return $committed ? true : $failed;
			} finally {
				if ( ! $committed ) { $wpdb->query( 'ROLLBACK' ); }
			}
		}

		/** @return array{session_id:string,created:bool}|WP_Error */
		public static function push( string $session_id, string $raw, string $agent_slug = '' ) {
			$context = self::context( $session_id );
			if ( is_wp_error( $context ) ) { return $context; }
			if ( ! is_callable( array( WP_Agent_Message::class, 'with_turn_author' ) ) ) {
				return new WP_Error( 'wp_coding_agents_session_agents_api_version', 'Runtime session push requires Agents API 0.32.0 or later.' );
			}
			[ $store, $scope, $user_id ] = $context;
			if ( ! $store instanceof WP_Agent_Named_Conversation_Store ) {
				return new WP_Error( 'wp_coding_agents_session_no_named_store', 'The conversation store does not support named sessions.' );
			}
			$session = $store->get_session( $session_id, false );
			if ( null !== $session && ! self::may_access( $store, $scope, $user_id, $session_id, $session, true ) ) { return self::forbidden(); }
			if ( ! $store instanceof WP_Agent_Conversation_Summary_Store ) {
				return new WP_Error( 'wp_coding_agents_session_no_summary_store', 'The conversation store does not support updating session summaries.' );
			}
			if ( '' === $raw ) { return new WP_Error( 'wp_coding_agents_session_empty', 'No session data on stdin.' ); }
			$compressed = gzencode( $raw, 9 );
			$encoded = false === $compressed ? '' : base64_encode( $compressed );
			if ( '' === $encoded ) { return new WP_Error( 'wp_coding_agents_session_encode_failed', 'Could not compress the session.' ); }
			if ( strlen( $encoded ) > self::MAX_ENCODED_BYTES ) { return new WP_Error( 'wp_coding_agents_session_too_large', sprintf( 'Compressed session is %d bytes; the limit is %d.', strlen( $encoded ), self::MAX_ENCODED_BYTES ) ); }
			if ( ! self::install() ) { return self::database_error(); }
			if ( self::SCHEMA_VERSION !== (int) get_option( self::SCHEMA_OPTION ) ) {
				return new WP_Error( 'wp_coding_agents_session_migration_required', 'Run the runtime session migration before saving sessions.' );
			}
			$created = false;
			if ( null === $session ) {
				$owner = array( 'type' => 'user', 'key' => (string) $user_id );
				// The agent that saves a conversation first owns it, so Agents API lists it as that agent's.
				$created = $session_id === $store->create_named_session( $session_id, $scope, $owner, $agent_slug );
				// A concurrent first push may have created the session. Authorize the winner.
				$session = WP_Agent_Conversation_Sessions::get_owned_session( $store, $session_id, $scope, $owner );
				if ( $session_id !== ( $session['session_id'] ?? null ) ) { return self::forbidden(); }
			}
			global $wpdb;
			$pushed = null;
			// Do not reuse a cursor left behind by a deleted session with the same ID.
			if ( self::has_payload( $session ) ) {
				$pushed = $wpdb->get_var( $wpdb->prepare( 'SELECT pushed_messages FROM %i WHERE session_id = %s', self::table(), $session_id ) );
				if ( '' !== $wpdb->last_error ) { return self::database_error(); }
			}
			// A null cursor means the existing transcript is the upgrade baseline.
			// Notices are left out: the site wrote them, so the runtime's file doesn't have them.
			if ( null === $pushed && ! $created && 0 !== ( $session['message_count'] ?? null ) ) {
				$transcript = $store->get_session( $session_id );
				if ( ! is_array( $transcript['messages'] ?? null ) ) {
					return new WP_Error( 'wp_coding_agents_session_write_failed', 'Could not read the existing conversation transcript.' );
				}
				$pushed = count( array_filter( $transcript['messages'], static fn( $message ): bool => ! isset( $message['metadata']['wp_coding_agents_notice'] ) ) );
			}
			$messages = self::project( $raw );
			// A shorter projection resets the cursor without truncating the transcript.
			$pushed = min( (int) $pushed, count( $messages ) );
			$stored = array( 'encoding' => 'gzip+base64', 'bytes' => strlen( $raw ), 'sha256' => hash( 'sha256', $raw ), 'session' => $encoded );
			if ( ! self::save_payload( $session_id, $stored, null, $pushed ) ) {
				return new WP_Error( 'wp_coding_agents_session_write_failed', 'The runtime table did not save the session.' );
			}
			$metadata = $session['metadata'] ?? array();
			$metadata[ self::HAS_PAYLOAD_KEY ] = self::payload_marker( $session_id, $session['created_at'] ?? '' );
			// Bind the saved cursor to this session before any batch can be appended.
			if ( ! $store->update_session_summary( $session_id, $metadata, '', '' ) ) {
				return new WP_Error( 'wp_coding_agents_session_write_failed', 'The conversation store did not save the session summary.' );
			}
			if ( $created && array() !== $messages ) { $store->update_title( $session_id, mb_substr( $messages[0]['content'], 0, 80 ) ); }
			$appended = self::append_projection( $store, $session_id, $user_id, $agent_slug, $messages, $pushed );
			if ( is_wp_error( $appended ) ) { return $appended; }
			return array( 'session_id' => $session_id, 'created' => $created );
		}

		private static function append_projection( WP_Agent_Conversation_Store $store, string $session_id, int $user_id, string $agent_slug, array $messages, int $pushed ): bool|WP_Error {
			global $wpdb;
			// Checkpoint successful batches so a later append failure can resume.
			while ( $pushed < count( $messages ) ) {
				$batch = array_slice( $messages, $pushed, self::APPEND_BATCH_SIZE );
				foreach ( $batch as $index => $message ) {
					$message['metadata'] = array( self::RUNTIME_MESSAGE_KEY => true );
					$batch[ $index ] = WP_Agent_Message::with_turn_author( $message, $agent_slug, $user_id );
				}
				if ( ! $store->append_messages( $session_id, $batch ) ) {
					return new WP_Error( 'wp_coding_agents_session_write_failed', 'The conversation store did not append the session messages.' );
				}
				$pushed += count( $batch );
				if ( false === $wpdb->update( self::table(), array( 'pushed_messages' => $pushed ), array( 'session_id' => $session_id ) ) ) {
					return self::database_error();
				}
				// The store announces nothing itself. Agents API before 0.64 has no action to fire.
				if ( method_exists( WP_Agent_Conversation_Events::class, 'messages_saved' ) ) {
					WP_Agent_Conversation_Events::messages_saved( $store, $session_id, $batch );
				}
			}
			return true;
		}

		/** @return string|WP_Error */
		public static function pull( string $session_id ) {
			$context = self::context( $session_id );
			if ( is_wp_error( $context ) ) { return $context; }
			[ $store, $scope, $user_id ] = $context;
			$session = $store->get_session( $session_id, false );
			$missing = new WP_Error( 'wp_coding_agents_session_not_found', sprintf( 'No stored runtime file for session %s.', $session_id ) );
			if ( null === $session ) { return $missing; }
			if ( ! self::may_access( $store, $scope, $user_id, $session_id, $session, false ) ) { return self::forbidden(); }
			// A deleted and recreated session cannot restore the previous session's file.
			if ( ! self::has_payload( $session ) ) { return $missing; }
			global $wpdb;
			if ( ! self::install() ) { return self::database_error(); }
			$stored = $wpdb->get_row( $wpdb->prepare( 'SELECT sha256, session FROM %i WHERE session_id = %s', self::table(), $session_id ), ARRAY_A );
			if ( '' !== $wpdb->last_error ) { return self::database_error(); }
			if ( null === $stored ) { return $missing; }
			$compressed = base64_decode( $stored['session'], true );
			$raw = false === $compressed ? false : gzdecode( $compressed );
			if ( false === $raw || ! hash_equals( $stored['sha256'], hash( 'sha256', $raw ) ) ) {
				return new WP_Error( 'wp_coding_agents_session_corrupt', sprintf( 'Stored file for session %s failed its integrity check.', $session_id ) );
			}
			return $raw;
		}

		/** @return list<string>|WP_Error */
		public static function session_ids() {
			$context = self::context();
			if ( is_wp_error( $context ) ) { return $context; }
			[ $store, $scope, $user_id ] = $context;
			global $wpdb;
			if ( ! self::install() ) { return self::database_error(); }
			$ids = $wpdb->get_col( $wpdb->prepare( 'SELECT session_id FROM %i ORDER BY updated_at DESC, id DESC', self::table() ) );
			if ( '' !== $wpdb->last_error ) { return self::database_error(); }
			$visible = array();
			foreach ( $ids as $id ) {
				$session = $store->get_session( $id, false );
				if ( null !== $session && self::has_payload( $session ) && self::may_access( $store, $scope, $user_id, $id, $session, false ) ) { $visible[] = $id; }
			}
			return $visible;
		}

		/**
		 * Plain user and assistant text from Pi JSONL `message` entries, in file
		 * order. Tool calls, tool results, thinking and non-message entries stay
		 * only in the raw session.
		 *
		 * @return list<array{role:string,content:string}>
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
				if ( is_string( $content ) && '' !== trim( $content ) ) { $messages[] = array( 'role' => $message['role'], 'content' => $content ); }
			}
			return $messages;
		}

		/** @return array{0:WP_Agent_Conversation_Store,1:WP_Agent_Workspace_Scope,2:int}|WP_Error */
		private static function context( ?string $session_id = null ) {
			if ( null !== $session_id && ! self::valid_id( $session_id ) ) {
				return new WP_Error( 'wp_coding_agents_session_invalid_id', 'Session ID must be 1-191 characters of letters, digits, ".", "_", ":" or "-".' );
			}
			$user_id = get_current_user_id();
			if ( $user_id <= 0 ) { return new WP_Error( 'wp_coding_agents_session_no_user', 'Run as the current user (--user=<user>).' ); }
			if ( ! class_exists( WP_Agent_Conversation_Sessions::class ) ) { return new WP_Error( 'wp_coding_agents_session_no_agents_api', 'Agents API is not loaded on this site.' ); }
			$store = WP_Agent_Conversation_Sessions::get_store();
			if ( ! $store instanceof WP_Agent_Conversation_Store ) { return new WP_Error( 'wp_coding_agents_session_no_store', 'No Agents API conversation store is registered on this site.' ); }
			return array( $store, WP_Agent_Workspace_Scope::from_parts( 'site', (string) get_current_blog_id() ), $user_id );
		}

		private static function table(): string {
			global $wpdb;
			return $wpdb->prefix . self::TABLE_SUFFIX;
		}

		private static function install( bool $migrating = false ): bool {
			global $wpdb;
			$version = (int) get_option( self::SCHEMA_OPTION, 0 );
			// Existing layouts are readable by session ID. Only migrate upgrades them.
			if ( self::SCHEMA_VERSION === $version || ( ! $migrating && $version > 0 ) ) { return true; }
			$table = self::table();
			if ( ! $migrating && $table === $wpdb->get_var( $wpdb->prepare( 'SHOW TABLES LIKE %s', $wpdb->esc_like( $table ) ) ) ) {
				return true;
			}
			$charset = $wpdb->get_charset_collate();
			$sql = "CREATE TABLE {$table} (
				id bigint unsigned NOT NULL AUTO_INCREMENT,
				session_id varchar(191) NOT NULL,
				encoding varchar(32) NOT NULL,
				bytes bigint unsigned NOT NULL,
				sha256 char(64) NOT NULL,
				session longtext NOT NULL,
				pushed_messages bigint unsigned DEFAULT NULL,
				created_at datetime NOT NULL,
				updated_at datetime NOT NULL,
				PRIMARY KEY  (id),
				UNIQUE KEY session_id (session_id)
			) {$charset};";
			require_once ABSPATH . 'wp-admin/includes/upgrade.php';
			dbDelta( $sql );
			if ( 'pushed_messages' !== $wpdb->get_var( $wpdb->prepare( 'SHOW COLUMNS FROM %i LIKE %s', $table, 'pushed_messages' ) ) ) { return false; }
			if ( ! $migrating ) { update_option( self::SCHEMA_OPTION, self::SCHEMA_VERSION, false ); }
			return true;
		}

		private static function database_error(): WP_Error {
			return new WP_Error( 'wp_coding_agents_session_db_error', 'Could not query the runtime session database.' );
		}

		private static function has_legacy_column(): bool {
			global $wpdb;
			return 'conversation' === $wpdb->get_var( $wpdb->prepare( 'SHOW COLUMNS FROM %i LIKE %s', self::table(), 'conversation' ) );
		}

		private static function drop_legacy_columns(): bool {
			global $wpdb;
			return false !== $wpdb->query( $wpdb->prepare( 'ALTER TABLE %i DROP INDEX user_conversation, DROP COLUMN conversation, DROP COLUMN user_id', self::table() ) );
		}

		private static function save_payload( string $session_id, array $stored, ?int $legacy_user_id, ?int $pushed ): bool {
			global $wpdb;
			$now = gmdate( 'Y-m-d H:i:s' );
			$data = array(
				'session_id' => $session_id,
				'encoding'   => (string) ( $stored['encoding'] ?? 'gzip+base64' ),
				'bytes'      => (int) ( $stored['bytes'] ?? 0 ),
				'sha256'     => (string) ( $stored['sha256'] ?? '' ),
				'session'    => $stored['session'],
				'updated_at' => $now,
				'created_at' => $now,
			);
			if ( null !== $legacy_user_id ) {
				$data['conversation'] = $session_id;
				$data['user_id'] = $legacy_user_id;
			}
			// Metadata-only legacy payloads have no projection cursor yet.
			if ( null === $pushed ) { return 1 === $wpdb->insert( self::table(), $data ); }
			return false !== $wpdb->query( $wpdb->prepare(
				'INSERT INTO %i (session_id, encoding, bytes, sha256, session, updated_at, created_at, pushed_messages) VALUES (%s, %s, %d, %s, %s, %s, %s, %d)
				ON DUPLICATE KEY UPDATE encoding = VALUES(encoding), bytes = VALUES(bytes), sha256 = VALUES(sha256), session = VALUES(session), updated_at = VALUES(updated_at), pushed_messages = VALUES(pushed_messages)',
				self::table(), ...array_values( $data + array( 'pushed_messages' => $pushed ) )
			) );
		}

		private static function valid_id( string $session_id ): bool {
			// Keep accepting the full range of IDs from the old runtime store.
			return 1 === preg_match( '/^[A-Za-z0-9._:-]{1,191}$/D', $session_id );
		}

		private static function payload_marker( string $session_id, string $created_at ): string {
			// Agents API accepts client metadata, so a client-set flag is not enough.
			return wp_hash( $session_id . '|' . $created_at, 'wp-coding-agents-runtime-file' );
		}

		private static function has_payload( array $session ): bool {
			$marker = $session['metadata'][ self::HAS_PAYLOAD_KEY ] ?? null;
			return is_string( $marker ) && hash_equals( self::payload_marker( $session['session_id'], $session['created_at'] ?? '' ), $marker );
		}

		private static function forbidden(): WP_Error {
			return new WP_Error( 'wp_coding_agents_session_forbidden', 'The current user cannot access this session.' );
		}

		private static function may_access( WP_Agent_Conversation_Store $store, WP_Agent_Workspace_Scope $scope, int $user_id, string $session_id, array $session, bool $write ): bool {
			if ( $session_id !== ( $session['session_id'] ?? null ) ) { return false; }
			$user = array( 'type' => 'user', 'key' => (string) $user_id );
			if ( null !== WP_Agent_Conversation_Sessions::get_owned_session( $store, $session_id, $scope, $user ) ) { return true; }
			$owner = agents_conversation_sessions_row_owner( $session );
			if ( WP_Agent_Channel_Owner_Access::OWNER_TYPE !== ( $owner['type'] ?? null ) ) { return false; }
			$owned = WP_Agent_Conversation_Sessions::get_owned_session( $store, $session_id, $scope, $owner );
			if ( null === $owned ) { return false; }
			$principal = WP_Agent_Execution_Principal::user_session( $user_id, 'wp-coding-agents', WP_Agent_Execution_Principal::REQUEST_CONTEXT_CLI );
			$access = new WP_Agent_Channel_Owner_Access();
			return $write ? $access->can_append( $principal, $owner, $owned ) : $access->can_read( $principal, $owner, $owned );
		}

		/** Both MySQL/MariaDB and WordPress's SQLite integration store metadata as JSON text. */
		private static function legacy_field( string $path ): string {
			return "JSON_EXTRACT(CASE WHEN JSON_VALID(s.metadata) THEN s.metadata ELSE '{}' END, '{$path}')";
		}
	}
}
