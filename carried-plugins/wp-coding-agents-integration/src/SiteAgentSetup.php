<?php
/**
 * Site agent setup: a new interactive site agent establishes its identity and first job.
 *
 * @package WpCodingAgents\Integration
 */

namespace WpCodingAgents\Integration;

use AgentsAPI\Core\FilesRepository\WP_Agent_Memory_Metadata;
use AgentsAPI\Core\FilesRepository\WP_Agent_Memory_Read_Result;
use AgentsAPI\Core\FilesRepository\WP_Agent_Memory_Scope;
use AgentsAPI\Core\FilesRepository\WP_Agent_Memory_Write_Result;
use DataMachine\Abilities\PermissionHelper;
use DataMachine\Core\Database\Agents\Agents;
use DataMachine\Core\FilesRepository\AgentMemory;
use DataMachine\Core\FilesRepository\DiskAgentMemoryStore;
use DataMachine\Engine\AI\MemoryFileRegistry;

if ( ! defined( 'ABSPATH' ) ) {
	exit;
}

final class SiteAgentSetup {
	const FILE    = 'SETUP.md';
	const ABILITY = 'wp-coding-agents/complete-site-agent-setup';

	public static function register_memory(): void {
		if ( ! class_exists( MemoryFileRegistry::class ) || ! class_exists( 'WP_Agent_Memory_Registry' ) || ! class_exists( WP_Agent_Memory_Scope::class ) || ! class_exists( DiskAgentMemoryStore::class ) ) {
			return;
		}

		MemoryFileRegistry::register(
			self::FILE,
			15,
			array(
				// Serve it on each personal turn, not in pinned shared chat context.
				'layer'              => MemoryFileRegistry::LAYER_USER,
				'label'              => 'Site Agent Setup',
				'editable'           => false,
				'protected'          => true,
				'injection_contexts' => array( MemoryFileRegistry::INJECTION_USER_PROFILE ),
			)
		);

		// The registry matches modes/contexts, not agent-specific predicates. Resolve
		// just this virtual file through the scoped store seam; leave every other
		// file and its storage provider alone. CLI consumers can read it inline.
		add_filter( 'wp_agent_memory_store', array( self::class, 'setup_store' ), PHP_INT_MAX, 2 );

		// Expose the same ability to Data Machine releases with native chat modes.
		if ( function_exists( 'datamachine_register_ability_tool' ) ) {
			datamachine_register_ability_tool(
				'complete_site_agent_setup',
				array( 'ability' => self::ABILITY, 'modes' => array( 'chat', 'pipeline_editor' ), 'requires_config' => false )
			);
		}
	}

	public static function setup_store( $store, array $context ) {
		$scope = $context['scope'] ?? null;
		if ( ! $scope instanceof WP_Agent_Memory_Scope || self::FILE !== $scope->filename || MemoryFileRegistry::LAYER_USER !== $scope->layer ) {
			return $store;
		}

		return new class() extends DiskAgentMemoryStore {
			public function exists( WP_Agent_Memory_Scope $scope ): bool {
				return SiteAgentSetup::is_pending( $scope->agent_id );
			}

			public function read( WP_Agent_Memory_Scope $scope, array $metadata_fields = WP_Agent_Memory_Metadata::FIELDS ): WP_Agent_Memory_Read_Result {
				if ( ! $this->exists( $scope ) ) {
					return WP_Agent_Memory_Read_Result::not_found();
				}

				$content = SiteAgentSetup::guidance( $scope->agent_id );
				return new WP_Agent_Memory_Read_Result( true, $content, sha1( $content ), strlen( $content ), null );
			}

			public function write( WP_Agent_Memory_Scope $scope, string $content, ?string $if_match = null, ?WP_Agent_Memory_Metadata $metadata = null ): WP_Agent_Memory_Write_Result {
				return WP_Agent_Memory_Write_Result::failure( 'read_only' );
			}

			public function delete( WP_Agent_Memory_Scope $scope ): WP_Agent_Memory_Write_Result {
				return WP_Agent_Memory_Write_Result::failure( 'read_only' );
			}
		};
	}

