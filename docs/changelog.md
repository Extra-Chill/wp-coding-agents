# Changelog

## [5.19.22] - 2027-01-02

### Changed
- Update homeboy to 0.580.28
  - let more parallel gates reuse a warm Cargo target
  - disclose the dispatched runtime and full model route

## [5.19.21] - 2027-01-02

### Changed
- Update homeboy to 0.580.27
  - let more parallel gates reuse a warm Cargo target
- Update intelligence to 2.3.2
  - delegate rendering to Data Machine
  - report a failed tree query instead of an empty wiki

## [5.19.20] - 2027-01-02

### Changed
- Update homeboy to 0.580.26
  - prepare and submit a gate with fewer requests to the runner

## [5.19.19] - 2027-01-02

### Changed
- Update homeboy to 0.580.25
  - don't measure the whole Cargo target before each command

## [5.19.18] - 2027-01-02

### Changed
- Update homeboy to 0.580.24
  - resolve shared dependencies with the same features for every package

## [5.19.17] - 2027-01-02

### Changed
- Update homeboy to 0.580.23
  - don't check out the candidate on the controller for Lab gates

## [5.19.16] - 2027-01-02

### Changed
- Update homeboy to 0.580.22
  - add only the new commits to the cached gate history when the base moves

## [5.19.15] - 2027-01-02

### Changed
- Update homeboy to 0.580.21
  - fetch a pinned extension's source once per host
  - ask origin for the base branch once before the agent and once after
  - read the installed Homeboy build from the daemon, not with a process per check

## [5.19.14] - 2027-01-02

### Changed
- Update homeboy to 0.580.19
  - read the installed Homeboy build from the daemon, not with a process per check

## [5.19.13] - 2027-01-02

### Changed
- Update homeboy to 0.580.18
  - fetch recent history first for release comparisons
  - keep setup logs off structured stdout

## [5.19.12] - 2027-01-02

### Changed
- Update homeboy to 0.580.17
  - pack a repository's history once per base, not for every gate checkout

## [5.19.11] - 2027-01-02

### Changed
- Update intelligence to 2.3.0
  - Turn a data ref into a chart image

### Fixed
- pin Roadie 0.116.2

## [5.19.10] - 2027-01-02

### Changed
- Update homeboy to 0.580.16
  - reuse installs of pnpm workspaces between gates and Cooks
  - ask GitHub for each fact once while publishing

## [5.19.9] - 2027-01-02

### Changed
- Update homeboy to 0.580.15
  - ask for a checkout's fixed facts once per operation
  - reuse prepared gate extension pins
  - give a loaded host time to finish exec

## [5.19.8] - 2027-01-02

### Changed
- Update homeboy to 0.580.14
  - ask for a checkout's fixed facts once per operation

## [5.19.7] - 2027-01-02

### Fixed
- give Homeboy a sender that works outside an agent's shell

## [5.19.6] - 2027-01-02

### Changed
- Update homeboy to 0.580.13
  - look for a run's leftover processes only when it ends
  - keep the shared SSH connection to a runner open
  - name the calling agent in PR disclosures

## [5.19.5] - 2027-01-02

### Changed
- Update homeboy to 0.580.12
  - keep the shared SSH connection to a runner open
  - start isolated commands without forking Homeboy
  - name the calling agent in PR disclosures

## [5.19.4] - 2027-01-02

### Changed
- Update homeboy to 0.580.11
  - start isolated commands without forking Homeboy
  - leave debug information out of dev and test builds

## [5.19.3] - 2027-01-02

### Changed
- Update homeboy to 0.580.10
  - leave debug information out of dev and test builds
  - batch extension release checks and overlap runner acquisition
  - retry scope discovery during Linux exec

## [5.19.2] - 2027-01-02

### Changed
- Update homeboy to 0.580.9
  - batch extension release checks and overlap runner acquisition
  - retry scope discovery during Linux exec

## [5.19.1] - 2027-01-02

### Fixed
- give agents every message sent while they were working

## [5.19.0] - 2027-01-02

### Added
- remove the runs-on command

## [5.18.32] - 2027-01-02

### Fixed
- log WordPress person filter denials

## [5.18.31] - 2027-01-02

### Fixed
- pass the agent display name to Homeboy

## [5.18.30] - 2027-01-02

### Fixed
- deliver chat messages with more than 8 attributes

## [5.18.29] - 2027-01-02

### Changed
- Update homeboy to 0.580.8
  - don't stop a gate for an extension it doesn't use

## [5.18.28] - 2027-01-02

### Changed
- Update data-machine to 0.323.0
- Update homeboy to 0.580.6
  - prioritize repair after repeated gate environment failures

## [5.18.27] - 2027-01-02

### Changed
- Update homeboy to 0.580.5
  - prioritize repair after repeated gate environment failures

## [5.18.26] - 2027-01-02

### Changed
- Update data-machine to 0.322.3
- Update homeboy to 0.580.4
  - read a release range without downloading the repository's files

### Fixed
- sync WordPress waits, activity, and tool steps

## [5.18.25] - 2027-01-01

### Changed
- Update homeboy to 0.580.3
  - reuse installed extensions when pinned content matches

## [5.18.24] - 2027-01-01

### Changed
- Update homeboy to 0.580.2
  - run the other gates when only lint rejects a candidate

## [5.18.23] - 2027-01-01

### Changed
- Update homeboy to 0.580.1
  - suggest a regate where the Cook's gates ran

## [5.18.22] - 2027-01-01

### Fixed
- keep homeboy on the service PATH when an unattended upgrade runs

## [5.18.21] - 2027-01-01

### Changed
- Update data-machine to 0.322.2
- Update @extrachill/roadie to 0.116.0
  - expose waits, turn steps, and aborts to chat platforms

## [5.18.20] - 2027-01-01

### Changed
- Update homeboy to 0.580.0
  - expose review, upgrade, and ship timings in run hotspots

### Fixed
- use WordPress display names for chat actors

## [5.18.19] - 2027-01-01

### Changed
- Update @extrachill/roadie to 0.115.6
  - run chat sessions without Discord dependencies

## [5.18.18] - 2027-01-01

### Fixed
- recover WordPress chat runs after restart

## [5.18.17] - 2027-01-01

### Changed
- Update @extrachill/roadie to 0.115.5
  - recover plugin chat threads after Roadie restarts

## [5.18.16] - 2027-01-01

### Changed
- Update homeboy to 0.579.7
  - notice the end of a short Lab job without a 5 s wait

## [5.18.15] - 2027-01-01

### Changed
- Update data-machine to 0.322.1
- Update homeboy to 0.579.6
  - read shared assets through a gate's linked store

## [5.18.14] - 2027-01-01

### Changed
- Update homeboy to 0.579.5
  - never replace an installed extension with an older one on upgrade

## [5.18.13] - 2027-01-01

### Changed
- Update homeboy to 0.579.4
  - run a package's tests when its in-repo dependency changed

## [5.18.12] - 2027-01-01

### Changed
- Update homeboy to 0.579.3
  - build gates from the manifest at the Cook's base commit

## [5.18.11] - 2026-12-31

### Changed
- Update data-machine to 0.322.0
- Update homeboy to 0.579.2
  - let a root gate say which packages it already tests

## [5.18.10] - 2026-12-31

### Changed
- Update @extrachill/roadie to 0.115.4
  - keep messages with incidental human mentions

## [5.18.9] - 2026-12-31

### Changed
- Update homeboy to 0.579.1
  - check gate tools on the Lab without copying the project

## [5.18.8] - 2026-12-31

### Changed
- Update homeboy to 0.579.0
  - deliver run outcomes to the session that started them

## [5.18.7] - 2026-12-31

### Changed
- Update data-machine to 0.321.0
- Update homeboy to 0.578.0
  - deliver run outcomes to the session that started them

## [5.18.6] - 2026-12-31

### Changed
- Update data-machine to 0.320.1

### Fixed
- wake an agent in a channel thread

## [5.18.5] - 2026-12-31

### Changed
- Update homeboy to 0.577.0
  - apply formatting fixes instead of failing the attempt
  - settle a Cook's record when its recoverable candidate is published

## [5.18.4] - 2026-12-31

### Changed
- Update data-machine to 0.319.2
- Update homeboy to 0.576.0
  - apply formatting fixes instead of failing the attempt
  - settle a Cook's record when its recoverable candidate is published

## [5.18.3] - 2026-12-31

### Changed
- Update @extrachill/roadie to 0.115.3
  - give other chat platforms a neutral system prompt

## [5.18.2] - 2026-12-31

### Fixed
- pass the site's chat context to runtimes

## [5.18.1] - 2026-12-31

### Changed
- Update homeboy to 0.575.37
  - give review test the host paths its extension declares

## [5.18.0] - 2026-12-31

### Added
- attribute host-run private turns to the signed-in asker

## [5.17.11] - 2026-12-31

### Changed
- Update @extrachill/roadie to 0.115.2
  - preserve split peer replies and batch queued turns

## [5.17.10] - 2026-12-31

### Fixed
- keep the site's tools in private chats their host runs

## [5.17.9] - 2026-12-31

### Changed
- Update homeboy to 0.575.36
  - reuse the PHPUnit file list instead of booting WordPress for it

## [5.17.8] - 2026-12-31

### Changed
- Update homeboy to 0.575.35
  - trim stale Cargo incremental state in pooled slots

## [5.17.7] - 2026-12-31

### Changed
- Update homeboy to 0.575.34
  - keep the version out of the crate everything depends on
  - say what happened when a repro passes on base

## [5.17.6] - 2026-12-31

### Changed
- Update homeboy to 0.575.33
  - keep the version out of the crate everything depends on

## [5.17.5] - 2026-12-31

### Changed
- Update homeboy to 0.575.32
  - keep the build cache valid after a failed gate
  - put dependency download stores under the shared cache limit

## [5.17.4] - 2026-12-31

### Changed
- Update homeboy to 0.575.31
  - put dependency download stores under the shared cache limit

## [5.17.3] - 2026-12-31

### Changed
- Update homeboy to 0.575.30
  - keep Git provenance out of the product identity crate

## [5.17.2] - 2026-12-30

### Changed
- Update homeboy to 0.575.29
  - keep runner exec jobs from starving Cooks and gates

### Fixed
- propose single runs with create_automation too

## [5.17.1] - 2026-12-30

### Changed
- Update data-machine to 0.319.1

## [5.17.0] - 2026-12-30

### Added
- keep an agent on the site instead of a runtime

### Changed
- Update data-machine to 0.319.0

## [5.16.2] - 2026-12-30

### Changed
- Update data-machine to 0.316.0

## [5.16.1] - 2026-12-30

### Changed
- Update homeboy to 0.575.28
  - run the base repro alongside the first agent attempt

## [5.16.0] - 2026-12-30

### Added
- scope runtime site tools to the turn asker

## [5.15.50] - 2026-12-30

### Changed
- Update @extrachill/roadie to 0.115.1
  - refresh the dependency versions the release bundles

## [5.15.49] - 2026-12-30

### Changed
- Update data-machine to 0.314.0

## [5.15.48] - 2026-12-30

### Changed
- Update @extrachill/roadie to 0.115.0
  - bundle dependencies into the release

## [5.15.47] - 2026-12-30

### Changed
- Update homeboy to 0.575.27
  - keep shared gate caches out of the failed-run budget

### Fixed
- have an agent propose a repeating automation instead of creating it

## [5.15.46] - 2026-12-30

### Changed
- Internal improvements

## [5.15.45] - 2026-12-30

### Fixed
- run automatic approvals as the turn asker

## [5.15.44] - 2026-12-30

### Changed
- Update homeboy to 0.575.26
  - give extension installs the adapter's shared download cache

## [5.15.43] - 2026-12-30

### Changed
- Update homeboy to 0.575.25
  - give extension installs the adapter's shared download cache

## [5.15.42] - 2026-12-30

### Changed
- Update @extrachill/roadie to 0.114.1
  - admit linked peer bots and reuse starter threads

## [5.15.41] - 2026-12-30

### Changed
- Update @extrachill/roadie to 0.114.0
  - keep agents running while Roadie restarts

## [5.15.40] - 2026-12-30

### Changed
- Update data-machine to 0.310.0

### Fixed
- honor automatic approval when a runtime runs a live bot's tools

## [5.15.39] - 2026-12-30

### Changed
- Update homeboy to 0.575.24
  - reuse stable source paths for Cargo gates
  - keep the generated lint gate when gates are replaced

## [5.15.38] - 2026-12-30

### Fixed
- route new site agents to the shared runtime

## [5.15.37] - 2026-12-30

### Changed
- Update @extrachill/roadie to 0.113.7
  - keep the Claude Code version current

## [5.15.36] - 2026-12-30

### Changed
- Update data-machine to 0.308.0
- Update @extrachill/roadie to 0.113.6
  - use an effort the model accepts when thinking is off

## [5.15.35] - 2026-12-30

### Changed
- Update intelligence to 2.2.0
  - Read a network's wiki from the site that holds it
- Update @extrachill/roadie to 0.113.5
  - take model limits from the provider

## [5.15.34] - 2026-12-30

### Changed
- Update homeboy to 0.575.23
  - reconcile version-only conflicts after overlapping releases

## [5.15.33] - 2026-12-30

### Changed
- Update @extrachill/roadie to 0.113.4
  - keep posting messages in long turns

## [5.15.32] - 2026-12-30

### Changed
- Update homeboy to 0.575.22
  - preserve component attribution on gate-fix attempts

## [5.15.31] - 2026-12-30

### Changed
- Update homeboy to 0.575.21
  - split dependency setup time in the gate receipt

## [5.15.30] - 2026-12-30

### Changed
- Update homeboy to 0.575.20
  - keep the setup cache of one component between gates
  - record a cancel during agent work as cancelled, not failed

## [5.15.29] - 2026-12-30

### Changed
- Update homeboy to 0.575.19
  - reap SSH workspaces in two connections
  - reuse runner identity reads within each startup phase
  - time every part of the source copy before an agent attempt

## [5.15.28] - 2026-12-30

### Changed
- Update homeboy to 0.575.18
  - reap SSH workspaces in two connections
  - time every part of the source copy before an agent attempt

## [5.15.27] - 2026-12-30

### Changed
- Update homeboy to 0.575.17
  - merge again when the base moved during the merge
- Update intelligence to 2.1.0
  - Return a wiki article's modification time in UTC

## [5.15.26] - 2026-12-30

### Changed
- Update data-machine to 0.306.0
- Update homeboy to 0.575.16
  - check origin refs in one process and find repository roots without Git
  - resolve launch destination and transfer cost once

## [5.15.25] - 2026-12-30

### Changed
- Update data-machine to 0.305.0
- Update homeboy to 0.575.15
  - resolve launch destination and transfer cost once

## [5.15.24] - 2026-12-30

### Changed
- Update data-machine to 0.304.0
- Update homeboy to 0.575.14
  - time the startup step before cook.execution

## [5.15.23] - 2026-12-30

### Changed
- Update data-machine to 0.303.2

## [5.15.22] - 2026-12-30

### Fixed
- deliver files sent in answer to a file request

## [5.15.21] - 2026-12-30

### Changed
- Update data-machine to 0.303.1
- Update homeboy to 0.575.13
  - resolve worktree paths without per-registration Git probes
  - deliver steers to attempts dispatched through deferred staging
  - preserve Cook component and mission on later attempts

## [5.15.20] - 2026-12-30

### Changed
- Update data-machine to 0.303.0

## [5.15.19] - 2026-12-30

### Changed
- Update homeboy to 0.575.11
  - preserve Cook component and mission on later attempts

### Fixed
- wake the bot when its question is answered

## [5.15.18] - 2026-12-30

### Changed
- Update data-machine to 0.302.0

## [5.15.17] - 2026-12-30

### Changed
- Update @extrachill/roadie to 0.113.3
  - name an unsaved session after its conversation

## [5.15.16] - 2026-12-30

### Changed
- Update homeboy to 0.575.10
  - keep the shared gate setup when an extension updates mid-Cook

## [5.15.15] - 2026-12-30

### Changed
- Update data-machine to 0.301.0
- Update @extrachill/roadie to 0.113.2
  - show buttons and file requests on plugin chat platforms

## [5.15.14] - 2026-12-30

### Fixed
- release a deleted agent's runtime registration

## [5.15.13] - 2026-12-29

