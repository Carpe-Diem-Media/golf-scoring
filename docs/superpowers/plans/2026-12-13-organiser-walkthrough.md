# GLS-96 · Organiser walkthrough implementation plan

**Goal** — An organiser can run one eight-player event from a blank dashboard through prizegiving and event completion using ordinary staff and player screens. Nobody needs a console, a pasted database ID or a guessed URL.

**Architecture** — Use the existing Phoenix LiveViews and Ash commands. Keep authorization, readiness, transaction locks and audit decisions in the domain. The event lifecycle needs domain work. The other main gaps are missing controls and navigation.

**Stack** — Phoenix LiveView, Ash, PostgreSQL, ExUnit and Chromium. Use the executing-plans skill for implementation. Each section below is a separate reviewable change. Start each with the failing test, run the targeted suite after the fix and obtain independent review before merging.

## What Phase 1 established

Baseline `bd613c30e6f4e2cbe80ba003546886984de3cb55` on main. The walkthrough used synthetic records in an isolated TEST transaction. It rolled back. No production event or delivery was involved.

| Evidence | Result |
| --- | --- |
| Authenticated Chromium | Created an event, followed Course setup, saved a course, 18 holes, a white tee and its profile. Returning to the dashboard showed zero rounds and no way to add one. A database read confirmed zero rounds. **This is the first point where an organiser must stop.** |
| LiveView forms after creating a draft round with `Competition.create_round` | Registered eight new players, configured a competition, placed them in two groups of four and four partnerships, set separate starts, snapshotted the route and tee, configured Standard and Mystery with one BEST rule and built handicaps using committee references for players without an index. Group selection displayed entry IDs and partnership entry required comma-separated IDs. |
| Same event, readiness command | Both group support screens showed unassigned roles and no handover form. Readiness returned exactly two missing primary scorers and two missing designated verifiers. Assigning distinct holders through domain commands allowed the ready and open commands to succeed. The round reached `scoring_open` while the event remained `draft`. |
| Source inspection | The player portal links to the assigned scorer's scorecard. The verifier route exists but has no player navigation link. Event publish, live and complete guards always return errors. Closing scoring and finalizing a round already have staff controls. |
| Separate regression suites | 316 tests passed, zero failures. Coverage included private access, scoring, browser reconnect and handover, verification, queries, staff standings, finalization, corrections and prizegiving. The temporary walkthrough also passed its one diagnostic test, which asserted the gaps above. |

The same eight players did **not** play all 18 holes or receive prizes in this run. The regression suites exercised separate scenarios. Indexed-player confirmation, real-device usability and a complete event without backend assistance still need a continuous rehearsal.

## 1. Create the first round from the dashboard · blocks setup

- [ ] Extend `test/golf_scoring_web/admin/dashboard_event_creation_test.exs`. Create an event, follow course setup, return to the empty event and assert an Event Admin can create a draft round and reach its setup screen.
- [ ] In `lib/golf_scoring_web/admin/{dashboard_live,components}.ex`, show a course selector and Create round action. When no course is available, point to Course setup. Use `Competition.create_round(event_id, course_id, actor: staff)` and the returned round ID.
- [ ] Verify the selected event and course on the server, preserve the selection on failure and refresh the round list after success. Test a forged event ID and a staff member without creation rights. Neither may create a round.

## 2. Select players by name and assign both roles · blocks readiness

- [ ] In `test/golf_scoring_web/admin/{group_assignment_live_test,group_support_live_test}.exs`, reproduce two groups with unassigned roles. Include two players with the same name. Assert the organiser can distinguish them without copying UUIDs.
- [ ] In `lib/golf_scoring_web/admin/group_assignment_live.ex`, use named options and partnership checkboxes backed by entry IDs. Reuse the round's authorized roster and a safe distinguishing label. Preserve membership validation.
- [ ] In `group_support_live.ex` in the same directory, offer eligible group members for vacant initial roles. Call `Competition.assign_primary_scorer/5` and `assign_designated_verifier/5` before play. Keep active-role handover separate.
- [ ] Prove a different eligible player holds each role in each group. Reject another group's entry, a stale selection and unauthorized staff. Confirm all four observed blockers disappear with valid assignments.

## 3. Show readiness and open scoring · blocks play

- [ ] Extend `test/golf_scoring_web/admin/dashboard_live_test.exs` with a blocked draft, a valid draft and a ready round whose configuration changes before opening.
- [ ] Add controls to the round summary in `lib/golf_scoring_web/admin/{dashboard_live,components}.ex`. Keep opening off the setup form as required by `round_setup_live_test.exs`. Map blockers to the relevant setup, registration or group screen.
- [ ] Call `Competition.mark_round_ready/3` and then, on a separate explicit action, `Competition.open_round/3`. Preserve revalidation, audit and post-commit notifications in `lib/golf_scoring/competition/services/open_round.ex`.
- [ ] Verify Event Admin and Competition Manager access, denied roles, stale attempts and a successful open. Reload to confirm the new state and frozen settings. Never update state directly.

## 4. Make verification reachable · blocks independent verification through the portal

