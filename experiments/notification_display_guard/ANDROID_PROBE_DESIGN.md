# Android display guard — isolated experiment design (review only)

Status: NOT BUILT, NOT RUN. No production change or safety claim. This design follows the in-memory Python model; the model's lock and visible-set assumptions are not Android evidence.

## Question and boundary
Can a test-only native receiver enforce an owner AND session-generation check immediately before posting, coordinate that check and posting with a session transition, and suppress an old already-scheduled alarm without preventing B's own reminder? A→B→A must reject A's first generation. This is an experiment on a dedicated emulator with synthetic accounts and content; it does not implement candidate B, solve deterministic-ID collisions, migrate existing application data, or prove complete isolation.

## Proposed isolated components
- New separate Android test application and application ID, different from both existing probes. No production files, Pub cache, prior app, or prior AVD state are modified in preparation. Only synthetic data.
- A test-only BroadcastReceiver receives explicit AlarmManager PendingIntents. Each carries owner and fresh generation plus a synthetic run identifier. Explicit identity and unique PendingIntent request codes for this bounded experiment; do not infer a production collision solution. The receiver rejects missing, malformed, unknown or stale ownership BEFORE notify and before any repeat/rearm. No real content in notifications or logs.
- State contains current owner/generation and a transition state. A single explicitly identified authority serializes check + notify and transition + cancellation in this model; actual processes, lifecycle and synchronization must be documented and verified, not presumed. A process-local monitor is only valid if all relevant paths are confirmed in the same Android process, and it does not itself make disk updates or OS effects atomic.
- Session transition commits a new session through the same authority; an experiment-owned registry permits cancellation of test notifications already visible. Track and report cancellation failure separately. B's independent synthetic alarm must still post. No global notification cancellation.
- Test-only barrier hooks at two points: before receiver authorization, and after authorization but before notify, to deliberately interleave a transition. Hooks must have bounded waits, explicit checkpoints, and safe abort that does not deliver a held request after cancellation. Never ship hooks.
- Instrumentation reports only run labels, UTC/monotonic timing where appropriate, stage and counts; no account identifiers, payloads, raw exception/stack or host data in shared logs. Logs remain synthetic and may identify A/B by labels if needed for proof. Review pending-intent identity, receiver exported status, initialization and clock handling before build.

## Candidate sequence and expected evidence
1. Validate package/AVD identity, build provenance, permissions, empty state and posting control. Fresh unique run IDs; stop on incomplete checkpoint.
2. A→B: schedule A, move to B before delivery, deliver A; assert explicit rejection and no A-visible notification. Separately schedule B and observe B delivery.
3. A→B→A: schedule A1, transition B then A2; A1 must reject and A2 must deliver. Use distinct generation, regardless of owner equality.
4. Check/notify race: block A after authorization; initiate B transition. Demonstrate transition cannot complete before A's post path resolves, then remove any A notification before reporting transition complete. Assert no A visible after transition, and B works. Also test transition wins before authorization: reject A. Capture both orderings. Avoid treating a timeout as a successful cancellation or a proof of deadlock.
5. Missing/unreadable owner or active state: fail closed for the affected item; B's unrelated correctly formed item should still work only when authoritative state is healthy. Missing global authoritative state may block all account notifications; this is an explicit limitation, not full independence.
6. Restart/crash injection at write/transition/post/cancel checkpoints: document durable state and verify recovery, including notification visible after crash. A test lock does not survive process death. Do not claim guarantees unless implementation and evidence support them. Test only with separately reviewed hooks.
7. Preserve artifacts and assess app-scoped visible notifications, known pending alarms, timestamps and errors. Observe beyond chosen deadline. Pending plugin/cache counts are not an exhaustive OS alarm inventory.

## Hard unresolved risks / acceptance gates
- Atomicity: a lock and notification-manager calls cannot make a durable write, OS notification, alarm registration, and process death one atomic transaction. Specify crash recovery and residual windows before any production claim.
- Already visible A notifications and in-flight OS posts can remain observable during/after a transition if cancellation fails or races. Need a precise privacy boundary and evidence; checking owner once is not enough.
- Legacy plugin PendingIntents target the plugin receiver and contain no trustworthy owner/generation. A new receiver does not intercept them. Version upgrade, boot rearm, legacy cancellation and unknown/orphan OS alarms require separate review and user decision; no blanket cancellation is preapproved.
- Plugin receiver, boot receiver, snooze/background isolates, native subscriptions and any repeat paths each need coverage, or an explicit inability to claim full isolation.
- Collision and PendingIntent identity/replacement, app install upgrade, OS versions, multi-process behavior, restore/rollback and corruption remain unproved. B deterministic IDs are not chosen.
- Active-state unavailable cannot simultaneously guarantee privacy and delivery for all users. Fail-closed may suppress B too; independent delivery in that failure requires a separately proven architecture and explicit recovery policy.

## Before any execution
Review source and protocol independently, define cleanup and behavior if an experiment is interrupted or a hold is not released, then obtain separate approval for copying/patching, building, installing and executing. Record build hashes and exact device state. Do not reuse or alter previous probe or production plugin. The Python model can be run locally without Android: `python -m unittest discover -s experiments/notification_display_guard -p 'test_*.py' -v`.