### Changed
- Update @extrachill/roadie to 0.113.1
  - let agents read attached PDFs

## [5.15.12] - 2026-12-29

### Fixed
- send Roadie questions as message envelopes

## [5.15.11] - 2026-12-29

### Changed
- Update homeboy to 0.575.9
  - refresh Composer root metadata after restoring vendor
  - publish archives from beside the dist manifest
  - protect existing pull requests from incomplete candidates

## [5.15.10] - 2026-12-29

### Changed
- Update homeboy to 0.575.7
  - don't reinstall dependencies the gate setup already prepared
  - keep an explicit Refs from the Cook prompt
  - build platform binaries while quality gates run

## [5.15.9] - 2026-12-29

### Changed
- Update data-machine to 0.300.0

## [5.15.8] - 2026-12-29

### Changed
- Update data-machine to 0.298.0

### Fixed
- resume Roadie questions from WordPress answers

## [5.15.7] - 2026-12-29

### Changed
- Update data-machine to 0.297.0

## [5.15.6] - 2026-12-29

### Changed
- Update data-machine to 0.296.0
- Update homeboy to 0.575.4
  - count workflow CPU once
  - resolve gate dependency folders once and send gate inputs over one connection

## [5.15.5] - 2026-12-29

### Fixed
- run site setup in at most two WordPress processes

## [5.15.4] - 2026-12-29

### Changed
- Update data-machine to 0.295.0

### Fixed
- count only the turns a site starts by itself toward its daily limit

## [5.15.3] - 2026-12-29

### Changed
- Update intelligence to 2.0.4
  - give bots the parameters of Intelligence's tools

## [5.15.2] - 2026-12-29

### Fixed
- deliver WordPress chat attachments to agents

## [5.15.1] - 2026-12-29

### Changed
- Update data-machine to 0.294.0
- Update homeboy to 0.575.3
  - let gates share setup with the lint gate when the base is the same
  - continue the original task after a provider interruption

## [5.15.0] - 2026-12-29

### Added
- let agents on outside runtimes send work to other channels and hear back

### Changed
- Update intelligence to 2.0.3
  - mark abilities that only look things up as read-only

## [5.14.1] - 2026-12-29

### Changed
- Update data-machine to 0.293.1

## [5.14.0] - 2026-12-29

### Added
- deliver runtime-started messages to WordPress chats

### Changed
- Update data-machine to 0.293.0

## [5.13.3] - 2026-12-29

### Changed
- Update data-machine to 0.292.2
- Update @extrachill/roadie to 0.113.0
  - route wakes and sends through registered chat platforms

## [5.13.2] - 2026-12-29

### Changed
- Update homeboy to 0.575.2
  - look up finalized artifacts by digest

## [5.13.1] - 2026-12-29

### Changed
- Update data-machine to 0.292.1

## [5.13.0] - 2026-12-29

### Added
- list the abilities of a site's plugins an agent may use

## [5.12.6] - 2026-12-29

### Changed
- Update homeboy to 0.575.1
  - send the failing output in CI repair feedback
  - sweep provider evidence with gate inputs
  - publish gate-green incomplete candidates with --publish-incomplete-draft

## [5.12.5] - 2026-12-29

### Changed
- Update homeboy to 0.575.0
  - release a tested commit while the default branch moves

## [5.12.4] - 2026-12-29

### Changed
- Update data-machine to 0.291.1

## [5.12.3] - 2026-12-29

### Changed
- Start a conversation's turns without waiting for the scheduler
- Update data-machine to 0.291.0
- Update homeboy to 0.574.16
  - reclaim executor artifacts and candidate bundles
  - reclaim orphaned workload scratch after one day
  - reject shared gate setup after an overwrite

## [5.12.2] - 2026-12-29

### Changed
- Update data-machine to 0.290.0

## [5.12.1] - 2026-12-29

### Changed
- Update data-machine to 0.289.2
- Update homeboy to 0.574.15
  - share setup across gates in one Cook attempt

## [5.12.0] - 2026-12-29

### Added
- keep a hosted agent to its own tools, and let it run the site's

## [5.11.10] - 2026-12-29

### Changed
- Update data-machine to 0.289.1

## [5.11.9] - 2026-12-29

### Changed
- Run the agents a message calls on side by side
- Update data-machine to 0.289.0
- Update homeboy to 0.574.14
  - give runtime tmp maintenance its share of the daemon pass
  - stop spawning ps during normal macOS supervision
  - defer base test runs until candidate comparison needs them
  - share one tree remover
  - leave clean moved-target replays to PR checks by default

## [5.11.8] - 2026-12-29

### Changed
- Update data-machine to 0.287.0
- Update homeboy to 0.574.11
  - set up the hermetic test environment in one process
  - remove child folders after the last record is released
  - reclaim recovered attempts after their source checkout is gone

## [5.11.7] - 2026-12-28

### Changed
- Update homeboy to 0.574.9
  - keep HOME changes from rebuilding tests
  - resume bounded runtime-tmp reclamation

## [5.11.6] - 2026-12-28

### Changed
- Update data-machine to 0.286.0
- Update homeboy to 0.574.8
  - allow clean merges with documentation-only overlap
  - preserve warm Cargo targets when single-use runs finish
  - stop publication when operator feedback is pending

## [5.11.5] - 2026-12-28

### Changed
- Update data-machine to 0.285.0
- Update homeboy to 0.574.7
  - promote unpublished feedback on the original base
  - report artifact-less attachments and discarded deploy settings

## [5.11.4] - 2026-12-28

### Changed
- Update @extrachill/roadie to 0.112.2
  - show sleep wakes as collapsed prompt cards

## [5.11.3] - 2026-12-28

### Changed
- Update homeboy to 0.574.6
  - publish Homebrew formulas without downgrading the tap
  - share Composer downloads across isolated gates
  - resolve prefixed GitHub releases and honor Git commit markers
  - surface review lint passes in runs hotspots

## [5.11.2] - 2026-12-28

### Changed
- Internal improvements

## [5.11.1] - 2026-12-28

### Added
- provision WordPress site agents with WP-CLI

### Changed
- Update homeboy to 0.574.5
  - keep gate phase names stable across Cook bases
  - skip Git base lint when the candidate is clean

## [5.11.0] - 2026-12-28

### Added
- let the site start turns that WordPress.com runs

## [5.10.32] - 2026-12-28

### Fixed
- teach WordPress.com bots to schedule work with Data Machine's Message step

## [5.10.31] - 2026-12-28

### Changed
- Internal improvements

## [5.10.30] - 2026-12-28

### Changed
- Update homeboy to 0.574.3
  - report why a typed upgrade failure was refused
  - report the runner's own reason when preflight stops an upgrade
  - update the source checkout before recording its revision
  - skip daemon startup when a managed peer serves the store

## [5.10.29] - 2026-12-28

### Changed
- Update intelligence to 2.0.2
  - leave recurring tasks off while the wiki is unused
- Update @extrachill/roadie to 0.112.1
  - send OpenAI models a prompt cache key per conversation

## [5.10.28] - 2026-12-28

### Changed
- Update homeboy to 0.574.1
  - report attempt failures before promotion
  - report unreadable runner inventory as an unknown transfer
  - release the shared size record before walking roots

## [5.10.27] - 2026-12-28

### Changed
- Update homeboy to 0.574.0
  - add package-only exact-ref previews
  - let doctor find the runner daemon's store
  - keep the stall timeout and resource guard after a daemon restart

## [5.10.26] - 2026-12-28

### Changed
- Update homeboy to 0.573.0
  - let a gate name tests the change will add

## [5.10.25] - 2026-12-28

### Changed
- Update homeboy to 0.572.2
  - report Lab gate progress before runner submission
  - keep reporting progress after daemon restart

## [5.10.24] - 2026-12-28

### Changed
- Update homeboy to 0.572.1
  - explain refused base test checks and reserve baseline_red for proven failures

## [5.10.23] - 2026-12-28

### Changed
- Update homeboy to 0.572.0
  - run lint gates before tests and report all lint findings together
  - let self-pinning themes opt in to the release layout
  - release only after published Homeboy can read the manifest

## [5.10.22] - 2026-12-28

### Changed
- Update homeboy to 0.571.3
  - treat extension update as maintenance of this host
  - defer a category whose lock another cleanup holds
  - refresh extensions with the newly installed controller
  - keep multiline feedback from blocking verified publication
  - resume every category where the last automatic pass stopped

## [5.10.21] - 2026-12-28

### Changed
- Update homeboy to 0.571.1
  - expire unused gate inputs
  - let a release layout require a component setting

## [5.10.20] - 2026-12-28

### Changed
- Update homeboy to 0.570.17
  - record a cancelled continuation as cancelled, not failed
  - reuse a recent process listing across scratch deletions

## [5.10.19] - 2026-12-28

### Changed
- Update homeboy to 0.570.16
  - remove an invocation's temp tree when it ends
  - wait for unlisted required checks

## [5.10.18] - 2026-12-27

### Changed
- Internal improvements

## [5.10.17] - 2026-12-27

### Changed
- Update homeboy to 0.570.15
  - gates wait while the runner daemon is unverified

## [5.10.16] - 2026-12-27

### Changed
- Update homeboy to 0.570.14
  - give admitted dependency trees time to reclaim storage
  - report when a Git command is terminated by a signal
  - preserve managed service stop requests across heartbeats
  - use the newest upstream root when retrying a continued PR

## [5.10.15] - 2026-12-27

### Changed
- Update homeboy to 0.570.12
  - recognize local step binding after materialization
  - report kernel memory kills on interrupted attempts
  - finish interrupted Cook baseline removals

## [5.10.14] - 2026-12-27

### Changed
- Update homeboy to 0.570.11
  - let retries publish to their Cook’s destination after transport replacement
  - stop retrying repairs for superseded PR heads
  - refresh the destination index before publication reset

## [5.10.13] - 2026-12-27

### Fixed
- ask about a working remote task instead of sending the turn again

## [5.10.12] - 2026-12-27

### Changed
- Update homeboy to 0.570.10
  - reclaim whole scratch leases before scanning dependency trees
  - prepare gate fixes on the candidate's recorded base
  - support direct installs on WordPress Studio
- Update @extrachill/roadie to 0.112.0
  - serve OpenAI-compatible clients (/v1/models, /v1/chat/completions)

## [5.10.11] - 2026-12-27

### Changed
- Update homeboy to 0.570.8
  - attribute attempt time to the phase that ran

## [5.10.10] - 2026-12-27

### Changed
- Update homeboy to 0.570.7
  - follow the queued target repair instead of starting a second one

## [5.10.9] - 2026-12-27

### Fixed
- tell the runtime what the site added to a conversation

## [5.10.8] - 2026-12-27

### Changed
- Update homeboy to 0.570.6
  - skip vanished temp entries and report retention failure causes
  - project the current Cook attempt in list
  - connect local clients to the service daemon on their store

## [5.10.7] - 2026-12-27

### Changed
- Update homeboy to 0.570.5
  - return feedback when its attempt ends unpublished

## [5.10.6] - 2026-12-27

### Changed
- Update homeboy to 0.570.4
  - queue target repairs on delivery blockers
  - stop rescanning retained run artifacts

## [5.10.5] - 2026-12-27

### Changed
- Update homeboy to 0.570.3
  - a base that could not be measured is not reported as red
  - publish only artifacts built from the tagged commit

## [5.10.4] - 2026-12-27

### Changed
- Update homeboy to 0.570.2
  - reclaim dependency trees from idle finished attempts
  - continue publication when upstream configuration fails

## [5.10.3] - 2026-12-27

### Changed
- Update homeboy to 0.570.1
  - wait through brief runner outages during Cook admission

## [5.10.2] - 2026-12-27

### Changed
- Update homeboy to 0.570.0
  - add --moved-target to leave a moved target to PR checks
  - remove readers for unwritten orchestration values
  - report verified blocked Cooks as agent declines
  - reconcile pruned Lab jobs from durable run records
  - reclaim finished Lab workspaces from any controller on the runner that holds them

## [5.10.1] - 2026-12-27

### Fixed
- recognize a person signed in through WordPress.com

## [5.10.0] - 2026-12-27

### Added
- tie a turn's site commands to its conversation

## [5.9.3] - 2026-12-27

### Changed
- Update homeboy to 0.569.3
  - make diagnose report the Cook's recorded stop reason

## [5.9.2] - 2026-12-27

### Changed
- Update homeboy to 0.569.2
  - make a job store transaction cost only the jobs it changes
  - allow persisted release notes of any component in the repository

## [5.9.1] - 2026-12-25

### Changed
- Update homeboy to 0.569.1
  - a gate that timed out on a busy Lab is retried with a larger limit

## [5.9.0] - 2026-12-25

### Added
- ship runtime sessions in the integration plugin

### Changed
- Update homeboy to 0.569.0
  - log a daily storage line with recorded category sizes
  - finish interrupted runner execs from one daemon pass
  - keep runs with referenced command arguments writable

## [5.8.1] - 2026-12-25

### Changed
- Update homeboy to 0.568.2
  - report CPU by thread group in the usage line

## [5.8.0] - 2026-12-25

### Added
- announce the messages a runtime session saves

## [5.7.0] - 2026-12-25

### Added
- continue Discord threads from dispatch conversation_id

## [5.6.15] - 2026-12-25

### Changed
- Update homeboy to 0.568.1
  - retry a continued pull request after its agent merged the target branch

## [5.6.14] - 2026-12-25

### Changed
- Update homeboy to 0.568.0
  - add --withhold-gate-output to keep gate output off the forge

## [5.6.13] - 2026-12-25

### Changed
- Update homeboy to 0.567.3
  - delete refusals no stored run can trigger
  - retry a tagged release that never got a build runner
  - remove the finished run-record conversions

## [5.6.12] - 2026-12-25

### Changed
- Update @extrachill/roadie to 0.111.2
  - let the released extension use Pi's SDK

## [5.6.11] - 2026-12-25

### Changed
- Update homeboy to 0.567.1
  - answer task history from run rows over one store connection

## [5.6.10] - 2026-12-25

### Changed
- Update homeboy to 0.567.0
  - announce when a cadence starts failing and when it recovers
  - delete the last public items only tests call

## [5.6.9] - 2026-12-25

### Changed
- Update homeboy to 0.566.8
  - delete public items only tests call
  - a foreach step never finishes before its last item

## [5.6.8] - 2026-12-25

### Changed
- Update homeboy to 0.566.7
  - delete 60 public items nothing calls
  - recover opens the pull request after a failed publication pushed the branch

## [5.6.7] - 2026-12-24

### Fixed
- answer Roadie's WordPress lookups from a warm worker

## [5.6.6] - 2026-12-24

### Changed
- Update homeboy to 0.566.6
  - resolve the component once per gate environment
  - give step children the state directory of the daemon that spawned them

## [5.6.5] - 2026-12-24

### Changed
- Update homeboy to 0.566.5
  - take the run resource's state and phase from the run projection
  - end a cancelled step's runner wait promptly; merge service tests
  - no needs-attention alert for an attempt that has a successor
  - log the daemon's own resource use and slow requests

## [5.6.4] - 2026-12-24

### Changed
- Update homeboy to 0.566.4
  - decide ownership and recovery from one run projection
  - drop handoff re-checks the store already makes
- Update @extrachill/roadie to 0.111.1
  - pass commands to bash exactly as written

## [5.6.3] - 2026-12-24

### Changed
- Update homeboy to 0.566.3
  - give every private run-record field a sealed row

## [5.6.2] - 2026-12-24

### Changed
- Update @extrachill/roadie to 0.111.0
  - let host plugins give the agent tools with an agent_tools filter

## [5.6.1] - 2026-12-24

### Changed
- Update @extrachill/roadie to 0.110.0
  - run a channel's agent shell in a per-channel sandbox

## [5.6.0] - 2026-12-24

### Added
- offer chosen WordPress abilities as agent tools

## [5.5.29] - 2026-12-24

### Changed
- Update homeboy to 0.566.2
  - seal the remaining run-record fields

## [5.5.28] - 2026-12-24

### Changed
- Update homeboy to 0.566.1
  - drop triggers this version does not declare

## [5.5.27] - 2026-12-24

### Changed
- Update homeboy to 0.566.0
  - let a gate declare its failure final
  - run metadata accepts only a closed set of annotations
  - do not re-run the gates of a red candidate on a moved target
  - controller failure and staging ownership as typed fields

