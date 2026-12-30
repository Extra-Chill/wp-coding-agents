<?php
/**
 * Keeps a bot to its own tools when a runtime outside WordPress runs it.
 *
 * Data Machine applies an agent's saved `tool_policy` to the turns it runs itself. A runtime with a
 * shell runs tools with its own access to the site, so it asks for the turn's tools instead
 * (`wp agents chat-context`). The answer covers the runtime's own tools and the site's, which the
 * runtime offers the agent through `wp coding-agents tools`.
 *
 * @package WpCodingAgents\Integration
 */

declare(strict_types=1);

namespace WpCodingAgents\Integration;

use AgentsAPI\AI\Abilities\WP_Agent_Ability_Dispatcher;

if (!defined('ABSPATH')) {
	exit;
}

final class AgentTurnTools {
	/** Pi's own tools, as a policy names them. */
	const RUNTIME_TOOLS = array('read', 'grep', 'find', 'ls', 'bash', 'edit', 'write');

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
	 * Narrow the tools a turn may run to the agent's own, whoever is asking.
	 *
	 * @param mixed                $tools Tools the person asking may use through the agent; null for no limit.
	 * @param array<string, mixed> $input The turn: `agent` is its slug.
	 * @return mixed
	 */
	public static function limit($tools, $input) {
		$slug   = is_array($input) && is_string($input['agent'] ?? null) ? $input['agent'] : '';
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
		$tools = self::site_tools($assoc['agent'], !empty($assoc['site-abilities']));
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
		// The tool runs as the agent's owner, who may not be in the conversation the turn belongs to.
		$session_id = (string) getenv('WP_AGENT_SESSION_ID');
		if (is_callable(array(WP_Agent_Ability_Dispatcher::class, 'host_chat_claim')) && null !== WP_Agent_Ability_Dispatcher::host_chat_claim($assoc['agent'], $session_id)) {
			add_filter('agents_api_current_session_id', static fn(): string => $session_id, 11);
		}
		$result = self::ability('datamachine/run-agent-tool', array('agent_slug' => $assoc['agent'], 'tool' => $args[0], 'parameters' => $parameters));
		if (is_wp_error($result)) {
			\WP_CLI::error($result->get_error_message());
		}
		$result = self::settle($result, $assoc['agent'], $session_id);
		if (is_wp_error($result)) {
			\WP_CLI::error($result->get_error_message());
		}
		\WP_CLI::line((string) wp_json_encode($result));
	}

	/** Whether a held change is being approved now for the person who asked, as they chose beforehand. */
	public static function settles_for_asker(): bool {
		return self::$settling;
	}

	/**
	 * Approve a change the tool held, when the person asking has that done for them.
	 *
	 * The command runs as one account whoever is asking, so it counts only when that account wrote
	 * the message this turn answers.
	 *
	 * @param mixed $result
	 * @return mixed
	 */
	private static function settle($result, string $agent, string $session_id) {
		$approve = 'AgentsAPI\\AI\\Approvals\\agents_maybe_approve_result';
		if ('' === $session_id || !is_array($result) || !function_exists($approve)) {
			return $result;
		}
		$asker = \WpCodingAgents_Inbound_Events::turn_asker($agent, $session_id);
		if ($asker <= 0 || get_current_user_id() !== $asker) {
			return $result;
		}
		self::$settling = true;
		try {
			// A tool that holds its own change returns the request inside its result.
			if ('approval_required' === ($result['result']['type'] ?? null)) {
				$settled = $approve($result['result']);
				return is_wp_error($settled) ? $settled : array_replace($result, array('result' => $settled));
			}
			return $approve($result);
		} finally {
			self::$settling = false;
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
	 * @return array<int, array<string, mixed>>|\WP_Error
	 */
	private static function site_tools(string $slug, bool $site_abilities) {
		$result = self::ability('datamachine/list-agent-tools', array('agent_slug' => $slug, 'site_abilities' => $site_abilities));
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
