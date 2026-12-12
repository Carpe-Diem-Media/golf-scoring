import { defineConfig } from "@playwright/test";

export default defineConfig({
  testDir: ".",
  testMatch: process.env.GLS82_BROWSER_FIXTURE ? ["test/browser/leaderboard_cache.spec.js"] : ["test/browser/scoring_queue_phoenix.spec.js"],
  testIgnore: ["**/.worktrees/**"],
  outputDir: "/tmp/golf-scoring-phoenix-playwright-results",
  workers: 1,
  reporter: "line",
  use: {
    browserName: "chromium",
    headless: true,
  },
});
