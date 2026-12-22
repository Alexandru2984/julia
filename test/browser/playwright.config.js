import { defineConfig, devices } from "@playwright/test";

// The server must already be running; see README.md.
export default defineConfig({
  testDir: ".",
  timeout: 45_000,
  expect: { timeout: 15_000 },
  workers: process.env.CI ? 2 : 3,
  retries: process.env.CI ? 1 : 0,
  reporter: process.env.CI ? [["list"], ["github"]] : "line",
  use: {
    baseURL: process.env.BASE_URL || "http://127.0.0.1:8095",
    launchOptions: { executablePath: process.env.CHROMIUM_PATH || undefined },
    trace: "retain-on-failure",
  },
  projects: [
    { name: "desktop", use: { ...devices["Desktop Chrome"], viewport: { width: 1440, height: 900 } } },
    { name: "phone", use: { ...devices["Pixel 7"] } },
  ],
});
