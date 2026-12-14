import { chromium, expect } from "@playwright/test";
import { randomUUID } from "node:crypto";

const browser = await chromium.launch();
const staff = await browser.newPage();
staff.setDefaultTimeout(8000);
const course = "Pilot Links " + randomUUID().slice(0, 8);
const players = ["Ali", "Bea", "Cam", "Dan", "Eve", "Fay", "Gus", "Han"];
const holes = Array.from({ length: 18 }, (_, i) => i + 1);
const field = (name) => staff.locator('[name="' + name + '"]');
const click = (selector) => staff.locator(selector).click();
const dashboard = async () => {
  await click("#staff-nav-dashboard");
  await staff.waitForSelector(".phx-connected #event-operations");
};
const area = async (name) => {
  await staff.locator("#event-operations article").getByRole("link", { name, exact: true }).click();
};

async function fillSignIn(page) {
  await page.goto(process.env.PILOT_BASE + "/");
  await expect(page.locator('a[href="/player"]')).toHaveCount(0);
  await page.getByRole("link", { name: "Staff dashboard" }).click();
  await page.waitForSelector(".phx-connected #staffuser-password-sign-in-with-password");
  await page.locator('[name="staffuser[email]"]').fill(process.env.PILOT_EMAIL);
  await page.locator('[name="staffuser[password]"]').fill(process.env.PILOT_PASSWORD);
}

async function keyboardSignIn() {
  const page = await browser.newPage({
    viewport: { width: 390, height: 844 },
    reducedMotion: "reduce",
  });
  await page.goto(process.env.PILOT_BASE + "/");
  const dark = page.getByRole("button", { name: "Use dark theme" });
  await dark.press("Enter");
  await expect(dark).toHaveAttribute("aria-pressed", "true");
  await page.reload();
  await expect(page.locator("html")).toHaveAttribute("data-theme", "dark");
  await page.getByRole("button", { name: "Use system theme" }).click();
  await expect(page.locator("html")).toHaveAttribute("data-theme-source", "system");
  await fillSignIn(page);
  await page.locator('[name="staffuser[password]"]').press("Enter");
  await expect(page.locator(".phx-connected #create-event-button")).toBeVisible();
  const menu = page.locator("#staff-shell-menu-toggle");
  const close = page.locator("#staff-shell-menu-close");
  await menu.press("Enter");
  await expect(close).toBeFocused();
  await page.keyboard.press("Tab");
  await expect(page.locator("#staff-nav-dashboard-mobile")).toBeFocused();
  await page.keyboard.press("Escape");
  await expect(menu).toBeFocused();
  await menu.press("Enter");
  await close.press("Enter");
  await expect(menu).toBeFocused();
  await expect(page.locator("#staff-mobile-nav")).toBeHidden();
  await menu.press("Enter");
  await page.locator("#staff-mobile-nav a").last().press("Tab");
  await expect(page.locator("#staff-shell-main :focus")).toHaveCount(1);
  await expect(page.locator("#staff-mobile-nav")).toBeHidden();
  await expect(menu).toHaveAttribute("aria-expanded", "false");
  await page.close();
}

async function createEvent() {
  await fillSignIn(staff);
  await click("#staffuser-password-sign-in-with-password [type=submit]");
  await click(".phx-connected #create-event-button");
  await click("#last-created-event a");
  await field("course[name]").fill(course);
  await field("course[location]").fill("Cape Town");
  await click("#course-create-button");
  await expect(staff.locator("#course-hole-list li")).toHaveCount(holes.length);
}

async function configureTee() {
  await field("tee_profile[marker]").fill("White");
  await field("tee_profile[rating_label]").fill("Pilot White");
  await field("tee_profile[course_rating]").fill("72.0");
  await field("tee_profile[slope_rating]").fill("113");
  for (const hole of holes) {
    const row = staff.locator("#card-hole-" + hole);
    await row.locator('[name$="[par]"]').selectOption("4");
    await row.locator('[name$="[stroke_index]"]').selectOption(String(hole));
    await row.locator('[name$="[distance_m]"]').fill("350");
  }
  await expect(staff.locator("#total-par")).toHaveText("Total par 72");
  await click("#tee-profile-save-button");
  const profiles = staff.locator("#tee-profile-list");
  await expect(profiles).toContainText("Pilot White");
  await click("#copy-women");
  await expect(field("tee_profile[rating_label]")).toHaveValue("Women’s");
  await field("tee_profile[marker]").fill("Red");
  await staff.locator('#card-hole-1 [name$="[par]"]').selectOption("5");
  await expect(staff.locator("#total-par")).toHaveText("Total par 73");
  await click("#tee-profile-save-button");
  await expect(profiles).toContainText("Red · Women’s · Par 73");
  await expect(profiles).toContainText("White · Pilot White · Par 72");
}

