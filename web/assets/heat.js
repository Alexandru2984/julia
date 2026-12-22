import { $, fetchSimulation, fitCanvas, formatMs, notice, onTheme, palette, setQuery, theme, wireCopy } from "./common.js";
import { Frames, Player } from "./player.js";

const CELLS = 48;
const ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";
const LEVEL = [128, 255, 1, 0];   // empty, hot, cold, wall as heat palette indices

const canvas = $("canvas");
const context = canvas.getContext("2d");
const frames = new Frames("heat", false);
const sketch = document.createElement("canvas");
sketch.width = sketch.height = CELLS;
let paint = new Uint8Array(CELLS * CELLS);
let colors;
let drawing = false;
let latest = 0;

const encode = () => {
  let text = "";
  for (let i = 0; i < paint.length; i += 3) text += ALPHABET[(paint[i] << 4) | (paint[i + 1] << 2) | paint[i + 2]];
  return text;
};
function decode(text) {
  if (!text || text.length !== (CELLS * CELLS) / 3) return false;
  const next = new Uint8Array(CELLS * CELLS);
  for (let i = 0; i < text.length; i += 1) {
    const value = ALPHABET.indexOf(text[i]);
    if (value < 0) return false;
    next.set([value >> 4, (value >> 2) & 3, value & 3], i * 3);
  }
  paint = next;
  return true;
}

function drawWalls() {
  const cell = canvas.width / CELLS;
  context.fillStyle = `#${(colors[0] & 0xffffff).toString(16).padStart(6, "0").replace(/(..)(..)(..)/, "$3$2$1")}`;
  for (let i = 0; i < paint.length; i += 1) {
    if (paint[i] !== 3) continue;
    const x = Math.round((i % CELLS) * cell);
    const y = Math.round(Math.floor(i / CELLS) * cell);
    context.fillRect(x, y, Math.ceil(cell) + 1, Math.ceil(cell) + 1);
  }
}

function drawFrame(position) {
  if (drawing || !frames.data) return;
  context.imageSmoothingEnabled = true;
  context.imageSmoothingQuality = "high";
  context.drawImage(frames.paint(position), 0, 0, canvas.width, canvas.height);
  drawWalls();
}

function drawSketch() {
  const image = new ImageData(CELLS, CELLS);
  const pixels = new Uint32Array(image.data.buffer);
  paint.forEach((cell, i) => { pixels[i] = colors[LEVEL[cell]]; });
  sketch.getContext("2d").putImageData(image, 0, 0);
  context.imageSmoothingEnabled = false;
  context.drawImage(sketch, 0, 0, canvas.width, canvas.height);
}

const player = new Player({ seconds: 9, draw: drawFrame });

async function run() {
  const cells = encode();
  const hold = $("hold").checked ? 1 : 0;
  const query = `cells=${cells}&hold=${hold}`;
  const ticket = ++latest;
  setQuery({ cells, hold });
  $("save").href = `/render/heat.png?${query}&p=${theme()}`;
  $("timing").textContent = "Julia is moving the heat around.";
  try {
    const result = await fetchSimulation(`/sim/heat?${query}`);
    if (ticket !== latest || drawing) return;
    await frames.load(result);
    $("timing").textContent = `Julia ran ${result.meta.steps.toLocaleString("en")} steps in ${formatMs(result.ms)}.`;
    player.start();
  } catch (error) {
    $("timing").textContent = error.message;
  }
}

// --- Painting