- [ ] Extend `test/golf_scoring_web/player/event_portal_live_test.exs` to follow a private player link as the designated verifier, navigate to the assigned group and verify a submitted hole. Cover an ordinary player and a replaced verifier.
- [ ] In `lib/golf_scoring_web/player/event_portal_live.ex`, resolve the active assignment from the current grant through an authorized scoring read. Add a link to the existing verification route in `lib/golf_scoring_web/router.ex`. Reuse `Scoring.load_player_verification_context/4` at the destination.
- [ ] Prove stale links cannot authorize a verification and a scorer cannot verify their own submission. Keep both standings tracks restricted to authorized staff.

## 5. Publish, go live and complete the event · blocks a complete event

Start the policy check alongside step 1. Finish this work before the rehearsal. The round state alone cannot establish that invitations are allowed or the whole event is finished.

- [ ] Map the event action and lifecycle tables in `docs/golf_live_scoring_v2_spec_v1.0.md` (§§61–62) to actual portal configuration, operational round states and required rounds. Identify any undefined predicates for owner decision before implementing them. Check invitation issuance and redemption against publication rules, including existing draft-event fixtures.
- [ ] Extend `test/golf_scoring/competition/event_test.exs`. Retain rejection for missing prerequisites. Add success cases for a portal-ready draft, a published event with an operational round and a live event whose required rounds are all finalized or cancelled. Include a second unfinished round and a stale transition.
- [ ] Replace the unconditional rejections in `lib/golf_scoring/competition/event_lifecycle_guard.ex` with checks under the event lock. Expose the guarded actions through `lib/golf_scoring/competition.ex`. Preserve the active Event Admin check and audit trail. Do not introduce automatic privilege or state changes.
- [ ] Add dashboard actions and explanations for blocked transitions. Prove publication precedes invitations, a Ready round permits going live before scoring opens, closing scoring alone cannot complete an event and completion survives reload.

## 6. Rehearse exceptions before using live scores

- [ ] Trace a withdrawal after play starts, a resulting role vacancy and a paper scorecard with the duty staff member. Check `lib/golf_scoring_web/admin/{registration_live,group_support_live}.ex` against `Competition.accept_round_entry_withdrawal`, `Competition.fill_group_role_vacancy` and `lib/golf_scoring/scoring/services/submit_group_hole.ex`. Initial assignment and ordinary handover do not cover these cases.
- [ ] For each missing staff path, write a failing LiveView test, expose the existing authorized operation and verify the recorded actor, reason where required and resulting score or role. Test duplicate paper entry and revoked access. Reconcile the final card with the paper record.
- [ ] Record any unsupported exception and the agreed operating limit before live use. These paths were inspected in source only. They did not cause the four readiness errors.

## 7. Acceptance walkthrough for the first pilot

- [ ] Add a repeatable scenario under `test/golf_scoring_web/admin/organiser_journey_test.exs` and browser coverage alongside `test/browser/scoring_queue_phoenix.spec.js`. Only provision the initial administrator outside the UI. Use ordinary navigation throughout. Record the first blocked step and stop counting the run as successful if any direct command, guessed URL or database edit is needed.
- [ ] Create the event, course, 18 holes, tee profile and round. Register eight players including indexed and no-index cases. Configure the two tracks, four partnerships, two groups, different starts and distinct scorers and verifiers. Publish when eligible. Issue private links through staff controls and use separate player sessions. Check player confirmation and handicap values before opening.
- [ ] Mark a round ready, take the published event live, then open scoring. On two groups' devices enter all 18 holes. Disconnect one scorer, reconnect and confirm exactly one accepted result per submission. Verify from separate sessions, resolve a query and compare the cards with authorized staff standings. Check that player sessions cannot see either board.
- [ ] Close scoring, finalize sides and round, compare official totals and prize recipients with an independently calculated card, then complete the event. Reload and verify the recorded result. Capture only sanitized outcomes, discrepancies and the tested commit.
- [ ] Treat a successful run as evidence for a supervised pilot only. External WhatsApp and email delivery, the full load rehearsal and operations runbook remain paused (GLS-68, GLS-69, GLS-67, GLS-66). Do not change branch protection (GLS-88) or redesign the retained layout.

## Verification procedure

Run `devcore-project doctor` first. Before database tests verify the actual connection with the command below. Stop unless the environment is test and both values are `golf_scoring_test`.

```sh
MIX_ENV=test devcore-project run test -- mix run -e 'IO.inspect({Mix.env(), GolfScoring.Repo.query!("SELECT current_database(), current_user").rows})'
MIX_ENV=test devcore-project run test -- mix run -e 'Mix.Tasks.Test.run(["test/golf_scoring_web/admin", "test/golf_scoring_web/player", "test/golf_scoring_web/scoring", "test/golf_scoring_web/leaderboard", "test/golf_scoring/competition/event_test.exs", "test/golf_scoring/competition/group_role_assignment_test.exs", "test/golf_scoring/competition/round_test.exs", "test/golf_scoring/competition/services/open_round_test.exs", "test/golf_scoring/scoring/recovery_after_pubsub_loss_test.exs"])'
```

For each implementation PR run the repository's separate format, compile, Credo and Ash codegen checks through the same TEST wrapper. Follow the repository frontend checks on changed screens, including authenticated narrow and wide views. Report the exact head, test results and any remaining manual steps.