async function createRound() {
  await click("#continue-to-round");
  await expect(staff.locator("#round-course option:checked")).toHaveText(course + " (Cape Town)");
  await click("#create-round button");
  for (const hole of holes) {
    await expect(staff.locator("#round-route-hole-" + hole + " option:checked")).toHaveText("Hole " + hole);
  }
  await click("#round-route-save-button");
  await expect(staff.locator("#round-route-list li")).toHaveCount(18);
  await staff.locator("#tee-profile-options").getByLabel(/Pilot White/).check();
  await click("#round-snapshot-button");
  await expect(staff.locator("#snapshot-status-list")).toContainText("Pilot White");
  await staff.locator("#tee-profile-options").getByLabel(/Pilot White/).uncheck();
  await click("#round-snapshot-button");
  await expect(staff.getByText(/Select at least one tee profile/)).toBeVisible();
  await expect(staff.locator("#snapshot-status-list")).toContainText("Pilot White");
  await staff.locator("#competition-handicap-allowance").fill("100");
  await click("#competition-allowance-save");
  await staff.getByText("Handicap allowance saved (100%).").waitFor();
  await click("#save-standard-track");
  await expect(staff.locator("#save-standard-track")).toContainText("Update");
  await click("#save-mystery-track");
  await expect(staff.locator("#save-mystery-track")).toContainText("Update");
  const rule = staff.locator("#mystery-hole-rules form").first();
  await rule.locator("select").selectOption("BOTH");
  await rule.locator("button").click();
  await staff.getByText("Mystery hole rule saved.").waitFor();
}

async function registerPlayers() {
  await dashboard();
  await staff.locator("#event-name").fill("Pilot Cup");
  await staff.locator("#playing-date").fill("2027-01-16");
  await click("#publish-event button");
  await staff.waitForSelector("#mark-event-live");
  await area("Registration");
  await staff.waitForSelector(".phx-connected #registration");
  for (const name of players) {
    if (!(await staff.locator("#first-name").isVisible())) await click("#registration summary");
    await staff.locator("#first-name").fill(name);
    await staff.locator("#surname").fill("Pilot");
    await click("#add-player button");
    await staff
      .locator("#registration article")
      .getByText(name + " Pilot")
      .waitFor();
  }
  await expect(staff.locator("#registration article")).toHaveCount(8);
}

const sessions = [];
const entry = (name) =>
  staff.locator("#starting-entries-list article").filter({ hasText: name + " Pilot" });
const registered = (name) => staff.locator("#registration article").filter({ hasText: name + " Pilot" });

async function assignTees() {
  await dashboard();
  await area("Round setup");
  for (const name of players) {
    const row = entry(name);
    await row.locator("select").selectOption({ label: "Pilot White" });
    await row.getByRole("button", { name: "Assign tee" }).click();
    await expect(row).toContainText("Tee: assigned");
  }
  const last = entry(players.at(-1));
  await last.getByLabel("Deemed handicap basis").fill("12");
  await last.getByLabel("Committee provenance reference").fill("Pilot committee card");
  await last.getByRole("button", { name: "Apply no-HI" }).click();
  await expect(last).toContainText("Basis: confirmed");
}

