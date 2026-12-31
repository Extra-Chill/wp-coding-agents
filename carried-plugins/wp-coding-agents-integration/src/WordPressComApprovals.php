<?php
/**
 * Lets a person decide a bot's pending actions through WordPress.com.
 *
 * Agents API takes a decision only from a request that proves who made it: a signed-in browser or
 * an application password. A client that reaches the site through WordPress.com has neither. Its
 * request is signed with the person's own Jetpack connection, which proves the same thing.
 *
 * @package WpCodingAgents\Integration
 */

declare(strict_types=1);

namespace WpCodingAgents\Integration;

use AgentsAPI\AI\WP_Agent_Execution_Principal as Principal;
use Automattic\Jetpack\Connection\Rest_Authentication;

if (!defined('ABSPATH')) {
	exit;
}

final class WordPressComApprovals {
	/** Only these: elsewhere in Agents API, a principal also picks which agent a request is for. */
	const ROUTE = '#^/wp-abilities/v1/abilities/(agents/(list-pending-actions|get-pending-action|resolve-pending-action|get-approval-mode|set-approval-mode)|wp-coding-agents/private-turn)/run/?$#D';

	/** @var array{\WP_REST_Request, \Closure}|null The request being answered, and its filter. */
	private static ?array $current = null;

	public static function register(): void {
		add_filter('rest_request_before_callbacks', array(self::class, 'begin'), 10, 3);
		add_filter('rest_request_after_callbacks', array(self::class, 'end'), 10, 3);
	}

	/**
	 * @param mixed $response
	 * @param mixed $handler
	 * @return mixed
	 */
	public static function begin($response, $handler, \WP_REST_Request $request) {
		$user_id = get_current_user_id();
		if (null === self::$current && $user_id > 0 && preg_match(self::ROUTE, $request->get_route())
			&& class_exists(Principal::class) && class_exists(Rest_Authentication::class) && Rest_Authentication::is_signed_with_user_token()
		) {
			$filter = static fn($principal) => $principal ?? Principal::user_session($user_id, '__wordpress_user__', Principal::REQUEST_CONTEXT_REST);
			add_filter('agents_api_execution_principal', $filter, 20);
			self::$current = array($request, $filter);
		}
		return $response;
	}

	/**
	 * @param mixed $response
	 * @param mixed $handler
	 * @return mixed
	 */
	public static function end($response, $handler, \WP_REST_Request $request) {
		if (null !== self::$current && self::$current[0] === $request) {
			remove_filter('agents_api_execution_principal', self::$current[1], 20);
			self::$current = null;
		}
		return $response;
	}
}