## [5.5.26] - 2026-12-24

### Changed
- Update homeboy to 0.565.36
  - provider executions as a typed ledger

## [5.5.25] - 2026-12-24

### Changed
- Update homeboy to 0.565.35
  - count a timed-out provider execution once
  - let an agent declare that no change is needed

## [5.5.24] - 2026-12-24

### Changed
- Update homeboy to 0.565.33
  - stop one job's processes from holding every gate

## [5.5.23] - 2026-12-24

### Changed
- Update homeboy to 0.565.32
  - progress and workspace evidence as typed fields

## [5.5.22] - 2026-12-24

### Changed
- Update homeboy to 0.565.31
  - reuse just-fetched tags when planning a release
  - give local agents and gates their own admission slots

## [5.5.21] - 2026-12-24

### Changed
- Update homeboy to 0.565.30
  - materialization evidence as typed fields
  - check only a run's own leases when removing scratch

## [5.5.20] - 2026-12-24

### Changed
- Update homeboy to 0.565.29
  - count deleted and renamed files when choosing tests

## [5.5.19] - 2026-12-23

### Changed
- Update homeboy to 0.565.28
  - stop refetching full history for partial-clone bundles
  - provider execution state as one typed field
  - run the full suite when a changed file may affect tests
  - terminal failure and stale-run evidence as typed fields
  - tell agents how to wait for background work
  - report a detached Cook as launched when its step starts first
  - stop the hermetic runner script racing other tests

## [5.5.18] - 2026-12-23

### Changed
- Update homeboy to 0.565.24
  - candidate adoption and acceptance as typed fields

## [5.5.17] - 2026-12-23

### Changed
- Update homeboy to 0.565.23
  - delivery and publication state as typed fields
  - deliver finished steps without waiting for the next poll
  - optimize SQLite, clap and serde_json in dev builds
  - run the full suite when a build manifest changes
  - skip a needless process scan and make the steer test wait for its provider
  - settle a Cook whose pull request already merged or closed without an alert

## [5.5.16] - 2026-12-23

### Changed
- Update homeboy to 0.565.20
  - keep waiting through a GitHub connection failure
  - keep submission identity on runs recorded before it became typed

## [5.5.15] - 2026-12-23

### Changed
- Update homeboy to 0.565.19
  - notice a finished provider without waiting out the poll interval
  - delete the reverse-broker job claim fields
  - keep a Cook cancelled during launch cancelled
  - wait for a head's workflow runs to finish, not only its listed checks
  - show the tool call in flight and tell agents to search only their workspace
  - keep Cook identity on runs recorded before it became a typed field

## [5.5.14] - 2026-12-23

### Changed
- Update homeboy to 0.565.17
  - repair a check that still fails after one base update

## [5.5.13] - 2026-12-23

### Changed
- Update homeboy to 0.565.16
  - notice a finished command without waiting out the poll interval
  - delete uncalled runner and contract code
  - follow payload references in every run record reader
  - delete uncalled worktree and cleanup code

## [5.5.12] - 2026-12-23

### Changed
- Update homeboy to 0.565.14
  - start the next step as soon as a step ends
  - replace a macOS daemon that lost its login session
  - keep Latest on the highest version

## [5.5.11] - 2026-12-23

### Fixed
- tell the user when a scheduled job gets no answer

## [5.5.10] - 2026-12-23

### Changed
- Update homeboy to 0.565.13
  - repository, controller and fanout identity as typed fields
  - start the next ordered child as soon as a merge is confirmed
  - stop a finished preview phase waiting for its heartbeat

## [5.5.9] - 2026-12-23

### Changed
- Update homeboy to 0.565.12
  - keep step start and finish times after job compaction
  - confirm a timed-out agent's diff before publishing it
  - ignore the primary checkout's untracked files at Cook admission
- Update intelligence to 1.6.0
  - limit an article to certain people or roles

## [5.5.8] - 2026-12-23

### Changed
- Update homeboy to 0.565.11
  - delete the unused reserved-CPU gate lane

## [5.5.7] - 2026-12-23

### Fixed
- tell a runtime about another runtime's open turn

## [5.5.6] - 2026-12-23

### Changed
- Update homeboy to 0.565.10
  - Cook identity as typed run fields
  - run every SSH runner as a host service

### Fixed
- give a busy runtime time to accept a turn

## [5.5.5] - 2026-12-23

### Changed
- Update homeboy to 0.565.9
  - stop adopting controller jobs without a scope
  - kill a descendant adopted after the kill deadline
  - stop rewriting the lease file on every request
  - size unseen gates by measured demand and honor priority
  - keep the destination worktree consistent when a Cook publishes its branch
  - settle gate runs that have no daemon job

## [5.5.4] - 2026-12-23

### Changed
- Update homeboy to 0.565.8
  - skip the service restart when the daemon already runs the selected binary
  - pack the dependency cache with zstd
  - settle runs whose runner job has ended
  - stop without waiting for an unanswered health probe
  - make progress saves cheap and skip unchanged ones
  - drop recovery for old Lab Git label refusals
  - give cancelled workloads their full shutdown grace
  - let a starting step finish launching before the daemon stops
- Update intelligence to 1.5.0
  - require WordPress 7.0
  - add a media library file to the wiki

### Fixed
- keep the chat going while an agent is offline

## [5.5.3] - 2026-12-22

### Changed
- Internal improvements
- Update intelligence to 1.3.0
  - show which person and bot made each change

## [5.5.2] - 2026-12-22

### Changed
- Update intelligence to 1.2.0
  - add a capability for reading a private wiki only

### Fixed
- tell runtimes when an agent decides whether to answer

## [5.5.1] - 2026-12-22

### Fixed
- let remote A2A 1.0 agents answer in site conversations

## [5.5.0] - 2026-12-22

### Added
- let a remote runtime run agents the site already has

## [5.4.21] - 2026-12-22

### Changed
- Update homeboy to 0.565.5
  - drop redundant checks from the reconcile sweep
  - run the full suite when the test harness changes
  - drop test-only disconnect parameters and generation selection
  - recover one runner-exec source per child
  - remove run-dir recovery from observation reconcile
  - retry lineage as typed fields
  - use synchronous=NORMAL on every observation store connection
  - settle task worktree records when their run ends

## [5.4.20] - 2026-12-22

### Changed
- Update homeboy to 0.565.3
  - index the stale-job and workflow-child lookups
  - stop the test wrapper hiding crashes and lost output, and leaking temp directories
  - hold Lab Cooks for their --after prerequisites
  - recover the finished candidate of an attempt from a retired layout
  - judge each check by its latest run

## [5.4.19] - 2026-12-22

### Fixed
- write WordPress chat replies to the site over HTTP

## [5.4.18] - 2026-12-22

### Fixed
- build routed turns from the saved conversation

## [5.4.17] - 2026-12-22

### Changed
- Update @extrachill/roadie to 0.109.1
  - send only what the turn adds in the system reminder

## [5.4.16] - 2026-12-22

### Fixed
- send notices to the site as run events
- run a redelivered WordPress chat message once

## [5.4.15] - 2026-12-22

### Changed
- Internal improvements
- Update @extrachill/roadie to 0.109.0
  - limit the tools a turn may run

## [5.4.14] - 2026-12-22

### Changed
- Update homeboy to 0.565.0
  - make one release commit for a components: all run
  - stop the dependency cache evicting itself on every monorepo run
  - reclaim runtime-tmp and controller-scratch with zero free inodes
  - let an operator retire feedback a green candidate already satisfies
  - reclaim dependency trees from finished controller-scratch workspaces and shorten retention under pressure
  - runner phase projection as a typed field
  - keep isolated gate temp on disk and report storage failures honestly
  - run cleanup on the host whose worktrees it cleans

### Fixed
- stop reporting a pool key passed this run as missing

## [5.4.13] - 2026-12-22

### Changed
- Update @extrachill/roadie to 0.108.1
  - add columns schema.sql gained to tables in existing databases

### Fixed
- keep plugin self-updates working if the repository moves
- start a fresh WordPress-chat install and keep the Kimaki migration from rolling back

## [5.4.12] - 2026-12-22

### Fixed
- run CLI dispatch on every site of a multisite

## [5.4.11] - 2026-12-22

### Fixed
- save the person's message in runtime-backed chats

## [5.4.10] - 2026-12-22

### Fixed
- stop the Roadie run when a chat is cancelled
- run the connector with the WP-CLI the installer probed
- attach the plugin zip to every release

## [5.4.9] - 2026-12-22

### Changed
- Scheduled jobs can message a WordPress.com-hosted agent
- Update homeboy to 0.563.2
  - prepared base and gate baselines as typed fields
  - let recover reach its step on hosts that deny local placement
  - send failing tests to the next attempt despite an earlier setup error

## [5.4.8] - 2026-12-22

### Changed
- Update homeboy to 0.563.1
  - keep a re-adopted job's result when its child exits
  - release terminal runs whose pull request merged or closed

## [5.4.7] - 2026-12-22

### Changed
- Update homeboy to 0.563.0
  - validate launches and return the run ID before admission
  - let CI finish before updating a head that is behind its base
  - stop pre-upgrade processes from restarting the upgraded daemon

## [5.4.6] - 2026-12-22

### Changed
- Update homeboy to 0.562.3
  - read runner job and remote run IDs from their typed run fields
  - drop converged controller-scratch rows from the index
  - report an accepted cancel that is still settling
  - fail when an analyzer cannot start and show why
  - keep a step alive until its process group ends
  - read failing tests past error: lines printed by passing tests

## [5.4.5] - 2026-12-22

### Changed
- Update homeboy to 0.562.2
  - Cook workspace binding as typed fields
  - count replacement blockers from run states without loading results
  - fold placement and admission leftovers into typed fields
  - delete retired compatibility paths and the tests that guard them
  - keep a partial delivery's remaining scope on its source issue
  - say Closes when the agent completed the task, even without a repro
  - recover active jobs of a dead daemon scope on a shared store
  - honor ordered .buildignore includes in packages

## [5.4.4] - 2026-12-22

### Fixed
- parse under the bash that ships with macOS

## [5.4.3] - 2026-12-22

### Fixed
- keep runtime agents routing when a saved agent record shares their slug

## [5.4.2] - 2026-12-22

### Changed
- Update homeboy to 0.562.1
  - drop runner-binding metadata copies in favour of lab_handoff, runner_job_terminal and run_owners
  - execution scheduling and step failure state as typed fields
  - release recorded Cook reservations without loading payloads
  - accept a v-prefixed --version
  - adopt a candidate from its clean base and name paths blocking adoption
  - add `runs find` to resolve PR, SHA, branch and id handles to persisted runs
  - stop inheriting workload-scoped TMPDIR into spawned daemons
  - exclude dependency hydration writes from Lab candidates
  - derive Cook worktrees from registered primary checkouts
  - reject bases missing from origin before admission
  - and 1 more

## [5.4.1] - 2026-12-21

### Changed
- Update homeboy to 0.561.6
  - delete drain intake and state.drain now that upgrades restart and re-adopt
  - reclaim Lab workspaces on the host that materialized them, reporting owner and inodes
  - keep gate logs and continuation workers off reclaimed temp roots

## [5.4.0] - 2026-12-21

### Added
- ship the runtime bridge in the integration plugin

### Changed
- Update homeboy to 0.561.5
  - publish cumulative changes after remediation
  - expire passed runs and their artifacts after seven days

## [5.3.4] - 2026-12-21

### Changed
- Update homeboy to 0.561.4
  - page Cook list, resolve Cook IDs across placements, always print the ID on --detach
  - typed newer-store error, schema-aware upgrade guard, and runner doctor schema check

## [5.3.3] - 2026-12-21

### Changed
- Update homeboy to 0.561.3
  - separate Cook gate queue time from command runtime
  - rearm a failed unclaimed continuation whose candidate passed its gates
  - gate pre-existing base test failures as a delta instead of aborting baseline_red

## [5.3.2] - 2026-12-21

### Changed
- Update homeboy to 0.561.2
  - report live Cook publication as queued or in progress, not unattempted
  - cap local execution and explain admission holds

## [5.3.1] - 2026-12-21

### Changed
- Update homeboy to 0.561.1
  - tolerate unknown child start identities in the job ledger

## [5.3.0] - 2026-12-21

### Added
- let remote A2A agents take runtime-backed conversation turns

## [5.2.0] - 2026-12-21

### Added
- let remote runtimes register agents and claim turns over REST

## [5.1.14] - 2026-12-21

### Fixed
- let runtime-backed agents join existing conversations

## [5.1.13] - 2026-12-21

### Changed
- Update homeboy to 0.561.0
  - enforce per-job CPU grants on Lab
  - recover Cook candidates that conflict with a moved target

## [5.1.12] - 2026-12-21

### Changed
- Update @extrachill/roadie to 0.108.0
  - coordinate Discord bot turns and add a policy provider

## [5.1.11] - 2026-12-21

### Changed
- Update homeboy to 0.560.5
  - promotion progress and replacement-gate fences as typed fields
  - upgrade restarts and re-adopts work instead of draining until idle
  - explain controller-behind admission waits

## [5.1.10] - 2026-12-21

### Changed
- Update homeboy to 0.560.4
  - reclaim idle shared Cargo targets without lifecycle metadata
  - verify Lab Git materialization modes at harvest
  - deduplicate control-plane ledger payloads

## [5.1.9] - 2026-12-21

### Changed
- Update homeboy to 0.560.3
  - remove base gates; verify ordinary gates only on the candidate

## [5.1.8] - 2026-12-21

### Changed
- Update homeboy to 0.560.2
  - hydrate only changed components in Lab review loops
  - compress dependency cache publications without reflinks
  - account for inode pressure and resume scratch retention
  - share npm downloads across isolated gate homes
  - exclude reaped job writes from daemon pressure attribution

## [5.1.7] - 2026-12-21

### Changed
- Update homeboy to 0.560.1
  - let queued jobs survive refresh restarts
  - mirror agent-task artifact refs before terminal registration

## [5.1.6] - 2026-12-21

### Changed
- Update homeboy to 0.560.0
  - fetch staged source directly from origin
  - land published PRs with --ship
  - store cancel request and live-cancel custody as one typed field
  - use Git trees for exec patch capture
  - reuse immutable Cargo cache files
  - plan dependency setup without running providers
  - avoid scanning protected job payloads during retention
  - bound controller scratch sizing and resume retention
  - stop SSH workspace prune from mistaking its wrapper for an owner
  - make cook-batch plan-only results explicit

## [5.1.5] - 2026-12-20

### Changed
- Runtime sessions: save a new conversation as its agent's

## [5.1.4] - 2026-12-20

### Fixed
- isolate Cook jobs from the daemon memory budget

## [5.1.3] - 2026-12-20

### Fixed
- key saved conversations by Agents API session ID

## [5.1.2] - 2026-12-20

### Changed
- Internal improvements

## [5.1.1] - 2026-12-20

### Changed
- Update @extrachill/roadie to 0.107.0
  - emit thread_renamed when a held thread's name changes

### Fixed
- retain managed VPS per-service resource history

## [5.1.0] - 2026-12-20

### Added
- keep recorded thread titles in sync with thread names

## [5.0.7] - 2026-12-20

### Changed
- Update homeboy to 0.559.3
  - eliminate the gate containment test PID race

## [5.0.6] - 2026-12-20

### Changed
- Update homeboy to 0.559.2
  - skip changed-since-base gates during Cook base-gate admission
  - one restart-survival verdict from the daemon job ledger
  - stop scanning settled history during idle maintenance

## [5.0.5] - 2026-12-20

### Fixed
- preserve shared conversation history on runtime session push

## [5.0.4] - 2026-12-20

### Changed
- Update homeboy to 0.559.1
  - name the gate CPU reserve when it holds Lab admission
  - Restore recovery when moved-target verification is blocked

## [5.0.3] - 2026-12-20

### Changed
- Update homeboy to 0.559.0
  - replay retained runner results during Cook recovery
  - re-adopt local children by portable process start identity

## [5.0.2] - 2026-12-20

### Changed
- Update homeboy to 0.558.9
  - bound rendered gate names and label changed-component gates

## [5.0.1] - 2026-12-20

### Changed
- Update homeboy to 0.558.8
  - stage release batches before switching providers first
  - record step timeout kills as timed_out

