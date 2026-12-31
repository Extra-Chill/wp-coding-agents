<?php
/**
 * Keeps a bot to its own tools when a runtime outside WordPress runs it.
 *
 * Data Machine applies an agent's saved `tool_policy` to the turns it runs itself. A runtime with a
 * shell asks for the turn's tools through Agents API. For someone who isn't an administrator,
 * the runtime can offer only site tools mediated by `wp coding-agents tools`.
 *
 * @package WpCodingAgents\Integration
 */

declare(strict_types=1);

namespace WpCodingAgents\Integration;

use AgentsAPI\AI\Abilities\WP_Agent_Ability_Dispatcher;
use AgentsAPI\AI\Approvals\WP_Agent_Pending_Action;
use DataMachine\Abilities\PermissionHelper;
use function AgentsAPI\AI\Connectors\agents_chat_permission;

if (!defined('ABSPATH')) {
	exit;
}

final class AgentTurnTools {
	/** Pi's own tools, as a policy names them. */
	const RUNTIME_TOOLS = array('read', 'grep', 'find', 'ls', 'bash', 'edit', 'write');

	private const LIST_ABILITY = 'datamachine/list-agent-tools';
	private const RUN_ABILITY = 'datamachine/run-agent-tool';

	private static bool $settling = false;

	public static function register(): void {
		add_filter('agents_chat_tools', array(self::class, 'limit'), 20, 2);
		if (defined('WP_CLI') && WP_CLI) {
			$agent = array('type' => 'assoc', 'name' => 'agent', 'description' => 'Agent slug.');
			\WP_CLI::add_command('coding-agents tools list', array(self::class, 'cli_list'), array(
				'shortdesc' => 'Print the site tools an agent may use, as a JSON array.',
				'synopsis'  => array($agent, array('type' => 'flag', 'name' => 'site-abilities', 'optional' => true, 'description' => "Also print the other abilities of the site's plugins the agent may use, marked deferred. A site can have hundreds.")),
			));
			\WP_CLI::add_command('coding-agents tools run', array(self::class, 'cli_run'), array(
				'shortdesc' => 'Run a site tool as an agent, with its parameters as a JSON object on stdin, and print its result.',
				'synopsis'  => array(array('type' => 'positional', 'name' => 'tool', 'description' => 'Tool name.'), $agent),
			));
		}
	}

	/**
	 * Keep administrator policy limits, and offer other chatters only mediated site tools.
	 *
	 * @param mixed                $tools Tools the person asking may use through the agent; null for no limit.
	 * @param array<string, mixed> $input The turn: `agent` is its slug and `session_id` its conversation.
	 * @return mixed
	 */
	public static function limit($tools, $input) {
		$slug   = is_array($input) && is_string($input['agent'] ?? null) ? $input['agent'] : '';
		// Agents API checks the current WordPress user, not a person named in the input.
		if (!current_user_can('manage_options')) {
			// Nothing is offered unless the claimed turn or private turn names this person.
			$session = is_array($input) && is_string($input['session_id'] ?? null) ? $input['session_id'] : '';
			if ('' === $slug || '' === $session || !get_current_user_id() || get_current_user_id() !== \WpCodingAgents_Inbound_Events::turn_asker($slug, $session)
				|| !self::supports_person()
				|| !is_callable(array(PermissionHelper::class, 'run_as_system'))
				|| !\WpCodingAgents_Runtime_Chat::has_runtime($slug)
				|| !agents_chat_permission(array_intersect_key($input, array('agent' => true, 'workspace_id' => true, 'client_id' => true)))) {
				return array();
			}
			// Only read the agent's policy-filtered declarations. The web request cannot use person_id.
			$site = PermissionHelper::run_as_system(static fn() => self::site_tools($slug, true));
			$names = is_wp_error($site) ? array() : array_column($site, 'name');
			return is_array($tools) && $tools ? array_values(array_intersect($tools, $names)) : $names;
		}
		$policy = self::policy($slug);
		if (null === $policy) {
			return $tools;
		}
		$runtime = array_keys((new \WP_Agent_Tool_Policy_Filter())->apply_named_policy(array_fill_keys(self::RUNTIME_TOOLS, array()), $policy));
		$site    = self::site_tools($slug, true);
		$own     = array_merge($runtime, is_wp_error($site) ? array() : array_column($site, 'name'));
		return is_array($tools) ? array_values(array_intersect($tools, $own)) : $own;
	}

