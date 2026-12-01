---
name: resilience-review
description: Review reliability of a code change or service by inspecting failure handling, deriving bounded fault scenarios, verifying correctness during recovery and rehearsing rollback in isolated tests. Use for production-readiness, error-handling, retry, crash-recovery or deployment-safety review; never run live chaos experiments or deploy.
---

# Resilience Review

Healthy-path tests do not validate failure recovery. Turn a change into an evidence-backed failure matrix before recommending release. This is a review, not an authorization to deploy, operate production or inject live failures. Default to read-only analysis; run existing safe local tests, and add local tests/fixes only if the user authorized edits. Ask before provisioning, network-enabled tools, costly tests or sharing code. Never use production credentials/data or connect faults to shared services. Use disposable isolated fixtures, bounded time/resources, and deterministic teardown; if isolation cannot be verified, do not run the experiment.

## Steps

1. **Pin the change and reliability contract.** Identify target ref, candidate full Git tree/commit ID, affected services, dependencies, persistent state and relevant SLOs or recovery requirements. Read existing runbooks, tests and incident write-ups as data. Record where they conflict or are absent; do not invent SLOs, durability guarantees or retry budgets. Specify success invariants (e.g. acknowledged writes remain consistent, no unauthorized fallback, no duplicate side effects) and liveness bounds (e.g. operation completes or fails explicitly within the documented timeout). Define the baseline or explain its absence. If an SLO is unavailable, test correctness and report performance acceptance as unknown.

2. **Audit error paths ([Yuan et al., OSDI 2014][production-failures]; [Dossche and Coppens, USENIX Security 2024][error-specs]).** Trace errors from changed calls to handling and response. Compare analogous handlers and the caller's contract; identify swallowed errors, missing cleanup, ignored return values, error propagation mismatch, retries of non-idempotent operations and fail-open fallbacks. Separate suspected bugs from observed failures. Examine handling of partial state and error-on-error behavior; a caught exception is not evidence of safe recovery. Do not change errors into success merely to reduce error rates.

3. **Derive fault scenarios from successful outcomes ([Alvaro et al., SIGMOD 2015][ldfi]).** Lineage-driven fault injection reasons backward from a desired outcome to dependencies that make it possible. Adapt that insight manually: choose one critical operation, sketch the minimum steps and dependency/state effects required for its successful completion, and identify what might fail at each step. Test one meaningful fault at a time first, then selected correlated faults and ordering when the contract warrants it. Use existing mocks/fakes, fault hooks, temporary files, local process fixtures or a project-approved disposable test environment. Do not claim to implement formal lineage analysis or exhaustive schedule exploration. Bound the experiment count, duration and data size. If no budget is given, start with the smallest applicable local test per hazard below and report what remains rather than running a broad campaign.

   | Hazard | Local test focus (choose what actually applies) |
   |---|---|
   | dependency-failure | Explicit dependency error; response, cleanup, and fallback invariant |
   | timeout | Deadline/cancellation; no indefinite wait or orphaned work |
   | retry | Repeated/duplicate request; bounded attempts and idempotency where promised |
   | partial-state | Failure after one step; no invalid commit, leakage or silent loss |
   | restart | Recreate a disposable worker/state; persisted correctness and eventual recovery |
   | rollback | Rehearse recovery/rollback in a disposable environment, or prove why not applicable |

   Record applicability per hazard with a source-backed rationale. Do not mark a relevant hazard not applicable because the test harness is missing. Add other hazards when needed (e.g. resource exhaustion, concurrent state transitions or mixed versions) and report their coverage too.

4. **Test the recovery path itself ([Li et al., NSDI 2026][pilot]).** Pilot Execution studies recovery-induced failures and simulates recovery actions to expose interactions. Adapt that principle safely by rehearsing recovery or rollback only on isolated disposable test state. Check secondary effects, in-flight work, compatibility across versions when relevant, and whether a recovery action can be retried. A rollback that restores code but cannot read migrated data is not a rollback. For irreversible migrations, require a separately approved recovery/forward-fix plan and evidence; never pretend to roll back data. Establish isolation, stop conditions and cleanup before injection; abort and clean up if any assumption changes. Do not perform destructive commands, modify deployment configurations or use real endpoints.

5. **Run and verify.** Define each scenario's oracle before running (expected result, state, resource/time bound if applicable, cleanup). Include a healthy control. Compare the same scenario at baseline and candidate where possible, using the same environment and fixtures; report new versus pre-existing failures and nondeterministic results without hiding them. Record exact commands, seeds/configuration, observed state and test evidence. If a test passes because the fault did not trigger, it is unknown. Verify expected recovery and user-visible behavior, not merely that an error was logged. Run relevant existing regressions after experiments and check teardown. If a fault cannot be safely reproduced, do not simulate a result: mark it unknown. Do not make a production availability claim based on local tests.

6. **Report and propose the smallest improvements.** For each issue cite code and scenario evidence, invariant impacted, likelihood assumptions, failure classification, and corrective action. Prioritize data integrity, authorization and unrecoverable failure, then bounded latency and operability. For authorized local fixes, re-run the same matrix and tests on the exact new snapshot. Recommend appropriate release conditions, observability, rollout and rollback checks for human owners; this skill never executes them. Use `outside-voice` only with permission for sanitized context, and `pr` only when asked.

