<?php
/**
 * Run: AGENTS_API_DIR=<agents-api checkout> php tests/smoke-agent-turn-tools.php
 *
 * @package WpCodingAgents
 */

declare(strict_types=1);

namespace DataMachine\Core\Database\Agents {
	class Agents {
		public function get_by_slug(string $slug): ?array {
			$id = array_search($slug, array_keys($GLOBALS['policies']), true);
			return false === $id ? null : array('agent_id' => $id + 1);
		}
	}
}

namespace DataMachine\Engine\AI\Tools\Policy {
	class DataMachineAgentToolPolicyProvider {
		public function getForAgent(int $id): ?array {
			return array_values($GLOBALS['policies'])[$id - 1];
		}
	}
}

namespace {
	define('ABSPATH', __DIR__);

	class WP_Error {}
	function current_user_can(string $capability): bool {
		return $GLOBALS['is_admin'];
	}
	function get_current_user_id(): int {
		return 1;
	}
	class WpCodingAgents_Runtime_Chat {
		public static function has_runtime(string $slug): bool {
			return true;
		}
	}
	function is_wp_error($value): bool {
		return $value instanceof WP_Error;
	}
	function wp_has_ability(string $name): bool {
		return true;
	}
	// The site's tools the agent has; one is named like a tool of the runtime.
	function wp_get_ability(string $name): object {
		return new class() {
			public function get_input_schema(): array {
				return array('type' => 'object');
			}
			public function execute(array $input) {
				return $GLOBALS['listing'] ? array('tools' => array_merge(array(array('name' => 'agent_memory'), array('name' => 'bash')), $input['site_abilities'] ? array(array('name' => 'wpab__shop__list-orders')) : array())) : new WP_Error();
			}
		};
	}

	$agents_api = getenv('AGENTS_API_DIR') ?: dirname(__DIR__, 2) . '/agents-api';
	if (!is_dir($agents_api)) {
		echo "skip: no Agents API checkout\n";
		exit(0);
	}
	require $agents_api . '/src/Tools/class-wp-agent-tool-policy.php';
	require $agents_api . '/src/Tools/class-wp-agent-tool-policy-filter.php';
	require __DIR__ . '/../carried-plugins/wp-coding-agents-integration/src/AgentTurnTools.php';

	use WpCodingAgents\Integration\AgentTurnTools;

	$policies = array(
		'open'   => null,
		'looker' => array('mode' => 'allow', 'tools' => array('read', 'agent_memory')),
		'denied' => array('mode' => 'deny', 'tools' => array('bash')),
	);
	$cases = array(
		'an agent without a policy is not limited'               => array('open', null, true, null),
		'an administrator gets the agent\'s tools and abilities' => array('looker', null, true, array('read', 'agent_memory', 'wpab__shop__list-orders')),
		'a person\'s own limit still counts'                      => array('looker', array('read', 'edit'), true, array('read')),
		'a person with no tools gets none'                       => array('looker', array(), true, array()),
		'a denied tool stays denied under the site\'s own name'   => array('denied', null, true, array('read', 'grep', 'find', 'ls', 'edit', 'write', 'agent_memory', 'wpab__shop__list-orders')),
		'site tools that can\'t be listed are left out'           => array('looker', null, false, array('read')),
	);
	foreach ($cases as $name => list($agent, $person, $listing, $expected)) {
		$is_admin = array() !== $person;
		$actual = AgentTurnTools::limit($person, array('agent' => $agent));
		if ($expected !== $actual) {
			fwrite(STDERR, "FAIL: {$name}: " . json_encode($actual) . "\n");
			exit(1);
		}
		echo "ok - {$name}\n";
	}
}
