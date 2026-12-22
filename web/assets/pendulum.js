import { $, fetchSimulation, fitCanvas, formatMs, numberParam, onTheme, palette, setQuery, theme, wireCopy } from "./common.js";
import { MapPicker } from "./map.js";
import { Player } from "./player.js";

const canvas = $("canvas");
const context = canvas.getContext("2d");
const params = new URLSearchParams(location.search);
const DEGREE = Math.PI / 180;
const TRAIL = 26;   // frames
const state = {
  a1: numberParam(params, "a1", 2, -Math.PI, Math.PI),
  a2: numberParam(params, "a2", 2.5, -Math.PI, Math.PI),
};
let run = null;
let colors = null;
let latest = 0;

const css = (rgba, alpha = 1) => `rgb(${rgba & 255} ${(rgba >> 8) & 255} ${(rgba >> 16) & 255} / ${alpha})`;

function bob(pendulum, exact, scale, cx, cy) {
  const frame = Math.min(run.frames - 2, Math.floor(exact));
  const mix = exact - frame;
  const at = (frame * run.count + pendulum) * 2;
  const next = at + run.count * 2;
  const a1 = run.angles[at] + (run.angles[next] - run.angles[at]) * mix;
  const a2 = run.angles[at + 1] + (run.angles[next + 1] - run.angles[at + 1]) * mix;
  const x1 = cx + scale * Math.sin(a1);
  const y1 = cy + scale * Math.cos(a1);
  return [x1, y1, x1 + scale * Math.sin(a2), y1 + scale * Math.cos(a2)];
}

function draw(position) {
  context.setTransform(1, 0, 0, 1, 0, 0);
  context.clearRect(0, 0, canvas.width, canvas.height);
  if (!run || !colors) return;
  const ratio = Math.min(devicePixelRatio || 1, 2);
  const scale = Math.min(canvas.width, canvas.height) * 0.235;
  const cx = canvas.width / 2;
  const cy = canvas.height / 2;
  const exact = position * (run.frames - 1);
  const ink = getComputedStyle(canvas).color;
  context.lineCap = "round";
  context.lineJoin = "round";
  for (let p = run.count - 1; p >= 0; p -= 1) {
    const color = colors[120 + Math.round((100 * p) / (run.count - 1))];
    // Trail of the lower bob, fading towards the past.
    let from = bob(p, Math.max(0, exact - TRAIL), scale, cx, cy);
    for (let step = 1; step <= TRAIL; step += 1) {
      const time = exact - TRAIL + step;
      if (time <= 0) continue;
      const to = bob(p, time, scale, cx, cy);
      context.strokeStyle = css(color, 0.75 * (step / TRAIL) ** 2);
      context.lineWidth = 2.2 * ratio;
      context.beginPath();
      context.moveTo(from[2], from[3]);
      context.lineTo(to[2], to[3]);
      context.stroke();
      from = to;
    }
    const [x1, y1, x2, y2] = bob(p, exact, scale, cx, cy);
    context.strokeStyle = ink;
    context.globalAlpha = p === 0 ? 0.9 : 0.16;
    context.lineWidth = (p === 0 ? 2.5 : 1.5) * ratio;
    context.beginPath();
    context.moveTo(cx, cy);
    context.lineTo(x1, y1);
    context.lineTo(x2, y2);
    context.stroke();
    context.globalAlpha = 1;
    context.fillStyle = css(color);
    context.beginPath();
    context.arc(x2, y2, 5 * ratio, 0, 2 * Math.PI);
    context.fill();
  }
  context.fillStyle = ink;
  context.beginPath();
  context.arc(cx, cy, 4 * ratio, 0, 2 * Math.PI);
  context.fill();
}

const player = new Player({ seconds: 24, draw });
const degrees = (radians) => Number((radians / DEGREE).toFixed(1));

function show() {
  $("a1").value = degrees(state.a1);
  $("a2").value = degrees(state.a2);
}

// First moment when any two pendulums are more than half a radian apart.
function partingTime() {
  for (let frame = 0; frame < run.frames; frame += 1) {
    let low = Infinity;
    let high = -Infinity;
    for (let p = 0; p < run.count; p += 1) {
      const angle = run.angles[(frame * run.count + p) * 2 + 1];
      low = Math.min(low, angle);
      high = Math.max(high, angle);
    }
    if (high - low > 0.5) return frame / run.fps;
  }
  return null;
}

async function release() {
  show();
  setQuery(state);
  const query = new URLSearchParams(state);
  $("save").href = `/render/double-pendulum.png?${query}&p=${theme()}`;
  $("timing").textContent = "Julia is working out the swing.";
  const ticket = ++latest;
  try {
    const { meta, buffer, offset, ms } = await fetchSimulation(`/sim/double-pendulum?${query}`);
    if (ticket !== latest) return;
    colors ??= await palette("ramp");
    run = { ...meta, angles: new Float32Array(buffer, offset) };
    const parting = partingTime();
    const story = parting === null
      ? "They stay together for the whole 24 seconds."
      : `They visibly part after ${parting.toFixed(1)} seconds.`;
    $("timing").textContent = `${story} Computed in ${formatMs(ms)}, with an energy drift of ${meta.energy_error.toExponential(0).replace("e-", " × 10⁻").replace(/⁻(\d+)$/, (_, n) => `⁻${[...n].map((d) => "⁰¹²³⁴⁵⁶⁷⁸⁹"[d]).join("")}`)}.`;
    player.start();
  } catch (error) {
    if (ticket === latest) $("timing").textContent = error.message;
  }
}

const tidy = (value) => Number(value.toFixed(4));
const map = new MapPicker($("map"), {
  left: -Math.PI, right: Math.PI, bottom: -Math.PI, top: Math.PI,
  describe: (x, y) => `Upper arm at ${degrees(x)} degrees, lower arm at ${degrees(y)} degrees`,
  onMove: (x, y) => { state.a1 = tidy(x); state.a2 = tidy(y); preview(); },
  onSettle: () => release(),
});

// While dragging, show where the arms would start.
function preview() {
  show();
  player.pause();
  latest += 1;
  if (!run) return;
  run = { count: 24, frames: 2, fps: 30, angles: new Float32Array(24 * 2 * 2) };
  for (let i = 0; i < run.angles.length; i += 2) run.angles.set([state.a1, state.a2], i);
  player.seek(0);
}

function choose(a1, a2) {
  const limit = (value) => tidy(Math.min(Math.PI, Math.max(-Math.PI, value * DEGREE)));
  state.a1 = limit(a1);
  state.a2 = limit(a2);
  map.set(state.a1, state.a2);
  release();
}
$("presets").addEventListener("click", (event) => {
  const { a1, a2 } = event.target.dataset ?? {};
  if (a1) choose(Number(a1), Number(a2));
});
$("readout").addEventListener("submit", (event) => event.preventDefault());
$("readout").addEventListener("change", () => {
  const read = (id) => Number.parseFloat($(id).value.replace("−", "-").replace(",", "."));
  const [a1, a2] = [read("a1"), read("a2")];
  choose(Number.isFinite(a1) ? a1 : degrees(state.a1), Number.isFinite(a2) ? a2 : degrees(state.a2));
});

wireCopy();
onTheme(async () => {
  colors = await palette("ramp");
  draw(player.position);
  $("save").href = $("save").href.replace(/p=\w+/, `p=${theme()}`);
});
new ResizeObserver(() => {
  fitCanvas(canvas);
  draw(player.position);
}).observe(canvas);
map.set(state.a1, state.a2);
release();
