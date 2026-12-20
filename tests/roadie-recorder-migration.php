<?php
/** Exercise the WP-CLI migration with stand-ins for wpdb and the Agents API stores. */

namespace AgentsAPI\Core\Database\Chat {
	class WP_Agent_Channel_Store {
		public function maybe_install_schema() {
			return true;
		}

		public function upsert_channel( $connector, $external_id, $name, $kind, $parent_id = null, $metadata = array(), $only_create = false ) {
			\check( '' === $name && $only_create, 'Migration must leave existing channel details alone.' );
			$key = "$connector:$external_id";
			return $GLOBALS['channels'][ $key ] ??= array( 'id' => count( $GLOBALS['channels'] ) + 1, 'kind' => $kind );
		}

		public function record_message_authors( $id, $messages ) {
			$GLOBALS['authors'][ $id ] = array_column( $messages, 'author' );
			return true;
		}
	}

	class WP_Agent_Table_Conversation_Store {
		public function maybe_install_schema() {
			return true;
		}

		public function table_name() {
			return 'wp_agent_conversation_sessions';
		}

		public function set_session_owner( $session_id, $owner, $expected_owner, $record_authors ) {
			$row = &$GLOBALS['rows'][ $session_id ];
			\check( $expected_owner === array( 'type' => $row['owner_type'], 'key' => $row['owner_key'] ), 'Expected owner must match.' );
			if ( ! $record_authors( $row['messages'] ) ) {
				return false;
			}
			$row['owner_type'] = $owner['type'];
			$row['owner_key']  = $owner['key'];
			return true;
		}
	}
}

namespace {
	function check( $condition, $message ) {
		if ( ! $condition ) {
			throw new RuntimeException( $message );
		}
	}

	function get_user_by( $field, $value ) {
		return 'login' === $field && 'recorder' === $value ? (object) array( 'ID' => 7 ) : false;
	}

	function get_current_blog_id() {
		return 1;
	}

	define( 'ARRAY_A', 'ARRAY_A' );
	$wpdb = new class() {
		public $last_error = '';

		public function prepare( $sql, ...$parameters ) {
			check( str_contains( $sql, 'id > %d ORDER BY id ASC LIMIT %d' ), 'Use an ordered, bounded keyset query.' );
			return $parameters;
		}

		public function get_results( $parameters, $format ) {
			list( $table, $workspace_type, $workspace_id, $owner_type, $owner_key, $agent, $cursor, $limit ) = $parameters;
			check( 'wp_agent_conversation_sessions' === $table && 'site' === $workspace_type && '1' === $workspace_id && ARRAY_A === $format, 'Query the local site workspace.' );
			return array_slice(
				array_filter( $GLOBALS['rows'], static fn( $row ) => $row['id'] > $cursor && $row['owner_type'] === $owner_type && $row['owner_key'] === $owner_key && $row['agent_slug'] === $agent ),
				0,
				$limit
			);
		}
	};

	$channels = array( 'discord:existing' => array( 'id' => 1, 'name' => 'Already named', 'kind' => 'channel' ) );
	$authors  = array();
	$rows     = array();
	for ( $i = 1; $i <= 105; ++$i ) {
		$rows[ "session-$i" ] = array(
			'id'          => $i,
			'session_id'  => "session-$i",
			'owner_type'  => 'user',
			'owner_key'   => 104 === $i ? '8' : '7',
			'agent_slug'  => 105 === $i ? 'another-agent' : 'franklin',
			'metadata'    => json_encode(
				array(
					'source'       => $i <= 99 ? 'other' : 'roadie',
					'platform'     => 'discord',
					'channel_id'   => 100 === $i ? 'dm' : 'existing',
					'channel_kind' => 100 === $i ? 'direct' : 'channel',
					'agent_slug'   => 103 === $i ? 'another-agent' : 'franklin',
				)
			),
			'messages'    => array( array( 'author' => 'U1' ) ),
			'parent'      => 'unchanged',
		);
	}

	function run_migration( $cursor ) {
		$args = array( 'recorder', 'franklin', (string) $cursor );
		ob_start();
		require __DIR__ . '/../bridges/roadie/migrate-recorder-sessions.php';
		return trim( ob_get_clean() );
	}

	check( '' === run_migration( 0 ) && 'user' === $rows['session-100']['owner_type'], 'No migration outside WP-CLI.' );
	define( 'WP_CLI', true );
	check( '100 1 0' === run_migration( 0 ), 'First batch must return the next cursor.' );
	check( '0 2 0' === run_migration( 100 ), 'Second batch must migrate remaining matches.' );
	check( '103 0 0' === run_migration( 0 ) && '0 0 0' === run_migration( 103 ), 'Rerunning must be a no-op.' );
	check( 'direct' === $channels['discord:dm']['kind'], 'DMs retain their kind.' );
	check( 'Already named' === $channels['discord:existing']['name'], 'Existing channel details are preserved.' );
	check( '2' === $rows['session-100']['owner_key'] && array( 'U1' ) === $authors[2], 'Move the DM and backfill its author.' );
	check( '1' === $rows['session-101']['owner_key'] && array( 'U1' ) === $authors[1], 'Move a public thread and backfill its author.' );
	check( 'unchanged' === $rows['session-102']['parent'], 'Thread lineage stays intact.' );
	foreach ( array( 99, 103, 104, 105 ) as $i ) {
		check( 'user' === $rows[ "session-$i" ]['owner_type'], 'Leave unrelated sessions untouched.' );
	}
	echo "PASS: Roadie recorder legacy session migration\n";
}
