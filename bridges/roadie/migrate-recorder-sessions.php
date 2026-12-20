<?php
/** Move legacy Roadie sessions in bounded pages during bridge reconciliation. */

use AgentsAPI\Core\Database\Chat\WP_Agent_Channel_Store;
use AgentsAPI\Core\Database\Chat\WP_Agent_Table_Conversation_Store;

if ( ! defined( 'WP_CLI' ) || ! WP_CLI || PHP_SAPI !== 'cli' ) {
	return;
}

if ( ! method_exists( WP_Agent_Channel_Store::class, 'upsert_channel' ) ||
	! method_exists( WP_Agent_Channel_Store::class, 'record_message_authors' ) ||
	! method_exists( WP_Agent_Table_Conversation_Store::class, 'set_session_owner' ) ) {
	echo "unsupported\n";
	return;
}

( static function ( array $args ): void {
	if ( 3 !== count( $args ) || '' === $args[0] || '' === $args[1] || ! ctype_digit( $args[2] ) ) {
		WP_CLI::error( 'Provide the legacy recorder login, agent slug, and cursor (start at 0).' );
		return;
	}

	global $wpdb;
	$user = get_user_by( 'login', $args[0] );
	if ( ! $user && ctype_digit( $args[0] ) ) {
		$user = get_user_by( 'id', (int) $args[0] );
	}
	if ( ! $user ) {
		WP_CLI::error( 'Legacy recorder user not found.' );
		return;
	}

	$agent    = $args[1];
	$cursor   = (int) $args[2];
	$limit    = 100;
	$store    = new WP_Agent_Table_Conversation_Store();
	$channels = new WP_Agent_Channel_Store();
	$old      = array( 'type' => 'user', 'key' => (string) $user->ID );
	if ( ! $store->maybe_install_schema() || ! $channels->maybe_install_schema() ) {
		WP_CLI::error( 'Could not initialize the Agents API conversation and channel tables.' );
		return;
	}

	// Use a keyset cursor: moving a row removes it from this query's result set.
	// phpcs:ignore WordPress.DB.DirectDatabaseQuery.DirectQuery, WordPress.DB.DirectDatabaseQuery.NoCaching -- CLI migration must read current rows.
	$rows = $wpdb->get_results(
		$wpdb->prepare(
			'SELECT id, session_id, agent_slug, metadata FROM %i WHERE workspace_type = %s AND workspace_id = %s AND owner_type = %s AND owner_key = %s AND agent_slug = %s AND id > %d ORDER BY id ASC LIMIT %d',
			$store->table_name(),
			'site',
			(string) get_current_blog_id(),
			$old['type'],
			$old['key'],
			$agent,
			$cursor,
			$limit
		),
		ARRAY_A
	);
	if ( $wpdb->last_error ) {
		WP_CLI::error( 'Could not read legacy recorder sessions.' );
		return;
	}

	$moved = 0;
	$failed = 0;
	foreach ( $rows as $row ) {
		$cursor   = (int) $row['id'];
		$metadata = json_decode( $row['metadata'], true );
		$platform = $metadata['platform'] ?? null;
		$external = $metadata['channel_id'] ?? null;
		if ( $row['agent_slug'] !== $agent || ( $metadata['agent_slug'] ?? $agent ) !== $agent || 'roadie' !== ( $metadata['source'] ?? null ) ||
			! is_string( $platform ) || '' === $platform || ! is_string( $external ) || '' === $external ) {
			continue;
		}

		$kind = in_array( $metadata['channel_kind'] ?? $metadata['channel_type'] ?? null, array( 'direct', 'dm' ), true ) || true === ( $metadata['is_dm'] ?? false ) ? 'direct' : 'channel';
		// Do not overwrite richer channel data already recorded by a connector.
		$channel = $channels->upsert_channel( $platform, $external, '', $kind, only_create: true );
		if ( ! $channel ) {
			++$failed;
			continue;
		}
		$id = (int) $channel['id'];
		if ( $store->set_session_owner( $row['session_id'], array( 'type' => 'channel', 'key' => (string) $id ), $old, static fn( array $messages ): bool => $channels->record_message_authors( $id, $messages ) ) ) {
			++$moved;
		} else {
			++$failed;
		}
	}

	printf( "%d %d %d\n", count( $rows ) === $limit ? $cursor : 0, $moved, $failed );
} )( $args );
