# Steady development handoff

## 1. Completed changes

Signed-in survivors start on a dedicated, personalized Home. Its primary action reacts to current prompts and symptom entry access. Recovery Journal shows up to three symptom entries written by the signed-in survivor, with their original ratings and dates. Today has its own tab for prompts, check-ins, reminders and activities. Circle links directly to Control, keeping five primary tabs on the survivor workspace. The demo workspace remains separate.

The injury date editor uses a native sheet with explicit confirmation or cancellation. Valid onboarding drafts advance after confirmation. Existing survivors can edit and save About You without revisiting symptom ranking. Back follows the actual tab visit sequence, with the role landing tab as fallback. Shared sync continues on foregrounding and the existing poll, with a quiet refresh error, timestamp and new-entry marker in Journal.

## 2. Requirements traceability

| Original Feedback | Requirement | Priority | Implementation Status | Verification | Remaining Limitations |
|---|---|---|---|---|---|
| Use Date stalls; existing date is hard to edit | Confirm a non-future date, preserve draft, advance valid onboarding, persist edits | Critical | Implemented via existing profile upsert | Source inspection and grammar parse | Native phone/iPad verification needed, including keyboard and compact widths |
| Back jumps to an unrelated landing screen | Previous relevant tab and safe fallback | Critical | Implemented bounded tab history and left child screens to NavigationStack | Updated native demo regression test source | XCTest still needs Mac |
| Journal is stale or requires manual reload | Automatic refresh, clear feedback, stable record identity | Critical | Implemented feedback and deduplication on existing foreground/poll/pull refresh | Portable backend suite; client code review | Existing 15-second poll and 200-record cap; scroll behavior needs device review |
| Initial workspace is too busy | Personalized Home, one contextual action, evidence-based summary and separate Today | Critical | Implemented; three latest authored records is the sprint’s design choice | Data filtering inspected | Verify returning accounts, setup errors and empty states on simulator |
| Prompts do not lead directly to check-in; breaks need actions | Start an existing symptom entry, resolve after save, dismiss or snooze without deleting history | High | Implemented for signed-in in-app prompts | Added XCTest for local day, deduplication, persistence and midnight snooze; parsed only | Snooze and resolution are account-scoped on one device; no background alert or cross-device synchronization |
| Yesterday’s prompts remain active | Local-day Today feed with empty state and rollover | High | Implemented; due snoozes use the due day | Same new XCTest; native execution pending | Existing active-circle query returns the latest 25 prompts; no new history screen |
| Circle invitation is always visible; grants are dense | Expand invitation on demand, group existing permissions and link roster to access | Medium | Implemented entirely in UI | Existing backend permissions and invite tests passed | Verify disclosure, revoke, grants, and navigation in signed-in UI |
| Improve usability and visual consistency | Reuse assets and typography, clear states, large tap targets, reduced motion | Medium | Targeted fixes on affected screens | Source inspection | Native VoiceOver, Dynamic Type, and contrast audit pending; no WCAG conformance claim |

## 3. Changed files and architecture

- `Steady/AccountView.swift`: signed-in Home/Today, Circle → Control navigation, roster and invite disclosure, Journal refresh feedback and account-scoped prompt display state. Home is available only to survivor accounts; caregiver and clinician continue to land on Today.
- `Steady/SurvivorProfileView.swift`: removes custom UIKit popover. The date stays a Gregorian date-only value and uses the existing backend profile fields. The deployment target remains iOS 17; there is no separate desktop target.
- `Steady/ContentView.swift`: shared tab history and prompt card actions. Existing local demo prompts retain their dismiss action.
- `Steady/CloudClient.swift`: deduplicates server journal records by ID, separates successful entry writes from a later refresh failure, and applies local prompt disposition rules. The server check-in is preserved; caregivers see a sent status, since local resolution is invisible to their device. Only prompt IDs, state and snooze dates are stored locally, with keys scoped per account.
- `AppTests/CloudClientTests.swift` and `SteadyUITests/SteadyUITests.swift`: prompt persistence and calendar tests, and updated Back regression. No new dependencies, routes on the server, schema, authorization, authentication or deployment changes.

## 4. Testing results

- Passed: `node --test test-tools/project.test.cjs test-tools/backend.test.mjs test-tools/demo-signup.test.mjs` (three suites, 1,149 backend assertions across 128 permission combinations), structural verification (45 checks), migration baseline (10 unchanged migrations), credential scan, 12-file Swift grammar parse and `git diff --check`.
- Setup issues resolved for portable verification: a background dependency install initially left modules missing on the final rerun. Reinstalling from the existing lockfile produced a clean pass. The pinned Swift grammar packages require a newer Python than available here, so the parse used workstation-compatible tree-sitter 0.23.2 and tree-sitter-swift 0.0.1. Grammar parsing does not perform type checks.
- Pending: `scripts/mac-check.sh`, app-hosted tests, XCUITest and native audit using the commands in `.github/workflows/ios-build.yml`. Also pending: live local Supabase E2E and manual runs using synthetic accounts only. No production data or shared infrastructure was touched.

## 5. Recommended next development session

1. **Before Wednesday:** smoke-test the signed-in flow below. Check VoiceOver, the keyboard and large text on a phone and iPad. Review Circle → Control discoverability and the role/category labels with the next developer. Preserve invitation and file behavior while fixing any issues.
2. **Care team architecture:** plan multiple named circles and membership management together. Begin with `AccountView.circleCard`, `CloudClient.loadCircles`, and current circle RPCs/RLS. Decide whether permission inheritance and survivor-controlled approval need separate migration and rollout work. These affect authorization and carry substantial integration risk.
3. **Invitations:** keep the existing one-time short codes. Confirm which future use case needs reusable codes or clickable links, then design expiration, identity binding and approval states before extending `create_invite_code` / `accept_invite_code`.
4. **Authentication and notifications:** plan email auth and account migration independently of UX changes. Device-level push and cross-device reminder state need entitlement, delivery and privacy review. Existing device token and reminder code is in `SteadyApp.swift` / `CloudClient.swift`.
5. **Files navigation:** keep Files directly reachable. Evaluate a move only after monitoring signed-in navigation and clinician upload with current permissions.

## 6. Demonstration readiness

The branch is ready for a Mac build and rehearsal. The signed-in journeys are implemented, with portable checks passing. Native device behavior and live integration still need verification before treating them as demo-ready. Use a local Supabase stack or a dedicated synthetic test environment.

- Create and reopen a synthetic survivor account. With the keyboard open, set an injury date, confirm Use date, go Back, finish setup, and reopen the profile. Change or clear the date, save directly, and confirm it after sign-out and sign-in.
- Verify Home greeting, an empty profile’s journal state, and a populated account’s own symptom records. Visit Home → Today → Journal → Files, then use Back twice. Review Activity log and reminder settings from Today.
- Sign in as a second synthetic caregiver and send both prompt types. Verify return from the symptom editor on cancel and successful resolution after Save. Dismiss another prompt, snooze a break, relaunch, and verify it returns when due. Test midnight with a local simulator clock or the app-hosted calendar test.
- From a second session, add a shared entry. Check that Journal updates without duplicate rows and that a selected row/type stays usable. Compare denied read versus allowed contribution.
- Expand Add to your care team, create and redeem a code, review role permissions in Control, and test clinician note/file access before and after a grant. Verify the caregiver and clinician still open on Today and can reach Circle and Files.
