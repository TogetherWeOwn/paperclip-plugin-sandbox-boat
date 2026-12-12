# Operations

Enabling, smoke procedures, rollback, budget and caps. Install steps are in the [README](../README.md#install-on-a-paperclip-host); every config key is in [Configuration](configuration.md). The host-specific install, config, shim and rollback runbook for rbx1 is [operations/rbx1.md](operations/rbx1.md).

## Enabling the executor bridge

There are independent gates; none enables another automatically:

1. **Native binding:** the worker must receive a host-authored
   `onEnvironmentRealizeWorkspace` payload containing the SDK's
   `workspace.metadata.workspaceRealizationRequest` and matching local source.
   Company, current run, workspace, repository and environment are bound from
   those params, never from the offload request body or an SDK workspace lookup.
   The driver config from that invocation supplies the scoped Boat credential
   in memory only. After a worker restart, a fresh native realization is required
   before new dispatch; unresolved old commands remain quarantined, never replayed.
   A local-only run for which the host never realizes this plugin's workspace
   remains local; a flag does not manufacture a trusted binding.
2. **Company plugin configuration:** explicitly approve only public, secret-free
   repositories and supply the guest delegation and host artifact root:

   ```json
   {
     "offloadExecutorEnabled": true,
     "offloadGuestTransportEnabled": true,
     "offloadAllowedRepos": ["repo:https://github.com/example/public-rust"],
     "offloadCgroupParent": "/sys/fs/cgroup/your-existing-delegated-parent",
     "offloadArtifactRoot": "/var/lib/paperclip/boat-offload-artifacts"
   }
   ```

   These are **company plugin** settings, not environment driver settings.
   Both flags default to false and the allowlist defaults to empty (deny all).
   Only literal boolean `true` opts in. Repository IDs use the route's canonical
   form (lowercase repository URL, no trailing slash or `.git`). The guest path
   must be an existing delegation, writable by the Boat SSH user, with functional
   `cgroup.procs`, `cgroup.events` and recursive `cgroup.kill`. The plugin never
   changes systemd, mounts, cgroup delegation or host services. The host artifact
   directory must be operator-owned, private, persistent and outside live source.
   All gates are rechecked for each new command; turning one off does not discard
   existing handles, receipts or uncertain holds. A custom host integration can
   still supply `ManagerDeps.offloadExecutor` instead of the stock transport.
3. **Client shim:** opt in the selected run with `BOAT_OFFLOAD=1`, as in the [Cargo offload shim](offload.md#cargo-offload-shim-binboat-offload-cargo).
   Keep secret-bearing/private-service commands local. The stock transport
   rejects all Cargo path overrides (`--manifest-path`, `--target-dir`, etc.)
   rather than guessing how to translate host paths.

Workspace authority comes from Paperclip's native `environmentRealizeWorkspace`
payload (whole-run leases) or, for local runs, from run/issue records plus
operator-configured source roots and the checkout's own on-disk identity
(below), never from the offload request body. Paperclip's
`server/src/services/environment-run-orchestrator.ts` supplies
`workspace.metadata.workspaceRealizationRequest`, built by
`server/src/services/workspace-realization.ts`: its `heartbeatRunId`,
`executionWorkspaceId` and `source` identify the run, repository and **local**
source root. The provider persists only the required source fields in its
existing company-scoped plugin state, keyed by run and execution workspace;
the VM's remote cwd and runtime-overlay commands are not source authority.
Bindings survive worker restart and cannot authorize another run or company.
**Local runs (agent stays on the Paperclip host).** Paperclip calls
`environmentRealizeWorkspace` only for runs on a plugin sandbox lease, so a local
run gets no realization payload. With `offloadLocalRunsEnabled: true` the plugin
builds the same payload as follows:

1. the `agent.run.started` domain event gives the run id and its issue id;
2. `ctx.issues.get` gives the issue's `executionWorkspaceId`;
3. `ctx.executionWorkspaces.get` gives that workspace's local `path`, repository
   and project — or, when the live issue shape leaves the execution workspace
   id null, `ctx.projects.getWorkspaceForIssue` gives the issue's project
   workspace instead, whose id is what the shim reports;
4. `offloadLocalApiKeySecretRef` (a Paperclip secret) gives the scoped boat key,
   resolved per binding and never stored; `offloadLocalEnvironmentId` and
   `offloadLocalDriverConfig` give the pool identity and settings.

The workspace row in step 3 is **not** authority: an agent with runtime access
can rewrite its `cwd`/`repoUrl`, so the row only nominates a candidate source.
The bind stands only when operator-owned facts prove it: `realpath(path)` lies
inside an `offloadLocalSourceRoots` entry (required — empty refuses every
local-run bind; list the managed workspaces directory), the checkout's own
on-disk `remote.origin.url`, parsed from its git config without executing git,
canonicalizes to the same repo id as the row's `repoUrl` — the payload then
carries the canonical path and the on-disk URL — and that identity is
authenticated against its remote: unauthenticated `git ls-remote` must
advertise the checkout's HEAD, and the tracked tree must match it. The on-disk
origin is agent-writable, so agreement of the row and the origin alone is not
proof; both strings could be rewritten to an allowlisted repo. The bound
source, its on-disk origin and its remote authentication are re-checked on
every executor resolve, so re-pointing the origin or losing remote
authentication after the bind stops dispatch (commands fall back locally,
never sync). The workspace row is not re-read: the bound workspace identity
is what each resolve re-proves. The offload request body
supplies nothing, and the secret in step 4 is resolved last, after every
check: a bind retried from an offload request runs only for a run with no
existing binding and only for the workspace that request named, so probing
with random workspace ids never spends secret resolutions. The started event
records ownership only, never a workspace binding or credential resolution.
Binding runs only after the admission gate: on the broad path (null
`offloadAdmission`) any offload request, dry-run included, may bind, as in
0.2.14; under an exact grant only its real submit binds. A telemetry report
never triggers it. A binding never replaces a whole-run
realization for the same run and workspace. `agent.run.finished`, `failed` and
`cancelled` drop the executor binding and the persisted workspace record, and fence
the run: a late or slow start handler cannot bind it again. A missing or refused
host fact (no execution workspace, no local path, no source root, an origin that
does not match, no secret) leaves the run unbound, and its
own commands fall back locally (503) before dispatch; other-agent runs keep the
403. The persisted per-run owner row is written only when the company uses Boat
at all (local-run offload enabled or a seen whole-run config), so idle
companies add no per-run state; the in-memory owner gate is always recorded.
Scoped sweeps age out owner records older than 24 hours and ended tombstones
via the persisted per-company owner index. Scheduled sweeps cover companies
known in memory or already enrolled by an admitted real submit or whole-run
realization. Start/telemetry-only events do not enroll a company for provider
upkeep: after restart, an owner-only company needs a scoped sweep or later
rediscovery. Unindexed rows cannot be enumerated by this collector. Age alone never retires a
live issue run: the sweep deletes a stale issue owner only on positive
disproof (its issue exists and names a different run, or a successful lookup
finds no issue at all). A thrown host lookup error or a missing issues
provider keeps the owner for the next sweep; the ownership gate stays
fail-closed (refuses) on the same uncertainty. A terminal forget whose row
delete fails leaves the ended tombstone indexed, so the next sweep retries
the delete instead of orphaning the row. A run that started while the company did not use
Boat has no persisted owner, so a worker restart before Boat is enabled leaves
that run unable to offload; runs started afterwards are unaffected. This adds five capabilities to the 0.2.2
set: `events.subscribe`, `execution.workspaces.read`, `secrets.read-ref`,
`projects.read` and `project.workspaces.read`; the
upgrade needs board approval of that capability change.

A custom host integration can still call
`BoatVmManager.rememberOffloadWorkspace(params)` with a host-authored
`PluginEnvironmentRealizeWorkspaceParams` payload instead. It performs no
provider work and is not exposed as an agent route. Older hosts without the
native realization metadata must keep the shim off, not supply a root in the
request body. This binding does not replace the executor resolver's source
confinement or enable dispatch. Failed optional binding persistence does not
break whole-run workspace realization.

## Exact-run admission (future operator procedure)

This section describes a future, separately authorized procedure. All offload
flags remain off, and nothing here authorizes enabling them or issuing a grant.

With `offloadAdmission` null or unset, admission is the 0.2.14 broad opt-in
path: the offload flags, allowlisted repos, host-owned source roots and
per-workspace isolation above decide for every owned run, with no grant,
verified run field or atomic create. Setting any value switches the company to
default-deny exact-run admission: only the `offloadAdmission` policy
([Configuration](configuration.md#company-plugin-settings-offload)) admits, in
addition to the gates above. A malformed, expired or spent grant denies; it
never falls back to the broad path. A config that cannot be read also denies.
A run whose exact grant was spent stays spent after a switch back to broad. The runtime parser (`src/offload/admission.ts`) is
the authority on its shape; the policy names exactly one company, agent, run,
execution workspace and command, for at most 75 minutes. It is not an
allowlist, and a policy the parser rejects admits nothing.

Required host capabilities. Missing either refuses the request, including a
dry run, and the plugin never creates state speculatively to probe:

- a verified `actor.authenticatedRunId`, supplied by the host from the agent's
  run JWT and equal to the effective run. A request body or environment value
  never substitutes for it;
- the optional `state.create(input, value): Promise<boolean>`, negotiated as a
  capability by the installed host. It must be a database-committed
  insert-if-absent. A newer SDK wrapper in this repository does not make it an
  installed capability, and `get`/`set` emulation is not accepted.

Consumption. Admission writes one permanent company-and-run tombstone in the
`boat-offload-admission-v1` namespace before the command is journaled. It
survives config expiry or replacement, completion, cancellation, worker
restart and journal retention. A spent run answers `OFFLOAD_EXECUTION_UNKNOWN`
unless receipts exist; use those receipts, never remint or run it locally.
Resetting or deleting state, uninstalling, replacing the plugin identity, and
resetting or restoring the database are not renewals. Preserve the tombstones,
and treat any such hazard as a reason to keep admission closed.

Shim. `BOAT_OFFLOAD_COMMAND_ID` is a selector only: it must be the exact
pinned UUID of the grant, with no local fallback and no remint. A real retry
of a pinned command is receipt-only and skips discovery. The shim first calls
`POST /offload/commands/:commandId/verify` with the normalized execution payload
(the exec body, `dryRun: false`). This route uses existing receipt authorization,
then the journal's payload-digest comparison before returning any output/result.
It never binds a workspace, checks/consumes admission, or submits work. Changed
workspace, cwd, tool/runner, argv, transmitted env or timeout fields conflict
(HTTP 409; shim exit 64), without replaying the old result or dispatching again.

Local-only settings such as newly present `DATABASE_URL` or `RUSTFLAGS` are not
transmitted execution fields; an otherwise identical invocation still verifies
and returns/polls its receipt without another exec submission. Only an explicit
unknown-ID response allows fresh workload validation and submission; an
ambiguous/unavailable verification never permits launch or downgrade to an
unverified result. Local-only settings still refuse fresh work without submitting
or running locally. Direct authenticated GET reads remain available for explicit
receipt/reconciliation access, independent of current flags/grants/profiles;
a raw read is not evidence that a different invocation succeeded. An old shim,
or one without a pin, still meets the server gate and is refused without a
matching grant.

Direct submit and receipt-verification retries share the journal's compatibility
rules. Tool/runner defaults are normalized as on submit, including legacy
Node/Python default-runner digests. New digests canonicalize environment key
order; legacy rows retain their original order-sensitive contract, so retries
must preserve their environment insertion order. Verification does not broaden
legacy matching or resubmit a payload.
A deterministic never-started refusal also fixes that command ID's payload,
without consuming a dispatch slot: it is not permission to reuse the ID for a
different workload.

Future enable window, each step separately authorized by the operator and none
performed now:

1. Pin the exact authenticated run, agent, company, execution workspace and a
   preselected command UUID.
2. Issue a narrow, expiring `offloadAdmission` for those values.
3. Read back the canonical config and the installed `state.create` capability
   through approved gates.
4. Collect isolated negative evidence (wrong run, agent, workspace, command,
   expired window, missing capability) before enabling anything.
5. In an explicit flags step, turn on the required flags.
6. Submit once, with the pinned command id.
7. Collect the receipts.
8. Turn the flags off, then expire or clear the policy. Never clear it first:
   a null policy with the flags on is the broad path.

The window covers one command, never a whole run and never several days.
Use the approved operator settings surface, not an agent request body or
project-wide environment, to set this company policy. For example, the shape
below is illustrative only: replace **all five IDs and both timestamps** with
the independently verified tuple and the approved window, never paste it as
a live grant:

```json
{
  "offloadAdmission": {
    "version": 1,
    "companyId": "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
    "agentId": "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb",
    "runId": "cccccccc-cccc-4ccc-8ccc-cccccccccccc",
    "executionWorkspaceId": "dddddddd-dddd-4ddd-8ddd-dddddddddddd",
    "commandId": "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee",
    "issuedAt": "2026-01-02T03:00:00.000Z",
    "expiresAt": "2026-01-02T04:00:00.000Z"
  }
}
```

Read back that company's stored policy and compare every field byte-for-byte
with the approved values; also record the three flags as OFF before the
separate flags step. Confirm the installed host's verified JWT actor field and
negotiated atomic-state capability, not merely a source revision or SDK method
name. Do not log JWTs or bearer credentials. If any readback, capability or
permanent-claim continuity check is unavailable, stop with the flags OFF.
Clearing means first verifying the flags OFF, then setting `offloadAdmission`
to `null` in that same company and reading back null; it never means deleting
state. A null policy with the flags on admits on the broad path.

Negative evidence must distinguish admission refusal from an unrelated disabled
executor gate. First use isolated fake-host fixtures with otherwise eligible
settings, as in `src/offload/admission.test.ts` and
`src/local-run-binding.test.ts`. Independently change the authenticated run,
agent, company, workspace and command; omit provenance or atomic capability;
use an absent, malformed, future or expired policy. Exercise real and dry-run
requests and assert no binding, secret resolution, command creation or dispatch
occurs. A matching dry-run must write nothing. A matching real request may
consume once; same-ID/same-payload retries reconcile receipts, conflicting
payloads fail, and a different ID remains denied after config replacement,
restart and retention. Retained receipts/read/heartbeat/cancel must remain
available under their existing authorization with admission cleared. Actual
installed-host or live negative testing requires its own explicit authorization;
these fake tests do not prove installed readiness or database atomicity.

A dry run is read-only: it does not bind a workspace, resolve secrets or
consume the grant. A workspace that is not yet bound cannot promise a remote
run; the later real request may still be refused. A pinned real shim never
falls back locally, even for a durable never-started receipt.

## Rollback

Set company `offloadExecutorEnabled` to `false` for new admissions,
then use `BOAT_OFFLOAD=0` for future local commands. Do not re-run an already
uncertain command locally. Broker restart still holds unresolved commands for
reconciliation; the [executor backend adapter](design/offload-internals.md#executor-backend-adapter) does not
automatically reattach lost handles.
The stock lifecycle executor uses the existing native sweep/recovery/shutdown
integration. Worker shutdown bounds the offload drain at a real-time 5 s and then closes all
SSH state (control masters, tunnels, key dir) even when the drain hangs or
rejects, so a stuck offload shutdown cannot leak SSH processes or key material.
Loopback SSH acceptance tests exercise actual kernel enforcement;
no deployment, live Boat call or live Boat enforcement claim is part of them.

The shim's own rollback and the native network-policy rollback rules are in [Cargo offload shim](offload.md#cargo-offload-shim-binboat-offload-cargo) and [Native task network-policy admission](security.md#native-task-network-policy-admission-not-network-isolation).

## Delegated guest template (required for remote offload)

For additional Node/browser and Python toolchains, follow the
[multi-toolchain template contract](multi-toolchain-template.md) alongside the
steps below; adding tools does not waive the untouched fresh-boot preflight.

The stock boat image has no cgroup v2 delegation for SSH sessions: session
scopes sit under `user-1000.slice`, systemd ignores `Delegate=` on slices,
and the guest preflight therefore returns false. Build a template once, on one
default VM:

1. Add `/etc/systemd/system/user@.service.d/10-delegate.conf` containing
   `[Service]` and `Delegate=cpu memory pids`, then run `daemon-reload` and
   `loginctl enable-linger user`.
2. Install `scripts/guest/paperclip-delegated-ssh` as
   `/usr/local/sbin/paperclip-delegated-ssh`. Add
   `/etc/ssh/sshd_config.d/60-paperclip-delegated.conf` with
   `Match User user` and `ForceCommand /usr/local/sbin/paperclip-delegated-ssh`.
   Every SSH command then runs in `systemd-run --user --scope -p Delegate=yes`,
   with stdio and exit status unchanged.

   Two more units are required by the existing recipe because the platform
   can rewrite `/etc/ssh/sshd_config.d/00-ascii-lockdown.conf` after the SSH
   listener starts. Correct files on disk do not prove that the listener,
   or an already accepted control-master session, uses the intended
   `ForceCommand` configuration. Install and enable
   `paperclip-sshd-settle.service`, which runs once per boot
   (`sleep 15; systemctl restart ssh`), and `paperclip-sshd-config.path`,
   which watches the sshd config and triggers `paperclip-sshd-config.service`
   (`sleep 2; sshd -t && systemctl restart ssh`) on later changes. The 15 s
   boot settle and 2 s change debounce are scheduling/coalescing heuristics,
   not proof that the platform has finished its intended config generation.
   Retain them: no supported generation-completion event/API has been
   established. Both units are additive only: they never edit platform
   lockdown policy or weaken `ForceCommand`/cgroup isolation, but restart
   sshd to re-read files. This source recipe does not certify installed-unit
   behavior.

   A safe replacement would require proof of the intended complete config
   generation, binding every included file to that generation/digest;
   `sshd -t` and effective-config validation for the actual user/connection
   constraints; an authorized native service operation loading that exact
   validated generation; and a fresh pinned transport/session through that
   listener returning literal `true` from the existing delegated preflight
   at the configured parent. Any config change invalidates the prior proof;
   generation, loaded config and session identity must remain consistent
   through admission. File existence/mtime, a digest alone, syntax or
   effective validation alone, a quiet interval, provider ready status,
   host-key pinning or a reused master cannot substitute for the whole proof.
   With that whole proof, no arbitrary extra 15 s/2 s hold would be needed.
   This description neither establishes that proof nor authorizes replacing
   the existing mechanism, unbounded restarts or admission through invalid
   security configuration.
3. Link the real stable `cargo`/`rustc` into `/usr/local/bin`, because the
   guest PATH is fixed to root-owned directories and has no `RUSTUP_HOME`.
   Each command also runs with a fresh per-command `HOME`, and its
   `CARGO_HOME`/`PYTHONUSERBASE` point at a per-VM cache under the offload
   state root (never on `PATH`), so nothing under a guest home directory may
   be part of the toolchain setup.
4. Install `rsync` on the template VM. Delta push shells out to the worker
   host's `rsync` over the pinned SSH transport, and the guest side needs the
   `rsync` binary too; without either end the push fails and the command stays
   local. The worker host needs `rsync` installed as well. A guest-side
   `rsync` that stalls (or is replaced by repo code that ran in the VM)
   cannot wedge the push: it is bounded by a fixed timeout, and on expiry
   the push fails, its ssh transport is killed with it, and the per-mirror
   lock is released for the next command. If the failed push's guest
   receiver cannot be proven dead, the next command's push fences that
   mirror first (kill, wipe, full resync), so expect one slower full sync
   after such a failure rather than a delta.
5. Reboot — hands-off: after the reboot, touch nothing by hand (in
   particular, no manual `systemctl restart ssh`) — then run the preflight
   with `offloadCgroupParent`
   `/sys/fs/cgroup/user.slice/user-1000.slice/user@1000.service`. It must print
   literal `true` on that untouched boot, preserving the existing placement,
   actual admission, outside-containment and kill checks. Refusal or UNKNOWN
   is not success. A pass proves the checked session's delegated execution
   capability at that moment, not platform-generation completion. A pass only
   after manual sshd restart does not qualify the untouched boot or establish
   root cause: the step-2 units may be absent, late, invalid, misordered or
   ineffective. Diagnose rather than infer that every later VM will fail
   identically.

   Recognized refusal tokens name the failing probe sub-step
   (`parent_invalid`, `parent_not_delegated`, `probe_mkdir_failed:EACCES`,
   `probe_admit_failed`, `probe_outside_failed`, `probe_kill_failed`),
   optionally suffixed with the SSH session's own placement
   (`:session_delegated`, `:session_not_delegated` or
   `:session_placement_unknown`: whether the probe process itself ran inside
   the configured parent); the same token appears as `detail=` on the
   server's "failed before transport" warn line. An undelegated session can
   result from a control master accepted before the listener reloaded the
   intended config; immediate reconnection need not fix it. The suffix is a
   diagnostic, not proof of that cause or of template correctness.

   Only a `:session_not_delegated` refusal enters the existing bounded
   drop/reconnect/identical-reprobe recovery. Each re-probe is pinned to the
   freshly opened session, not a reused pre-reload master. Backoffs are 2,
   4, 8 and 16 s, with at most 4 refreshes and no refresh starting after 45 s
   from the first probe; each probe retains its 15 s RPC fence. The 45 s is a
   refresh-start bound, not a guarantee that the last connection/probe has
   completed by second 45. Keep tighter connect and overall command bounds.
   Only literal `true` admits; all other refusal, unknown-placement and
   transport results retain their existing no-refresh semantics. Shutdown
   stops further refreshes at the loop and post-backoff checks; it does not
   cancel an in-flight backoff, reconnect or re-probe.

   Recovery runs on the command's reserved VM inside its original timed
   window, billed to that command and funded by the pre-start allowance
   (see "Offload TTL funding" below). Retries never reset or renew the
   provider TTL, account reservation or command window. Without literal
   `true` within the permitted attempts/window, refuse guest eligibility
   with the existing `OFFLOAD_GUEST_INELIGIBLE` receipt/detail and normal
   cleanup; do not admit a remote command or claim success. Unknown execution
   never permits replay. Any local fallback remains subject to applicable
   policy: full suites and CI mirrors run only in GitHub Actions; the local
   allowance is focused reproduction of one failing test or crate. Retain
   source-only export, `--no-env`, guarded budget and cleanup controls for
   any permitted heavy focused reproduction through the guarded Boat wrapper.

   The warn line's `refreshes=` counts reconnect attempts; `reprobes=` counts
   those that connected and ran another probe. Four of each without success
   mean the checked sessions did not produce a passing preflight within the
   bounded attempts, not that the listener "never settled." Fewer reprobes
   than refreshes identify failed reconnect attempts, not their root cause.
   Counts and tokens are diagnostics, not generation/load proof or permission
   to change the template. Diagnose the failing sub-step and repeat the
   untouched-boot qualification; do not smoke against an ineligible template.
6. Save the VM as a named snapshot (not available during the boat free trial)
   and set the driver `templateSnapshot` to that name. Offload pool VMs then
   boot from it, as whole-run leases do; a missing snapshot is a refused start
   and the command stays local. The pool identity does not include the
   snapshot, so VMs recorded before a template change stay owned. They are
   never reused: VM reuse is keyed on the template name, and an idle VM from the old
   image is retired through the normal stop path and then deleted at the
   provider, so its disk does not outlive pool retirement. Adding `rsync` to an existing
   template therefore means saving under a NEW snapshot name and updating
   `templateSnapshot`, so pre-rsync VMs are retired instead of served.

   On the free trial named snapshots are blocked, so stop the template VM
   (archived, never deleted) and set the driver `templateSourceSandboxId` to
   its sandbox id instead. Offload pool VMs then fork from it, with the same
   refusal semantics: a missing source is a refused start and the command
   stays local. VM reuse is keyed on the source id apart from snapshot and
   stock keys, and `templateSnapshot` wins when both are set.

   A cargo `--offline` command (or `--frozen`, which implies offline) cannot
   download missing crates, so the guest primes its cargo cache with
   `cargo fetch --locked` (plus the profile's validated `+toolchain` selector
   when the invocation carries one) before the command's supervisor exists; a
   failing fetch fails the prepare and the command runs locally instead. The
   fetch never invokes registry credential providers: cargo merges
   array-valued config, so a CLI override cannot clear an inherited
   provider, and the guest instead refuses to prime at all when any config
   cargo would load names one (the prepare then fails and the command runs
   locally). It also runs in its own session so a hung fetch is group-killed
   at its fence. A source tree whose
   cargo config points at a private registry, a source replacement, or stored
   credentials stays local too, because the guest fetch could not satisfy it.

   The guest mirror holds git-tracked files only. A source tree with any
   untracked file that git does not ignore (`git ls-files --others
   --exclude-standard`, for example a new module before its first commit)
   therefore stays local for every tool, with the reason `untracked files
   present; running local`: the host build could read that file and the
   guest build could not, so a remote run would report a false compile
   error. Dry-run returns `mode: "local"` with the same reason, and the real
   submit refuses before any VM is reserved. Ignored files (`target/`,
   anything in `.gitignore`) do not count. If git cannot answer, the
   command stays local too. Commit or ignore the new files to make the
   command a remote candidate again. Untracked files are never synced.

   Submodule contents are not in the parent index, and `git ls-files
   --others` in the parent does not list files inside a submodule. A source
   whose index holds a gitlink (mode 160000 in `git ls-files --stage`) with a
   populated work-tree directory therefore stays local for every tool, with
   the reason `submodules present; running local`, on dry-run and the real
   submit alike. A gitlink whose directory is empty or absent (an
   uninitialized submodule) does not count, a gitlink path that is not a
   plain directory or a git failure keeps the command local, and submodule
   contents are never synced.

## Smoke procedures

### Deferred one-VM operator smoke (after install, maximum 30 VM-minutes)

Run later on the **Boat Pilot Builder** agent, after the reviewed package is
installed. This is not a deployment or fleet-enable instruction. Never use
production data, private dependencies, production credentials or real workspaces.

1. Use a disposable public Rust canary with no external dependencies and an
   installed supported toolchain. Keep the agent/model local and release any
   whole-run pilot VM first. The host must supply this plugin's native realization
   binding for the canary run. If it cannot, stop: do not forge a binding through
   the agent API or reintroduce a workspace capability.
2. Record start time, baseline provider usage and a hard cutoff. Set native driver
   config `maxOffloadVms: 1`, `maxActive: 1`, `offloadIdleStopSeconds: 15`; retain
   budget admission and provider auto-stop. Use a scoped operations key, never a
   master key. Permit **one VM total and at most 30 aggregate billed VM-minutes**,
   including starts, idle tail and stop lag. Do not create replacement VMs.
3. Verify an existing guest delegation and a private persistent host artifact
   directory. Missing delegation means expected local fallback, not permission
   for a process-group-only workaround. Leave fleet gates off and report the
   guest-image prerequisite.
4. Apply both company flags and an allowlist containing only this canary's repo
   ID; set `BOAT_OFFLOAD=1` only on that run. Execute
   `boat-offload-cargo -- test --locked`. Observe incremental streams, an exit-0
   receipt, real boot/cgroup identity and no second VM. A changed `Cargo.lock`
   must yield a staged artifact/exit 74, with live source unchanged.
5. Cancel a 60-second sleeping canary test via the shim's SIGINT path. Confirm
   exit 130 and an empty cgroup after TERM/KILL grace. Separately test a short
   command timeout (exit 124), then stop only the canary client's heartbeats to
   verify guest interest expiry within 30 s. Do not restart a production worker
   for testing. Inspect uncertain receipts without local replay.
6. Set both company flags false and future clients to `BOAT_OFFLOAD=0`. Confirm
   the sole VM becomes stopped/archived after the idle tail; use native pool stop
   reconciliation if it does not. Confirm billed usage stayed within 30 VM-minutes,
   preserve receipts/staged artifacts for review, then remove the canary/artifacts
   through normal ownership controls. Failed ownership or cleanup is a stop
   condition, never a reason for broader rollout.

### Live smoke test

`scripts/live-smoke.mjs` runs the plugin's own code against the real API. It does create, SSH, env (an allowlisted key arrives, denied keys and `ASCII_TOKEN` do not), tunnel, stop, resume, stop and delete. It also checks that boat's `ASCII_TOKEN`/`BOAT_*` names are in neither `/proc/$PPID/environ` (nor any readable ancestor's), `/etc/environment` nor `~/.bashrc`; that `.paperclip-runtime` is a real directory that passes Paperclip's own check and `~/.boatignore` has the rule, so a stand-in run MCP config written there is in no snapshot tree (per-minute or stop) and is gone after the resume; that Paperclip's workspace extract of a host tar with a `.paperclip-runtime/` member, run through Execute with the VM's own tar, keeps the directory and the stand-in and unpacks none of the host's runtime files (it also prints the VM's tar version and what that tar does without the exclude); and that a command killed by SIGTERM exits 143. It costs about $0.001.

```sh
npm run build
read -rs BOAT_API_KEY; export BOAT_API_KEY
SMOKE_TUNNEL_HOST=127.0.0.1 node scripts/live-smoke.mjs
```

### Native sync smoke

After exact-head CI/review, an authorized operator can run `node scripts/native-sync-smoke.mjs` on the built package with the existing scoped `BOAT_API_KEY` and run-owned `PAPERCLIP_RUN_SCRATCH_DIR`. It creates one isolated trial VM, sends 46.4 MB in and 36.9 MB out through the real hooks, verifies hashes, logs CLI/lease boundaries, stops and deletes only its fresh smoke VM. It conservatively counts the entire acquired-lease-to-release interval minus the measured remote CLI duration as combined staging, and separately reports acquisition-inclusive timing. It fails acceptance unless combined staging is below 30 seconds. **The script is a measurement procedure, not a claimed live timing result.** Do not activate a package or change a running environment just to run it.

## Budget and caps

### Cost rules

* **One VM per card.** The key is the execution workspace, else the issue, else the run. The mapping lives in plugin state and in the VM's name, `<namePrefix>-<16 hex>`, so a lost state does not lose the VM. The checkout and build dirs stay on the stopped disk. boat keeps a stopped disk free for 14 days.
* **Stop on release.** Billing stops at the stop ([docs](https://docs.boat.dev/snapshots/stop)). In our trial a resume within 10 minutes of a stop got the same machine back and did not count as a start.
* **One lock per card.** Acquire, ResumeLease, release, destroy, capture and the sweep's stop, stop confirmation (including usage closure) and delete take the same per-card lock, so a new run never reads the VM as running while the previous run's release stops it, and the sweep never stops or deletes a VM that a run is taking: under the lock it reads boat, plugin state and its own activity again and leaves the VM alone if anything changed. A VM of ours with no record (an orphan, after plugin state was lost) has no known card, so acquire and ResumeLease also take a lock on the VM's name, which the sweep takes for an orphan. A new run, a resumed lease or a command that finds the VM still stopping (`archiving`) waits up to `stopConfirmTimeoutMs` for the save to end, then resumes it, or fails with `BOAT_STOP_PENDING` without starting anything.
* **Auto-stop is a deadline, not idle detection.** It counts from the start or resume ([docs](https://docs.boat.dev/long-running-tasks/auto-stop)). The plugin sets it to `autoStopMinutes` (120, the trial maximum) as a safety net. It extends the deadline only while a command is running and less than half of it is left. An idle VM is never extended.
* **Idle sweep, every 5 minutes.** It runs outside any host request (`src/proactive.ts`), because the host refuses plugin state in a scheduled job's company-less request and in a request that already ended. A VM with no active run is stopped after `idleStopMinutes` (5) idle. A VM whose lease is held but sent no command for `staleLeaseMinutes` (20) is stopped too. Before each of these stops the sweep removes the run MCP config, the same as release, opening an SSH session when this worker has none; a VM where that fails is deleted instead, unless a run still holds it (an active run, or a resumed lease's open run window), which keeps its disk. A scrub that found nothing left but could not search the whole disk stops the VM with its disk kept. A stopped VM is deleted when its card is done or cancelled, or after `deleteAfterDays` (7) untouched. The sweep only touches sandboxes named with our prefix. While a company's plugin state cannot be read, a VM with no record may be that company's (with an active lease), so the sweep neither stops nor deletes such a VM until the state can be read again; companies whose state it reads are swept as usual. The sweep is single-flight and bounded, so one stalled call cannot freeze it: every Boat API request times out (30 s; 180 s for create, resume, fork and snapshot saves, `src/boat-client.ts`), all offload upkeep inside the sweep (the pool sweep and every company's broker retention) runs concurrently under one shared 60 s budget before it is reported unverified and the VM pass runs anyway, each VM's locked stop or delete gets 5 minutes before the sweep leaves that VM and moves on to the next, and the sweep as a whole gives up after 10 minutes so the next scheduled sweep starts fresh. A timed-out list or stop is reported in the sweep's `errors`, never treated as "no VMs". Whole-run hooks persist the sweep's non-secret config per environment (never the resolved key), so after a worker restart the sweep rehydrates it and authenticates through the host key instead of skipping with `no_config_seen`; an environment with an inline key rehydrates only when the host key belongs to the same account (matching account digest, default API only), otherwise it stays absent until a hook re-caches it, so the sweep never forgets another account's live VMs from a host-account listing. The sweep covers every remembered company, including offload-only ones, and registered but unloaded offload pools still get past-due stops, stopping confirmations, provider-gone settlement and ledger reconciliation without a new command resolving them; an unloaded-pool sweep holds a retired fence while it runs, re-reads each VM after its provider call, and merges on save, so a reservation made mid-sweep is left alone. A quarantined pool VM is reconciled against provider state on sweep and recovery, and recovery installs the loaded pool before reconciling so it never persists an emptied pool: a gone guest (`archived`/`cancelled`/`deleted`) releases the slot with its journal settled to terminal-read `unknown` (never replayed), and a failed settlement keeps the slot fenced for retry instead of freeing it; a running VM rejoins only on a verified-clean observe with a known workspace and no unresolved command receipt (a pending receipt keeps it fenced until a terminal provider observation settles it, and the fenced VM is still stopped to halt billing while it stays fenced); a past-due idle VM with no verifiable identity is stopped while it stays fenced, and a quarantined stop that never took effect is retried. An unreadable VM document fails closed: the sweep reports a state error and leaves that company's VMs alone rather than treating them as orphans.
* **Budget guard.** Before every create or resume, the plugin reads `GET /limits` once. It refuses the start, fast and with a clear error, when any of these is true:
  * `maxActive` (2) VMs already run;
  * `maxStartsPerDay` (70) starts happened in the last 24 hours;
  * boat's hour or minute start window is full;
  * fewer than `minComputeHoursLeft` (1.0) compute hours are left;
  * the size is not allowed on the plan.

  A warning log line names the limit. If the limits cannot be read, nothing is started.
* **Fail-fast starts.** A start that finds no ready machine gets `503 no_ready_machine` at once. Nothing is started or billed. The plugin retries twice, 5 s apart, then fails with `BOAT_NO_READY_MACHINE`.
* **Retries never double-bill.** Creates send an `Idempotency-Key`. boat documents the key for create and fork only, and the SDK has no key for resume. A resume retry therefore checks the VM state first and treats `sandbox_resuming` as done. Pool creates carry the reservation id as the key, so a retry after a lost reply replays the same provider effect instead of billing a second VM: a compatible retry adopts the VM and runs on it, an incompatible one stops it, settles the reservation, and frees the slot for a fresh create.
* **A failed delete stops.** If the provider delete fails on release of a per-run VM (or on destroy), the plugin stops the VM instead so billing stops, records the stop, and rethrows the delete error. No tombstone is written: the record keeps the VM tracked (stopped) so later sweep passes still see it.

### Offload TTL funding

Every offload claim sets the pool VM's provider TTL (on create, resume or the
warm update) to `timeout + 90 s + offloadIdleStopSeconds`, at least 60 s, and
the account ledger admits and holds exactly that envelope. The 90 s is the
pre-start allowance: the TTL starts at the claim, but the guest only spawns
after the sync push, the boot-id read and the guest preflight. The delegation
recovery's 45 s bounds refresh starts, not final completion: a connection/probe
can remain in flight, and each probe retains its 15 s RPC fence. Tighter
connect and overall/funded command bounds remain authoritative. Recovery does
not reset or renew the original provider TTL, pre-start funding, account
reservation or command window; this clarification adds no allowance.
The allowance counts toward `minComputeHoursLeft`, the compute check and the
monthly cap like the rest of the envelope; it adds no start, so
`maxStartsPerDay` is unchanged.

The guest deadline never outlives the funded window (claim time plus timeout
plus allowance; the idle tail stays free for sync-out). When pre-start fits
the allowance, the command gets its full timeout. When pre-start is slower (a
large push, a `cargo fetch` prime), the guest deadline is trimmed to what is
left of the window, so the command reports a timeout instead of being cut off
by the provider TTL with an unknown result. A pre-start that used up the whole
window refuses before spawn and falls back locally with
`OFFLOAD_GUEST_INELIGIBLE` and `detail=funded_window_elapsed`.

### Offload VM-hour cap

`offloadMonthlyVmHourCap` (default 0, disabled) caps the month's tracked
offload VM-hours per company against the existing account-ledger usage rows;
once reached, new commands run local until next month. The check is strict:
admission counts settled usage plus pending envelopes plus the new request's
own command-plus-allowance-plus-tail envelope, so a request that would cross the cap is
refused instead of admitting one extra envelope past it. Stop lag does not
inflate the month: a tail closed on late terminal evidence ends at the stop
deadline plus a 5-minute grace (or the funded tail plus a 5-minute grace), and a still-open tail
counts at most its funded tail plus grace. Ambiguous or never-reported starts
hold capacity only until their provider TTL plus 10 minutes, then retire as
`aborted_start` instead of locking the account forever.

### Usage accounting

* For each run, the plugin records the boat sandbox id, the size, the start kind (create, resume or shared) and the start and stop times.
* At release it reads boat's own meter, `GET /sandboxes/{id}/usage`, for that run's window and for the VM's lifetime.
* `GET /api/plugins/<pluginId>/api/usage?companyId=<id>` (board auth) returns:
  * totals;
  * per card;
  * per VM;
  * per run, in seconds and dollars;
  * `budget`: a cached successful environment-probe observation for this company, or `null`.
* The budget observation includes `snapshot`, the completion time `at`, and `provenance` (`environmentId`, `apiBase`, and `credentialSource`, either `inline` or `host`). It reports account-level provider limits, not a company allocation. The latest completed successful probe among eligible environments is selected, even when completion timestamps tie; another eligible environment can supply the observation if the latest source is invalidated. Credential values and account digests are never returned.
* Observations are worker-local and start empty after restart. A changed operations credential, API base or credential source invalidates the environment's observation when its config is next seen; a missing or changed host credential is also checked on usage reads. A pending result from a replaced source is not retained. An unsuccessful probe on an unchanged source keeps the earlier successful observation and its original timestamp. There is no age-based expiry: `at` describes freshness, not a promise of current provider capacity. Usage reads do not fetch provider limits; run an environment probe to update them. The account-wide admission ledger remains independent of these observations.
* `refresh=0` skips the live usage-meter re-read, not the provenance checks above. By default, run windows read right at a stop are read again, because the meter can lag.
* `POST .../api/sweep` runs the sweep now.

### Included-capacity telemetry

After lifecycle cleanup, the existing five-minute scheduled job samples Boat
`limits` for accounts already known through trusted configs/bindings or a
registered pool whose credential provenance matches. It starts no VM, resolves
no new company secret and changes no plan, budget or admission gate. Unmarked
legacy pools and foreign credentials do not authorize account reads. The job
keeps company-scoped observations for at most eight accounts and 2,560 samples
per account, with eight-day retention. Only numeric capacity facts and an
opaque account id are stored, never keys or raw provider payloads.

The usage response adds `capacity: { accounts, error }`. Each account includes
its observation time, included balance/renewal, start-window and active counts,
coverage and forecast operands. Included hours come from
`planIncluded.vmHoursRemaining`, not deprecated credit fields or a partial
per-run meter; they already use Boat's size-equivalent accounting. Burn is the
decrease in that account balance, including activity outside this plugin and
subject to the provider's reporting precision. A new period, changed allowance
or increasing balance resets history rather than inventing negative burn.

The forecast warns when
`1.25 * max(last24hHours, avg7dHoursPerDay) * daysRemaining > remainingHours - 5`.
Both windows need an observation at or up to 15 minutes before their baseline;
missing windows are explicitly `insufficient`, never an all-clear. A 24-hour
window alone can raise a conservative warning while seven-day history fills.
Separately, any minute/hour/day start window or active count at **80% or more**
of its actual provider cap raises pressure. No plan price or fixed plan cap is
hard-coded. `canStart=false` is also reported as a warning.

A warning transition, or an unchanged warning after 24 hours, emits a deduplicated
log hint with its numbers. A read/state failure is unavailable; reports older
than 15 minutes are stale, even if the last stored observation looked healthy.
An empty account list means no verified telemetry source, not zero demand.
`capacity.error` names unreadable telemetry state without hiding the existing
per-run usage. Reading usage does not trigger new capacity provider calls.

The existing reporting routine should consume the persisted reasons, timestamps
and numeric operands and relay a triggered warning to the owner. A log hint is
not proof that a person was notified. Recommend an upgrade only from measured
need, after distinguishing routing gaps and start churn; any purchase, wallet
top-up or plan change retains its separate approval. This telemetry adds no host
automation, duplicate routine, automatic notification card or spend authority.

## Worker topology and command activity

Run **one lifecycle worker per plugin state/account**. Card/name locks and company-document updates are serialized in that worker, not distributed compare-and-swap locks; active-active acquire/release/destroy is not supported. Use the native plugin job for sweeps, not independent host sweep scripts.

Execute and native sync publish a separate per-VM activity timestamp before admission, every 15 seconds while in flight, and on completion. A replacement/overlapping manager's sweep reads that shared heartbeat both before selecting an idle stop and again under its card lock. A silent command therefore remains active past the 20-minute stale threshold; after a crash, heartbeats cease and normal idle/stale reclamation resumes. Heartbeats contain **only timestamps**, never command text, env values or output. An unreadable/invalid heartbeat skips the stop, and a failed initial write refuses command admission. These heartbeats protect overlapping sweeps; they do not turn the lifecycle store into an active-active coordinator. Boat's auto-stop remains the independent deadline safety net.

## Weekly refresh from the pilot cost log

The offline refresh utility consumes one JSON object per completed or failed job. Use the same workload definition and timing boundary for every size within a class. Log complete jobs, including build/setup time and retries required to finish; do not log a failed attempt as a fast success. `hourlyRate` is the price in effect for that sample. CPU and peak-RSS fields may be kept alongside these required fields; they are not substituted for wall duration.

```jsonl
{"taskClass":"rust-build-test-clippy","size":"default","status":"completed","durationSeconds":316,"hourlyRate":0.036,"measuredAt":"2026-10-23T07:20:59.605Z"}
{"taskClass":"rust-build-test-clippy","size":"large","status":"completed","durationSeconds":182,"hourlyRate":0.072,"measuredAt":"2026-10-23T07:20:59.605Z"}
{"taskClass":"rust-build-test-clippy","size":"small","status":"failed"}
```

Run both commands from a repository source checkout; staged and published plugin packages do not include `scripts/recompute-size-cost-table.mjs`.

```sh
npm run build
node scripts/recompute-size-cost-table.mjs /path/to/pilot.jsonl > /path/to/size-policy-patch.json
# Reproduce a historical weekly window:
node scripts/recompute-size-cost-table.mjs /path/to/pilot.jsonl --now 2026-10-23T08:00:00Z
```

Output is `{ "sizeCostTable": { ... } }`. It uses completed samples in the trailing seven days, skips failures and older samples, and fails on malformed or future-dated completed rows rather than silently selecting a cheap bad measurement or clearing the table after a clock error. It averages per-job cost for each class/size; a duration-weighted effective hourly rate preserves that average if prices changed. Measurement age and sample count remain visible in the table.

**Operator procedure, once per week:** run the utility on the pilot log, inspect the resulting patch, and replace only `sizeCostTable` on the environment (preserve API-key references and other settings). An empty result clears the measurements and restores the configured fallback. Save through environment config validation. The plugin keeps the last saved table until replaced; it does not silently expire data or mutate environment settings. This utility has no network calls, starts no VMs, and installs no cron or routine. Scheduling and applying weekly updates belong to the environment operator.
