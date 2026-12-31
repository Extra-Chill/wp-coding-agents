<?php
/**
 * Run: AGENTS_API_DIR=<agents-api checkout> php tests/smoke-wordpress-com-approvals.php
 *
 * @package WpCodingAgents
 */

declare(strict_types=1);

namespace Automattic\Jetpack\Connection {
	class Rest_Authentication {
		public static bool $signed = true;
		public static function is_signed_with_user_token(): bool {
			return self::$signed;
		}
	}
}

namespace {
	define('ABSPATH', __DIR__);

	class WP_REST_Request {
		public function __construct(private string $route) {}
		public function get_route(): string {
			return $this->route;
		}
	}

	$filters = array();
	$user_id = 7;
	function get_current_user_id(): int {
		return $GLOBALS['user_id'];
	}
	function add_filter(string $hook, callable $callback, int $priority = 10): void {
		$GLOBALS['filters'][$hook][] = $callback;
	}
	function remove_filter(string $hook, callable $callback, int $priority = 10): void {
		$GLOBALS['filters'][$hook] = array_filter($GLOBALS['filters'][$hook], static fn($added) => $added !== $callback);
	}
	function apply_filters(string $hook, $value, ...$args) {
		foreach ($GLOBALS['filters'][$hook] ?? array() as $callback) {
			$value = $callback($value, ...$args);
		}
		return $value;
	}

	$agents_api = getenv('AGENTS_API_DIR') ?: dirname(__DIR__, 2) . '/agents-api';
	if (!is_dir($agents_api)) {
		echo "skip: no Agents API checkout\n";
		exit(0);
	}
	require $agents_api . '/src/Runtime/class-wp-agent-execution-principal.php';
	require __DIR__ . '/../carried-plugins/wp-coding-agents-integration/src/WordPressComApprovals.php';

	use Automattic\Jetpack\Connection\Rest_Authentication;
	use AgentsAPI\AI\WP_Agent_Execution_Principal as Principal;

	WpCodingAgents\Integration\WordPressComApprovals::register();

	// The person Agents API sees while the site answers a request, and afterwards.
	$people = static function (string $ability): array {
		$request = new WP_REST_Request("/wp-abilities/v1/abilities/{$ability}/run/");
		apply_filters('rest_request_before_callbacks', null, array(), $request);
		$during = Principal::resolve();
		apply_filters('rest_request_after_callbacks', null, array(), $request);
		return array($during?->acting_user_id, Principal::resolve()?->acting_user_id);
	};

	$cases = array(
		'a person signed in through WordPress.com decides as themselves' => array('agents/resolve-pending-action', true, 7, array(7, null)),
		'and chooses whether they are asked'                             => array('agents/set-approval-mode', true, 7, array(7, null)),
		'and says their own message starts a private turn'                 => array('wp-coding-agents/private-turn', true, 7, array(7, null)),
		'other abilities keep choosing their own principal'              => array('agents/chat', true, 7, array(null, null)),
		'a request without the person\'s own signature proves nobody'    => array('agents/resolve-pending-action', false, 7, array(null, null)),
		'a request from nobody proves nobody'                            => array('agents/resolve-pending-action', true, 0, array(null, null)),
	);
	foreach ($cases as $name => list($ability, Rest_Authentication::$signed, $user_id, $expected)) {
		if ($expected !== $people($ability)) {
			fwrite(STDERR, "FAIL: {$name}\n");
			exit(1);
		}
		echo "ok - {$name}\n";
	}
}
