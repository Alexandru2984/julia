import { $, fetchSimulation, fitCanvas, formatMs, numberParam, onTheme, setQuery, theme, wireCopy } from "./common.js";
import { MapPicker } from "./map.js";
import { Frames, Player } from "./player.js";

const canvas = $("canvas");
const context = canvas.getContext("2d");
const frames = new Frames("ramp", true);
const params = new URLSearchParams(location.search);
const state = {
  f: numberParam(params, "f", 0.0545, 0.01, 0.08),
  k: numberParam(params, "k", 0.062, 0.04, 0.07),
  seed: Math.round(numberParam(params, "seed", 1, 1, 9999)),
};
let latest = 0;

function draw(position) {
  if (!frames.data) return;
  const bitmap = frames.paint(position);
  // The dish wraps around, so tiles of it cover any screen without a seam.
  const tile = Math.round(Math.max(canvas.width, canvas.height) / (canvas.width > canvas.height * 1.35 ? 2 : 1.4));
  context.imageSmoothingQuality = "high";
  for (let y = 0; y < canvas.height; y += tile) {
    for (let x = 0; x < canvas.width; x += tile) {
      context.drawImage(bitmap, 1, 1, frames.size, frames.size, x, y, tile, tile);
    }
  }
}

const player = new Player({ seconds: 8, draw });
const tidy = (value) => Number(value.toFixed(4));

function show() {
  $("f").value = state.f;
  $("k").value = state.k;
  for (const chip of document.querySelectorAll("#presets button")) {
    chip.setAttribute("aria-pressed", String(Number(chip.dataset.f) === state.f && Number(chip.dataset.k) === state.k));
  }
}

async function run() {
  show();
  setQuery(state);
  const query = new URLSearchParams(state);
  $("save").href = `/render/reaction-diffusion.png?${query}&p=${theme()}`;
  $("timing").textContent = "Julia is growing the pattern.";
  const ticket = ++latest;
  try {
    const result = await fetchSimulation(`/sim/reaction-diffusion?${query}`);
    if (ticket !== latest) return;
    await frames.load(result);
    const last = frames.data.subarray((frames.count - 1) * frames.size ** 2);
    const alive = last.some((value) => value !== last[0]);
    $("timing").textContent = `Julia ran ${result.meta.steps.toLocaleString("en")} steps in ${formatMs(result.ms)}.${alive ? "" : " Nothing survives here. Try closer to the curved edge."}`;
    player.start();
  } catch (error) {
    if (ticket === latest) $("timing").textContent = error.message;
  }
}

const map = new MapPicker($("map"), {
  left: 0.04, right: 0.07, bottom: 0.01, top: 0.08,
  describe: (k, f) => `Feed rate ${tidy(f)}, kill rate ${tidy(k)}`,
  onMove: (k, f) => { state.f = tidy(f); state.k = tidy(k); show(); },
  onSettle: () => run(),
});

function choose(f, k) {
  state.f = f;
  state.k = k;
  map.set(k, f);
  run();
}
$("presets").addEventListener("click", (event) => {
  const { f, k } = event.target.dataset ?? {};
  if (f) choose(Number(f), Number(k));
});
$("readout").addEventListener("submit", (event) => event.preventDefault());
$("readout").addEventListener("change", () => {
  const f = Number.parseFloat($("f").value.replace(",", "."));
  const k = Number.parseFloat($("k").value.replace(",", "."));
  choose(
    Number.isFinite(f) ? tidy(Math.min(0.08, Math.max(0.01, f))) : state.f,
    Number.isFinite(k) ? tidy(Math.min(0.07, Math.max(0.04, k))) : state.k,
  );
});
$("reseed").addEventListener("click", () => {
  state.seed = 1 + Math.floor(Math.random() * 9999);
  run();
});

wireCopy();
onTheme(async () => {
  await frames.recolor();
  draw(player.position);
  $("save").href = $("save").href.replace(/p=\w+/, `p=${theme()}`);
});
new ResizeObserver(() => {
  fitCanvas(canvas);
  draw(player.position);
}).observe(canvas);
map.set(state.k, state.f);
run();
