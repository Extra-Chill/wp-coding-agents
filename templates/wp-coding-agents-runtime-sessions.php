<?php
/**
 * Plugin Name: wp-coding-agents - runtime sessions
 * Description: Persists runtime session files in the site's Agents API conversation store. Managed by wp-coding-agents.
 *
 * `wp coding-agents session push <conversation>` reads the runtime's session
 * file on stdin and upserts it into one conversation session owned by the
 * current user and keyed by `<conversation>` in a site-local runtime table.
 * `wp coding-agents session pull <conversation>` writes the stored file back
 * to stdout, byte for byte, or exits with status 3 when there is none.
 *
 * The raw file is opaque: it is gzip-compressed, base64-encoded and kept in
 * the runtime table with its SHA-256. Plain user and assistant text from Pi
 * JSONL message entries is projected into the store's `messages` so other
 * clients can read the history. Session metadata publishes `runtime_conversation`
 * but no longer holds the file. Agents API still hides the legacy private key.
 *
 * After syncing this plugin, setup and upgrade run `wp coding-agents session
 * migrate` in bounded background batches on sites with the Agents API table
 * store. A later run picks up unfinished work. Completed sites skip the
 * metadata scan. Migration covers all users on the selected site. List and
 * pull include unmigrated table-store conversations, and push moves the
 * conversation it updates.
 */

declare( strict_types = 1 );

use AgentsAPI\AI\WP_Agent_Message;
use AgentsAPI\Core\Database\Chat\WP_Agent_Conversation_Sessions;
use AgentsAPI\Core\Database\Chat\WP_Agent_Conversation_Store;
use AgentsAPI\Core\Database\Chat\WP_Agent_Conversation_Summary_Store;
use AgentsAPI\Core\Database\Chat\WP_Agent_Table_Conversation_Store;
use AgentsAPI\Core\Workspace\WP_Agent_Workspace_Scope;

defined( 'ABSPATH' ) || exit;

