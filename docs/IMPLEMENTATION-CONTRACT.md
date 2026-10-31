# Implementation contract

Task: implementation of the agreed local Pro drive controller, 2026-10-21. Working name Drive Harbor. Incubating project; no migration or maturity claim.

1. Native lightweight menu-bar UI, compact per-drive graphics and capacity gauges; event-driven idle state.
2. Explicit enrolment of external volumes, renewed connection review, refusal of incomplete/ambiguous identity. No automatic trust after restart or reconnect.
3. Manual mount, normal unmount then physical eject, no force or process killing. Refuse shared/unknown physical topology and OS failures; optionally report visible blockers.
4. One managed folder-copy queue, unique no-overwrite output, source preservation, byte verification, bounded buffers/batches and paced utility-priority work.
5. Pause/checkpoint owned work before eject. Durable internal state; interrupted/failed work never resumes without review. Retain incomplete output and evidence.
6. Honest health reporting: unsupported/unknown stays unknown, no repair/stress testing, no claim to prevent hardware failure or switch dock power off.
7. Package for Intel/Apple Silicon, verify local code and UI, provide bounded disposable-data Pro acceptance checks. No remote control, installation, archive access or settings changes on Pro in this task.

Acceptance: copied bytes match, originals and preexisting files remain; hostile paths/collisions/corrupt output fail closed; restart/disconnect requires review; OS busy refusal propagates; UI does not equate mounting or missing SMART with health; reproducible package and actual target limitations recorded.

Verification owner: this Codex build task owns core automated checks, local build/package, visual inspection and local idle measurement. The Pro's local agent/user owns actual Sequoia/Intel/dock acceptance because this task does not reconnect to or operate that computer.

Execution contract: preserve this full scope, keep routine decisions within the owning module, use existing evidence for the same revision, repair one consolidated list of in-scope defects and rerun affected checks. New ideas stay outside this build. For a blocked harness, record the exact command/error and one distinct attempt; reuse the established working harness where available. Do not weaken safety behavior to satisfy tooling. Cleanup only task-created fixture files/processes; preserve failed visual evidence until disposition is agreed.