## [5.0.0] - 2026-12-20

### Changed
- Record Roadie threads under WordPress channel owners
- Update homeboy to 0.558.7
  - reclaim job temporary files with scratch leases
  - wait for gate scratch space and retry storage failures
  - recover candidates after Lab gate transport failures
  - honor host placement policy during regate recovery
  - isolate hygiene, runtime promotion, and release fixtures

## [4.0.3] - 2026-12-20

### Changed
- Update @extrachill/roadie to 0.106.0
  - include channel and server metadata in thread_created

## [4.0.2] - 2026-12-20

### Changed
- Update homeboy to 0.558.5
  - skip terminal history scans when no jobs are due
  - attribute Cook usage to recorded phases

## [4.0.1] - 2026-12-20

### Changed
- Enable AGENTS.md composition through memory-file registration

## [4.0.0] - 2026-12-19

### Changed
- adopt the Agents API dispatch connector contract
- Update homeboy to 0.558.4
  - scope breaking commits to the monorepo component they name
  - preserve the start of timed-out gate logs

## [3.35.36] - 2026-12-19

### Changed
- Register AGENTS.md from the managed guidance mu-plugin

## [3.35.35] - 2026-12-19

### Fixed
- fail closed on runtime chat permissions

## [3.35.34] - 2026-12-19

### Changed
- Update homeboy to 0.558.3
  - never orphan a task Cook admission whose launcher dies before recording it

## [3.35.33] - 2026-12-19

### Changed
- Update homeboy to 0.558.2
  - bind Lab gate candidate check to HEAD and tree, and let adoption supersede a stale regate failure

## [3.35.32] - 2026-12-19

### Changed
- Update homeboy to 0.558.1
  - run same-runner Lab gates in the verified agent-stage workspace
  - keep run-plan envelopes parseable through runner result redaction

## [3.35.31] - 2026-12-19

### Changed
- Keep Data Machine AGENTS.md composition at the WordPress root

## [3.35.30] - 2026-12-19

### Changed
- Update homeboy to 0.558.0
  - add per-gate must-pass verification

## [3.35.29] - 2026-12-18

### Changed
- Update @extrachill/roadie to 0.105.3
  - re-send speaker context after compaction

## [3.35.28] - 2026-12-18

### Changed
- Update homeboy to 0.557.2
  - type unpublished ship repair retries instead of polling CI on their local SHA
  - admit red test baselines with identified failures

## [3.35.27] - 2026-12-18

### Changed
- Update homeboy to 0.557.1
  - create issue Cook destinations at the pinned base

## [3.35.26] - 2026-12-18

### Changed
- Update homeboy to 0.557.0
  - make the caller-data size limit configurable

## [3.35.25] - 2026-12-18

### Changed
- Update homeboy to 0.556.0
  - stop retrying repeated step failures

## [3.35.24] - 2026-12-17

### Changed
- Update intelligence to 1.1.6
  - Harden wiki read surfaces, context-server trust, and wiki write paths

## [3.35.23] - 2026-12-17

### Changed
- Update homeboy to 0.555.1
  - seed a persistent runner Git mirror for thin transfers and record materialization retries

## [3.35.22] - 2026-12-17

### Fixed
- run runtime session migration during setup and upgrade

## [3.35.21] - 2026-12-17

### Changed
- Update homeboy to 0.555.0
  - Show live provider activity and make run logs easier to page
  - verify local delivery after Cook conflict recovery

## [3.35.20] - 2026-12-17

### Changed
- Update homeboy to 0.554.24
  - converge runner binaries by kind

## [3.35.19] - 2026-12-17

### Changed
- Update homeboy to 0.554.23
  - adopt gate receipts after runner reconnect

## [3.35.18] - 2026-12-17

### Changed
- Update homeboy to 0.554.22
  - keep nested bullets as entry details

## [3.35.17] - 2026-12-16

### Changed
- Update homeboy to 0.554.21
  - recover Cooks whose controller daemon stopped with the job active
  - accept object-cache checkouts when snapshots exclude .git
  - keep the cause, log ref, and workspace of a failed gate dependency setup
  - one controller/daemon skew verdict that names a converging fix
  - never replace a compatible daemon with work in flight because a client of another build connected
  - print the JSON status envelope with wait_reason when piped
  - replay npm prepare after a dependency cache restore
  - keep dev-sync builds and name failed runner commands
  - name the missing destination plainly when --head and --task-url are absent

## [3.35.16] - 2026-12-16

### Fixed
- key runtime sessions and move raw files out of metadata

## [3.35.15] - 2026-12-16

### Changed
- Update @extrachill/roadie to 0.105.2
  - let host notices steer a busy turn instead of waiting it out

## [3.35.14] - 2026-12-16

### Changed
- Update homeboy to 0.554.20
  - reconnect and adopt terminal receipts for in-flight jobs
  - retry transient Git transport failures during Cook admission
- Update intelligence to 1.1.5
  - gate command servers, restrict transports and agent access, enforce wiki read policy on core surfaces and confine wiki writes

## [3.35.13] - 2026-12-16

### Changed
- Update homeboy to 0.554.19
  - verify warm-cache checkouts as Git materializations

## [3.35.12] - 2026-12-16

### Changed
- Update intelligence to 1.1.4
  - dedicated wiki taxonomies, extension-less bin entry points, stdin bridge credentials, content backfill and hydration host allowlist

## [3.35.11] - 2026-12-16

### Changed
- Update homeboy to 0.554.18
  - converge when the live file already matches the merged commit
  - isolate missing release assets in outdated deploys
- Update intelligence to 1.1.3
  - enforce read policy, write confinement and input validation across wiki, import and bridge paths

## [3.35.10] - 2026-12-16

### Changed
- Update intelligence to 1.1.2
  - apply source and status read policy to public wiki results
  - limit public knowledge-graph reads to published pages

## [3.35.9] - 2026-12-15

### Changed
- Update homeboy to 0.554.17
  - pin PR rework to the advertised merge-base
  - retain failed step and Cook gate output

## [3.35.8] - 2026-12-15

### Changed
- Update homeboy to 0.554.15
  - show live Lab baseline gate preparation in status

## [3.35.7] - 2026-12-15

### Changed
- Update homeboy to 0.554.14
  - estimate Lab Git transfer cost before placement
  - cascade Cook cancellation to active attempts and report what stopped
  - bind gate fixtures in provider sessions

## [3.35.6] - 2026-12-15

### Changed
- Update homeboy to 0.554.13
  - give gate setup its own timeout budget

## [3.35.5] - 2026-12-15

### Changed
- Update homeboy to 0.554.12
  - compact gate Git caches and pack only pinned history
  - seed missing gate commits from origin on the runner
  - reuse frozen provider evidence after concurrent publish

## [3.35.4] - 2026-12-14

### Fixed
- hide raw session metadata and expose the conversation ID

## [3.35.3] - 2026-12-14

### Changed
- Update homeboy to 0.554.11
  - deliver feedback after terminal attempts

## [3.35.2] - 2026-12-14

### Fixed
- preserve nginx vhosts with an inline Markdown deny

## [3.35.1] - 2026-12-14

### Fixed
- claim host capabilities only where wp-coding-agents runs beside WordPress

## [3.35.0] - 2026-12-14

### Added
- let hosts shape the site agent setup conversation

## [3.34.0] - 2026-12-14

### Added
- guide new site agents through first-conversation setup

## [3.33.8] - 2026-12-14

### Changed
- Update homeboy to 0.554.10
  - wait for rebound Cook attempts to publish
- Update @extrachill/roadie to 0.105.1
  - phrase agent-facing directives as positive actions

## [3.33.7] - 2026-12-14

### Changed
- phrase shipped agent guidance as positive instructions

## [3.33.6] - 2026-12-14

### Changed
- Update homeboy to 0.554.9
  - treat failing repro gates as candidate failures

## [3.33.5] - 2026-12-14

### Changed
- Converge the nginx Markdown deny on setup and upgrade

## [3.33.4] - 2026-12-13

### Changed
- Update homeboy to 0.554.8
  - route scoped review and review batch to Lab

## [3.33.3] - 2026-12-13

### Changed
- Update homeboy to 0.554.7
  - align staged workspace root and dispatch cwd for nested components

## [3.33.2] - 2026-12-13

### Changed
- Update @extrachill/roadie to 0.105.0
  - add roadie_report_issue tool for shell-free intake tickets
  - prune attachment cache and cap carried compaction file lists

## [3.33.1] - 2026-12-13

### Changed
- Update @extrachill/roadie to 0.104.0
  - expose current Discord thread messages to agents
  - carry user messages verbatim through compaction

## [3.33.0] - 2026-12-13

### Added
- persist Roadie issue reporting settings

## [3.32.11] - 2026-12-13

### Changed
- Update intelligence to 1.1.0
  - make agent conversation history searchable and readable

## [3.32.10] - 2026-12-13

### Changed
- Update homeboy to 0.554.6
  - derive continuation deadlines from declared budgets

## [3.32.9] - 2026-12-12

### Changed
- Update homeboy to 0.554.5
  - rebuild missing published continuation workspaces

## [3.32.8] - 2026-12-12

### Changed
- Update homeboy to 0.554.4
  - surface feedback continuation refusals

## [3.32.7] - 2026-12-12

### Changed
- Update homeboy to 0.554.3
  - acknowledge feedback continuation intents

## [3.32.6] - 2026-12-12

### Changed
- batch conversation recording over WordPress REST

## [3.32.5] - 2026-12-12

### Changed
- Update homeboy to 0.554.2
  - show dependency setup commands and working directories in preview
  - repair legacy target-move blockers on the live tip
  - name the failing gate command and first error line in notifications

## [3.32.4] - 2026-12-12

### Changed
- Update homeboy to 0.554.1
  - give repairs check evidence, key them per failure, and block on a dead continuation

## [3.32.3] - 2026-12-12

### Changed
- Update homeboy to 0.554.0
  - include upstream changes in dependency refresh notes
  - Follow replacement Lab gate jobs without re-enqueueing

## [3.32.2] - 2026-12-12

### Changed
- Update homeboy to 0.553.0

## [3.32.1] - 2026-12-12

### Changed
- Update homeboy to 0.552.1

## [3.32.0] - 2026-12-12

### Added
- record Roadie thread conversations in the Agents API conversation store

## [3.31.9] - 2026-12-12

### Changed
- Update @extrachill/roadie to 0.103.0

## [3.31.8] - 2026-12-12

### Changed
- Update homeboy to 0.552.0

## [3.31.7] - 2026-12-12

### Changed
- Update homeboy to 0.551.1

## [3.31.6] - 2026-12-12

### Changed
- Update homeboy to 0.551.0

## [3.31.5] - 2026-12-11

### Changed
- Update homeboy to 0.550.0

## [3.31.4] - 2026-12-11

### Changed
- Update homeboy to 0.549.0

## [3.31.3] - 2026-12-11

### Changed
- Update homeboy to 0.548.1

## [3.31.2] - 2026-12-11

### Changed
- Update homeboy to 0.548.0

## [3.31.1] - 2026-12-11

### Changed
- Update homeboy to 0.547.1

## [3.31.0] - 2026-12-11

### Added
- start --wait blocks and returns the upgrade's result

## [3.30.21] - 2026-12-11

### Changed
- Update homeboy to 0.547.0

## [3.30.20] - 2026-12-11

### Changed
- wp-control: let the warm worker boot through its own transport

## [3.30.19] - 2026-12-11

### Changed
- Update homeboy to 0.546.1

## [3.30.18] - 2026-12-11

### Fixed
- turn off Roadie status footers for WordPress runtime chats

## [3.30.17] - 2026-12-11

### Changed
- Update homeboy to 0.546.0

## [3.30.16] - 2026-12-11

### Changed
- Update @extrachill/roadie to 0.102.1

## [3.30.15] - 2026-12-11

### Changed
- Update homeboy to 0.545.1

## [3.30.14] - 2026-12-11

### Fixed
- mark accepted runtime chat turns as pending

## [3.30.13] - 2026-12-11

### Changed
- Update homeboy to 0.545.0

## [3.30.12] - 2026-12-11

### Fixed
- map pre-created A2A sessions on the first runtime turn

## [3.30.11] - 2026-12-11

### Changed
- Update homeboy to 0.544.8

## [3.30.10] - 2026-12-11

### Changed
- Update homeboy to 0.544.7

### Fixed
- mark agents with a chat runtime as human-facing

## [3.30.9] - 2026-12-11

### Changed
- Update homeboy to 0.544.6

## [3.30.8] - 2026-12-11

### Changed
- Update homeboy to 0.544.4

## [3.30.7] - 2026-12-11

### Changed
- Update homeboy to 0.544.3

## [3.30.6] - 2026-12-11

### Changed
- Update homeboy to 0.544.2

## [3.30.5] - 2026-12-11

### Changed
- Internal improvements

## [3.30.4] - 2026-12-11

### Changed
- Update homeboy to 0.543.1

## [3.30.3] - 2026-12-11

### Changed
- Update homeboy to 0.543.0

## [3.30.2] - 2026-12-11

### Changed
- retire the runtime model mu-plugin; Data Machine reports the model

## [3.30.1] - 2026-12-11

### Changed
- Update homeboy to 0.542.3

## [3.30.0] - 2026-12-10

### Added
- site tools — wp, and grep/find on the mount through site-exec

## [3.29.3] - 2026-12-10

### Changed
- Update homeboy to 0.542.2

## [3.29.2] - 2026-12-10

### Changed
- Update @extrachill/roadie to 0.102.0

## [3.29.1] - 2026-12-10

### Fixed
- restore WordPress runtime chat turn delivery

## [3.29.0] - 2026-12-10

### Added
- report the agent's model with its injectable memory files

## [3.28.15] - 2026-12-10

### Changed
- Update homeboy to 0.542.1

## [3.28.14] - 2026-12-10

### Changed
- Update homeboy to 0.542.0

## [3.28.13] - 2026-12-10

### Changed
- Update homeboy to 0.541.2

## [3.28.12] - 2026-12-10

### Changed
- Update homeboy to 0.541.1

## [3.28.11] - 2026-12-10

### Changed
- Update homeboy to 0.541.0

## [3.28.10] - 2026-12-10

### Changed
- Update homeboy to 0.540.0

## [3.28.9] - 2026-12-10

### Changed
- Update homeboy to 0.539.0

## [3.28.8] - 2026-12-10

### Changed
- Update homeboy to 0.538.8

## [3.28.7] - 2026-12-09

### Fixed
- keep TMPDIR when Homeboy runs as the service user

## [3.28.6] - 2026-12-09

### Changed
- Update homeboy to 0.538.7

## [3.28.5] - 2026-12-09

### Fixed
- run the pin upgrade from an executable TMPDIR

## [3.28.4] - 2026-12-09

### Changed
- serve boot-flag, --batch and concurrent calls from a warm worker

## [3.28.3] - 2026-12-09

### Changed
- skip per-site probes when Data Machine is network-active

## [3.28.2] - 2026-12-09

### Changed
- Update homeboy to 0.538.6

## [3.28.1] - 2026-12-09

### Changed
- Update @extrachill/roadie to 0.101.3

## [3.28.0] - 2026-12-09

### Added
- provision, upgrade and verify the credential pool host as a managed role

## [3.27.18] - 2026-12-09

### Changed
- Update homeboy to 0.538.5

## [3.27.17] - 2026-12-09

### Changed
- Update homeboy to 0.538.4

## [3.27.16] - 2026-12-09

### Changed
- Update homeboy to 0.538.3

## [3.27.15] - 2026-12-09

### Changed
- Update homeboy to 0.538.2

## [3.27.14] - 2026-12-09

### Changed
- Update homeboy to 0.538.1

## [3.27.13] - 2026-12-09

### Changed
- Update homeboy to 0.538.0

## [3.27.12] - 2026-12-09

### Changed
- Update homeboy to 0.537.0

## [3.27.11] - 2026-12-09

### Changed
- Update homeboy to 0.536.16

## [3.27.10] - 2026-12-09

### Changed
- Update homeboy to 0.536.15

## [3.27.9] - 2026-12-09

### Changed
- Update @extrachill/roadie to 0.101.2

## [3.27.8] - 2026-12-09

### Changed
- Store runtime sessions in the Agents API table store

## [3.27.7] - 2026-12-09