let previous = null;
function stamp(event) {
  const box = canvas.getBoundingClientRect();
  const x = ((event.clientX - box.left) / box.width) * CELLS;
  const y = ((event.clientY - box.top) / box.height) * CELLS;
  const brush = Number(document.querySelector("input[name=brush]:checked").value);
  const radius = brush === 3 ? 0.9 : 1.6;
  const from = previous || { x, y };
  const steps = Math.max(1, Math.ceil(Math.hypot(x - from.x, y - from.y) * 2));
  for (let s = 0; s <= steps; s += 1) {
    const cx = from.x + ((x - from.x) * s) / steps;
    const cy = from.y + ((y - from.y) * s) / steps;
    for (let j = Math.floor(cy - radius); j <= cy + radius; j += 1) {
      for (let i = Math.floor(cx - radius); i <= cx + radius; i += 1) {
        if (i < 0 || j < 0 || i >= CELLS || j >= CELLS) continue;
        if (Math.hypot(i + 0.5 - cx, j + 0.5 - cy) <= radius) paint[j * CELLS + i] = brush;
      }
    }
  }
  previous = { x, y };
  drawSketch();
}
canvas.addEventListener("pointerdown", (event) => {
  if (event.button !== 0 || !colors) return;
  event.preventDefault();
  canvas.setPointerCapture(event.pointerId);
  player.pause();
  drawing = true;
  previous = null;
  stamp(event);
});
canvas.addEventListener("pointermove", (event) => {
  if (drawing) for (const point of event.getCoalescedEvents?.() ?? [event]) stamp(point);
});
for (const type of ["pointerup", "pointercancel"]) {
  canvas.addEventListener(type, () => {
    if (!drawing) return;
    drawing = false;
    run();
  });
}

// --- Ready-made drawings

const fill = (x0, y0, x1, y1, value) => {
  for (let y = y0; y < y1; y += 1) paint.fill(value, y * CELLS + x0, y * CELLS + x1);
};
const PRESETS = {
  door() {
    fill(23, 0, 25, 19, 3);
    fill(23, 27, 25, 48, 3);
    fill(6, 8, 13, 15, 1);
    fill(34, 32, 41, 39, 2);
  },
  maze() {
    for (let i = 0; i < 5; i += 1) {
      const x = 7 + i * 8;
      if (i % 2) fill(x, 8, x + 2, 48, 3);
      else fill(x, 0, x + 2, 40, 3);
    }
    fill(1, 1, 6, 6, 1);
    fill(42, 42, 47, 47, 2);
  },
  ring() {
    for (let y = 0; y < CELLS; y += 1) {
      for (let x = 0; x < CELLS; x += 1) {
        const r = Math.hypot(x - 23.5, y - 23.5);
        if (r > 15 && r < 18) paint[y * CELLS + x] = 1;
        if (r < 4) paint[y * CELLS + x] = 2;
      }
    }
  },
  checks() {
    for (let j = 0; j < 4; j += 1) for (let i = 0; i < 4; i += 1) fill(i * 12 + 4, j * 12 + 4, i * 12 + 8, j * 12 + 8, (i + j) % 2 ? 1 : 2);
  },
};
$("presets").addEventListener("click", (event) => {
  const name = event.target.dataset?.preset;
  if (!name) return;
  paint.fill(0);
  PRESETS[name]();
  run();
});
$("clear").addEventListener("click", () => {
  paint.fill(0);
  player.pause();
  latest += 1;
  frames.data = null;
  drawSketch();
  $("timing").textContent = "The plate is empty. Pick a brush and draw on it.";
});
$("hold").addEventListener("change", run);

wireCopy();
onTheme(async () => {
  colors = await palette("heat");
  if (frames.data) {
    await frames.recolor();
    drawFrame(player.position);
  } else drawSketch();
  $("save").href = $("save").href.replace(/p=\w+/, `p=${theme()}`);
});

const params = new URLSearchParams(location.search);
$("hold").checked = params.get("hold") !== "0";
if (!decode(params.get("cells"))) PRESETS.door();
palette("heat").then((table) => {
  colors = table;
  new ResizeObserver(() => {
    fitCanvas(canvas);
    if (frames.data) drawFrame(player.position);
    else drawSketch();
  }).observe(canvas);
  run();
}).catch((error) => notice(error.message));
