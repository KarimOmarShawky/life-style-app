# Investigation experiments — review only

These files preserve synthetic probes, exploratory test fixtures and candidate patch files. They are not release-ready fixes, an endorsement of any candidate, or proof of production/device behavior. Patch files under this directory have **not** been applied to production by being committed. Some probes are known to fail or be inconclusive; they are retained for evidence rather than as a mandatory passing suite.

`notification_emulator_probe` contains isolated emulator experiment source and historical protocols; its status text reflects preparation at the time written, not the later run results. `notification_display_guard` contains an in-memory model and a proposed Android design, not a production guard. Do not ship test instrumentation or use real account data in these probes.

The original Flutter test correction is separate from these investigations. It is not an application architecture fix. See separately shared investigation reports for results, scope, risks and untested cases.
