import { expect, test } from "@playwright/test"

const fixture = JSON.parse(process.env.GLS82_BROWSER_FIXTURE || "null")

test("staff standings survive disconnect only until expiry and need a new read", async ({ page, context }) => {
  test.skip(!fixture, "The Phoenix test supplies an authenticated staff session")
  await context.addCookies([{
    name: "_golf_scoring_key", value: fixture.cookie, url: new URL(fixture.url).origin, httpOnly: true,
  }])
  await page.setViewportSize({width: 375, height: 760})
  await page.clock.install()
  await page.goto(fixture.url)
  const status = page.locator("#standings-status")
  const snapshot = page.locator("[data-snapshot-at]")
  await expect(status).toHaveText(/^Updated /)
  await expect(page.locator("#mystery-pending")).toBeVisible()
  const stamp = await snapshot.getAttribute("data-snapshot-at")
  const rows = await snapshot.innerText()
  const side = await page.locator("#standard-standings tbody tr").first().getAttribute("data-side-id")
  expect(side).toMatch(/^[0-9a-f-]{36}$/i)
  expect(rows).not.toContain(side)
  expect(await snapshot.innerHTML()).not.toContain(fixture.rule_id)
  await context.setOffline(true)
  await expect(status).toContainText("Not current. Last updated")
  expect(await snapshot.innerText()).toEqual(rows)
  await context.setOffline(false)
  // A brief network interruption may leave the original socket connected.
  await expect(snapshot).not.toHaveAttribute("data-snapshot-at", stamp)
  await expect(status).toHaveText(/^Updated /)

  const refreshed = await snapshot.getAttribute("data-snapshot-at")
  await context.setOffline(true)
  await expect(status).toContainText("Not current")
  await page.evaluate(() => window.liveSocket.disconnect())
  await context.setOffline(false)
  // Connectivity alone is not evidence of a successful server read.
  await expect(status).toContainText("Not current")
  await page.evaluate(() => window.liveSocket.connect())
  await expect(snapshot).not.toHaveAttribute("data-snapshot-at", refreshed)
  await expect(status).toHaveText(/^Updated /)
  await page.clock.fastForward(61000)
  await expect(status).toContainText("Not current")
  await page.clock.fastForward(120000)
  await expect(status).toContainText("unavailable")
  await expect(page.locator("table")).toHaveCount(0)
  // An expired snapshot must also be absent from LiveView's retained diff.
  expect(await page.evaluate(id =>
    JSON.stringify(window.liveSocket.main.rendered.rendered).includes(id), side)).toBe(false)
  await page.locator("#refresh-standings").press("Enter")
  await expect(page.locator("#mystery-standings")).toBeVisible()
  await expect(status).toHaveText(/^Updated /)

  for (const [field, value] of [["scope", "another-session"], ["tracks", "standard-only"], ["snapshotAt", "invalid"]]) {
    await snapshot.evaluate((node, [key, value]) => { node.dataset[key] = value }, [field, value])
    await expect(status).toContainText("unavailable")
    await expect(page.locator("table")).toHaveCount(0)
    await page.locator("#refresh-standings").click()
    await expect(page.locator("#mystery-standings")).toBeVisible()
  }

  const other = await context.newPage()
  await other.goto(fixture.url)
  await expect(other.locator("#mystery-standings")).toBeVisible()
  await other.locator("#staff-sign-out").click()
  await expect(other).toHaveURL(/admin\/sign-in/)
  await expect(page).toHaveURL(/admin\/sign-in/)
  await expect(page.locator("table")).toHaveCount(0)
})