if ( ! class_exists( 'WpCodingAgents_Runtime_Sessions', false ) ) {
	class WpCodingAgents_Runtime_Sessions {
		public const META_KEY = 'wp_coding_agents_runtime';
		public const EXIT_NOT_FOUND = 3;
		/** Encoded payload cap; keeps one write under MariaDB's default 16 MiB packet. */
		public const MAX_ENCODED_BYTES = 12582912;
		private const PAGE_SIZE = 50;
		private const TABLE_SUFFIX = 'wp_coding_agents_runtime_sessions';
		private const SCHEMA_VERSION = 2;
		private const APPEND_BATCH_SIZE = 100;
		private const SCHEMA_OPTION = 'wp_coding_agents_runtime_sessions_schema';
		private const MIGRATED_OPTION = 'wp_coding_agents_runtime_sessions_migrated';

		private static bool $resolving_host_store = false;

		public static function register(): void {
			add_filter( 'agents_api_enable_default_conversation_store', array( self::class, 'enable_default_store' ) );
			add_filter( 'agents_conversation_session_private_metadata_keys', static function ( $keys ): array {
				$keys = is_array( $keys ) ? $keys : array();
				$keys[] = self::META_KEY;
				return $keys;
			} );
			if ( defined( 'WP_CLI' ) && WP_CLI ) {
				$conversation = array( 'type' => 'positional', 'name' => 'conversation', 'description' => 'Runtime conversation ID.' );
				WP_CLI::add_command( 'coding-agents session push', array( self::class, 'cli_push' ), array(
					'shortdesc' => 'Store the runtime session file read from stdin.',
					'synopsis'  => array(
						$conversation,
						array( 'type' => 'flag', 'name' => 'porcelain', 'optional' => true, 'description' => 'Print only the session ID.' ),
						array( 'type' => 'assoc', 'name' => 'agent', 'optional' => true, 'description' => 'Attribute assistant messages to this agent slug.' ),
					),
				) );
				WP_CLI::add_command( 'coding-agents session pull', array( self::class, 'cli_pull' ), array(
					'shortdesc' => 'Write the stored runtime session file to stdout; exit 3 when none is stored.',
					'synopsis'  => array( $conversation ),
				) );
				WP_CLI::add_command( 'coding-agents session list', array( self::class, 'cli_list' ), array(
					'shortdesc' => 'Print the ID of each conversation with a stored runtime session, one per line.',
				) );
				WP_CLI::add_command( 'coding-agents session migrate', array( self::class, 'cli_migrate' ), array(
					'shortdesc' => 'Move a batch of legacy runtime payloads out of session metadata for this site.',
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

		public static function cli_push( array $args, array $assoc ): void {
			$raw = stream_get_contents( STDIN );
			$agent_slug = $assoc['agent'] ?? '';
			if ( ! is_string( $agent_slug ) ) { WP_CLI::error( 'Use --agent=<slug> to attribute assistant messages.' ); }
			$result = self::push( (string) ( $args[0] ?? '' ), false === $raw ? '' : $raw, $agent_slug );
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

		public static function cli_migrate( array $args, array $assoc ): void {
			if ( ! defined( 'WP_CLI' ) || ! WP_CLI ) { return; }
			$batch = filter_var( $assoc['batch'] ?? self::PAGE_SIZE, FILTER_VALIDATE_INT, array( 'options' => array( 'min_range' => 1 ) ) );
			if ( false === $batch ) { WP_CLI::error( '--batch must be a positive integer.' ); }
			if ( 'done' === get_option( self::MIGRATED_OPTION ) ) {
				WP_CLI::line( 'Migrated: 0. Remaining: 0.' );
				return;
			}
			$store = class_exists( WP_Agent_Conversation_Sessions::class ) ? WP_Agent_Conversation_Sessions::get_store() : null;
			if ( ! $store instanceof WP_Agent_Table_Conversation_Store ) { WP_CLI::error( 'Migration requires the Agents API table store.' ); }
			if ( ! self::install() ) { WP_CLI::error( self::database_error()->get_error_message() ); }

			global $wpdb;
			$where = "workspace_type = 'site' AND workspace_id = %s AND owner_type = 'user' AND " . self::legacy_field( 'session' ) . ' IS NOT NULL';
			$table = $store->table_name();
			$site = (string) get_current_blog_id();
			// Fetch only IDs as a batch; at most one raw blob is loaded into PHP at a time.
			$ids = $wpdb->get_col( $wpdb->prepare( "SELECT id FROM %i WHERE {$where} ORDER BY id LIMIT %d", $table, $site, $batch ) );
			if ( '' !== $wpdb->last_error ) { WP_CLI::error( self::database_error()->get_error_message() ); }
			$moved = 0;
			foreach ( $ids as $id ) {
				if ( self::migrate_row( $table, (int) $id ) ) {
					++$moved;
				} else {
					WP_CLI::warning( "Could not migrate Agents API row {$id}; its metadata was left intact." );
				}
			}
			$remaining = $wpdb->get_var( $wpdb->prepare( "SELECT COUNT(*) FROM %i WHERE {$where}", $table, $site ) );
			if ( null === $remaining ) { WP_CLI::error( self::database_error()->get_error_message() ); }
			// Agents API may still have posts to import in subsequent CLI invocations.
			if ( 0 === (int) $remaining && 'done' === get_option( WP_Agent_Table_Conversation_Store::MIGRATION_OPTION ) ) {
				update_option( self::MIGRATED_OPTION, 'done', false );
			}
			WP_CLI::line( sprintf( 'Migrated: %d. Remaining: %d.', $moved, $remaining ) );
			if ( $moved !== count( $ids ) ) { WP_CLI::error( 'Some legacy sessions could not be migrated.' ); }
		}

		private static function migrate_row( string $table, int $id ): bool {
			global $wpdb;
			$row = $wpdb->get_row( $wpdb->prepare( 'SELECT owner_key, session_id, metadata FROM %i WHERE id = %d', $table, $id ), ARRAY_A );
			if ( ! is_array( $row ) ) { return '' === $wpdb->last_error; }
			$metadata = json_decode( $row['metadata'], true );
			$stored = $metadata[ self::META_KEY ] ?? null;
			if ( ! isset( $stored['session'] ) ) { return true; } // A push or another migration already cleaned it up.
			$conversation = $stored['conversation'] ?? '';
			$user_id = (int) $row['owner_key'];
			if ( ! is_string( $conversation ) || ! self::valid_conversation( $conversation ) || $user_id <= 0 || ! is_string( $stored['session'] ) ) { return false; }
			$linked = self::find( $user_id, $conversation );
			if ( is_wp_error( $linked ) ) { return false; }
			if ( null === $linked ) {
				if ( ! self::save_payload( $user_id, $conversation, $row['session_id'], $stored, false ) ) { return false; }
			} elseif ( $row['session_id'] !== $linked['session_id'] ) {
				return false; // Never discard a blob belonging to a conflicting session.
			}
			// Don't rewrite the transcript or its timestamps. Compare the old metadata
			// so an overlapping push or metadata update isn't overwritten.
			$small = wp_json_encode( self::small_metadata( $metadata, $conversation ) );
			return false !== $small && 1 === $wpdb->query( $wpdb->prepare(
				'UPDATE %i SET metadata = %s WHERE id = %d AND metadata = %s',
				$table, $small, $id, $row['metadata']
			) );
		}

		/** @return array{session_id:string,created:bool}|WP_Error */
		public static function push( string $conversation, string $raw, string $agent_slug = '' ) {
			$context = self::context( $conversation );
			if ( is_wp_error( $context ) ) { return $context; }
			if ( ! is_callable( array( WP_Agent_Message::class, 'with_turn_author' ) ) ) {
				return new WP_Error( 'wp_coding_agents_session_agents_api_version', 'Runtime session push requires Agents API 0.32.0 or later.' );
			}
			if ( '' === $raw ) { return new WP_Error( 'wp_coding_agents_session_empty', 'No session data on stdin.' ); }
			$compressed = gzencode( $raw, 9 );
			$encoded = false === $compressed ? '' : base64_encode( $compressed );
			if ( '' === $encoded ) { return new WP_Error( 'wp_coding_agents_session_encode_failed', 'Could not compress the session.' ); }
			if ( strlen( $encoded ) > self::MAX_ENCODED_BYTES ) { return new WP_Error( 'wp_coding_agents_session_too_large', sprintf( 'Compressed session is %d bytes; the limit is %d.', strlen( $encoded ), self::MAX_ENCODED_BYTES ) ); }
			[ $store, $scope, $user_id ] = $context;
			$row = self::find( $user_id, $conversation );
			if ( is_wp_error( $row ) ) { return $row; }
			$session = null === $row ? null : $store->get_session( $row['session_id'], false );
			if ( null !== $row && null === $session && $store instanceof WP_Agent_Table_Conversation_Store ) {
				// Agents API deletion does not notify the runtime table. Remove an
				// orphan only if the linked row is still absent in the active store.
				global $wpdb;
				$deleted = $wpdb->query( $wpdb->prepare(
					'DELETE FROM %i WHERE user_id = %d AND session_id = %s AND NOT EXISTS (SELECT 1 FROM %i WHERE session_id = %s)',
					self::table(), $user_id, $row['session_id'], $store->table_name(), $row['session_id']
				) );
				if ( 1 === $deleted ) { $row = null; }
			}
			if ( null === $row ) { $session = self::find_legacy( $store, $scope, $user_id, $conversation ); }
			if ( is_wp_error( $session ) ) { return $session; }
			if ( ( null !== $row || null !== $session ) && ! self::owns_session( $session, $scope, $user_id ) ) {
				return new WP_Error( 'wp_coding_agents_session_write_failed', 'The linked conversation session is missing or has a different owner.' );
			}
			$metadata = self::small_metadata( $session['metadata'] ?? array(), $conversation );
			$messages = self::project( $raw );
			$created = null === $session;
			// A null cursor means the existing store transcript is the upgrade baseline.
			$pushed = $row['pushed_messages'] ?? $session['message_count'] ?? null;
			if ( null === $pushed && ! $created ) {
				// Some legacy sessions have no count in their summary.
				$transcript = $store->get_session( $session['session_id'] );
				if ( ! is_array( $transcript['messages'] ?? null ) ) {
					return new WP_Error( 'wp_coding_agents_session_write_failed', 'Could not read the existing conversation transcript.' );
				}
				$pushed = count( $transcript['messages'] );
			}
			$session_id = $created ? $store->create_session( $scope, $user_id, '', $metadata ) : (string) $session['session_id'];
			// Compaction or reset starts a shorter projection, not a transcript replacement.
			$pushed = min( (int) $pushed, count( $messages ) );
			$stored = array( 'encoding' => 'gzip+base64', 'bytes' => strlen( $raw ), 'sha256' => hash( 'sha256', $raw ), 'session' => $encoded );
			if ( '' === $session_id || ! self::save_payload( $user_id, $conversation, $session_id, $stored, null !== $row, $pushed ) ) {
				if ( $created && '' !== $session_id ) { $store->delete_session( $session_id ); }
				return new WP_Error( 'wp_coding_agents_session_write_failed', 'The runtime table did not save the session.' );
			}
			$appended = self::append_projection( $store, $session_id, $user_id, $agent_slug, $messages, $pushed );
			if ( is_wp_error( $appended ) ) { return $appended; }
			if ( $store instanceof WP_Agent_Conversation_Summary_Store && ! $store->update_session_summary( $session_id, $metadata, '', '' ) ) {
				return new WP_Error( 'wp_coding_agents_session_write_failed', 'The conversation store did not save the session summary.' );
			}
			if ( $created && array() !== $messages ) { $store->update_title( $session_id, mb_substr( $messages[0]['content'], 0, 80 ) ); }
			return array( 'session_id' => $session_id, 'created' => $created );
		}

		/** @return true|WP_Error */
		private static function append_projection( WP_Agent_Conversation_Store $store, string $session_id, int $user_id, string $agent_slug, array $messages, int $pushed ) {
			global $wpdb;
			// Agents API limits append calls to 100 items. Checkpoint successful
			// batches so a later append failure can resume from the saved cursor.
			while ( $pushed < count( $messages ) ) {
				$batch = array_slice( $messages, $pushed, self::APPEND_BATCH_SIZE );
				foreach ( $batch as $index => $message ) {
					$batch[ $index ] = WP_Agent_Message::with_turn_author( $message, $agent_slug, $user_id );
				}
				if ( ! $store->append_messages( $session_id, $batch ) ) {
					return new WP_Error( 'wp_coding_agents_session_write_failed', 'The conversation store did not append the session messages.' );
				}
				$pushed += count( $batch );
				if ( false === $wpdb->update( self::table(), array( 'pushed_messages' => $pushed ), array( 'session_id' => $session_id, 'user_id' => $user_id ) ) ) {
					return self::database_error();
				}
			}
			return true;
		}

		/** @return string|WP_Error */
		public static function pull( string $conversation ) {
			$context = self::context( $conversation );
			if ( is_wp_error( $context ) ) { return $context; }
			[ $store, $scope, $user_id ] = $context;
			$stored = self::find( $user_id, $conversation, true );
			if ( is_wp_error( $stored ) ) { return $stored; }
			if ( null === $stored ) {
				$session = self::find_legacy( $store, $scope, $user_id, $conversation );
				if ( is_wp_error( $session ) ) { return $session; }
				$stored = $session['metadata'][ self::META_KEY ] ?? null;
			} elseif ( ! self::owns_session( $store->get_session( $stored['session_id'], false ), $scope, $user_id ) ) {
				$stored = null;
			}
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
			global $wpdb;
			if ( ! self::install() ) { return self::database_error(); }
			[ $store, $scope, $user_id ] = $context;
			$where = 'WHERE runtime.user_id = %d';
			$params = array( self::table(), $user_id );
			if ( $store instanceof WP_Agent_Table_Conversation_Store ) {
				$where .= ' AND EXISTS (SELECT 1 FROM %i AS transcript WHERE transcript.session_id = runtime.session_id)';
				$params[] = $store->table_name();
			}
			if ( ! $store instanceof WP_Agent_Table_Conversation_Store || 'done' === get_option( self::MIGRATED_OPTION ) ) {
				$conversations = $wpdb->get_col( $wpdb->prepare( "SELECT runtime.conversation FROM %i AS runtime {$where} ORDER BY runtime.updated_at DESC, runtime.id DESC", ...$params ) );
				return '' === $wpdb->last_error ? $conversations : self::database_error();
			}

			// Read both sources in one snapshot so migration cannot move an ID between reads.
			$sql = "SELECT conversation FROM (
				SELECT runtime.conversation, runtime.updated_at AS updated_at, runtime.id AS row_id, 1 AS is_runtime FROM %i AS runtime {$where}
				UNION ALL
				SELECT " . self::legacy_field( 'conversation' ) . ' AS conversation, updated_gmt AS updated_at, id AS row_id, 0 AS is_runtime
				FROM %i WHERE workspace_type = %s AND workspace_id = %s AND owner_type = %s AND owner_key = %s AND ' . self::legacy_field( 'session' ) . ' IS NOT NULL
			) AS sessions ORDER BY updated_at DESC, is_runtime DESC, row_id DESC';
			array_push( $params, $store->table_name(), $scope->workspace_type, $scope->workspace_id, 'user', (string) $user_id );
			$ids = $wpdb->get_col( $wpdb->prepare( $sql, ...$params ) );
			if ( '' !== $wpdb->last_error ) { return self::database_error(); }
			$conversations = array();
			foreach ( $ids as $id ) {
				// MySQL returns JSON strings with quotes; SQLite returns the bare value.
				if ( is_string( $id ) && str_starts_with( $id, '"' ) ) { $id = json_decode( $id, true ); }
				if ( is_string( $id ) && self::valid_conversation( $id ) ) { $conversations[] = $id; }
			}
			return array_values( array_unique( $conversations, SORT_STRING ) );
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
		private static function context( ?string $conversation = null ) {
			if ( null !== $conversation && ! self::valid_conversation( $conversation ) ) {
				return new WP_Error( 'wp_coding_agents_session_invalid_conversation', 'Conversation ID must be 1-191 characters of letters, digits, ".", "_", ":" or "-".' );
			}
			$user_id = get_current_user_id();
			if ( $user_id <= 0 ) { return new WP_Error( 'wp_coding_agents_session_no_user', 'Run as the owning user (--user=<user>).' ); }
			if ( ! class_exists( WP_Agent_Conversation_Sessions::class ) ) { return new WP_Error( 'wp_coding_agents_session_no_agents_api', 'Agents API is not loaded on this site.' ); }
			$store = WP_Agent_Conversation_Sessions::get_store();
			if ( ! $store instanceof WP_Agent_Conversation_Store ) { return new WP_Error( 'wp_coding_agents_session_no_store', 'No Agents API conversation store is registered on this site.' ); }
			return array( $store, WP_Agent_Workspace_Scope::from_parts( 'site', (string) get_current_blog_id() ), $user_id );
		}

		private static function table(): string {
			global $wpdb;
			return $wpdb->prefix . self::TABLE_SUFFIX;
		}

		private static function install(): bool {
			global $wpdb;
			if ( (int) get_option( self::SCHEMA_OPTION, 0 ) >= self::SCHEMA_VERSION ) { return true; }
			$table = self::table();
			$charset = $wpdb->get_charset_collate();
			$sql = "CREATE TABLE {$table} (
				id bigint unsigned NOT NULL AUTO_INCREMENT,
				user_id bigint unsigned NOT NULL,
				conversation varbinary(191) NOT NULL,
				session_id varchar(191) NOT NULL,
				encoding varchar(32) NOT NULL,
				bytes bigint unsigned NOT NULL,
				sha256 char(64) NOT NULL,
				session longtext NOT NULL,
				pushed_messages bigint unsigned DEFAULT NULL,
				created_at datetime NOT NULL,
				updated_at datetime NOT NULL,
				PRIMARY KEY  (id),
				UNIQUE KEY user_conversation (user_id,conversation),
				UNIQUE KEY session_id (session_id)
			) {$charset};";
			require_once ABSPATH . 'wp-admin/includes/upgrade.php';
			dbDelta( $sql );
			if ( $table !== $wpdb->get_var( $wpdb->prepare( 'SHOW TABLES LIKE %s', $wpdb->esc_like( $table ) ) ) ) { return false; }
			update_option( self::SCHEMA_OPTION, self::SCHEMA_VERSION, false );
			return true;
		}

		private static function database_error(): WP_Error {
			return new WP_Error( 'wp_coding_agents_session_db_error', 'Could not query the runtime session database.' );
		}

		/** @return array<string,mixed>|WP_Error|null */
		private static function find( int $user_id, string $conversation, bool $payload = false ) {
			global $wpdb;
			if ( ! self::install() ) { return self::database_error(); }
			$columns = $payload ? 'session_id, sha256, session' : 'session_id, pushed_messages';
			// A hex literal compares as bytes on both MySQL and SQLite.
			$hex = bin2hex( $conversation );
			$row = $wpdb->get_row( $wpdb->prepare( "SELECT {$columns} FROM %i WHERE user_id = %d AND conversation = X'{$hex}'", self::table(), $user_id ), ARRAY_A );
			return '' === $wpdb->last_error ? $row : self::database_error();
		}

		private static function save_payload( int $user_id, string $conversation, string $session_id, array $stored, bool $update, ?int $pushed = null ): bool {
			global $wpdb;
			$now = gmdate( 'Y-m-d H:i:s' );
			$data = array(
				'encoding'   => (string) ( $stored['encoding'] ?? 'gzip+base64' ),
				'bytes'      => (int) ( $stored['bytes'] ?? 0 ),
				'sha256'     => (string) ( $stored['sha256'] ?? '' ),
				'session'    => $stored['session'],
				'updated_at' => $now,
			);
			if ( null !== $pushed ) { $data['pushed_messages'] = $pushed; }
			$key = array( 'user_id' => $user_id, 'conversation' => $conversation, 'session_id' => $session_id );
			// Never replace a mapping on a unique-key conflict (including concurrent first pushes).
			return $update
				? false !== $wpdb->update( self::table(), $data, array( 'session_id' => $session_id, 'user_id' => $user_id ) )
				: 1 === $wpdb->insert( self::table(), $data + $key + array( 'created_at' => $now ) );
		}

		private static function valid_conversation( string $conversation ): bool {
			return 1 === preg_match( '/^[A-Za-z0-9][A-Za-z0-9._:-]{0,190}$/D', $conversation );
		}

		private static function owns_session( ?array $session, WP_Agent_Workspace_Scope $scope, int $user_id ): bool {
			return $user_id === (int) ( $session['user_id'] ?? 0 ) && $scope->workspace_type === ( $session['workspace_type'] ?? null ) && $scope->workspace_id === ( $session['workspace_id'] ?? null );
		}

		private static function small_metadata( array $metadata, string $conversation ): array {
			unset( $metadata[ self::META_KEY ] );
			$metadata['runtime_conversation'] = $conversation;
			return $metadata;
		}

		/** Both MySQL/MariaDB and WordPress's SQLite integration store metadata as JSON text. */
		private static function legacy_field( string $key ): string {
			return "JSON_EXTRACT(CASE WHEN JSON_VALID(metadata) THEN metadata ELSE '{}' END, '$." . self::META_KEY . ".{$key}')";
		}

		/** @return array<string,mixed>|WP_Error|null */
		private static function find_legacy( WP_Agent_Conversation_Store $store, WP_Agent_Workspace_Scope $scope, int $user_id, string $conversation ) {
			if ( $store instanceof WP_Agent_Table_Conversation_Store ) {
				$state = get_option( self::MIGRATED_OPTION );
				if ( 'done' === $state ) { return null; }
				global $wpdb;
				// A fresh site needs no migration. Check once, after Agents API has
				// finished importing any posts, so new conversations stay keyed there too.
				if ( false === $state && 'done' === get_option( WP_Agent_Table_Conversation_Store::MIGRATION_OPTION ) ) {
					$legacy = $wpdb->get_var( $wpdb->prepare(
						"SELECT 1 FROM %i WHERE workspace_type = 'site' AND workspace_id = %s AND owner_type = 'user' AND " . self::legacy_field( 'session' ) . ' IS NOT NULL LIMIT 1',
						$store->table_name(), $scope->workspace_id
					) );
					if ( '' !== $wpdb->last_error ) { return self::database_error(); }
					// A CLI migration racing this probe may already have marked it done.
					add_option( self::MIGRATED_OPTION, null === $legacy ? 'done' : 'pending', '', false );
					if ( null === $legacy ) { return null; }
				}
				$session_id = $wpdb->get_var( $wpdb->prepare(
					'SELECT session_id FROM %i WHERE workspace_type = %s AND workspace_id = %s AND owner_type = %s AND owner_key = %s AND HEX(' . self::legacy_field( 'conversation' ) . ') = HEX(JSON_EXTRACT(%s, \'$\')) AND ' . self::legacy_field( 'session' ) . ' IS NOT NULL ORDER BY updated_gmt DESC, id DESC LIMIT 1',
					$store->table_name(), $scope->workspace_type, $scope->workspace_id, 'user', (string) $user_id, wp_json_encode( $conversation )
				) );
				if ( '' !== $wpdb->last_error ) { return self::database_error(); }
				$session = null === $session_id ? null : $store->get_session( $session_id, false );
				return self::owns_session( $session, $scope, $user_id ) ? $session : null;
			}
			// Custom and posts stores have no portable metadata query.

			foreach ( self::sessions( $store, $scope, $user_id ) as $session ) {
				if ( $conversation === ( $session['metadata'][ self::META_KEY ]['conversation'] ?? null ) ) { return $session; }
			}
			return null;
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
