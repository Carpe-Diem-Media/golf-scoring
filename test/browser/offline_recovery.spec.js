import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { chromium, expect, test } from "@playwright/test";
import { enqueueInBrowser, installReceipt, submission } from "../../assets/test/scoring/recovery_fixtures.js";

test("restart and reconnect preserve a rejected hole and its successors without resending accepted scores", async ({ baseURL }) => {
  const profile = await mkdtemp(join(tmpdir(), "gls-65-recovery-"));
  const inputs = [1, 2, 3].map((n) => submission(n, "2026-11-05T12:00:00.000Z"));
  const commands = inputs.map((input) => input.command);
  let context;

  async function start() {
    context = await chromium.launchPersistentContext(profile, { headless: true });
    await installReceipt(context);
    const page = await context.newPage();
    await page.goto(baseURL);
    await page.evaluate(async () => {
      await import("/scoring/queue.js");
      await import("/scoring/connection_state.js");
    });
    return page;
  }

  try {
    const first = await start();
    await context.setOffline(true);
    await enqueueInBrowser(first, inputs);
    await context.close();

    const restarted = await start();
    await context.setOffline(true);
    const scope = inputs[0].scope;
    expect(await replay(restarted, scope)).toEqual({ state: "PENDING", calls: [], pending: commands });
    await context.setOffline(false);
    expect(await replay(restarted, scope)).toEqual({
      state: "CONFLICT_STOP", calls: commands.slice(0, 2), pending: commands.slice(1),
    });
    await context.close();

    const stopped = await start();
    expect(await replay(stopped, scope)).toEqual({
      state: "CONFLICT_STOP", calls: [], pending: commands.slice(1),
    });
  } finally {
    await context?.close();
    await rm(profile, { recursive: true, force: true });
  }
});

async function replay(page, scope) {
  return page.evaluate(async (scope) => {
    const { createConnectionState } = await import("/scoring/connection_state.js");
    const { recoverPending } = await import("/scoring/queue.js");
    const calls = [];
    const controller = createConnectionState({
      scope,
      transport: async (command, context) => {
        calls.push(command);
        if (context.sequence === 2) return { status: "rejected", reason: "stale_authority" };
        return { status: "accepted", receipt: window.__scoringTestReceipt(command, context) };
      },
    });
    const state = await controller.replay();
    const pending = (await recoverPending(scope)).map((record) => record.command);
    return { state, calls, pending };
  }, scope);
}