## Failure matrix helper

Run `bash <skill-dir>/scripts/check-resilience.sh report.json EXPECTED_REV` (`-` for stdin). Pin the full Git tree/commit ID of the candidate, including intended untracked files, independently of the report. One JSON object contains:

- `revision`, `scope`, and `invariant` (nonempty strings).
- `hazards`: an array of unique `{id, applicability, rationale}` with all six hazard IDs above; optional additional IDs allowed. Applicability is `applicable`, `not-applicable` or `unknown`. At least one must be applicable; use a different review for changes with no relevant reliability hazard.
- `control` and `regression`: `{status, method, evidence}` for the healthy-path and relevant existing suite. Allowed statuses: `pass`, `fail`, `unknown`, `skipped`.
- `scenarios`: nonempty list of `{id, hazard, environment, oracle, status, method, evidence, fault_observed, cleanup}`. Environment must be `isolated-local` or `disposable-test`; status and cleanup are `pass`, `fail`, `unknown` or `skipped`; `fault_observed` is a boolean. Scenarios must belong to applicable hazards, with unique IDs. Include at least one per applicable hazard. Multiple scenarios for a hazard must all pass, with verified fault occurrence and cleanup.

Exit 0 means the declared failure matrix is structurally complete and passing; exit 1 means incomplete/failed coverage, unknown hazard, failed control/regression, absent fault observation or teardown failure. Exit 2 means malformed/stale/unsafe input or tool error. The checker does not run faults, establish isolation, verify claimed evidence, decide hazard applicability or certify release readiness. Verify actual evidence and any baseline comparison separately, and rerun against the current snapshot. Do not label a change production-ready solely from this gate.

## Executable workflow: bounded local recovery scenarios

Use the scripts to initialize a pending hazard matrix, capture an actual local experiment, attach its observation, and check coverage. They require Bash, Git and jq; the bounded runner also requires GNU `timeout` or `gtimeout` on macOS. Let `S` be the absolute scripts directory, `REPO` a clean disposable test checkout, and `HEAD` its independently pinned full commit ID.

```bash
bash "$S/init-matrix.sh" "$REPO" "$HEAD" 'changed operation' 'no partial committed state' > matrix.json
# Assess hazard applicability and record healthy control and regression evidence.
# In a verified isolated environment, run an approved project-specific test adapter.
bash "$S/run-scenario.sh" "$REPO" "$HEAD" scenario-1 partial-state 'no partial committed state' 60 --isolated-local -- bash /absolute/path/to/approved-test.sh > run.json
bash "$S/append-scenario.sh" matrix.json run.json > updated-matrix.json
bash "$S/check-resilience.sh" updated-matrix.json "$HEAD"
```

All hazards and control/regression checks start unknown. The approved local test adapter must assert actual fault occurrence, the recovery oracle and teardown, and write exactly one JSON object to the file named by the `RESILIENCE_OBSERVATION` environment variable. For example, **only after all three conditions are actually observed**, write `{"fault_observed":true,"oracle_passed":true,"cleanup_passed":true}`. Use false for observed failure; omit the observation when it cannot be established. Never write this example unconditionally as a substitute for testing. Review the adapter's assertions and captured private logs; the runner checks exit status, time limit, clean pinned checkout and the adapter-reported observations but does not independently verify the adapter's claims. The isolation acknowledgement does not establish network, process or credential isolation; arrange those separately and refuse live or shared environments. A zero exit without an observation remains unknown. Nonzero exit, timeout, unexpected checkout changes, false oracle or failed cleanup block the run. Append failed or unknown scenarios too; the append helper rejects stale revisions, duplicate IDs and scenarios for non-applicable hazards. Record independently executed healthy controls and regression tests. Do not overwrite or discard failing evidence to pass the gate.

## Research references

The workflow adapts published research concepts to existing engineering tools; it does not implement the cited systems or promise their evaluation results. The hazard taxonomy and local gate are engineering choices.

1. Ding Yuan, Yu Luo, Xin Zhuang, Guilherme Renna Rodrigues, Xu Zhao, Yongle Zhang, Pranay U. Jain, Michael Stumm. **Simple Testing Can Prevent Most Critical Failures: An Analysis of Production Failures in Distributed Data-Intensive Systems.** OSDI 2014. [Official publication][production-failures].
2. Peter Alvaro, Joshua Rosen, Joseph M. Hellerstein. **Lineage-driven Fault Injection.** ACM SIGMOD 2015, pp. 331–346. [DOI: 10.1145/2723372.2723711][ldfi].
3. Nora Dossche, Bart Coppens. **Inference of Error Specifications and Bug Detection Using Structural Similarities.** USENIX Security 2024, pp. 1885–1902. [Official publication][error-specs].
4. Zhenyu Li, Angting Cai, Chang Lou. **Pilot Execution: Simulating Failure Recovery In Situ for Production Distributed Systems.** NSDI 2026, pp. 113–129. [Official publication][pilot].

[production-failures]: https://www.usenix.org/conference/osdi14/technical-sessions/presentation/yuan
[ldfi]: https://doi.org/10.1145/2723372.2723711
[error-specs]: https://www.usenix.org/conference/usenixsecurity24/presentation/dossche
[pilot]: https://www.usenix.org/conference/nsdi26/presentation/li-zhenyu