### Changed
- Update @extrachill/roadie to 0.101.1

## [3.27.6] - 2026-12-09

### Changed
- Update @extrachill/roadie to 0.101.0

## [3.27.5] - 2026-12-09

### Changed
- Update homeboy to 0.536.14

## [3.27.4] - 2026-12-08

### Changed
- Update homeboy to 0.536.13

## [3.27.3] - 2026-12-08

### Fixed
- surface homeboy upgrade output when the pin converge fails

## [3.27.2] - 2026-12-08

### Changed
- Update homeboy to 0.536.12

## [3.27.1] - 2026-12-08

### Changed
- Update homeboy to 0.536.11

## [3.27.0] - 2026-12-08

### Added
- restart the warm worker right after a command that changes the site

## [3.26.0] - 2026-12-08

### Added
- track Data Machine and Intelligence through a release lock and core update hooks

## [3.25.6] - 2026-12-08

### Changed
- Update homeboy to 0.536.10

## [3.25.5] - 2026-12-08

### Changed
- Update @extrachill/roadie to 0.100.2

## [3.25.4] - 2026-12-08

### Changed
- Update homeboy to 0.536.9

## [3.25.3] - 2026-12-08

### Changed
- Update homeboy to 0.536.8

## [3.25.2] - 2026-12-08

### Changed
- Update homeboy to 0.536.7

## [3.25.1] - 2026-12-08

### Changed
- Update homeboy to 0.536.6

## [3.25.0] - 2026-12-08

### Added
- serve plain calls from a warm WordPress worker

### Changed
- Update @extrachill/roadie to 0.100.1

## [3.24.2] - 2026-12-08

### Changed
- Update homeboy to 0.536.5

## [3.24.1] - 2026-12-08

### Changed
- Internal improvements

## [3.24.0] - 2026-12-07

### Added
- add steer-only turns

## [3.23.1] - 2026-12-07

### Changed
- Update @extrachill/roadie to 0.100.0

## [3.23.0] - 2026-12-07

### Added
- add wca-turn/1 spec and conformance check

## [3.22.7] - 2026-12-07

### Changed
- Update @extrachill/roadie to 0.99.0

## [3.22.6] - 2026-12-07

### Changed
- Update @extrachill/roadie to 0.98.0

## [3.22.5] - 2026-12-07

### Changed
- Update @extrachill/roadie to 0.97.1

## [3.22.4] - 2026-12-07

### Changed
- Update @extrachill/roadie to 0.97.0

## [3.22.3] - 2026-12-07

### Changed
- Update @extrachill/roadie to 0.96.0

## [3.22.2] - 2026-12-06

### Changed
- Update homeboy to 0.535.5

## [3.22.1] - 2026-12-06

### Changed
- Internal improvements

## [3.22.0] - 2026-12-06

### Added
- add wp-control --batch to run several WP-CLI commands in one WordPress boot

## [3.21.1] - 2026-12-06

### Fixed
- activate projected context from a plainly named generation
- install bin/roadie launcher only when the Roadie chat bridge is enabled

## [3.21.0] - 2026-12-06

### Added
- isolate Cook daemon memory bursts from the chat bridge

## [3.20.0] - 2026-12-06

### Added
- add agent slice CPU policy and validate host.conf with the fetched upgrade script

## [3.19.5] - 2026-12-06

### Changed
- Update homeboy to 0.534.1

## [3.19.4] - 2026-12-06

### Changed
- Update homeboy to 0.534.0

## [3.19.3] - 2026-12-06

### Changed
- Update homeboy to 0.533.1

## [3.19.2] - 2026-12-06

### Fixed
- define convergence wrappers at top level so --plugins-only completes

## [3.19.1] - 2026-12-06

### Changed
- Update homeboy to 0.533.0

## [3.19.0] - 2026-12-06

### Added
- install and update Intelligence from Automattic/intelligence release zip by default
- accept --host-guidance <file> for generated AGENTS.md

## [3.18.2] - 2026-12-06

### Changed
- Internal improvements

## [3.18.1] - 2026-12-05

### Fixed
- size the agent slice from configured reservations and allow host-config pins

## [3.18.0] - 2026-12-05

### Added
- list the conversations with a stored session

## [3.17.4] - 2026-12-05

### Changed
- Update homeboy to 0.531.10

## [3.17.3] - 2026-12-05

### Fixed
- restart bridges only when something they loaded changed

## [3.17.2] - 2026-12-05

### Fixed
- long-poll claims inside one WordPress boot instead of booting every second

## [3.17.1] - 2026-12-05

### Fixed
- wordpress platform loads getOrCreateRuntime from runtime-registry

## [3.17.0] - 2026-12-05

### Added
- install runtime-sessions mu-plugin into external WordPress mounts

## [3.16.0] - 2026-12-05

### Added
- read adapter config from an option

## [3.15.0] - 2026-12-05

### Added
- persist runtime sessions in the site's Agents API conversation store

## [3.14.3] - 2026-12-05

### Fixed
- emit per-step deadline-exceeded warning from the calling shell

## [3.14.2] - 2026-12-05

### Changed
- wait on bounded steps instead of polling them

## [3.14.1] - 2026-12-05

### Changed
- Update homeboy to 0.531.9

## [3.14.0] - 2026-12-05

### Added
- add wp-coding-agents-runtime dispatch transport

## [3.13.13] - 2026-12-05

### Changed
- Update homeboy to 0.531.8

## [3.13.12] - 2026-12-05

### Changed
- Update homeboy to 0.531.7

## [3.13.11] - 2026-12-05

### Changed
- Update homeboy to 0.531.6

## [3.13.10] - 2026-12-05

### Changed
- Update homeboy to 0.531.5

## [3.13.9] - 2026-12-05

### Changed
- Update homeboy to 0.531.3

## [3.13.8] - 2026-12-05

### Changed
- Update homeboy to 0.531.2

## [3.13.7] - 2026-12-05

### Changed
- Update homeboy to 0.531.1

## [3.13.6] - 2026-12-05

### Changed
- Update homeboy to 0.531.0

## [3.13.5] - 2026-12-05

### Changed
- Update homeboy to 0.530.3

## [3.13.4] - 2026-12-05

### Fixed
- reserve host headroom when sizing the agent slice

## [3.13.3] - 2026-12-05

### Changed
- Update homeboy to 0.530.2

## [3.13.2] - 2026-12-05

### Changed
- Update homeboy to 0.530.1

## [3.13.1] - 2026-12-04

### Added
- describe a mounted site and a site-exec command

### Changed
- Update homeboy to 0.530.0

## [3.13.0] - 2026-12-04

### Added
- host-config opt-in and multisite drain

## [3.12.41] - 2026-12-04

### Changed
- Update homeboy to 0.529.8

## [3.12.40] - 2026-12-04

### Changed
- Update homeboy to 0.529.7

## [3.12.39] - 2026-12-04

### Changed
- Update @extrachill/roadie to 0.95.0

## [3.12.38] - 2026-12-04

### Changed
- Update homeboy to 0.529.6

## [3.12.37] - 2026-12-04

### Changed
- Update homeboy to 0.529.5

## [3.12.36] - 2026-12-04

### Changed
- Update homeboy to 0.529.4

## [3.12.35] - 2026-12-04

### Changed
- Update @extrachill/roadie to 0.94.1

## [3.12.34] - 2026-12-04

### Changed
- Update homeboy to 0.529.3

## [3.12.33] - 2026-12-04

### Changed
- Update homeboy to 0.529.2

## [3.12.32] - 2026-12-04

### Changed
- Update homeboy to 0.529.1

## [3.12.31] - 2026-12-04

### Changed
- Internal improvements

## [3.12.30] - 2026-12-04

### Changed
- Accept already-fetched Data Machine context for external WordPress setups
- Update @extrachill/roadie to 0.94.0

## [3.12.29] - 2026-12-04

### Changed
- fetch external WordPress context in one WP-CLI call
- Update @extrachill/roadie to 0.93.2

## [3.12.28] - 2026-12-03

### Changed
- Inbound bridge: deliver queued events to an HTTP runtime and post Slack replies
- Update homeboy to 0.520.0

## [3.12.27] - 2026-12-03

### Changed
- Update homeboy to 0.519.13

## [3.12.26] - 2026-12-03

### Changed
- Update homeboy to 0.519.12

## [3.12.25] - 2026-12-03

### Changed
- Update homeboy to 0.519.11

## [3.12.24] - 2026-12-03

### Changed
- Update homeboy to 0.519.10

## [3.12.23] - 2026-12-03

### Changed
- Update homeboy to 0.519.9

## [3.12.22] - 2026-12-03

### Changed
- Update homeboy to 0.519.8

## [3.12.21] - 2026-12-03

### Changed
- Internal improvements

## [3.12.20] - 2026-12-02

### Changed
- Update @extrachill/roadie to 0.93.0

## [3.12.19] - 2026-12-02

### Changed
- Update homeboy to 0.518.4

## [3.12.18] - 2026-12-02

### Changed
- Update homeboy to 0.518.3
- Update @extrachill/roadie to 0.92.1

## [3.12.17] - 2026-12-02

### Changed
- Update homeboy to 0.518.2

## [3.12.16] - 2026-12-02

### Changed
- Update homeboy to 0.518.1

## [3.12.15] - 2026-12-02

### Changed
- Update homeboy to 0.518.0

## [3.12.14] - 2026-12-02

### Changed
- Update homeboy to 0.517.9

## [3.12.13] - 2026-12-02

### Changed
- Update homeboy to 0.517.7

## [3.12.12] - 2026-12-02

### Changed
- Update homeboy to 0.517.6

## [3.12.11] - 2026-12-02

### Changed
- Update @extrachill/roadie to 0.92.0

## [3.12.10] - 2026-12-02

### Fixed
- skip symlinked installs and swap subtree updates atomically

## [3.12.9] - 2026-12-02

### Changed
- Update homeboy to 0.517.5

## [3.12.8] - 2026-12-02

### Changed
- Update homeboy to 0.517.4

## [3.12.7] - 2026-12-02

### Changed
- Update homeboy to 0.517.3

## [3.12.6] - 2026-12-01

### Changed
- Update homeboy to 0.517.2

## [3.12.5] - 2026-12-01

### Changed
- Update homeboy to 0.517.1

## [3.12.4] - 2026-12-01

### Changed
- Update homeboy to 0.517.0

## [3.12.3] - 2026-12-01

### Changed
- Update homeboy to 0.516.0

## [3.12.2] - 2026-12-01

### Changed
- Update homeboy to 0.515.0

## [3.12.1] - 2026-12-01

### Changed
- Update homeboy to 0.514.0

## [3.12.0] - 2026-12-01

### Added
- add --roadie-send-listen option preserved across re-render

### Changed
- Update homeboy to 0.513.0
- Update @extrachill/roadie to 0.91.0

## [3.11.92] - 2026-12-01

### Changed
- Update homeboy to 0.512.9

## [3.11.91] - 2026-12-01

### Changed
- Update homeboy to 0.512.8

## [3.11.90] - 2026-12-01

### Changed
- Update homeboy to 0.512.7

## [3.11.89] - 2026-12-01

### Changed
- Update homeboy to 0.512.6

## [3.11.88] - 2026-11-30

### Changed
- Update homeboy to 0.512.5

## [3.11.87] - 2026-11-30

### Changed
- Update homeboy to 0.512.4

## [3.11.86] - 2026-11-30

### Changed
- Update homeboy to 0.512.3

## [3.11.85] - 2026-11-30

### Changed
- Update homeboy to 0.512.2

## [3.11.84] - 2026-11-30

### Changed
- Update homeboy to 0.512.1

## [3.11.83] - 2026-11-30

### Changed
- Update homeboy to 0.512.0

## [3.11.82] - 2026-11-30

### Changed
- Internal improvements

## [3.11.81] - 2026-11-29

### Changed
- Internal improvements

## [3.11.80] - 2026-11-29

### Changed
- Update homeboy to 0.506.2

## [3.11.79] - 2026-11-29

### Changed
- Update homeboy to 0.506.1

## [3.11.78] - 2026-11-29

### Fixed
- preserve live Cook workers across restarts

## [3.11.77] - 2026-11-29

### Changed
- Update homeboy to 0.506.0

## [3.11.76] - 2026-11-29

### Changed
- Update homeboy to 0.505.0
- Update @extrachill/roadie to 0.90.0

## [3.11.75] - 2026-11-29

### Fixed
- guide team seats to discover public web fetch

## [3.11.74] - 2026-11-29

### Fixed
- keep rendered guidance toolchain-agnostic

## [3.11.73] - 2026-11-29

### Changed
- Update homeboy to 0.504.4

## [3.11.72] - 2026-11-29

### Changed
- Internal improvements

## [3.11.71] - 2026-11-28

### Fixed
- scope team-seat read to wp-content
- converge the root install's system binary on the pin

## [3.11.70] - 2026-11-28

### Changed
- Update homeboy to 0.501.4

## [3.11.69] - 2026-11-28

### Changed
- Update homeboy to 0.501.3

## [3.11.68] - 2026-11-28

### Changed
- Update homeboy to 0.501.2

## [3.11.67] - 2026-11-28

### Changed
- Update homeboy to 0.501.1

## [3.11.66] - 2026-11-28

### Changed
- Update homeboy to 0.501.0

## [3.11.65] - 2026-11-28

### Fixed
- converge existing service system PATH order

## [3.11.64] - 2026-11-28

### Fixed
- accept quoted service homes and Composer diagnostics
- keep system runtimes behind managed service binaries

## [3.11.63] - 2026-11-27

### Changed
- Update homeboy to 0.499.0

## [3.11.62] - 2026-11-27

### Changed
- Update homeboy to 0.498.0

## [3.11.61] - 2026-11-27

### Changed
- Update homeboy to 0.497.33

## [3.11.60] - 2026-11-27

### Changed
- Update homeboy to 0.497.32

## [3.11.59] - 2026-11-26

### Changed
- Update homeboy to 0.497.31

### Fixed
- apply OOM protection to running service processes

## [3.11.58] - 2026-11-26

### Changed
- bump GitHub Actions off the Node 20 runtime

### Fixed
- share agent memory budget and protect local caches

## [3.11.57] - 2026-11-25

### Changed
- Update homeboy to 0.497.24

## [3.11.56] - 2026-11-25

### Changed
- Update homeboy to 0.497.23

## [3.11.55] - 2026-11-25

### Changed
- Update homeboy to 0.497.22

## [3.11.54] - 2026-11-25

### Changed
- Update homeboy to 0.497.21

## [3.11.53] - 2026-11-25

### Changed
- Update homeboy to 0.497.20

## [3.11.52] - 2026-11-25

### Changed
- Update homeboy to 0.497.19

## [3.11.51] - 2026-11-25

### Changed
- Update homeboy to 0.497.18

## [3.11.50] - 2026-11-25

### Changed
- Update homeboy to 0.497.17

## [3.11.49] - 2026-11-25

### Changed
- Update homeboy to 0.497.16

## [3.11.48] - 2026-11-25

### Changed
- Update homeboy to 0.497.15

## [3.11.47] - 2026-11-25

### Changed
- Update homeboy to 0.497.14

## [3.11.46] - 2026-11-25

### Changed
- Update homeboy to 0.497.13

## [3.11.45] - 2026-11-25

### Changed
- Update homeboy to 0.497.12

## [3.11.44] - 2026-11-25

### Changed
- Update homeboy to 0.497.11

## [3.11.43] - 2026-11-25

### Changed
- Update homeboy to 0.497.10

## [3.11.42] - 2026-11-25

### Changed
- Update homeboy to 0.497.9

## [3.11.41] - 2026-11-25

### Changed
- Update homeboy to 0.497.8

## [3.11.40] - 2026-11-25

### Changed
- Update homeboy to 0.497.7

## [3.11.39] - 2026-11-25

### Changed
- Update homeboy to 0.497.6

## [3.11.38] - 2026-11-25

### Changed
- Update homeboy to 0.497.5

## [3.11.37] - 2026-11-25

### Changed
- Update homeboy to 0.497.4

## [3.11.36] - 2026-11-25

### Changed
- Update homeboy to 0.497.3

## [3.11.35] - 2026-11-25

### Changed
- Update homeboy to 0.497.2

## [3.11.34] - 2026-11-25

### Changed
- Update homeboy to 0.497.1

