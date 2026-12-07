# Steady sprint progress

The work is on local branch `sprint/steady-overnight`. The starting checkpoint `checkpoint/steady-overnight-start` points at main commit `5a056b1`.

| Checkpoint | Status |
|---|---|
| `7a4351b` | Injury date selection and editing, previous-tab Back, shared journal refresh feedback. |
| `d97d590` | Signed-in survivor Home and separate Today, with existing Control reachable from Circle. |
| `b4ac4a4` | In-app check-in actions, local-day filtering, persistent device-local prompt state, and break snooze. |
| `da022d0` | Collapsed care-team form, role/category permissions, and journal update indicators. |
| Branch tip | Final UI polish and development handoff. |

Portable checks passed: 45 structural checks, all 10 immutable migration hashes, three Node suites including 1,149 backend assertions, Swift grammar parsing of 12 files, and the tracked-file secret scan. The Node suite was rerun successfully after reinstalling its locked dependencies.

Native compile, XCTest, simulator/device smoke testing and a live Supabase run were unavailable on this Windows workstation. No shared accounts or data were written, and no remote branch was pushed. Next: run the Mac validation and signed-in smoke checklist in [STEADY_DEVELOPMENT_HANDOFF.md](STEADY_DEVELOPMENT_HANDOFF.md).
