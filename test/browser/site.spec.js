import { readFileSync } from "node:fs";
import { expect, test } from "@playwright/test";

const PAGES = ["/", "/heat", "/reaction-diffusion", "/double-pendulum", "/benchmarks"];

// Any uncaught error or failed request on any page fails the test.
test.beforeEach(async ({ page }) => {
  page.problems = [];
  page.on("pageerror", (error) => page.problems.push(error.message));
  page.on("console", (message) => {
    // Chrome drops requests when the machine itself gains or loses a network
    // interface, as Docker hosts do all the time. That says nothing about the site.
    if (message.type() === "error" && !message.text().includes("ERR_NETWORK_CHANGED")) page.problems.push(message.text());
  });
});
test.afterEach(async ({ page }) => expect(page.problems).toEqual([]));

// Reads the canvas as a small fingerprint, to tell pictures apart.
const picture = (page) => page.locator("#canvas").evaluate((canvas) => {
  const probe = document.createElement("canvas");
  probe.width = probe.height = 24;
  const context = probe.getContext("2d");
  context.drawImage(canvas, 0, 0, 24, 24);
  return [...context.getImageData(0, 0, 24, 24).data].join();
});

const dragPoint = async (page, fx, fy) => {
  const map = page.locator("#map");
  await map.evaluate((node) => node.scrollIntoView({ block: "end" }));
  const box = await map.boundingBox();
  await page.mouse.move(box.x + box.width * 0.5, box.y + box.height * 0.5);
  await page.mouse.down();
  await page.mouse.move(box.x + box.width * fx, box.y + box.height * fy, { steps: 6 });
  await page.mouse.up();
};

for (const path of PAGES) {
  test(`${path} fits narrow and wide screens`, async ({ page }, info) => {
    test.skip(info.project.name !== "desktop", "sets its own screen sizes");
    await page.goto(path);
    await expect(page.locator("h1")).toBeVisible();
    await page.evaluate(() => document.fonts.ready);
    for (const width of [320, 390, 768, 1440]) {
      await page.setViewportSize({ width, height: 800 });
      const extra = await page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth);
      expect(extra, `horizontal overflow at ${width}px`).toBeLessThanOrEqual(0);
    }
  });
}

test("dragging the point changes the Julia set and the address", async ({ page }) => {
  await page.goto("/");
  await expect(page.locator("#timing")).toContainText("Julia computed");
  const before = await picture(page);
  await dragPoint(page, 0.3, 0.42);
  await expect(page).toHaveURL(/cr=-1\.2/);
  await expect.poll(() => picture(page)).not.toBe(before);

  // The address alone brings the same picture back.
  await expect(page.locator("#timing")).toContainText("Julia computed");
  await page.waitForTimeout(600);
  const cr = await page.locator("#cr").inputValue();
  await page.reload();
  await expect(page.locator("#cr")).toHaveValue(cr);
});

test("the point and the picture work from the keyboard", async ({ page }) => {
  await page.goto("/?cr=0&ci=0");
  await page.locator("#map .point").focus();
  await page.keyboard.press("Shift+ArrowRight");
  await expect(page.locator("#cr")).toHaveValue("0.056");
  await page.locator("#canvas").focus();
  await page.keyboard.press("+");
  await expect(page.locator("#zoom-reset")).toBeVisible();
  await expect(page).toHaveURL(/z=1\.6/);
  await page.keyboard.press("0");
  await expect(page.locator("#zoom-reset")).toBeHidden();
});

test("the tour moves the point until it is stopped", async ({ page }) => {
  await page.goto("/");
  await expect(page.locator("#timing")).toContainText("Julia computed");
  await page.locator("#tour").click();
  const start = await page.locator("#cr").inputValue();
  await expect.poll(() => page.locator("#cr").inputValue()).not.toBe(start);
  await page.locator("#tour").click();
  await expect(page.locator("#tour")).toHaveText("Follow the edge");
});

test("painting on the plate runs a new simulation", async ({ page }) => {
  await page.goto("/heat");
  await expect(page.locator("#timing")).toContainText("Julia ran");
  await page.locator("#clear").click();
  await expect(page.locator("#timing")).toContainText("empty");
  const plate = page.locator("#canvas");
  await plate.scrollIntoViewIfNeeded();
  const box = await plate.boundingBox();
  await page.mouse.move(box.x + box.width * 0.3, box.y + box.height * 0.3);
  await page.mouse.down();
  await page.mouse.move(box.x + box.width * 0.6, box.y + box.height * 0.4, { steps: 8 });
  await page.mouse.up();
  await expect(page.locator("#timing")).toContainText("Julia ran");
  const cells = new URL(page.url()).searchParams.get("cells");
  expect(cells).toHaveLength(768);
  expect(cells).not.toMatch(/^A+$/);
});

test("a pattern grows for the chosen point and says when nothing survives", async ({ page }) => {
  await page.goto("/reaction-diffusion");
  await expect(page.locator("#timing")).toContainText("Julia ran");
  await page.getByRole("button", { name: "Worms" }).click();
  await expect(page.locator("#f")).toHaveValue("0.046");
  await expect(page.locator("#timing")).toContainText("Julia ran");
  await dragPoint(page, 0.97, 0.05);
  await expect(page.locator("#timing")).toContainText("Nothing survives");
});