## [3.11.33] - 2026-11-25

### Changed
- Update homeboy to 0.497.0

## [3.11.32] - 2026-11-24

### Changed
- Update homeboy to 0.496.7

## [3.11.31] - 2026-11-24

### Changed
- Update homeboy to 0.496.6

## [3.11.30] - 2026-11-24

### Changed
- Update homeboy to 0.496.5
- Update @extrachill/roadie to 0.88.0

## [3.11.29] - 2026-11-24

### Fixed
- route team-seat turns to person-scoped ability tools
- allow read-only grep/find/ls for team seats without exposing secrets
- run agent-wp as the current speaker when --user is omitted

## [3.11.28] - 2026-11-24

### Changed
- Internal improvements
- Update homeboy to 0.496.4

## [3.11.27] - 2026-11-24

### Changed
- Internal improvements
- Update homeboy to 0.496.3

## [3.11.26] - 2026-11-24

### Changed
- Update homeboy to 0.496.1

## [3.11.25] - 2026-11-24

### Changed
- Update homeboy to 0.496.0

## [3.11.24] - 2026-11-24

### Changed
- Update homeboy to 0.495.3

## [3.11.23] - 2026-11-24

### Changed
- Update homeboy to 0.495.2

## [3.11.22] - 2026-11-23

### Changed
- Update homeboy to 0.495.1

## [3.11.21] - 2026-11-23

### Changed
- Update homeboy to 0.495.0

## [3.11.20] - 2026-11-23

### Changed
- Update homeboy to 0.494.5

## [3.11.19] - 2026-11-23

### Changed
- Update homeboy to 0.494.4

## [3.11.18] - 2026-11-23

### Changed
- Update homeboy to 0.494.3

## [3.11.17] - 2026-11-23

### Fixed
- set opcache.revalidate_path=1 for PHP-FPM so Homeboy can use atomic release dirs

## [3.11.16] - 2026-11-23

### Changed
- Update homeboy to 0.494.2

## [3.11.15] - 2026-11-23

### Changed
- Update homeboy to 0.494.1

## [3.11.14] - 2026-11-23

### Changed
- Update homeboy to 0.494.0

## [3.11.13] - 2026-11-23

### Changed
- Update homeboy to 0.493.1

## [3.11.12] - 2026-11-23

### Changed
- Update homeboy to 0.493.0

## [3.11.11] - 2026-11-23

### Changed
- Update homeboy to 0.492.3

## [3.11.10] - 2026-11-23

### Changed
- Update homeboy to 0.492.2

## [3.11.9] - 2026-11-23

### Changed
- Update homeboy to 0.492.1

## [3.11.8] - 2026-11-23

### Changed
- Update homeboy to 0.492.0

## [3.11.7] - 2026-11-23

### Changed
- Update homeboy to 0.491.1

## [3.11.6] - 2026-11-23

### Changed
- Update homeboy to 0.491.0

## [3.11.5] - 2026-11-23

### Changed
- notify extrachill when a dependency refresh releases

## [3.11.4] - 2026-11-23

### Changed
- refresh immediately when an upstream releases
- Update homeboy to 0.490.1

## [3.11.3] - 2026-11-22

### Changed
- Internal improvements
- Update homeboy to 0.490.0
- Update @extrachill/roadie to 0.86.4

## [3.11.2] - 2026-11-22

### Changed
- Internal improvements

## [3.11.1] - 2026-11-22

### Changed
- dispatch component-released to extrachill after each release
- Update homeboy to 0.488.11

## [3.11.0] - 2026-11-21

### Added
- pin Homeboy and converge the managed binary on upgrade

## [3.10.0] - 2026-11-20

### Added
- let the agent apply PHP security patch upgrades

## [3.9.0] - 2026-11-20

### Added
- place agent caches on configured workspace storage

## [3.8.4] - 2026-11-20

### Fixed
- bound agent memory and protect local database services

## [3.8.3] - 2026-11-18

### Changed
- Internal improvements
- Update @extrachill/roadie to 0.85.1

## [3.8.2] - 2026-11-18

### Fixed
- state the <@USER_ID> Discord mention format in the managed bridge prompt

## [3.8.1] - 2026-11-16

### Changed
- stop treating a dash-leading secret as a grep option

## [3.8.0] - 2026-11-16

### Added
- allow host-declared local upgrade accounts

### Fixed
- share Roadie service tool PATH

## [3.7.18] - 2026-11-11

### Fixed
- bound WordPress platform tests and eliminate upload readiness race

## [3.7.17] - 2026-11-11

### Changed
- Update @extrachill/roadie to 0.84.25

## [3.7.16] - 2026-11-11

### Fixed
- direct parallel scoped work to runtime subagents

## [3.7.15] - 2026-11-11

### Changed
- Update @extrachill/roadie to 0.84.24

## [3.7.14] - 2026-11-11

### Changed
- Update @extrachill/roadie to 0.84.22

### Fixed
- never refuse site-root forks on ambiguous or pending task ownership

## [3.7.13] - 2026-11-10

### Changed
- Update @extrachill/roadie to 0.84.18

## [3.7.12] - 2026-11-10

### Changed
- fake wp writes its state atomically

## [3.7.11] - 2026-11-09

### Changed
- Update @extrachill/roadie to 0.84.14

## [3.7.10] - 2026-11-08

### Changed
- Update @extrachill/roadie to 0.84.13

## [3.7.9] - 2026-11-08

### Changed
- Update @extrachill/roadie to 0.84.12

## [3.7.8] - 2026-11-07

### Changed
- Update @extrachill/roadie to 0.84.11

## [3.7.7] - 2026-11-06

### Changed
- Internal improvements
- Update @extrachill/roadie to 0.84.8

## [3.7.6] - 2026-11-04

### Changed
- Deny public access to root-level agent Markdown files

### Fixed
- render parseable systemd BindPaths operands
- keep agent scratch off the production root volume

## [3.7.5] - 2026-11-02

### Changed
- Update @extrachill/roadie to 0.84.4

## [3.7.4] - 2026-11-01

### Changed
- Make agent scratch an explicit --agent-tmpdir choice

## [3.7.3] - 2026-11-01

### Changed
- Put agent scratch on the workspace volume with age-based cleanup

## [3.7.2] - 2026-11-01

### Changed
- Update @extrachill/roadie to 0.84.3

## [3.7.1] - 2026-11-01

### Changed
- Update @extrachill/roadie to 0.84.2

## [3.7.0] - 2026-10-31

### Added
- install and upgrade Data Machine from GitHub release zips

## [3.6.0] - 2026-10-31

### Added
- delete the OpenCode runtime; Pi is the only runtime

## [3.5.18] - 2026-10-31

### Changed
- Pin Roadie 0.84.1 with fork-safe reworded fork notes

## [3.5.17] - 2026-10-31

### Fixed
- attribute HOMEBOY_REQUESTER to the speaker's display name

## [3.5.16] - 2026-10-30

### Changed
- Update @extrachill/roadie to 0.83.13

## [3.5.15] - 2026-10-30

### Changed
- Update @extrachill/roadie to 0.83.12

## [3.5.14] - 2026-10-30

### Changed
- Update @extrachill/roadie to 0.83.11

### Fixed
- lead the Homeboy section with its purpose

## [3.5.13] - 2026-10-30

### Fixed
- quote space-capable Environment= values in homeboy-daemon.service

## [3.5.12] - 2026-10-30

### Fixed
- leave workspace checkouts operator-owned after setup

## [3.5.11] - 2026-10-29

### Changed
- Route Homeboy guidance runner health and Cook recovery to current CLI verbs

## [3.5.10] - 2026-10-29

### Changed
- Update @extrachill/roadie to 0.83.8

## [3.5.9] - 2026-10-28

### Changed
- Update @extrachill/roadie to 0.83.7

## [3.5.8] - 2026-10-28

### Changed
- Internal improvements
- Update @extrachill/roadie to 0.83.6

## [3.5.7] - 2026-10-27

### Changed
- Internal improvements
- Update @extrachill/roadie to 0.83.4

## [3.5.6] - 2026-10-26

### Fixed
- map chat speaker to HOMEBOY_REQUESTER

## [3.5.5] - 2026-10-26

### Changed
- Revert "Protect the agent home site's identity from automated changes (#824)"
- Update @extrachill/roadie to 0.82.1

## [3.5.4] - 2026-10-26

### Changed
- Protect the agent home site's identity from automated changes

## [3.5.3] - 2026-10-23

### Changed
- Internal improvements
- Update @extrachill/roadie to 0.78.1

## [3.5.2] - 2026-10-22

### Changed
- declare the Node 24 runtime the Roadie gates need

## [3.5.1] - 2026-10-22

### Fixed
- pin the default lock port for the web-user CLI channel

## [3.5.0] - 2026-10-21

### Added
- dispatch personal onboarding intros asynchronously

### Changed
- Update @extrachill/roadie to 0.73.13

### Fixed
- use Node 24 for release post-refresh tests

## [3.4.0] - 2026-10-20

### Added
- release non-breaking Roadie and Pi pin refreshes automatically

## [3.3.0] - 2026-10-20

### Added
- refresh Roadie and Pi pins through Homeboy's declared dependency_stack

## [3.2.0] - 2026-10-20

### Added
- host opt-ins declared in a reviewed git repo

## [3.1.4] - 2026-10-19

### Fixed
- fail the upgrade when the Roadie install did not land

## [3.1.3] - 2026-10-19

### Changed
- Internal improvements

## [3.1.2] - 2026-10-19

### Changed
- isolate convention-file fixture from host AGENTS.md

## [3.1.1] - 2026-10-19

### Fixed
- require resolve-chat-person before switching WordPress identity plugins

## [3.1.0] - 2026-10-19

### Added
- local launchd upgrade path for roadie upgrade / /upgrade-and-restart

## [3.0.2] - 2026-10-17

### Fixed
- wordpress platform resolves runtime modules through the managed symlinked entrypoint

## [3.0.1] - 2026-10-17

### Changed
- Internal improvements

## [3.0.0] - 2026-10-17

