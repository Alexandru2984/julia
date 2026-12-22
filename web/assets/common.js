const root = document.documentElement;
const themeListeners = new Set();

export const reducedMotion = matchMedia("(prefers-reduced-motion: reduce)").matches;
export const $ = (id) => document.getElementById(id);

export function theme() {
  return root.dataset.theme || (matchMedia("(prefers-color-scheme: dark)").matches ? "night" : "plum");
}

export const onTheme = (listener) => themeListeners.add(listener);

const themed = (url, name = theme()) => `${url}${/[?&]$/.test(url) ? "" : url.includes("?") ? "&" : "?"}p=${name}`;

function paintTheme() {
  const name = theme();
  for (const button of document.querySelectorAll("[data-theme-choice]")) {
    button.setAttribute("aria-pressed", String(button.dataset.themeChoice === name));
  }
  for (const img of document.querySelectorAll("img[data-render]")) {
    const url = themed(img.dataset.render, name);
    if (new URL(img.currentSrc || img.src, location).href === new URL(url, location).href) continue;
    img.parentElement.querySelectorAll("source").forEach((source) => source.remove());
    img.src = url;
  }
}

for (const button of document.querySelectorAll("[data-theme-choice]")) {
  button.addEventListener("click", () => {
    root.dataset.theme = button.dataset.themeChoice;
    try { localStorage.setItem("theme", theme()); } catch { /* storage blocked */ }
    paintTheme();
    themeListeners.forEach((listener) => listener(theme()));
  });
}
matchMedia("(prefers-color-scheme: dark)").addEventListener("change", () => {
  if (root.dataset.theme) return;
  paintTheme();
  themeListeners.forEach((listener) => listener(theme()));
});
paintTheme();

// Pictures refused by a busy server come back on their own.
function retryPicture(img) {
  const tries = Number(img.dataset?.tries ?? 0);
  if (!img.dataset?.render || tries >= 3) return;
  img.dataset.tries = tries + 1;
  setTimeout(() => { img.src = themed(img.dataset.render); }, 1500 * (tries + 1));
}
document.addEventListener("error", (event) => retryPicture(event.target), true);
// Some may have failed before this script arrived.
for (const img of document.querySelectorAll("img[data-render]")) {
  if (img.complete && !img.naturalWidth) retryPicture(img);
}

let noticeTimer;
export function notice(text) {
  const node = $("notice");
  node.textContent = text;
  node.hidden = false;
  clearTimeout(noticeTimer);
  noticeTimer = setTimeout(() => { node.hidden = true; }, 3500);
}

export const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

// Computation can be refused for a moment (429 from the proxy, 503 from the
// queue). Wait and retry instead of failing the visitor's drag.
export async function request(url, options = {}) {
  for (let attempt = 0; ; attempt += 1) {
    let response;
    try {
      response = await fetch(url, options);
    } catch {
      // The connection dropped. Reads are safe to repeat; a POST might not be.
      if (attempt < 2 && (options.method ?? "GET") === "GET") {
        await sleep(500 * 2 ** attempt);
        continue;
      }
      throw new Error("The connection dropped. Check it and try again.");
    }
    if (response.ok) return response;
    if ((response.status === 429 || response.status === 503) && attempt < 4) {
      await sleep(400 * 2 ** attempt);
      continue;
    }
    let message = "Julia could not answer. Try again in a moment.";
    if (response.status === 429 || response.status === 503) message = "The server is busy. Wait a few seconds and try again.";
    else if ((response.headers.get("Content-Type") || "").includes("json")) message = (await response.json()).error || message;
    throw new Error(message);
  }
}

export function computeTime(response) {
  const match = /compute;dur=([\d.]+)/.exec(response.headers.get("Server-Timing") || "");
  return match ? Number(match[1]) : null;
}

export const formatMs = (ms) => (ms === null ? "a moment" : ms < 10 ? `${ms.toFixed(1)} ms` : `${Math.round(ms)} ms`);

// Binary simulations: UInt32 header length, JSON header, raw data.
export async function fetchSimulation(url, options) {
  const response = await request(url, options);
  const buffer = await response.arrayBuffer();
  const length = new DataView(buffer).getUint32(0, true);
  const meta = JSON.parse(new TextDecoder().decode(new Uint8Array(buffer, 4, length)));
  return { meta, buffer, offset: 4 + length, ms: computeTime(response) };
}

let palettes;
export async function palette(kind) {
  palettes ??= request("/api/palettes").then((response) => response.json());
  const hex = (await palettes)[theme()][kind];
  const table = new Uint32Array(256);
  for (let i = 0; i < 256; i += 1) {
    const [r, g, b] = [0, 2, 4].map((at) => parseInt(hex.slice(i * 6 + at, i * 6 + at + 2), 16));
    table[i] = (255 << 24) | (b << 16) | (g << 8) | r;
  }
  return table;
}

export function numberParam(params, key, fallback, lo, hi) {
  const value = Number.parseFloat(params.get(key));
  return Number.isFinite(value) ? Math.min(hi, Math.max(lo, value)) : fallback;
}

// The address bar always describes what is on screen.
export function setQuery(values) {
  const query = new URLSearchParams();
  for (const [key, value] of Object.entries(values)) {
    if (value !== null && value !== undefined) query.set(key, String(value));
  }
  history.replaceState(null, "", `${location.pathname}?${query}`);
}

export function wireCopy(getUrl = () => {
  const url = new URL(location.href);
  if (url.search) url.searchParams.set("p", theme());
  return url.href;
}) {
  $("copy")?.addEventListener("click", async () => {
    const url = getUrl();
    try {
      await navigator.clipboard.writeText(url);
      notice("Link copied");
    } catch {
      prompt("Copy this link:", url);
    }
  });
}

export function fitCanvas(canvas) {
  const ratio = Math.min(devicePixelRatio || 1, 2);
  const { width, height } = canvas.getBoundingClientRect();
  canvas.width = Math.max(1, Math.round(width * ratio));
  canvas.height = Math.max(1, Math.round(height * ratio));
  return { width, height, ratio };
}
