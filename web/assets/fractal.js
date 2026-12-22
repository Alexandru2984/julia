import { $, computeTime, fitCanvas, formatMs, notice, numberParam, onTheme, request, setQuery, theme, wireCopy } from "./common.js";
import { MapPicker } from "./map.js";

const holder = $("picture");
const canvas = $("canvas");
const context = canvas.getContext("2d");
const MAX_ZOOM = 1e11;

const params = new URLSearchParams(location.search);
const state = {
  cr: numberParam(params, "cr", 0.36, -2.5, 2.5),
  ci: numberParam(params, "ci", 0.36, -2.5, 2.5),
  x: numberParam(params, "x", 0, -2, 2),
  y: numberParam(params, "y", 0, -2, 2),
  z: numberParam(params, "z", 1, 0.5, MAX_ZOOM),
};

let size = { width: 1, height: 1, ratio: 1 };
let shown = null;        // last bitmap with the view it was computed for
let wanted = null;       // newest request that has not started yet
let running = false;
let settleTimer;
let touring = false;

// At zoom 1 the short side spans 2.6 units, exactly as in src/fractals.jl.
const unitsPerPixel = (view = state) => 2.6 / (view.z * Math.min(size.width, size.height));

function url(extra) {
  const query = new URLSearchParams({ cr: state.cr, ci: state.ci });
  if (state.z !== 1 || state.x !== 0 || state.y !== 0) {
    query.set("x", state.x);
    query.set("y", state.y);
    query.set("z", state.z);
  }
  for (const [key, value] of Object.entries(extra)) query.set(key, value);
  return `/render/julia.png?${query}`;
}

function draw() {
  context.setTransform(1, 0, 0, 1, 0, 0);
  context.clearRect(0, 0, canvas.width, canvas.height);
  if (!shown) return;
  // Until the new picture arrives, move and stretch the old one to match.
  const scale = (state.z / shown.z) * size.ratio;
  const px = unitsPerPixel() / size.ratio;
  const cx = canvas.width / 2 + (shown.x - state.x) / px;
  const cy = canvas.height / 2 - (shown.y - state.y) / px;
  const w = size.width * scale;
  const h = size.height * scale;
  context.imageSmoothingQuality = "high";
  context.drawImage(shown.bitmap, cx - w / 2, cy - h / 2, w, h);
}

function ask(final) {
  const longest = Math.max(size.width, size.height);
  // Finished pictures carry extra pixels on ordinary screens, to smooth the edges.
  const scale = final ? Math.max(size.ratio, 1.5) : Math.min(1, 520 / longest);
  const w = Math.max(64, Math.round(size.width * scale));
  const h = Math.max(64, Math.round(size.height * scale));
  wanted = { url: url({ w, h, p: theme() }), x: state.x, y: state.y, z: state.z, final, pixels: w * h };
  pump();
}

// One request at a time; anything older than the newest wish is skipped.
async function pump() {
  if (running || !wanted) return;
  running = true;
  const job = wanted;
  wanted = null;
  try {
    const response = await request(job.url);
    const bitmap = await createImageBitmap(await response.blob());
    shown?.bitmap.close();
    shown = { bitmap, x: job.x, y: job.y, z: job.z };
    holder.classList.add("ready");
    draw();
    if (job.final && !wanted) {
      $("timing").textContent = `Julia computed ${(bitmap.width * bitmap.height).toLocaleString("en")} points in ${formatMs(computeTime(response))}.`;
    }
  } catch (error) {
    notice(error.message);
  } finally {
    running = false;
    pump();
  }
}

const tidy = (value) => Number(value.toFixed(5));

function changed({ settle = true } = {}) {
  $("zoom-reset").hidden = state.z === 1 && state.x === 0 && state.y === 0;
  holder.classList.toggle("zoomed", state.z > 1);
  draw();
  ask(false);
  clearTimeout(settleTimer);
  if (!settle) return;
  settleTimer = setTimeout(() => {
    ask(true);
    const moved = state.z !== 1 || state.x !== 0 || state.y !== 0;
    setQuery({ cr: state.cr, ci: state.ci, x: moved ? state.x : null, y: moved ? state.y : null, z: moved ? state.z : null });
    $("save").href = url({ w: 1920, h: 1200, p: theme() });
  }, 180);
}

function showC() {
  if (document.activeElement !== $("cr")) $("cr").value = state.cr;
  if (document.activeElement !== $("ci")) $("ci").value = state.ci;
}

function setC(cr, ci, options) {
  state.cr = tidy(cr);
  state.ci = tidy(ci);
  showC();
  changed(options);
}

const map = new MapPicker($("map"), {
  left: -2.1, right: 0.7, bottom: -1.4, top: 1.4,
  describe: (x, y) => `Point c is ${tidy(x)} plus ${tidy(y)} i`,
  onMove: (x, y) => { stopTour(); setC(x, y); },
  onSettle: (x, y) => setC(x, y),
});

$("readout").addEventListener("submit", (event) => event.preventDefault());
for (const id of ["cr", "ci"]) {
  $(id).addEventListener("change", () => {
    const value = Number.parseFloat($(id).value.replace("−", "-").replace(",", "."));
    stopTour();
    if (Number.isFinite(value)) state[id] = tidy(Math.min(2.5, Math.max(-2.5, value)));
    $(id).value = state[id];
    map.set(state.cr, state.ci);
    changed();
  });
}

// --- Moving around in the picture