async function invitePlayers() {
  await dashboard();
  await area("Registration");
  await staff.waitForSelector(".phx-connected #registration");
  for (const name of players) {
    const row = registered(name);
    await row.getByRole("button", { name: "Check in" }).click();
    await expect(row).toContainText("Checked in");
    await row.getByRole("button", { name: "Issue access link" }).click();
    if (name === players[0]) {
      // Exercise both outcomes without writing a private link to the system clipboard.
      await staff.evaluate(() => {
        Object.defineProperty(navigator, "clipboard", {
          value: { writeText: async value => {
            if (value !== document.querySelector("#player-link").value) throw new Error();
          } },
        });
      });
      await click("#copy-player-link");
      await expect(staff.locator("#copy-link-status")).toHaveText("Private link copied.");
      await staff.evaluate(() => { navigator.clipboard.writeText = async () => { throw new Error(); }; });
      await click("#copy-player-link");
      await expect(staff.locator("#copy-link-status")).toContainText("Link selected");
      expect(await staff.locator("#player-link").evaluate(el =>
        el.selectionStart === 0 && el.selectionEnd === el.value.length)).toBe(true);
    }
    const link = new URL(await staff.locator("#player-link").inputValue());
    expect(link.pathname).toBe("/player/access");
    // The test endpoint listens on an ephemeral port.
    const player = await browser.newPage();
    sessions.push(player);
    player.setDefaultTimeout(8000);
    await player.goto(process.env.PILOT_BASE + link.pathname + link.search);
    const details = player.locator(".phx-connected #round-details");
    await expect(details).toContainText(name + " Pilot");
    if (name === players[0]) {
      await player.goto(process.env.PILOT_BASE + "/");
      await player.getByRole("link", { name: "Return to player home" }).click();
      await expect(details).toContainText(name + " Pilot");
    }
    if (name === players.at(-1)) {
      await expect(details).toContainText("Committee handicap basis: 12");
    } else {
      await details.getByRole("link", { name: "Confirm or correct Handicap Index" }).click();
      await player.locator("#handicap-index").fill("0.0");
      await player.locator("#confirm-index button").click();
      await expect(player.locator("#confirmation")).toContainText("Handicap confirmed");
      await player.getByRole("link", { name: "Player home" }).click();
    }
    await staff.getByRole("link", { name: "Return to registration" }).click();
    await staff.waitForSelector(".phx-connected #registration");
  }
}

async function buildHandicaps() {
  await dashboard();
  await area("Round setup");
  for (const [index, name] of players.entries()) {
    const row = entry(name);
    const value = index === 7 ? 12 : 0;
    await expect(row).toContainText("Basis: confirmed");
    await row.getByRole("button", { name: "Build course handicap" }).click();
    await expect(row).toContainText("Course HI: " + value);
    await row.getByRole("button", { name: "Build playing handicap" }).click();
    await expect(row).toContainText("Playing HI: " + value);
    await sessions[index].reload();
    await expect(sessions[index].locator("#round-details")).toContainText("Playing Handicap: " + value);
  }
}

const sideIds = [];

async function setGroups() {
  await dashboard();
  await area("Groups and roles");
  const sides = staff.locator("#competition-side-list article");
  const groups = staff.locator("#group-list article");
  for (let i = 0; i < 4; i++) {
    await click("#create-competition-side-partnership");
    await expect(sides).toHaveCount(i + 1);
  }
  for (let i = 0; i < 2; i++) {
    await click("#create-playing-group-button");
    await expect(groups).toHaveCount(i + 1);
  }
  for (const [index, name] of players.entries()) {
    const group = groups.nth(Math.floor(index / 4));
    await group.getByLabel("Assign player").selectOption({ label: name + " Pilot" });
    await group.getByRole("button", { name: "Assign", exact: true }).click();
    await expect(group.locator("li")).toHaveCount((index % 4) + 1);
  }
  for (let i = 0; i < 4; i++) {
    const side = sides.nth(i);
    sideIds.push(await side.locator('[name="side[side_id]"]').inputValue());
    for (const name of players.slice(2 * i, 2 * i + 2)) await side.getByLabel(name + " Pilot").check();
    await side.getByRole("button", { name: "Save side membership" }).click();
    await expect(side.locator("li")).toHaveCount(2);
  }
  for (const [i, hole] of [1, 10].entries()) {
    const group = groups.nth(i);
    await group
      .getByLabel("Starting hole")
      .selectOption({ label: "Hole " + hole + " (play " + hole + ")" });
    await group.getByLabel("Position").fill("1");
    await group.locator("form[phx-submit=assign_start] button").click();
    await expect(group).toContainText("Start: " + hole + "A");
    await group.getByRole("link", { name: "Scoring roles" }).click();
    for (const [offset, role] of ["primary_scorer", "designated_verifier"].entries()) {
      const name = players[i * 4 + offset] + " Pilot";
      await staff.locator(".phx-connected #initial-" + role).selectOption({ label: name });
      await click("#assign-" + role + " button");
      await expect(staff.locator("#" + role + " p").first()).toContainText(name);
    }
    await dashboard();
    if (i === 0) await area("Groups and roles");
  }
}