	/** @param array<string, string|bool> $assoc */
	public static function cli_list(array $args, array $assoc): void {
		$person = self::turn_person($assoc['agent'], (string) getenv('WP_AGENT_SESSION_ID'));
		if (is_wp_error($person)) {
			\WP_CLI::line('[]');
			return;
		}
		$tools = self::site_tools($assoc['agent'], $person > 0 || !empty($assoc['site-abilities']), $person);
		if ($person > 0 && is_wp_error($tools)) {
			$tools = array();
		}
		if (is_wp_error($tools)) {
			\WP_CLI::error($tools->get_error_message());
		}
		\WP_CLI::line((string) wp_json_encode($tools));
	}

	/**
	 * @param string[]              $args
	 * @param array<string, string> $assoc
	 */
	public static function cli_run(array $args, array $assoc): void {
		$parameters = json_decode((string) stream_get_contents(STDIN), true);
		if (!is_array($parameters)) {
			\WP_CLI::error('The parameters must be a JSON object on stdin.');
		}
		$session_id = (string) getenv('WP_AGENT_SESSION_ID');
		$agent      = $assoc['agent'];
		$asker      = '' === $session_id ? 0 : \WpCodingAgents_Inbound_Events::turn_asker($agent, $session_id);
		$person_id  = self::turn_person($agent, $session_id, $asker);
		if (is_wp_error($person_id) || ($person_id > 0 && in_array($args[0], self::RUNTIME_TOOLS, true))) {
			$error = is_wp_error($person_id) ? $person_id->get_error_message() : 'This turn cannot use runtime tools.';
			\WP_CLI::line((string) wp_json_encode(array('success' => false, 'error' => $error)));
			return;
		}
		$input = array('agent_slug' => $agent, 'tool' => $args[0], 'parameters' => $parameters);
		if ($person_id > 0) {
			$input['person_id'] = $person_id;
		}
		$person = static function (int $user_id, WP_Agent_Pending_Action $action) use ($asker, $session_id): int {
			if (null !== $action->get_session_id() && $session_id !== $action->get_session_id()) {
				return $user_id;
			}
			return $asker ?: $user_id;
		};
		$session = static fn(): string => $session_id;
		if ($asker > 0 || (is_callable(array(WP_Agent_Ability_Dispatcher::class, 'host_chat_claim')) && null !== WP_Agent_Ability_Dispatcher::host_chat_claim($agent, $session_id))) {
			add_filter('agents_api_current_session_id', $session, 11);
			// The CLI knows which agent is running, even if the tool hasn't named it on the proposal.
			add_filter('agents_pending_action_person', $person, 10, 2);
		}
		try {
			$result = self::ability(self::RUN_ABILITY, $input);
		} finally {
			remove_filter('agents_pending_action_person', $person);
			remove_filter('agents_api_current_session_id', $session, 11);
		}
		if (is_wp_error($result)) {
			\WP_CLI::error($result->get_error_message());
		}
		$result = self::settle($result, $agent, $session_id, $asker);
		if (is_wp_error($result)) {
			\WP_CLI::error($result->get_error_message());
		}
		\WP_CLI::line((string) wp_json_encode($result));
	}

	/** Zero keeps the command's original behavior; a positive ID scopes it to the recorded person. */
	private static function turn_person(string $agent, string $session_id, ?int $asker = null): int|\WP_Error {
		if ('' === $session_id) {
			return 0;
		}
		$asker ??= \WpCodingAgents_Inbound_Events::turn_asker($agent, $session_id);
		if (0 === $asker) {
			// A host without a recorded turn must decide who can use tools with `chat_tools`.
			if (!\WpCodingAgents_Inbound_Events::keeps_turns($session_id)) {
				if (!class_exists(PrivateTurn::class, false) || 0 === PrivateTurn::recorded_person($agent, $session_id)) {
					return 0;
				}
				// A live but no longer authorized record must not lend the runtime's access.
				$actor = 0;
			} else {
				$actor = \WpCodingAgents_Inbound_Events::turn_actor($agent, $session_id);
			}
			return $actor > 0 && user_can($actor, 'manage_options') ? 0 : new \WP_Error(
				'no_turn_asker',
				'This turn cannot use site tools because it is not answering a message from one identifiable person.'
			);
		}
		// Not because it is the command's own account: that one can be anybody's.
		if (user_can($asker, 'manage_options')) {
			return 0;
		}
		return self::supports_person() ? $asker : new \WP_Error('person_tools_unavailable', 'This site cannot run tools as the person who asked.');
	}