function zoomAt(factor, px = size.width / 2, py = size.height / 2) {
  const before = unitsPerPixel();
  const z = Math.min(MAX_ZOOM, Math.max(0.5, state.z * factor));
  const dx = px - size.width / 2;
  const dy = size.height / 2 - py;
  const after = 2.6 / (z * Math.min(size.width, size.height));
  state.x = Math.min(2, Math.max(-2, state.x + dx * (before - after)));
  state.y = Math.min(2, Math.max(-2, state.y + dy * (before - after)));
  state.z = z;
  changed();
}

function resetView() {
  Object.assign(state, { x: 0, y: 0, z: 1 });
  changed();
}

canvas.addEventListener("wheel", (event) => {
  event.preventDefault();
  const box = canvas.getBoundingClientRect();
  zoomAt(Math.exp(-event.deltaY * (event.deltaMode ? 0.05 : 0.0016)), event.clientX - box.left, event.clientY - box.top);
}, { passive: false });

canvas.addEventListener("dblclick", (event) => {
  const box = canvas.getBoundingClientRect();
  zoomAt(3, event.clientX - box.left, event.clientY - box.top);
});

const fingers = new Map();
canvas.addEventListener("pointerdown", (event) => {
  fingers.set(event.pointerId, event);
  canvas.setPointerCapture(event.pointerId);
});
canvas.addEventListener("pointermove", (event) => {
  const last = fingers.get(event.pointerId);
  if (!last) return;
  const others = [...fingers.values()].filter((finger) => finger.pointerId !== event.pointerId);
  if (others.length === 1) {
    const [other] = others;
    const distance = (finger) => Math.hypot(finger.clientX - other.clientX, finger.clientY - other.clientY);
    const box = canvas.getBoundingClientRect();
    zoomAt(distance(event) / Math.max(1, distance(last)), (event.clientX + other.clientX) / 2 - box.left, (event.clientY + other.clientY) / 2 - box.top);
  } else if (others.length === 0 && (event.pointerType === "mouse" || state.z > 1)) {
    const step = unitsPerPixel();
    state.x = Math.min(2, Math.max(-2, state.x - (event.clientX - last.clientX) * step));
    state.y = Math.min(2, Math.max(-2, state.y + (event.clientY - last.clientY) * step));
    changed();
  }
  fingers.set(event.pointerId, event);
});
for (const type of ["pointerup", "pointercancel"]) canvas.addEventListener(type, (event) => fingers.delete(event.pointerId));
// With two fingers down the gesture is a pinch, so keep the page from scrolling.
canvas.addEventListener("touchmove", (event) => event.touches.length > 1 && event.preventDefault(), { passive: false });

canvas.addEventListener("keydown", (event) => {
  const step = 60 * unitsPerPixel();
  const move = { ArrowLeft: [-step, 0], ArrowRight: [step, 0], ArrowUp: [0, step], ArrowDown: [0, -step] }[event.key];
  if (move) {
    state.x = Math.min(2, Math.max(-2, state.x + move[0]));
    state.y = Math.min(2, Math.max(-2, state.y + move[1]));
    changed();
  } else if (event.key === "+" || event.key === "=") zoomAt(1.6);
  else if (event.key === "-") zoomAt(1 / 1.6);
  else if (event.key === "0") resetView();
  else return;
  event.preventDefault();
});

$("zoom-in").addEventListener("click", () => zoomAt(2));
$("zoom-out").addEventListener("click", () => zoomAt(0.5));
$("zoom-reset").addEventListener("click", resetView);

// --- Tour: walk c along the border of the map's main body

let tourAngle = 0.6;
function tour() {
  touring = true;
  $("tour").textContent = "Stop";
  Object.assign(state, { x: 0, y: 0, z: 1 });
  let last = performance.now();
  const step = (now) => {
    if (!touring) return;
    tourAngle += Math.min(100, now - last) * 0.00009;
    last = now;
    // The cardioid e^(ia)/2 - e^(2ia)/4, pushed slightly outwards.
    const cr = 1.03 * (Math.cos(tourAngle) / 2 - Math.cos(2 * tourAngle) / 4);
    const ci = 1.03 * (Math.sin(tourAngle) / 2 - Math.sin(2 * tourAngle) / 4);
    map.set(cr, ci);
    if (!running) setC(cr, ci, { settle: false });
    requestAnimationFrame(step);
  };
  requestAnimationFrame(step);
}
function stopTour() {
  if (!touring) return;
  touring = false;
  $("tour").textContent = "Follow the edge";
}
$("tour").addEventListener("click", () => {
  if (touring) {
    stopTour();
    changed();
  } else tour();
});

$("presets").addEventListener("click", (event) => {
  const link = event.target.closest("a[data-cr]");
  if (!link || event.ctrlKey || event.metaKey || event.shiftKey) return;
  event.preventDefault();
  stopTour();
  Object.assign(state, { x: 0, y: 0, z: 1 });
  map.set(Number(link.dataset.cr), Number(link.dataset.ci));
  setC(Number(link.dataset.cr), Number(link.dataset.ci));
  holder.scrollIntoView({ block: "center" });
});

wireCopy();
onTheme(() => changed());
new ResizeObserver(() => {
  size = fitCanvas(canvas);
  draw();
  clearTimeout(settleTimer);
  settleTimer = setTimeout(() => ask(true), shown ? 180 : 0);
}).observe(canvas);
map.set(state.cr, state.ci);
showC();
$("zoom-reset").hidden = state.z === 1 && state.x === 0 && state.y === 0;
holder.classList.toggle("zoomed", state.z > 1);
$("save").href = url({ w: 1920, h: 1200, p: theme() });