async function openScoring() {
  await click("[id^=mark-ready-]");
  await click("#mark-event-live");
  await click("[id^=open-scoring-]");
  await expect(staff.locator("#event-operations article")).toContainText("Scoring open");
  await staff.reload();
  await expect(staff.locator(".phx-connected #event-operations article")).toContainText("Scoring open");
  for (const [i, player] of sessions.entries()) {
    await player.reload();
    await expect(player.locator(".phx-connected #round-details")).toContainText(
      "Start " + (i < 4 ? "1A" : "10A"),
    );
    await expect(player.locator("#player-scorecard-link")).toHaveCount(i % 4 === 0 ? 1 : 0);
    await expect(player.locator("[id^=verify-round-]")).toHaveCount(i % 4 < 2 ? 1 : 0);
    await expect(player.locator("a[href*=leaderboard], a[href*=standings]")).toHaveCount(0);
  }
}

function strokes(index, hole) {
  return [3, 4, 4, 5, 5, 6, 6, 5][index] + (hole === 9 ? 1 : 0);
}

async function playGroup(start, offset) {
  const page = sessions[offset];
  await page.locator("#player-scorecard-link").click();
  const sync = page.locator("#scoring-sync-label");
  await expect(sync).toHaveText("Saved");
  if (offset === 0) {
    const original = page.viewportSize();
    for (const width of [390, 1366]) {
      await page.setViewportSize({ width, height: 844 });
      await page.locator("#submit-group-hole").scrollIntoViewIfNeeded();
      await expect(page.locator("#current-hole")).not.toBeInViewport();
      await page.locator("#player-nav-scoring").click();
      await expect.poll(() => page.evaluate(() => {
        const header = document.querySelector("#player-shell-header").getBoundingClientRect();
        return ["#current-hole", "#scoring-sync-status"].every(selector => {
          const rect = document.querySelector(selector).getBoundingClientRect();
          return rect.top >= header.bottom && rect.bottom <= window.innerHeight;
        });
      })).toBe(true);
    }
    await page.setViewportSize(original);
  }
  for (const step of holes) {
    const hole = ((start + step - 2) % 18) + 1;
    await expect(page.locator("#current-hole")).toHaveText("Hole " + hole);
    const offline = offset === 4 && step === 2;
    if (offline) {
      await page.context().setOffline(true);
      await page.waitForFunction(() => !navigator.onLine);
    }
    for (let i = offset; i < offset + 4; i++) {
      const row = page.locator("[data-scorecard-entry-id]").filter({ hasText: players[i] + " Pilot" });
      const score = strokes(i, hole);
      if (step <= 2) {
        await row.locator(`[data-gross="${score}"]`).click();
        await expect(row.getByLabel("Outcome")).toHaveValue("holed_out");
        await expect(row.getByLabel("Gross strokes")).toHaveValue(String(score));
      } else {
        await row.getByLabel("Outcome").selectOption("holed_out");
        await row.getByLabel("Gross strokes").fill(String(score));
      }
    }
    await page.locator("#submit-group-hole").click();
    if (offline) {
      await expect(sync).toHaveText("Pending sync");
      await expect(page.locator("#scoring-pending-count")).toHaveText("1 pending");
      await page.context().setOffline(false);
      await page.waitForFunction(() => navigator.onLine);
    }
    await expect(sync).toHaveText("Saved", { timeout: 10000 });
  }
  await expect(page.locator("#group-play-complete")).toBeVisible();
  await page.reload();
  await expect(page.locator(".phx-connected #group-play-complete")).toBeVisible();
  await expect(sync).toHaveText("Saved");
  await expect(page.locator("#scoring-pending-count")).toHaveText("0 pending");
  await page.locator("#player-nav-home").click();
}

async function playRound() {
  await playGroup(1, 0);
  await playGroup(10, 4);
}

async function verifyGroup(offset) {
  // The scorer checks the designated verifier's card. The verifier checks the other three.
  const assignments = [
    [sessions[offset + 1], [offset, offset + 2, offset + 3]],
    [sessions[offset], [offset + 1]],
  ];
  for (const [page, subjects] of assignments) {
    await page.locator("[id^=verify-round-]").click();
    const results = page.locator(".phx-connected #verification-results li");
    await expect(results).toHaveCount(72);
    const buttons = results.getByRole("button");
    await expect(buttons).toHaveCount(subjects.length * holes.length);
    for (const i of subjects) {
      for (const hole of holes) {
        const label = "Verify " + players[i] + " Pilot, hole " + hole + ", revision 1";
        const button = page.getByRole("button", { name: label, exact: true });
        const result = results.filter({ has: button });
        const score = strokes(i, hole) + " strokes, revision 1";
        await expect(result.getByText(score, { exact: true })).toBeVisible();
        await button.click();
        await expect(button).toHaveCount(0);
      }
    }
    await expect(buttons).toHaveCount(0);
  }
  const scorer = sessions[offset];
  await scorer.reload();
  await expect(scorer.locator(".phx-connected #verification-results li").getByText("Verified", {
    exact: true,
  })).toHaveCount(72);
}

