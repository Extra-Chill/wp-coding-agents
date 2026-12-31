<?php
/**
 * Short-lived attribution for private turns that a chat host runs itself.
 *
 * @package WpCodingAgents\Integration
 */

declare(strict_types=1);

namespace WpCodingAgents\Integration;

use AgentsAPI\AI\Approvals\WP_Agent_Default_Pending_Action_Resolver;
use AgentsAPI\AI\Approvals\WP_Agent_Resolution_Actor;
use AgentsAPI\AI\WP_Agent_Execution_Principal;
use AgentsAPI\Core\Database\Chat\WP_Agent_Conversation_Member_Store;
use AgentsAPI\Core\Database\Chat\WP_Agent_Conversation_Sessions;
use function AgentsAPI\AI\Approvals\agents_pending_action_execution_principal;
use function AgentsAPI\AI\Approvals\agents_pending_action_model_caller;
use function AgentsAPI\AI\Connectors\agents_chat_permission;

if (!defined('ABSPATH')) {
	exit;
}

final class PrivateTurn {
	private const OPTION = 'wp_coding_agents_private_turns';
	private const LIFETIME = 15 * MINUTE_IN_SECONDS;
	private const LIMIT = 20;

	public static function register(): void {
		add_action('wp_abilities_api_init', array(self::class, 'register_ability'));
	}

	public static function register_ability(): void {
		wp_register_ability('wp-coding-agents/private-turn', array(
			'label' => 'Record Private Turn',
			'description' => 'Record when your own message starts or ends a turn in a private chat.',
			'category' => 'wp-coding-agents',
			'input_schema' => array(
				'type' => 'object',
				'required' => array('agent', 'session_id', 'state'),
				'additionalProperties' => false,
				'properties' => array(
					'agent' => array('type' => 'string', 'minLength' => 1, 'maxLength' => 191),
					'session_id' => array('type' => 'string', 'minLength' => 1, 'maxLength' => 191),
					'state' => array('type' => 'string', 'enum' => array('started', 'ended')),
				),
			),
			'permission_callback' => static fn(): bool => self::request_person() > 0,
			'execute_callback' => array(self::class, 'record'),
			'meta' => array('show_in_rest' => true),
		));
	}

	/** A WordPress user ID alone is not proof of who authenticated the REST request. */
	private static function request_person(): int {
		if ((defined('WP_CLI') && WP_CLI) || !wp_is_serving_rest_request() || wp_doing_cron()
			|| did_action('action_scheduler_begin_execute') || !function_exists('AgentsAPI\AI\Approvals\agents_pending_action_execution_principal')
			|| !function_exists('AgentsAPI\AI\Approvals\agents_pending_action_model_caller') || null !== agents_pending_action_model_caller()
			|| !is_callable(array(WP_Agent_Default_Pending_Action_Resolver::class, 'person_id'))
		) {
			return 0;
		}
		$principal = agents_pending_action_execution_principal();
		if (null === $principal || !in_array($principal->auth_source, array(WP_Agent_Execution_Principal::AUTH_SOURCE_USER, WP_Agent_Execution_Principal::AUTH_SOURCE_APPLICATION_PASSWORD), true)) {
			return 0;
		}
		return WP_Agent_Default_Pending_Action_Resolver::person_id(WP_Agent_Resolution_Actor::from_principal($principal));
	}

	/** @param array{agent:string,session_id:string,state:string} $input */
	public static function record(array $input): array|\WP_Error {
		$person = self::request_person();
		$agent = $input['agent'];
		$session = $input['session_id'];
		$start = 'started' === $input['state'];
		if (!$person || ($start && (!self::is_private($person, $agent, $session)
			|| !function_exists('AgentsAPI\AI\Connectors\agents_chat_permission')
			|| !agents_chat_permission(array('agent' => $agent, 'session_id' => $session))))) {
			return self::forbidden();
		}

		global $wpdb;
		$key = hash('sha256', $session);
		// Update the conversation's owner and the person's quota together. Concurrent requests
		// must not replace another person's turn, including for an as-yet unsaved conversation.
		for ($try = 0; $try < 3; ++$try) {
			$stored = $wpdb->get_var($wpdb->prepare("SELECT option_value FROM {$wpdb->options} WHERE option_name = %s", self::OPTION));
			if ('' !== $wpdb->last_error) {
				break;
			}
			if (null === $stored && !$start) {
				return array('state' => 'ended');
			}
			$now = time();
			$turns = array_filter((array) json_decode($stored ?? '[]', true), static fn(array $turn): bool => $turn['expires'] > $now);
			$previous = $turns[$key] ?? null;
			if (null !== $previous && ($person !== $previous['person'] || (!$start && $agent !== $previous['agent']))) {
				return self::forbidden();
			}
			unset($turns[$key]);
			if ($start) {
				$own = array_filter($turns, static fn(array $turn): bool => $person === $turn['person']);
				foreach (array_slice(array_keys($own), 0, max(0, count($own) - self::LIMIT + 1)) as $oldest) {
					unset($turns[$oldest]);
				}
				$turns[$key] = array('person' => $person, 'agent' => $agent, 'session' => $session, 'expires' => $now + self::LIFETIME);
			}
			$value = wp_json_encode($turns);
			if (false === $value) {
				break;
			}
			$query = null === $stored
				? $wpdb->prepare("INSERT IGNORE INTO {$wpdb->options} (option_name, option_value, autoload) VALUES (%s, %s, 'off')", self::OPTION, $value)
				: $wpdb->prepare("UPDATE {$wpdb->options} SET option_value = %s WHERE option_name = %s AND HEX(option_value) = HEX(%s)", $value, self::OPTION, $stored);
			if ($value === $stored || 1 === $wpdb->query($query)) {
				wp_cache_delete(self::OPTION, 'options');
				wp_cache_delete('notoptions', 'options');
				return array('state' => $input['state']);
			}
		}
		return new \WP_Error('wp_coding_agents_private_turn_not_saved', 'The private turn could not be saved. Try again.', array('status' => 503));
	}