### Added
- opt-in --wordpress-chat-agent activation for the WordPress runtime-chat pipeline
- route Pi sessions through the WP AI Gateway
- wordpress chat platform plugin over the inbound queue and run write abilities
- route runtime-backed agents' chat turns through the inbound queue
- self-serve identity linking via link-chat-identity
- make wordpress-context a thin adapter over resolve-chat-person
- carry ROADIE_PI_TITLE_MODEL like ROADIE_PI_MODEL
- give seats their per-person MCP servers from the context
- derive the chat seat tier from the Data Machine agent access role
- render the remote pool admin key (roadie#238)

### Changed
- allow an explicit bump on manual dispatch
- boot-test the Roadie pin and route breaking releases through a PR
- seed roadie-fork-workspace fixture runs through agent-task cook
- remove the Codex and Claude Code runtimes
- configure Roadie as Pi-only and pin v0.67.1

### Fixed
- isolate bridge-render.sh from ambient host config and secrets roots
- answers to a waiting run resume the same run
- wordpress platform follows only the main session's lifecycle
- refresh-roadie-pin can detect breaking releases and retry its PR
- name the cause of a failed WordPress context lookup and make its timeout configurable
- gate dependent upgrade steps on a timed-out Roadie bridge install
- converge managed ROADIE_PLUGINS on existing systemd units
- surface AGENTS.md compose failures when the webroot is not writable
- resolve the managed homeboy binary for the AGENTS.md homeboy section
- read homeboy list rows from data.entities
- remove the managed Codex projection when Codex is not the runtime

## [2.3.0] - 2026-10-14

### Added
- bill a bot through a remote credential pool host

## [2.2.2] - 2026-10-14

### Fixed
- make the managed prompt backend- and platform-neutral

## [2.2.1] - 2026-10-14

### Changed
- actually pin Homeboy for the fork-workspace fixture

### Fixed
- send AGENTS.md once when the runtime loads it from disk
- render ROADIE_PI_MODEL only when Pi can serve it

## [2.2.0] - 2026-10-13

### Added
- provision Pi and run it as Roadie's backend once it verifies

### Fixed
- declare the OpenCode backend so Roadie 0.60 does not crash-loop

## [2.1.2] - 2026-10-13

### Fixed
- upgrade refreshes the installer-owned ROADIE_PLUGINS list

## [2.1.1] - 2026-10-13

### Fixed
- cook wp-coding-agents

## [2.1.0] - 2026-10-13

### Changed
- retire the Roadie OpenCode plugins in favor of Roadie-native primitives

### Fixed
- context provider owns all Data Machine memory; tolerate DM without principal layer

## [2.0.17] - 2026-10-10

### Changed
- move the bridge off subrouter onto Roadie credential pools

### Fixed
- give the daemon the bridge session sender so cook notifications deliver

## [2.0.16] - 2026-10-10

### Fixed
- keep Homeboy's data root on the workspace volume

## [2.0.15] - 2026-10-09

### Fixed
- fetch the bot's guild member by id, not members/@me

## [2.0.14] - 2026-10-09

### Fixed
- rename the kimaki Discord role to Roadie on install/upgrade

## [2.0.13] - 2026-10-09

### Fixed
- tolerate PHP diagnostics on the WordPress context resolver's stdout

## [2.0.12] - 2026-10-08

### Fixed
- pin database service identity correction

## [2.0.11] - 2026-10-08

### Fixed
- pin verified IPC authentication runtime

## [2.0.10] - 2026-10-08

### Fixed
- keep narrow upgrades outside repository materialization

## [2.0.9] - 2026-10-08

### Fixed
- fork same-repository coordinators without stopping workers

## [2.0.8] - 2026-10-06

### Fixed
- pin published source-attributed fork diagnostics

## [2.0.7] - 2026-10-06

### Fixed
- keep bound checkout authority during pending task admission

## [2.0.6] - 2026-10-06

### Changed
- verify fork ownership against published Homeboy v0.409.0

### Fixed
- share runtime providers with unregistered fork repositories
- select fork repositories from active task ownership

## [2.0.5] - 2026-10-06

### Fixed
- restore opencode.json model choices when the health gate rolls back to Kimaki
- keep conversation forks reliable across repository scopes

## [2.0.4] - 2026-10-06

### Changed
- release automatically on push to main

### Fixed
- cook wp-coding-agents

## [2.0.3] - 2026-10-05

### Fixed
- enable native workspace APIs for automatic forks
- resolve automatic fork ownership from coding scope

## [2.0.2] - 2026-10-05

### Changed
- Internal improvements

## [2.0.1] - 2026-10-05

### Fixed
- verify live Homeboy WordPress extension readiness
- cook wp-coding-agents

## [2.0.0] - 2026-10-05

### Added
- provision fork workspaces through Homeboy
- refresh the Roadie pin to the newest release automatically
- resolve Roadie speaker context through WordPress memory
- supervise the Homeboy daemon as its own systemd unit
- move subscription accounts and model choices into subrouter during the Kimaki migration
- export Homeboy's bridge-neutral session contract to agent shells

### Changed
- make portable OpenCode specialist projection explicit
- /upgrade-and-restart upgrades the install; retire the upgrade skill
- replace Kimaki with Roadie; Telegram and cc-connect bridges removed until Roadie supports them

### Fixed
- retain explicit Roadie application policy in managed services
- reload managed launchd configuration on restart
- honor canonical agent grants for Roadie user context
- cook wp-coding-agents
- retire Kimaki grants and unit once Roadie is healthy
- keep managed Homeboy first when upgrading the service PATH
- admit locked local tool paths for self-upgrade
- emit literal upgrade help under macOS system Bash
- preserve Roadie migration parity across upgrades
- service PATH prefers the service user's OpenCode over a distro copy
- command guard treats heredoc bodies as data
- converge OpenCode version, Composer and the Roadie migration
- preserve managed prompt dispatch and enforce coding ownership

## [1.25.7] - 2026-10-01

### Fixed
- cook wp-coding-agents

## [1.25.6] - 2026-09-27

### Fixed
- reject cross-user Kimaki restart records before write

## [1.25.5] - 2026-09-27

### Fixed
- compose AGENTS.md as the site directory owner

## [1.25.4] - 2026-09-27

### Fixed
- converge Homeboy on one compose-visible service binary

## [1.25.3] - 2026-09-27

### Fixed
- keep managed Homeboy upgrades service-owned
- bake a compose-reachable homeboy path into AGENTS.md guidance

## [1.25.2] - 2026-09-27

### Fixed
- cook wp-coding-agents

## [1.25.1] - 2026-09-26

### Fixed
- accept matching OpenCode general agent model
- reconcile legacy global Claude auth plugin on upgrade

## [1.25.0] - 2026-09-26

### Added
- provision managed-vps host prerequisites agents need

### Fixed
- claude-code-auth defers to Kimaki and shares its auth-state contract

## [1.24.0] - 2026-09-23

### Added
- run the local wp server with a worker pool

### Fixed
- restart-continuation sudo/unit-drift/dispatch-flag + upgrade.sh --help hang

## [1.23.3] - 2026-09-22

### Fixed
- resolve Claude Code client identity dynamically
- stop writing generated backups into the public document root
- avoid duplicating AGENTS memory source

## [1.23.2] - 2026-09-20

### Fixed
- phrase AGENTS.md guidance as positive routing

## [1.23.1] - 2026-09-20

### Fixed
- remove retired homeboy-codebox-agent-tasks AGENTS.md guidance on sync

## [1.23.0] - 2026-09-19

### Added
- route every privilege grant through one validated path

### Fixed
- capture an AGENTS.md composition failure instead of aborting on it
- share the launchd document frame and escape every value

## [1.22.2] - 2026-09-16

### Fixed
- agent state follows the service identity

## [1.22.1] - 2026-09-16

### Fixed
- hand the installation profile to the service identity and degrade when unreadable

## [1.22.0] - 2026-09-15

### Added
- add host process capability contract

### Changed
- hermetic service migration preflight

### Fixed
- account for install source and replaced files
- recover nested abandoned compose leases
- coalesce explicit site across worktrees
- harden memory compose lease recovery
- coalesce concurrent memory composition
- make shell file metadata portable
- gate guidance provenance remediation
- harden guidance provenance remediation
- expose guidance provenance
- isolate agent WP-CLI registration warnings
- fail closed process capability
- require complete CLI process contract
- declare installed host process support

## [1.21.2] - 2026-09-06

### Changed
- isolate multi-instance rendering

### Fixed
- isolate service-user install environment
- make managed Kimaki install self-upgradable
- update Claude Code client identity
- report managed systemd unit health during reconcile
- bake the resolved homeboy path into AGENTS.md guidance

## [1.21.1] - 2026-09-03

### Fixed
- upgrade manifests written before general_agent existed

## [1.21.0] - 2026-09-03

### Added
- materialize declared workspace repositories
- add focused WordPress integration package
- resolve DMC Cook destinations
- route DMC worktrees through Homeboy
- configure typed DMC retention
- enable native general dispatch

### Changed
- keep convergence fixture generic
- update convergence option probe
- declare OpenCode workspace repository
- retire DMC integration paths
- retire removed Homeboy map fixture
- retire DMC integration contracts
- update workspace guidance assertion
- add DMC-free workspace fixture
- decouple capability consumers with hooks
- provide disabled Homeboy fixture
- Refactor setup and upgrade through shared convergence
- persist credential-free installation profile
- reconcile plugins-only desired state
- Manage an optional local WordPress service
- map Homeboy handoff freshness evidence
- Route worktree guidance through Homeboy
- Preserve DMC-owned worktree abilities
- Route DMC planning through standalone provider
- make WordPress CLI transport argv-native
- distinguish verification guidance from compose calls

### Fixed
- stop a failed system prompt patch from blocking service start
- converge managed runtime projections
- reconcile workspace verification authority
- resolve local Kimaki plugin paths directly
- verify retired option without parsing output
- preserve Homeboy test executable
- report partial plugin mutations
- retain Homeboy adapter CI coverage
- retire unsupported DMC migrations
- preserve DMC-free workspace invariants
- require worktree owner references
- stabilize composed WP-CLI transport
- preserve native DMC worktree creation
- configure native general model
- preserve WP CLI transport in AGENTS guidance
- Fix Homeboy worktree freshness contract
- leave copied DMC installs to Homeboy
- mark trackerless lifecycle plans explicitly
- fail closed on unusable WP CLI transports
- allow trackerless release planning
- decouple DMC finalizer state
- decouple DMC lifecycle finalizer config
- finalize Homeboy DMC lifecycles
- allow trackerless lifecycle resolution
- isolate WP-CLI scalar captures from PHP diagnostics
- Fix DMC planning supervision timeout
- quote Kimaki systemd WordPress transport JSON
- carry argv-native WordPress transport through Kimaki memory sync
- resolve WordPress CLI transport by capability
- restore DMC tracker adoption by path
- flag disposable task worktree in Homeboy DMC provider config
- report typed converge refusals faithfully
- deduplicate overlapping skill roots
- isolate subagent graph JSON
- negotiate standalone DMC task lookup
- verify plugin state after WP-CLI preambles
- make Data Machine worker opt-in
- isolate DMC workspace path output
- isolate DMC provider discovery JSON
- escape Data Machine worker launchd XML
- isolate DMC JSON from diagnostics
- bound plugin-only phases
- wire DMC tracker attachment into Homeboy
- resume managed Kimaki upgrades after restart
- align Homeboy verification guidance
- make DMC readiness recovery replayable
- validate DMC resolve template
- scope plugins-only upgrades
- bound DMC task lookup supervision
- bound DMC workspace discovery

## [1.20.2] - 2026-08-24

### Fixed
- skip stale plugins during release recovery

## [1.20.1] - 2026-08-24

### Fixed
- recover interrupted DMC release pointer

## [1.20.0] - 2026-08-24

### Added
- configure task lookup absence
- resolve DMC worktrees by task

### Fixed
- reap bounded lookup session leader
- resolve exact DMC worktrees standalone
- isolate DMC task lookup processes
- bound DMC task process capture
- normalize numeric task ports
- bound DMC task result projection
- use bounded complete DMC task lookup
- bound DMC task worktree lookup

## [1.19.2] - 2026-08-24

### Fixed
- resolve DMC worktree from scoped inventory

## [1.19.1] - 2026-08-24

### Fixed
- embed local subagent graph sources
- discover DMC workspace before Homeboy config

## [1.19.0] - 2026-08-24

### Added
- manage copied DMC releases

### Changed
- defer Data Machine memory composition
- stabilize DMC integration path assertion
- execute colocated subagent reader payload

### Fixed
- allow bounded DMC worktree planning
- scope DMC worktree inventory by repository
- verify DMC release asset digests
- preserve DMC tracker evidence in resolve
- classify OpenCode projection failures
- resolve DMC provider from source contract
- preserve upgrade recovery summaries
- bootstrap colocated OpenCode subagent graph
- plan DMC worktrees for Homeboy
- expose DMC provider convergence

## [1.18.1] - 2026-08-22

### Fixed
- evaluate bounded log policies frequently
- bound unreadable proc descriptor evidence
- probe standalone DMC provider readiness

## [1.18.0] - 2026-08-22

### Added
- provision managed VPS capabilities

### Changed
- drop the opencode-claude-auth wrapper strip, keep the decision pinned

### Fixed
- pass Homeboy lifecycle to DMC ensure
- use standalone DMC worktree provider
- retry external WordPress transport
- preserve external context records

## [1.17.0] - 2026-08-21

### Added
- separate gateway model identity
- project subagents into external runtimes
- support portable external WordPress runtimes
- project Agents API subagents for OpenCode

### Changed
- repair degenerate snapshots and refuse to record them
- Scope inbound claims by runtime
- Add external inbound event delivery
- Add durable inbound event bridge

### Fixed
- seed external Kimaki credentials
- avoid hanging Kimaki version probe
- retry stalled external graph reads
- bound external subagent graph reads
- skip PHP package detection with dependencies
- use native OpenAI gateway provider
- tolerate Kimaki lookup startup latency
- order external WordPress global flags
- use OpenCode environment interpolation
- serialize empty subagent maps
- configure gateway for external runtimes
- bound CLI dispatch process trees
- Fix canonical OpenCode workspace permissions
- bridge Kimaki session attribution

## [1.16.3] - 2026-08-07

### Fixed
- make scaffold-to-editable actually work, three bugs deep

## [1.16.2] - 2026-08-07

### Fixed
- an hour is not a latency, it is a wall

## [1.16.1] - 2026-08-07

### Fixed
- a crashed prompt test is not a leaking prompt filter

## [1.16.0] - 2026-08-07

### Added
- assert the cross-layer invariants with verify.sh

## [1.15.0] - 2026-08-06

### Added
- reconcile the owned source set continuously, not at upgrade time

## [1.14.0] - 2026-08-06

### Added
- derive the owned source set from site state

### Fixed
- the unit's environment must follow the service identity
- redact CLI transport diagnostics

## [1.13.1] - 2026-08-05

### Fixed
- reconcile the manifest and migrate the sibling option keys

## [1.13.0] - 2026-08-05

### Added
- project the declared owned sources to a readable manifest

## [1.12.0] - 2026-08-05

### Added
- owned mode defaults to a non-root service user
- migrate an installed root agent onto a non-root service user
- guard the agent runtime against admin-UI deactivation on managed installs

### Changed
- rename posture to source mode (workspace | owned)

### Fixed
- run the whole test suite in CI, and repair the break it was hiding
- use environment for Kimaki lock port

## [1.11.4] - 2026-08-03

### Fixed
- reconcile external_directory and pass all declarations to the reconciler

## [1.11.3] - 2026-08-03

### Fixed
- grant log paths as both literal and subtree

## [1.11.2] - 2026-08-03

### Changed
- Restore the wordpress-source section's purpose; close the wp-admin/wp-config/mu-plugins gaps

## [1.11.1] - 2026-08-03

### Fixed
- scope managed posture to declared owned sources
- set KIMAKI_NO_DEFAULT_CHANNEL on managed Kimaki services

## [1.11.0] - 2026-08-02

### Added
- support a managed-hosting posture

## [1.10.7] - 2026-07-29

### Fixed
- configure targeted DMC path resolution
- provision DMC Cook worktree destinations

## [1.10.6] - 2026-07-27

### Fixed
- isolate agent sync from login profiles
- deduplicate managed runtime skills
- detect stale Kimaki dispatch helpers
- stop provisioning exposing wp-config.php

## [1.10.5] - 2026-07-24

### Fixed
- remove Homeboy notification command shim

## [1.10.4] - 2026-07-24

### Changed
- Refine generated agent routing guidance

### Fixed
- Fix effective prompt contract drift

## [1.10.3] - 2026-07-23

### Fixed
- migrate legacy Claude edit denies

## [1.10.2] - 2026-07-23

### Fixed
- anchor Claude WordPress edit denies

## [1.10.1] - 2026-07-23

### Changed
- Own generic WordPress agent guidance and runtime permissions

## [1.10.0] - 2026-07-22

### Added
- Bridge Kimaki context to Homeboy notifications: map validated Kimaki thread/channel snowflakes to a generic Homeboy notification route (`HOMEBOY_NOTIFICATION_ROUTE`) at the OpenCode-to-wrapper boundary, with concurrent-thread isolation, so a cook reports run completion back to its originating Discord thread without hardcoding launcher assumptions in Homeboy core ([#261](https://github.com/Extra-Chill/wp-coding-agents/pull/261)) (by Chris Huber)

## [1.9.8] - 2026-07-22

### Changed
- Invalidate cached Homeboy guidance on upgrades ([#289](https://github.com/Extra-Chill/wp-coding-agents/pull/289)) (by Chris Huber)

## [1.9.7] - 2026-07-21

### Changed
- Generate live Homeboy configuration pointers in AGENTS.md ([#287](https://github.com/Extra-Chill/wp-coding-agents/pull/287)) (by Chris Huber)

## [1.9.6] - 2026-07-16

### Fixed
- support evolving Kimaki prompt signatures

## [1.9.5] - 2026-07-13

### Fixed
- make non-root upgrades idempotent

## [1.9.4] - 2026-07-13

### Fixed
- back up Kimaki config in writable state

## [1.9.3] - 2026-07-13

### Fixed
- preserve web directory permissions during sync

## [1.9.2] - 2026-07-13

### Fixed
- omit directory times during carried sync

## [1.9.1] - 2026-07-13

### Fixed
- support non-root carried plugin sync

## [1.9.0] - 2026-07-13

### Added
- support multiple service instances
- configure targeted DMC worktree resolution
- add Data Machine worker heartbeat (#262)

### Changed
- register runtime context projections
- Install worker heartbeat during upgrades

### Fixed
- drive cron from worker heartbeat (#270)
- resolve Studio CLI for Data Machine worker (#267)
- map DMC worktree safety output for Homeboy
- normalize ownership + group-write on service files written into the web tree
- enumerate homeboy CLI command map live at AGENTS.md compose time (#254)

## [1.8.6] - 2026-07-05

### Fixed
- prune AGENTS.md upgrade backups

## [1.8.5] - 2026-07-05

### Fixed
- allow non-root upgrade identity adoption

## [1.8.4] - 2026-07-03

### Fixed
- sync OpenCode auth state on account rotation

## [1.8.3] - 2026-07-03

### Fixed
- refresh Anthropic OAuth after auth failures

## [1.8.2] - 2026-07-03

### Fixed
- sync OpenCode auth plugin during upgrade

## [1.8.1] - 2026-07-03

### Fixed
- harden OpenCode Anthropic OAuth refresh

## [1.8.0] - 2026-07-02

### Added
- add OpenCode Claude Code auth

## [1.7.0] - 2026-07-02

### Added
- add Codex as a supported runtime with generated AGENTS.override.md loading, project-local skills, runtime attribution, and a managed Data Machine memory mirror
- add Codex runtime support

## [1.6.2] - 2026-06-30

### Fixed
- support macOS bash in Homeboy provider config

## [1.6.1] - 2026-06-30

### Changed
- Clarify Homeboy AGENTS orchestration map

## [1.6.0] - 2026-06-30

### Added
- configure homeboy DMC worktree provider

### Fixed
- make upgrade cover the Claude Code runtime + single-agent scoping

## [1.5.4] - 2026-06-26

### Fixed
- grant kimaki dispatch to service user

## [1.5.3] - 2026-06-21

### Fixed
- run scheduled Kimaki dispatch as the adopted service user

## [1.5.2] - 2026-06-18

### Fixed
- pin writable HOME for CLI dispatch so scheduled kimaki sends survive WP-cron

## [1.5.1] - 2026-06-16

### Changed
- gate homeboy AGENTS guidance fixture

### Fixed
- gate generated AGENTS guidance

## [1.5.0] - 2026-06-15

### Added
- write DATAMACHINE_COMPOSE_AGENTS_MD gate to wp-config on setup/upgrade

### Changed
- Add opt-in WP AI Gateway setup for OpenCode
- Revert "fix kimaki dm memory prompt injection"

### Fixed
- fix opencode dm instruction repair
- fix kimaki dm memory prompt injection
- fix kimaki instruction prompt leaks

## [1.4.9] - 2026-06-15

### Fixed
- resolve kimaki binary against adopted service identity, not invoking shell

## [1.4.8] - 2026-06-15

### Fixed
- fix kimaki managed system prompt patch

## [1.4.7] - 2026-06-15

### Changed
- test kimaki managed runtime freshness

### Fixed
- fix kimaki final system prompt stripping
- fix kimaki datamachine command context
- fix kimaki launchd stale opencode cleanup

## [1.4.6] - 2026-06-14

### Fixed
- fix homeboy project resolution by site path

## [1.4.5] - 2026-06-14

### Fixed
- fix homeboy component attach status handling

## [1.4.4] - 2026-06-14

### Fixed
- Fix managed Kimaki prompt replacement and skill surface enforcement.

## [1.4.3] - 2026-06-14

### Changed
- Internal improvements

## [1.4.2] - 2026-06-13

### Changed
- assert live managed runtime state

### Fixed
- refresh managed upgrade skill
- tolerate partial component pruning
- prune stale worktree components
- fix upgrade homeboy service user context

## [1.4.1] - 2026-06-13

### Changed
- clarify managed prompt replacement invariant

### Fixed
- keep managed prompt conditional
- replace managed system prompt
- strip stale orchestration guidance

## [1.4.0] - 2026-06-13

### Added
- feat(agents-md): generate presence-gated homeboy CLI section from homeboy --help (#208)

## [1.3.1] - 2026-06-13

### Changed
- Restore generated changelog
- Remove unsupported Studio Code runtime
- Remove unrelated prompt snapshot refresh
- Remove manual changelog entry
- Add Kimaki managed plugin rig

### Fixed
- Fix Homeboy release packaging config
- adopt service identity from existing unit instead of assuming root

## [1.3.0] - 2026-06-12

### Added
- make wp-coding-agents skills opt-in
- derive opencode instructions from Data Machine injectable memory files
- keep WP Codebox current via subtree-aware plugin updates

### Changed
- Own CLI dispatch transport in wp-coding-agents
- Encode empty tool_use input as a JSON object
- Add structured tool calling to Claude Code provider
- add claude-opus-4-8 model to Claude Code provider
- replace Claude Code CLI provider with OAuth API
- add Claude Code provider plugin
- clarify upgrade skill boundary
- add Homeboy Codebox canary verification
- clarify agents guidance sync API

### Fixed
- allowlist managed skills
- disable critique skill in managed services
- register a web-traversable kimaki binary for CLI dispatch (#198)
- fix Claude Code provider Codebox canary
- install only upgrade skill by default
- preserve Homeboy project detection for blank site URLs
- add AGENTS.md section provenance metadata
- tighten Kimaki prompt hint filtering
- scope agent task guidance to available tooling
- cover compiler edge cases
- preserve home path expansion in compiler
- publish codebox agent task guidance

## [1.2.2] - 2026-05-30

### Fixed
- resolve eslint findings in dm-agent-sync plugin
- single-source homeboy_project_id and resolve real registered id
- report attach-path results truthfully and resolve project id consistently
- normalize HOME paths in effective-prompt snapshots

## [1.2.1] - 2026-05-28

### Fixed
- Removed stale Kimaki skill names from the managed disable list so Kimaki 0.13
  startup does not warn about non-bundled skills.

## [1.2.0] - 2026-05-28

### Changed
- Kimaki bridge now registers native `kimaki` for CLI-channel dispatch and
  relies on Kimaki 0.13's unavailable-agent fallback to the default/build
  agent instead of shipping a Data Machine command adapter.
- Kimaki bridge now uses native `kimaki send --cwd` routing instead of the
  `datamachine-kimaki-session` handoff helper.
- Kimaki upgrade/config sync now uses Kimaki 0.13 native skill filters via
  `--disable-skill` instead of deleting package-owned skill directories.
- `dm-agent-sync` now only recomposes Data Machine memory and no longer mutates
  OpenCode agent prompt slots.
- `dm-context-filter` keeps generic Kimaki `--agent <current_agent>` guidance
  when it survives the existing section-level filters; the old inline stripping
  only existed to compensate for pre-0.13 missing-agent behavior.
- Runtime-signature registration now records only observed env vars: OpenCode's
  `OPENCODE_RUN_ID`; Kimaki signature blocks from older releases are removed
  until Kimaki exports stable session/thread attribution env vars.

### Removed
- Removed the `datamachine-kimaki` send-argument adapter and upgrade-time
  command shim installation. Upgrade now deletes prior wp-coding-agents-owned
  adapter files when their marker proves they came from this package.
- Removed the `datamachine-kimaki-session` helper and its smoke test.

## [1.1.0] - 2026-05-17

### Added
- register kimaki + opencode worktree runtime signatures

## [1.0.0] - 2026-05-16

### Added
- Outbound chat-bridge dispatch via `agents/dispatch-message` (#130). Each
  chat bridge (`kimaki`, `cc-connect`, `telegram`) now writes a marker-
  delimited block to `wp-content/mu-plugins/wp-coding-agents-channels.php`
  during install and on every upgrade, registering a channel → command +
  argv template entry consumed by Data Machine Code's generic CLI transport
  runtime (Extra-Chill/data-machine-code#412, shipped in DMC v0.44.0). With
  this in place a Data Machine flow can call `agents/dispatch-message` with
  `channel='kimaki'` (or `cc-connect`, or `telegram`) and the runtime shells
  the configured command — no HTTP webhook, no nginx hop, no sidecar process.
- `lib/cli-channel.sh`: idempotent mu-plugin registrar with per-bridge block
  markers, atomic rewrite, optional dry-run, and shell-safe substitution of
  `{recipient}`, `{message}`, `{conversation_id}`, `{channel}`.
- README section "Outbound Dispatch" documents the integration model, what
  `recipient` means per bridge, and the manual migration runbook for retiring
  any legacy ad-hoc agent-ping webhooks.

### Changed
- `bridges/kimaki.sh`, `bridges/cc-connect.sh`, `bridges/telegram.sh` each
  call their respective `_<name>_register_cli_channel` at install time and
  on `bridge_sync_config` (upgrade-time), so the resolved command path and
  any captured credentials stay fresh across npm-global moves and rotations.
- `setup.sh` and `upgrade.sh` load the new `lib/cli-channel.sh` module.
- Kimaki bridge: adapt `kimaki send` flag handling for Data Machine compat
  (#121), allow native worktree routing through dm-context-filter (#128),
  make the context filter strip-only (#119), prefer the command shim in
  launchd sessions (#122), point opencode plugin paths at persistent
  config (#124), use durable local plugin paths (#123), stop installing
  redundant external skills (#127), and clarify agent slot normalization
  in dm-context-filter docs (#3f40caf).

### Earlier (originally drafted as 0.9.0 on 2026-05-04, never tagged)

### Removed
- BREAKING: drop all `opencode-claude-auth` integration (#117). The bash
  wrapper at the global `opencode` binary, the PascalCase patch, the
  third-party plugin entry in generated `opencode.json`, and the matching
  drift check in `lib/repair-opencode-json.py` are gone. Kimaki's built-in
  AnthropicAuthPlugin handles OAuth on Kimaki bridges; non-Kimaki bridges
  use opencode's native auth flow (`opencode auth login anthropic`). Older
  upgrades installed the wrapper unconditionally on every Kimaki VPS, which
  shimmed the npm-shipped binary purely to feed a plugin we no longer load.
- delete `lib/patch-claude-auth.py` and `tests/opencode-wrapper.sh`.

### Added
- `_remove_legacy_opencode_wrapper` in `runtimes/opencode.sh`. Detects the
  `wp-coding-agents-opencode-wrapper-v2` sentinel on the global `opencode`
  binary, restores a hardlink (or symlink) to the real `.opencode` binary,
  and cleans up matching `.bak.*` files. Runs from `runtime_install` and
  from upgrade Phase 7. Idempotent and a no-op on installs that never had
  the wrapper.
- `tests/opencode-wrapper-removal.sh` regression: legacy wrapper is removed
  cleanly, repo no longer ships the install machinery, non-wrapper binaries
  are never touched.

### Changed
- upgrade Phase 7 renamed from `reapply_claude_auth_patch` to
  `remove_legacy_opencode_wrapper_phase`.
- `.github/workflows/shell.yml`: replace `opencode-wrapper` job with
  `opencode-wrapper-removal`.

## [0.8.2] - 2026-05-03

### Fixed
- satisfy agent sync lint
- preserve Data Machine context
- symlink CLAUDE.md → AGENTS.md for Claude-model opencode sessions
- refresh stale kimaki wrapper

## [0.8.1] - 2026-05-03

### Changed
- refresh systemd bridge snapshot

### Fixed
- satisfy plugin lint rules
- strip project routing guidance
- reap orphaned opencode-serve children on service start

## [0.8.0] - 2026-05-02

### Added
- register Homeboy project

### Fixed
- verify WordPress extension during setup
- attach DMC primaries as project components

## [0.7.5] - 2026-05-02

### Fixed
- add Data Machine session handoff

## [0.7.4] - 2026-04-30

### Fixed
- declare homeboy availability before compose
- add WordPress runtime guidance

## [0.7.3] - 2026-04-28

### Fixed
- retry-with-backoff git clones, force HTTPS for setup deps
- include user tool dirs in launchd PATH

## [0.7.2] - 2026-04-27

### Fixed
- warn when context filter plugins are missing
- fall back when data-dir sources are missing
- skip wp-env-based plugin builds when Docker is unavailable
- follow Data Machine memory CLI drift
- data-machine CLI drift breaks SessionStart hook + Phase 4.5 scaffold

## [0.7.1] - 2026-04-27

### Fixed
- strip agent override minion examples
- update Data Machine plugins by tag

## [0.7.0] - 2026-04-26

### Changed
- collapse chat bridges into auto-discovered bridges/*.sh files

## [0.6.4] - 2026-04-26

### Changed
- trim upgrade-wp-coding-agents to policy + procedure

## [0.6.3] - 2026-04-26

### Fixed
- prepend node bin dir on launchd PATH for nvm installs
- point AGENTS.md regeneration at `datamachine memory compose`

## [0.6.2] - 2026-04-26

### Fixed
- restore opencode plugins (dm-context-filter, dm-agent-sync) after npm update (#71)
- make dm-context-filter stripSection fence-aware so fenced bash comments stop being treated as headings (#72)
- install security-policy plugins on every setup/upgrade, not just fresh (#67)
- resolve Data Machine memory paths in Studio (#69)
- refresh kimaki service PATHs (#70)

### Added
- effective-prompt regression test harness with pluggable args/filters/triggers, wired into upgrade.sh (#72)

## [0.6.1] - 2026-04-25

### Fixed
- include node bin dir in launchd PATH
- migrate agent.build.prompt to instructions array

## [0.6.0] - 2026-04-23

### Added
- populate every detected runtime's skills dir

### Fixed
- restore wp-coding-agents skills on every kimaki restart
- fix(dm-context-filter): strip project discovery from system prompt

## [0.5.0] - 2026-04-22

### Added
- feat(dm-agent-sync): recompose AGENTS.md at session start
- install in-repo skills and silence workspace prompts

### Changed
- make Data Machine mandatory, drop --no-data-machine

### Fixed
- use instructions array, not agent.build.prompt

## [0.4.2] - 2026-04-21

### Changed
- refactor(chat-bridges): centralize metadata + unit templates into lib/chat-bridges.sh

## [0.4.1] - 2026-04-20

### Fixed
- skip claude-auth on kimaki + upgrade.sh repair path for existing installs
- run detect_environment before chat-bridge detection (closes #54)
- add cc-connect + telegram chat-bridge support (closes #48)
- make upgrade.sh + skill env-agnostic for local installs

## [0.4.0] - 2026-04-19

### Added
- add upgrade.sh for safe VPS upgrades

### Fixed
- use in-place compose for AGENTS.md

## [0.3.0] - 2026-04-18

### Added
- add launchd service for Kimaki on macOS
- add multi-agent support via dm-agent-sync plugin

### Changed
- Patch opencode-claude-auth to use PascalCase mcp_ tool names
- Add --runtime-only flag to skip infrastructure phases
- Replace python3 with jq for settings.json merge and fix hook format
- delegate AGENTS.md generation to SectionRegistry compose
- Improve AGENTS.md: add abilities, expand Data Machine, drop stale sections
- Add Studio Code runtime support
- Remove BOOTSTRAP.md — setup skills handle first-run
- Use gh repo clone for GitHub URLs in install_plugin
- Add DM workspace to Claude Code additionalDirectories
- Rename launchd service prefix from com.extrachill to com.wp
- Install composer/npm deps for pre-cloned plugins
- Decouple agent display name from slug in SOUL.md and setup
- Add agent naming question to setup skill
- Add credential sync wrapper for opencode-claude-auth + Kimaki
- Unify AGENTS.md as single source of truth for agent instructions
- Add opencode-claude-auth to OpenCode runtime for Claude Max/Pro OAuth
- Use --content flag for agent file writes, add SessionStart hook for DM sync
- Modularize setup.sh, add runtime auto-discovery, merge Claude Code
- Build JS assets in install_plugin, add macOS launchd for Telegram
- Update setup skill: add Telegram, WP_CMD, dry-run, local verification
- Add EXTRA_PLUGINS, MCP_SERVERS, and WP_CMD env var support
- Move platform detection before root check
- Set DATAMACHINE_WORKSPACE_PATH in wp-config.php during setup
- Use platform-aware workspace path for Data Machine Code
- Remove RunAtLoad from Kimaki launchd plist
- lean down AGENTS.md template (93 → 33 lines)

### Fixed
- fix(kimaki-plugin): strip worktree conflicts + low-value sections from agent context
- Fix Studio Code runtime writing invalid SessionStart hook format
- Fix Studio Code runtime to detect dev CLI
- Fix dm-agent-sync hook: detect dev CLI, handle inline JSON summary
- Fix install_plugin gh clone failing on macOS due to .git suffix
- Fix README: accurately describe the memory system
- Fix README: DM creates two files on activation, not three
- Fix OpenCode plugin paths for local mode
- Fix Kimaki launchd: only start service when bot token is provided
- Fix opencode.json prompt strings to use escaped newlines
- Fix JSON extraction from wp datamachine agent paths on SQLite
- Fix KIMAKI_DATA_DIR for local mode

## [0.2.1] - 2026-04-07

### Changed
- Remove reference to private repo from README
- Update README for local/macOS support and new architecture
- Extract helper functions to reduce repetition
- Add --local flag for macOS and local WordPress installs
- Install data-machine-code alongside Data Machine core
- Document Telegram bridge support in README — matches setup.sh capabilities
- Add Abilities API section to README — connect Data Machine to WordPress core

## [0.2.0] - 2026-04-04

### Added
- Phase 4.5: Create Data Machine agent during setup with scaffolded SOUL.md and MEMORY.md (#15)
- `AGENT_SLUG` environment variable to override the auto-derived agent slug
- Agent slug shown in setup completion summary and saved to credentials file
- `--multisite` flag for fresh installs — converts WordPress to multisite (subdirectory by default)
- `--subdomain` flag — use with `--multisite` for subdomain-based multisite (requires wildcard DNS)
- `--no-skills` flag — skip WordPress agent skills installation
- Multisite auto-detection for `--existing` mode
- Per-site Data Machine activation on multisite (uses `--url` flag, not network activation)
- Nginx configs for both subdomain and subdirectory multisite
- Wildcard SSL guidance for subdomain multisite installs
- WordPress agent skills cloned dynamically from [WordPress/agent-skills](https://github.com/WordPress/agent-skills) at install time
- Data Machine skill (bundled)
- `wp-coding-agents-setup` skill for local agents assisting with installation
- `README.md`, `LICENSE` (MIT), `VERSION`
- `docs/changelog.md`
- use 'wp datamachine agent paths' for file discovery instead of hardcoded paths
- add Telegram bridge support via --chat telegram
- add skills, README, LICENSE, VERSION, and --no-skills flag
- add --multisite/--subdomain flags and docs/changelog

### Changed
- Register as Homeboy component with version pattern
- Allow Data Machine workspace as external_directory in opencode.json
- AGENTS.md: grep examples point to full WP install (plugins, themes, core)
- AGENTS.md: grep tip applies to all plugins/themes, not just DM
- AGENTS.md: discovery-first CLI guidance
- Clone DM skill from data-machine-skills repo instead of bundling
- Merge kimaki-config into wp-coding-agents
- Default to root user, add --non-root flag
- Remove hardcoded model defaults, let OpenCode use zen free models
- Add USER.md injection, multisite support, small_model
- Initial scaffolding: setup.sh, AGENTS.md template, BOOTSTRAP.md

### Fixed
- Fix Why Root section: acknowledge multi-agent VPSes
- Fix skills discovery with Kimaki and make phases idempotent for safe re-runs
- Fix skills discovery: use .opencode/skills/ path, add --skills-only flag
- Fix OpenCode install: use official install script instead of npm
- create service user before Phase 4 chown

## 0.1.0 - 2026-02-25

### Added
- Initial release
- `setup.sh` with 9-phase provisioning (deps, database, WordPress, DM, nginx, SSL, service user, OpenCode, chat bridge)
- `--existing` mode for adding OpenCode to existing WordPress installations
- `--no-data-machine` flag to skip Data Machine plugin
- `--no-chat` flag to skip chat bridge installation
- `--chat <bridge>` flag for pluggable chat interfaces (default: Kimaki for Discord)
- `--dry-run` flag for testing
- `--root` flag to run agent as root
- Multisite detection for existing installs (per-site agent file path resolution)
- AGENTS.md template with `{{SITE_PATH}}` placeholder
- BOOTSTRAP.md for first-run agent instructions
- Kimaki systemd service configuration
- OpenCode JSON config generation with DM memory file injection