test("pendulums report when they part", async ({ page }) => {
  await page.goto("/double-pendulum");
  await expect(page.locator("#timing")).toContainText("visibly part after");
  await page.getByRole("button", { name: "Calm swing" }).click();
  await expect(page.locator("#timing")).toContainText("stay together");
});

test("the time slider works without autoplay when motion is reduced", async ({ page }) => {
  await page.emulateMedia({ reducedMotion: "reduce" });
  await page.goto("/reaction-diffusion");
  await expect(page.locator("#timing")).toContainText("Julia ran");
  await expect(page.locator("#play")).toHaveText("Play");
  const grown = await picture(page);
  await page.locator("#scrub").fill("0");
  expect(await picture(page)).not.toBe(grown);
});

test("a benchmark shows its result next to the button and gets its own page", async ({ page }) => {
  await page.goto("/benchmarks");
  const bench = page.locator("#heat-diffusion");
  await bench.getByRole("button", { name: "Run the test" }).click();
  await expect(bench.locator(".verdict")).toBeVisible({ timeout: 30_000 });
  await expect(bench.locator(".strip-row")).toHaveCount(2);
  const verdict = await bench.locator(".verdict").textContent();
  await bench.getByRole("link", { name: "Open a page for this result" }).click();
  await expect(page).toHaveURL(/\/r\/[0-9A-Za-z]{12}$/);
  await expect(page.locator(".intro")).toContainText(verdict);
  await expect(page.locator(".strip-row")).toHaveCount(2);
});

test("the chosen colours stay on the next page and recolour pictures", async ({ page }) => {
  await page.goto("/");
  await page.getByRole("button", { name: "Moss colours" }).click();
  await expect(page.locator("#map img")).toHaveAttribute("src", /p=moss/);
  await page.goto("/heat");
  await expect(page.locator("html")).toHaveAttribute("data-theme", "moss");
});

test("a busy server is retried instead of failing the visitor", async ({ page }) => {
  let refused = 0;
  await page.route("**/sim/double-pendulum**", (route) => {
    refused += 1;
    return refused <= 2 ? route.fulfill({ status: 503, body: "busy" }) : route.continue();
  });
  await page.goto("/double-pendulum");
  await expect(page.locator("#timing")).toContainText("Computed in");
  expect(refused).toBe(3);
  page.problems = page.problems.filter((text) => !text.includes("503"));
});

test("everything works under the production security policy", async ({ page }) => {
  const config = readFileSync(new URL("../../nginx/julia.micutu.com", import.meta.url), "utf8");
  const policy = /Content-Security-Policy "([^"]+)"/.exec(config)[1].replace(/;?\s*upgrade-insecure-requests/, "");
  await page.route((url) => PAGES.includes(url.pathname), async (route) => {
    const response = await route.fetch();
    await route.fulfill({ response, headers: { ...response.headers(), "content-security-policy": policy } });
  });
  for (const [path, done] of [["/", "Julia computed"], ["/heat", "Julia ran"], ["/reaction-diffusion", "Julia ran"], ["/double-pendulum", "Computed in"]]) {
    await page.goto(path);
    await expect(page.locator("#timing")).toContainText(done);
  }
  await page.goto("/benchmarks");
  await page.locator("#random-walk button").click();
  await expect(page.locator("#random-walk .strip-row")).toHaveCount(2, { timeout: 30_000 });
});

test("an unknown address leads back to the site", async ({ page }) => {
  const response = await page.goto("/nowhere");
  expect(response.status()).toBe(404);
  await page.getByRole("link", { name: "Go to the Julia sets" }).click();
  await expect(page.locator("h1")).toContainText("Julia set");
  page.problems = page.problems.filter((text) => !text.includes("404"));
});

test("a refused picture loads on a later try", async ({ page }) => {
  let requests = 0;
  await page.route("**/render/heat.png*", (route) =>
    requests++ ? route.continue() : route.fulfill({ status: 503, headers: { "Retry-After": "2" } }));
  await page.goto("/");
  const picture = page.locator('img[data-render^="/render/heat.png"]');
  await picture.scrollIntoViewIfNeeded();
  await expect.poll(() => picture.evaluate((img) => img.naturalWidth), { timeout: 15_000 }).toBeGreaterThan(0);
  expect(requests).toBeGreaterThan(1);
  // Chrome logs the refusal itself, which is expected here.
  page.problems = page.problems.filter((text) => !text.includes("503"));
});

for (const name of ["reaction-diffusion", "double-pendulum"]) {
  test(`resizing before the colours arrive does not break ${name}`, async ({ page }) => {
    let sendColours;
    const held = new Promise((resolve) => { sendColours = resolve; });
    await page.route("**/api/palettes*", async (route) => { await held; await route.continue(); });
    const computed = page.waitForResponse(`**/sim/${name}*`);
    await page.goto(`/${name}`);
    await (await computed).finished();
    const { width, height } = page.viewportSize();
    for (const step of [20, 40, 0]) {
      await page.setViewportSize({ width: width - step, height });
      await page.waitForTimeout(150);
    }
    sendColours();
    await expect(page.locator("#timing")).toContainText(/\d/);
  });
}
