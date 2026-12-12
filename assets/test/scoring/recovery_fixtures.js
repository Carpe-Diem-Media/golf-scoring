const eventId = "11111111-1111-4111-8111-111111111111";
const roundId = "22222222-2222-4222-8222-222222222222";
const groupId = "33333333-3333-4333-8333-333333333333";
const scorerId = "44444444-4444-4444-8444-444444444444";
const assignmentId = "55555555-5555-4555-8555-555555555555";
const secondPlayerId = "66666666-6666-4666-8666-666666666666";
const secondAssignmentId = "99999999-9999-4999-8999-999999999999";

function submission(index, capturedAt, { scorerId: selectedScorerId = scorerId, assignmentId: selectedAssignmentId = assignmentId } = {}) {
  const suffix = String(index).padStart(12, "0");

  return {
    scope: {
      event_id: eventId,
      round_id: roundId,
      playing_group_id: groupId,
      scorer: { type: "player", round_entry_id: selectedScorerId },
    },
    assignment: {
      id: selectedAssignmentId,
      round_entry_id: selectedScorerId,
      assignment_version: 3,
    },
    active_round_entry_ids: [scorerId, secondPlayerId],
    command: {
      client_submission_id: `88888888-8888-4888-8888-${suffix}`,
      playing_group_id: groupId,
      round_hole_id: `77777777-7777-4777-8777-${suffix}`,
      expected_group_score_revision: 8 + index - 1,
      role_assignment_version: 3,
      captured_at: capturedAt,
      results: [
        { round_entry_id: scorerId, outcome: "holed_out", gross_strokes: 4 + index },
        {
          round_entry_id: secondPlayerId,
          outcome: "picked_up",
          gross_strokes: null,
          strokes_taken: 5,
        },
      ],
    },
  };
}

async function enqueueInBrowser(page, commands) {
  return page.evaluate(async (inputs) => {
    const { enqueueSubmission } = await import("/scoring/queue.js");
    const saved = [];
    for (const input of inputs) saved.push(await enqueueSubmission(input));
    return saved;
  }, commands);
}

async function installReceipt(context) {
  await context.addInitScript(() => {
    window.__scoringTestReceipt = (command, context) => ({
      id: command.client_submission_id,
      client_submission_id: command.client_submission_id,
      round_id: context.scope.round_id,
      playing_group_id: command.playing_group_id,
      round_hole_id: command.round_hole_id,
      expected_group_score_revision: command.expected_group_score_revision,
      group_role_assignment_id: context.assignment.id,
      role_assignment_version: command.role_assignment_version,
      submitted_by_round_entry_id: context.scope.scorer.round_entry_id,
      payload_fingerprint: "a".repeat(64),
      captured_at: command.captured_at,
      submitted_payload: {
        playing_group_id: command.playing_group_id,
        round_hole_id: command.round_hole_id,
        expected_group_score_revision: command.expected_group_score_revision,
        role_assignment_version: command.role_assignment_version,
        captured_at: command.captured_at,
        actor: {
          type: "player",
          round_entry_id: context.scope.scorer.round_entry_id,
          role_assignment_version: command.role_assignment_version,
        },
        results: command.results.map((result) => ({
          ...result,
          strokes_taken: result.strokes_taken ?? null,
        })).sort((left, right) => left.round_entry_id.localeCompare(right.round_entry_id)),
      },
    });
  });
}

export { submission, enqueueInBrowser, installReceipt, secondPlayerId, secondAssignmentId };