	private static function eligible_agent( int $agent_id ): ?array {
		if ( $agent_id <= 0 || ! class_exists( Agents::class ) || ! function_exists( 'wp_get_agent' ) ) {
			return null;
		}

		$agent  = ( new Agents() )->get_agent( $agent_id );
		$config = $agent['agent_config'] ?? array();
		if ( ! $agent || ! empty( $config['datamachine_bundle'] ) || false === ( $config['wp_coding_agents_site_agent_setup'] ?? true ) ) {
			return null;
		}
		if ( isset( $agent['site_scope'] ) && get_current_blog_id() !== (int) $agent['site_scope'] ) {
			return null;
		}

		// Packaged agents ship their own identity. Code-registered agents, such as Data Machine's
		// default site agent, qualify while their SOUL.md is still the scaffold.
		$definition = wp_get_agent( $agent['agent_slug'] );
		if ( $definition && ! empty( $definition->get_meta()['source_package'] ) ) {
			return null;
		}

		return $agent;
	}

	private static function completion_key( int $agent_id ): string {
		return 'wp_coding_agents_site_agent_setup_complete_' . $agent_id;
	}

	public static function is_pending( int $agent_id ): bool {
		if ( $agent_id <= 0 || ! function_exists( 'datamachine_get_scaffold_defaults' ) || ! class_exists( AgentMemory::class ) || get_site_option( self::completion_key( $agent_id ) ) ) {
			return false;
		}

		$agent = self::eligible_agent( $agent_id );
		if ( ! $agent ) {
			return false;
		}

		$soul = ( new AgentMemory( (int) $agent['owner_id'], $agent_id, 'SOUL.md' ) )->read();
		if ( ! $soul->exists ) {
			return false;
		}

		// Both named and generic SOUL scaffolds have been used for persisted agents.
		$defaults = datamachine_get_scaffold_defaults( (string) $agent['agent_name'] );
		return trim( $soul->content ) === trim( $defaults['SOUL.md'] )
			|| trim( $soul->content ) === trim( datamachine_get_scaffold_defaults()['SOUL.md'] );
	}

	public static function register_ability(): void {
		if ( ! class_exists( PermissionHelper::class ) ) {
			return;
		}

		wp_register_ability(
			self::ABILITY,
			array(
				'label'               => 'Complete Site Agent Setup',
				'description'         => 'Mark setup complete for this site agent after saving its personalized SOUL.md and USER.md.',
				'category'            => 'datamachine-memory',
				'input_schema'        => array(
					'type'       => 'object',
					'required'   => array( 'agent_id' ),
					'properties' => array(
						'agent_id' => array( 'type' => 'integer', 'minimum' => 1 ),
					),
				),
				'output_schema'       => array(
					'type'       => 'object',
					'properties' => array( 'success' => array( 'type' => 'boolean' ) ),
				),
				'permission_callback' => array( self::class, 'can_complete' ),
				'execute_callback'    => array( self::class, 'complete' ),
				'meta'                => array( 'show_in_rest' => true, 'mcp' => array( 'public' => true ) ),
			)
		);
	}

	public static function can_complete( ?array $input = null ): bool {
		$agent_id = (int) ( $input['agent_id'] ?? 0 );
		$acting   = (int) PermissionHelper::get_acting_agent_id();
		return $agent_id > 0 && ( 0 === $acting || $acting === $agent_id ) && PermissionHelper::can_manage()
			&& ( ( defined( 'WP_CLI' ) && WP_CLI ) || PermissionHelper::can_access_agent( $agent_id, 'admin' ) );
	}

