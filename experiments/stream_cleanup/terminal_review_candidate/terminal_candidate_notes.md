# Terminal cleanup review candidate — unverified

Base: commit 4d9af305ef22724e2da5b598e17a699e1235b63e, not the already-patched Windows candidate. This patch includes the earlier switch-privacy candidate and adds terminal cleanup handling. It changes only ai_transport.dart; it does not modify the forwarder. It must not be stacked on the existing switch patch. `git apply --check` succeeded against the workspace base, but this is not runtime validation.

## Intended behavior

`finished = true` in `finish` is the proposed terminal decision point. When the output controller invokes onCancel after that point, upstream cleanup starts but its future is not returned to the controller. Its failure is caught and logged with a fixed message and name, with no error or stack passed to the logger. When onCancel runs before `finished`, its cleanup future is returned, preserving the existing cancellation path and the earlier candidate's switch-failure behavior. The earlier candidate logs failed switching with a fixed diagnostic and sends a safe `stream_failed` error, or returns the original failure to a cancellation that has already reached the internal callback.

No source or original test was changed. The forwarder is unchanged because it receives the inner stream's done after the inner controller no longer returns pending cleanup; whether that is sufficient must be proven with the existing end-to-end contract. This cannot guarantee prompt completion if the consumer pauses, or if an upstream source fails to deliver a terminal event to transport. Successful final delivery does not mean background cleanup completed.

## Risks and required tests before any production consideration

- Run the existing terminal pending-cleanup contract unchanged, then verify cleanup-failure diagnostics (exactly one fixed record, null error and stack), including a throwing diagnostic hook or zone, and no uncaught asynchronous errors through explicit checkpoints.
- Deterministically test user-cancel-first and terminal-first orderings, including cancellation during switching and attachment. A caller's request time alone does not establish internal arrival order. Verify first-error identity and that cleanup runs once.
- Verify synchronous onCancel throw, already-failed and delayed cleanup, natural onDone and [DONE], terminal errors, pause/resume, immediate and reentrant cancellation, and first-error identity. Check late errors and memory/resource lifecycle with a held cleanup gate.
- Rerun all prior privacy, race, forwarder, transport, service and original cleanup tests; then analyzer, formatting and full suites on the pinned SDK/lockfile. Existing failures must not be hidden or weakened.
- Verify candidate applies only to a fresh independent copy and compare hashes. The previous review candidate must not be overwritten. No original tests or production files may be edited without separate approval.

Potential concern: a user cancellation requested after `finish` but before delivery may receive a completed cancellation rather than a pending cleanup failure; this is the proposed terminal-wins rule and needs explicit acceptance and race tests. Error handling for simultaneous switching and terminal cleanup and multiple diagnostics needs verification. The patch has not been executed, formatted or analyzed. It is not a permanent-fix claim or production approval.