	/** Find a live private turn, without treating it as a site-issued run or claim. */
	public static function asker(string $agent, string $session): int {
		$person = self::recorded_person($agent, $session);
		return $person > 0 && self::is_private($person, $agent, $session) && \WpCodingAgents_Inbound_Events::asker_can_chat($person, $agent, $session) ? $person : 0;
	}

	/** The record may still exist even though this person can no longer act. */
	public static function recorded_person(string $agent, string $session): int {
		global $wpdb;
		$stored = $wpdb->get_var($wpdb->prepare("SELECT option_value FROM {$wpdb->options} WHERE option_name = %s", self::OPTION));
		$turns = json_decode($stored ?? '[]', true);
		$turn = $turns[hash('sha256', $session)] ?? null;
		if (null === $turn || $agent !== $turn['agent'] || $session !== $turn['session'] || $turn['expires'] <= time()) {
			return 0;
		}
		return $turn['person'];
	}

	/** Recheck access as the recorded person, not as the runtime or the caller inspecting the turn. */
	public static function can_chat(int $person, string $agent, string $session): bool {
		if (!get_userdata($person) || !function_exists('AgentsAPI\AI\Connectors\agents_chat_permission')) {
			return false;
		}
		$current = get_current_user_id();
		$principal = static fn() => WP_Agent_Execution_Principal::user_session($person, WP_Agent_Resolution_Actor::WORDPRESS_USER_AGENT_ID, WP_Agent_Execution_Principal::REQUEST_CONTEXT_REST);
		add_filter('agents_api_execution_principal', $principal, PHP_INT_MAX);
		try {
			wp_set_current_user($person);
			return agents_chat_permission(array('agent' => $agent, 'session_id' => $session));
		} finally {
			remove_filter('agents_api_execution_principal', $principal, PHP_INT_MAX);
			wp_set_current_user($current);
		}
	}

	private static function is_private(int $person, string $agent, string $session): bool {
		if ('' === trim($session) || !isset(\WpCodingAgents_Runtime_Pull::agents()[$agent]) || !\WpCodingAgents_Runtime_Chat::has_runtime($agent)
			|| \WpCodingAgents_Inbound_Events::keeps_turns($session) || !class_exists(WP_Agent_Conversation_Sessions::class)
			|| !class_exists(WP_Agent_Conversation_Member_Store::class)) {
			return false;
		}
		$store = WP_Agent_Conversation_Sessions::get_store();
		if (null === $store) {
			return false;
		}
		global $wpdb;
		$saved = $store->get_session($session, false);
		if ('' !== $wpdb->last_error || (null !== $saved && ($session !== ($saved['session_id'] ?? null)
			|| 'user' !== ($saved['owner_type'] ?? null) || (string) $person !== ($saved['owner_key'] ?? null)))) {
			return false;
		}
		$members = new WP_Agent_Conversation_Member_Store();
		if (WP_Agent_Conversation_Member_Store::enabled() && !$members->maybe_install_schema()) {
			return false;
		}
		$roster = $members->resolve(array(array('type' => 'session', 'id' => $session)), (string) ($saved['agent_slug'] ?? ''));
		return null !== $roster && !array_diff(array_column($roster, 'member'), array('user:' . $person, 'agent:' . $agent));
	}

	private static function forbidden(): \WP_Error {
		return new \WP_Error('wp_coding_agents_private_turn_forbidden', 'You cannot record a private turn for this conversation.', array('status' => 403));
	}
}