	/** Both discovery and execution must support the restricted turn context. */
	private static function supports_person(): bool {
		foreach (array(self::LIST_ABILITY, self::RUN_ABILITY) as $name) {
			$ability = wp_has_ability($name) ? wp_get_ability($name) : null;
			if (!$ability || !isset($ability->get_input_schema()['properties']['person_id'])) {
				return false;
			}
		}
		return true;
	}

	/** Whether a held change is being approved now for the person who asked, as they chose beforehand. */
	public static function settles_for_asker(): bool {
		return self::$settling;
	}

	/**
	 * Approve a change the tool held, when the person asking has that done for them.
	 *
	 * @param mixed $result
	 * @return mixed
	 */
	private static function settle($result, string $agent, string $session_id, int $asker) {
		$approve = 'AgentsAPI\\AI\\Approvals\\agents_maybe_approve_result';
		if ('' === $session_id || !is_array($result) || !function_exists($approve)) {
			return $result;
		}
		$nested = 'approval_required' === ($result['result']['type'] ?? null);
		if (!$nested && 'approval_required' !== ($result['type'] ?? null)) {
			return $result;
		}
		if ($asker <= 0 || $asker !== \WpCodingAgents_Inbound_Events::turn_asker($agent, $session_id)) {
			return $result;
		}
		$account = get_current_user_id();
		$switch = $account !== $asker;
		if ($switch && (
			!defined('AGENTS_API_VERSION')
			|| version_compare(AGENTS_API_VERSION, '0.99.0', '<')
			|| !\WpCodingAgents_Inbound_Events::asker_can_chat($asker, $agent, $session_id)
		)) {
			return $result;
		}
		try {
			if ($switch) {
				wp_set_current_user($asker);
			}
			self::$settling = true;
			// A tool that holds its own change returns the request inside its result.
			if ($nested) {
				$settled = $approve($result['result']);
				return is_wp_error($settled) ? $settled : array_replace($result, array('result' => $settled));
			}
			return $approve($result);
		} finally {
			self::$settling = false;
			if ($switch) {
				wp_set_current_user($account);
			}
		}
	}

	/** @return array<string, mixed>|null The agent's saved tool policy, or null when it may use everything. */
	private static function policy(string $slug): ?array {
		if ('' === $slug || !class_exists(\DataMachine\Core\Database\Agents\Agents::class)) {
			return null;
		}
		$agent = (new \DataMachine\Core\Database\Agents\Agents())->get_by_slug($slug);
		return $agent ? (new \DataMachine\Engine\AI\Tools\Policy\DataMachineAgentToolPolicyProvider())->getForAgent((int) $agent['agent_id']) : null;
	}

	/**
	 * The site's tools the agent's policy allows, but for one named like a tool of the runtime.
	 *
	 * @param bool $site_abilities Whether to include the abilities of the site's plugins that have no tool.
	 * @param int  $person The asker for a scoped WP-CLI listing, or zero for unscoped discovery.
	 * @return array<int, array<string, mixed>>|\WP_Error
	 */
	private static function site_tools(string $slug, bool $site_abilities, int $person = 0) {
		$input = array('agent_slug' => $slug, 'site_abilities' => $site_abilities);
		if ($person > 0) {
			$input['person_id'] = $person;
		}
		$result = self::ability(self::LIST_ABILITY, $input);
		return is_wp_error($result) ? $result : array_values(array_filter(
			$result['tools'],
			static fn(array $tool): bool => !in_array($tool['name'], self::RUNTIME_TOOLS, true)
		));
	}

	/** @param array<string, mixed> $input */
	private static function ability(string $name, array $input) {
		$ability = wp_has_ability($name) ? wp_get_ability($name) : null;
		return $ability ? $ability->execute($input) : new \WP_Error('ability_missing', "This site has no $name ability.");
	}
}
