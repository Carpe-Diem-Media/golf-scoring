import { expect, test } from "@playwright/test";
import { enqueueInBrowser, installReceipt, submission } from "./recovery_fixtures.js";

test("recovery rejects a replacement assignment and resumes only the authorized queue in order", async ({ page, context }) => {
  await installReceipt(context);
  await page.goto("/");
  const inputs = [1, 2].map((n) => submission(n, "2026-11-05T12:00:00.000Z"));
  await enqueueInBrowser(page, inputs);

  const result = await page.evaluate(async (scope) => {
    const { createConnectionState } = await import("/scoring/connection_state.js");
    const { recoverPending } = await import("/scoring/queue.js");
    const calls = [];
    const controller = createConnectionState({
      scope,
      transport: async (command, context) => {
        calls.push(command.client_submission_id);
        if (calls.length === 1) return { status: "rejected", reason: "scoring_unavailable" };
        return { status: "accepted", receipt: window.__scoringTestReceipt(command, context) };
      },
    });
    const stopped = await controller.replay();
    const authorize = ({ scope_key, conflict, assignment }) => ({
      status: "authorized",
      scope_key,
      submission_id: conflict.submission_id,
      assignment_id: assignment.id,
      assignment_version: assignment.assignment_version,
    });

    const denied = await controller.recover({
      authorize: (request) => ({
        ...authorize(request),
        assignment_version: request.assignment.assignment_version + 1,
      }),
    });
    const automatic = await controller.replay();
    const held = (await recoverPending(scope)).map((record) => record.command);
    const resumed = await controller.recover({ authorize });
    const finished = await controller.replay();
    return { stopped, denied, automatic, held, resumed, finished, calls, pending: await recoverPending(scope) };
  }, inputs[0].scope);

  const [first, second] = inputs.map((input) => input.command);
  expect(result).toEqual({
    stopped: "CONFLICT_STOP",
    denied: "CONFLICT_STOP",
    automatic: "CONFLICT_STOP",
    held: [first, second],
    resumed: "RECOVERY",
    finished: "CAUGHT_UP",
    calls: [first.client_submission_id, first.client_submission_id, second.client_submission_id],
    pending: [],
  });
});