	/**
	 * @return array{success: bool}|\WP_Error
	 */
	public static function complete( array $input ) {
		$agent_id = (int) ( $input['agent_id'] ?? 0 );
		// Do not check is_pending(): SOUL.md should already have changed.
		if ( ! self::eligible_agent( $agent_id ) ) {
			return new \WP_Error( 'site_agent_setup_ineligible', 'This agent is not eligible for site agent setup.', array( 'status' => 404 ) );
		}

		$key = self::completion_key( $agent_id );
		if ( ! update_site_option( $key, true ) && ! get_site_option( $key ) ) {
			return new \WP_Error( 'site_agent_setup_not_saved', 'Could not save site agent setup completion.', array( 'status' => 500 ) );
		}

		return array( 'success' => true );
	}

	public static function guidance( int $agent_id ): string {
		$ability = self::ABILITY;
		$opener  = self::opener( $agent_id );
		return <<<MD
# Set up your site agent

{$opener}

Continue from the conversation so far, including any proactive welcome. Ask only for setup details still missing. Once you know their chosen name, voice, job and goals for you, save their goals and preferences in USER.md for the person you're helping, then replace the scaffold in your own SOUL.md (name, voice, job). Use your memory tools in the correct user and agent scope. After both writes succeed, call {$ability} (complete_site_agent_setup in native chat) with agent_id {$agent_id}.

Finish by doing one authorized piece of the job now, such as creating a flow or drafting a change, and show what you did. If a write needs access you lack, explain what is needed and offer a draft you can make now.
MD;
	}

	/**
	 * The setup conversation's content for an agent. Hosts shape it with the
	 * `wp_coding_agents_site_agent_setup_content` filter, given the agent ID:
	 *
	 * - `intro`: how the agent introduces itself.
	 * - `groups`: the powers it shows, each mapping ability names to an example;
	 *   the first registered ability's example is shown.
	 * - `context`: what the host knows for certain, such as whether the site is
	 *   new and what its owner signed up to do.
	 *
	 * @return array{intro:string, groups:array<string, array<string, string>>, context:string}
	 */
	public static function content( int $agent_id ): array {
		$content = apply_filters(
			'wp_coding_agents_site_agent_setup_content',
			array(
				'intro'   => 'Introduce yourself briefly as their own site agent, theirs to name and shape.',
				'groups'  => array(
					'Runs your site'           => array(
						'datamachine/upsert-post'        => 'draft a page',
						'datamachine/get-wordpress-post' => 'review an existing page',
					),
					'Watches your business'    => array(
						'datamachine/get-jobs-summary' => 'spot failed site automations',
						'datamachine/google-analytics' => 'check where visitors come from',
					),
					'Works while you\'re away' => array(
						'datamachine/create-flow' => 'set up a flow to run a weekly report',
					),
					'Remembers you'            => array(
						'datamachine/update-agent-memory' => 'remember your goals and preferences',
					),
				),
				'context' => 'Use site state quietly: on a new site ask what to build or run; on an established site bring in what exists when it fits the job.',
			),
			$agent_id
		);
		return array(
			'intro'   => (string) ( $content['intro'] ?? '' ),
			'groups'  => is_array( $content['groups'] ?? null ) ? $content['groups'] : array(),
			'context' => (string) ( $content['context'] ?? '' ),
		);
	}

	public static function opener( int $agent_id ): string {
		$content = self::content( $agent_id );
		$prompt  = "When opening the setup conversation: {$content['intro']} Show these powers before asking what your job should be. Give one short example per group based on registered abilities usable here. The suggestions below are grounded in this site's registry. If a suggestion is unavailable to this person, pick another usable example from the tools here, or say plainly that the group isn't available.\n";
		foreach ( $content['groups'] as $name => $examples ) {
			$prompt .= "\n- **{$name}**";
			foreach ( (array) $examples as $slug => $example ) {
				if ( function_exists( 'wp_has_ability' ) && wp_has_ability( (string) $slug ) ) {
					$prompt .= " — e.g. {$example} ({$slug})";
					break;
				}
			}
		}

		return $prompt . "\n\n{$content['context']} Check the agent directory if available (such as datamachine/list-agents). Name other agents' known jobs when there are any and offer a job that complements them.";
	}
}