async function verifyRound() {
  await verifyGroup(0);
  await verifyGroup(4);
  await staff.reload();
  const dashboard = staff.locator(".phx-connected #event-operations");
  const totals = "0 missing scores, 0 awaiting verification";
  await expect(dashboard.getByText(totals, { exact: true })).toBeVisible();
}

async function reviewScore() {
  await area("Score queries");
  await staff.locator("#query-hole").fill("11");
  await click("#find-scores button");
  await staff.getByLabel("Eve Pilot (group 10A), 5 strokes, revision 1", { exact: true }).check();
  await staff.locator("#query-reason").fill("Check the offline entry against the card");
  await click("#open-query [type=submit]");
  const query = staff.locator("#score-queries li");
  await expect(query.getByText("Open", { exact: true })).toBeVisible();
  await query.getByRole("button", { name: "Resolve without score change for Eve Pilot, hole 11" }).click();
  await staff.getByLabel("Decision reason").fill("Card confirms five strokes");
  await click("#decision-form [type=submit]");
  await expect(staff.locator("#decision-message")).toHaveText("Decision recorded.");
  await staff.reload();
  await expect(query.getByText("Resolved", { exact: true })).toBeVisible();
  await expect(query.getByText("Current score: 5 strokes", { exact: true })).toBeVisible();
  await expect(staff.locator("#query-blockers [role=status]")).toHaveText("No queries block finalization");
}

const prize = staff.locator("#prizes article");

async function configurePrize() {
  await area("Prizegiving");
  await staff.getByText("Add a challenge", { exact: true }).click();
  await staff.locator("#new-challenge").getByLabel("11", { exact: true }).check();
  await staff.locator("#prize").fill("Pilot trophy");
  await staff.locator("#required").check();
  await click("#new-challenge button");
  await prize.getByRole("button", { name: "Arm challenge" }).click();
  await expect(prize).toContainText("Required · Armed");
  await dashboard();
}

async function openPrize() {
  await area("Prizegiving");
  await prize.getByRole("button", { name: "Open challenge" }).click();
  await expect(prize).toContainText("Required · Open");
  await dashboard();
}

async function checkStandings(status) {
  await click("#staff-nav-leaderboard");
  await expect(staff.locator("#standings-snapshots p").first()).toHaveText(status + " standings");
  // Par 4 throughout, an extra stroke taken on 9. Han gets a stroke on holes 1–12.
  // Best-ball cards: 18×3−1, 18×2−1, 18×1−1, 12×2+6×1−1.
  // Hole 1 counts both partners for Mystery, adding 2, 1, 0 and 0 respectively.
  for (const [track, totals] of [
    ["standard", [53, 35, 17, 29]],
    ["mystery", [55, 36, 17, 29]],
  ]) {
    const rows = staff.locator("#" + track + "-standings tbody tr");
    await expect(rows).toHaveCount(4);
    for (const [rank, pair] of [0, 1, 3, 2].entries()) {
      const row = rows.nth(rank);
      await expect(row).toHaveAttribute("data-side-id", sideIds[pair]);
      const partners = players.slice(pair * 2, pair * 2 + 2).map(name => name + " Pilot");
      await expect(row.locator("th")).toHaveText(partners.join(" & "), { useInnerText: true });
      // The queried partnership stays under review until staff mark it ready.
      const state = pair === 2 && status === "Provisional" ? "Under review" : status;
      await expect(row.locator("td")).toHaveText(
        [String(rank + 1), String(totals[pair]), "18", state],
        { useInnerText: true },
      );
    }
  }
}

async function confirmClick(selector, question) {
  staff.once("dialog", async (dialog) => {
    if (dialog.message() === question) await dialog.accept();
    else await dialog.dismiss();
  });
  await click(selector);
}

async function finalizeRound() {
  await checkStandings("Provisional");
  await dashboard();
  await area("Prizegiving");
  await prize.getByLabel("Play has ended for this challenge").check();
  await prize.getByRole("button", { name: "Close challenge" }).click();
  await expect(prize).toContainText("Required · Closed");
  await dashboard();
  await area("Finalization");
  await confirmClick("#close-scoring", "Stop new score submissions for this round?");
  await expect(staff.locator("#close-scoring")).toHaveCount(0);
  const sides = staff.locator("#blocker-side_not_terminal li");
  await expect(sides).toHaveCount(4);
  for (let remaining = 4; remaining > 0; remaining--) {
    await sides.first().getByRole("button", { name: "Mark ready" }).click();
    await sides.first().getByRole("button", { name: "Finalize side" }).click();
    await expect(sides).toHaveCount(remaining - 1);
  }
  await confirmClick("#finalize-round", "Publish both leaderboards as official?");
  await expect(staff.locator("#publication")).toHaveText("Official standings");
  // Finalization also queues a PubSub refresh. Let the LiveView process it
  // before navigation can interrupt a read on the shared sandbox connection.
  const confirmation = staff.getByText("Both leaderboards are now official.", { exact: true });
  await expect(confirmation).toBeVisible();
  await click("#refresh-finalization");
  await expect(confirmation).toHaveCount(0);
  await expect(staff.locator("#publication")).toHaveText("Official standings");
  await checkStandings("Official");
}

async function checkPlayerAccess() {
  for (const player of sessions) {
    await player.locator("#player-nav-home").click();
    await player.waitForSelector(".phx-connected #player-home");
    await player.reload();
    await player.waitForSelector(".phx-connected #player-home");
    await expect(player.locator("#player-nav-leaderboard")).toHaveAttribute("aria-disabled", "true");
    await expect(player.locator("#standard-standings, #mystery-standings, a[href*=leaderboard], a[href*=standings]")).toHaveCount(0);
  }
}

async function awardPrize() {
  await dashboard();
  await area("Prizegiving");
  await expect(staff.locator("#readiness")).toHaveText("Prizegiving on hold");
  // Synthetic closest-to-pin marker sheet, in millimetres.
  const readings = [["Bea Pilot", 850], ["Fay Pilot", 425], ["Cam Pilot", 1200]];
  const [[winner, distance], [runner]] = readings.sort((a, b) => a[1] - b[1]);
  await field("result[winner]").selectOption({ label: winner });
  await field("result[runner]").selectOption({ label: runner });
  await field("result[distance]").fill(String(distance));
  await prize.getByRole("button", { name: "Save draft" }).click();
  await expect(prize.getByText(distance + " mm", { exact: true })).toBeVisible();
  await confirmClick("#prizes [phx-click=verify]", "Does this saved result match the physical board?");
  await click("#prizes [phx-click=finalize]");
  await expect(staff.locator("#readiness")).toHaveText("Ready for prizegiving");
  await staff.reload();
  await expect(prize.getByText("Finalized result", { exact: true })).toBeVisible();
  await expect(prize.getByText("Winner · " + winner, { exact: true })).toBeVisible();
  await expect(prize.getByText("Runner-up · " + runner, { exact: true })).toBeVisible();
}

async function completeEvent() {
  await dashboard();
  await click("#complete-event");
  const events = staff.locator(".phx-connected #event-operations nav");
  await expect(events).toContainText("(Completed)");
  await staff.reload();
  await expect(events).toContainText("(Completed)");
  await expect(staff.locator("#complete-event")).toHaveCount(0);
  await area("Finalization");
  await expect(staff.locator("#publication")).toHaveText("Official standings");
  await expect(staff.locator("#reopen-round")).toHaveCount(0);
  await checkStandings("Official");
}

for (const stage of [
  keyboardSignIn,
  createEvent,
  configureTee,
  createRound,
  registerPlayers,
  assignTees,
  invitePlayers,
  buildHandicaps,
  setGroups,
  configurePrize,
  openScoring,
  openPrize,
  playRound,
  verifyRound,
  reviewScore,
  finalizeRound,
  checkPlayerAccess,
  awardPrize,
  completeEvent,
]) {
  try {
    await stage();
  } catch (error) {
    // Playwright diagnostics can contain private links and form values.
    const lines = [...error.stack.matchAll(/organiser_journey\.js:(\d+):/g)].map((match) => match[1]);
    console.error("Blocked at", stage.name, error.name, "lines", lines.join(", "));
    process.exitCode = 1;
    break;
  }
}
await browser.close();
