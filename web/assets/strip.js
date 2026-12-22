// Dot plot of repeated timings, one row per variant, all on one axis from zero.

function el(tag, className, text) {
  const node = document.createElement(tag);
  if (className) node.className = className;
  if (text !== undefined) node.textContent = text;
  return node;
}

export function time(ms) {
  if (ms >= 1000) return `${(ms / 1000).toFixed(2)} s`;
  if (ms >= 100) return `${Math.round(ms)} ms`;
  if (ms >= 1) return `${ms.toFixed(ms >= 10 ? 1 : 2)} ms`;
  return `${(ms * 1000).toFixed(ms >= 0.01 ? 0 : 1)} µs`;
}

function memory(bytes) {
  if (bytes < 1024) return `${bytes} B`;
  if (bytes < 1024 ** 2) return `${(bytes / 1024).toFixed(1)} KB`;
  return `${(bytes / 1024 ** 2).toFixed(1)} MB`;
}

export function renderOutcome(node, { verdict, variants }, { headline = true } = {}) {
  node.replaceChildren();
  if (headline) node.append(el("p", "verdict", verdict));

  // A few very slow samples would flatten everything else, so the axis ends at
  // twice the slowest upper quartile and later samples sit open on the edge.
  const slowest = Math.max(...variants.map((v) => Math.max(...v.samples_ms)));
  const limit = Math.min(slowest, 2 * Math.max(...variants.map((v) => v.q3_ms))) * 1.02 || 1;
  let beyond = 0;

  const strip = el("div", "strip");
  const tip = el("div", "strip-tip");
  tip.hidden = true;
  for (const v of variants) {
    const row = el("div", "strip-row");
    row.append(el("b", "", v.name), el("span", "value", time(v.median_ms)));
    const track = el("div", "strip-track");
    track.setAttribute("aria-hidden", "true");
    for (const sample of v.samples_ms) {
      const dot = el("i", sample > limit ? "beyond" : "");
      if (sample > limit) beyond += 1;
      dot.style.left = `${Math.min(1, sample / limit) * 100}%`;
      track.append(dot);
    }
    const median = el("em");
    median.style.left = `${Math.min(1, v.median_ms / limit) * 100}%`;
    track.append(median);
    track.addEventListener("pointermove", (event) => {
      const box = track.getBoundingClientRect();
      const at = ((event.clientX - box.left) / box.width) * limit;
      const nearest = v.samples_ms.reduce((best, sample) => (Math.abs(sample - at) < Math.abs(best - at) ? sample : best));
      tip.textContent = time(nearest);
      tip.hidden = false;
      const outer = strip.getBoundingClientRect();
      const left = Math.min(1, nearest / limit) * box.width;
      tip.style.left = `${Math.min(outer.width - 30, Math.max(30, left))}px`;
      tip.style.top = `${box.top - outer.top + 2}px`;
    });
    track.addEventListener("pointerleave", () => { tip.hidden = true; });
    row.append(track);
    strip.append(row);
  }
  const axis = el("div", "strip-axis");
  axis.append(el("span", "", "0"), el("span", "", time(limit)));
  strip.append(axis, tip);
  node.append(strip);
  if (beyond) node.append(el("p", "muted", `${beyond} slower ${beyond === 1 ? "run is" : "runs are"} off the scale, shown as open dots.`));

  const details = el("details");
  details.append(el("summary", "", "Show the numbers"));
  const scroll = el("div", "table-scroll");
  const table = el("table");
  const head = el("tr");
  for (const [text, numeric] of [["Version"], ["Median", 1], ["Fastest", 1], ["Middle half", 1], ["Runs", 1], ["Memory per run", 1]]) {
    const cell = el("th", numeric ? "num" : "", text);
    cell.scope = "col";
    head.append(cell);
  }
  const thead = el("thead");
  thead.append(head);
  const body = el("tbody");
  for (const v of variants) {
    const row = el("tr");
    row.append(el("td", "", v.name));
    for (const text of [time(v.median_ms), time(v.min_ms), `${time(v.q1_ms)} to ${time(v.q3_ms)}`, String(v.samples_ms.length), memory(v.allocated_bytes)]) row.append(el("td", "num", text));
    body.append(row);
  }
  table.append(thead, body);
  scroll.append(table);
  details.append(scroll);
  node.append(details);
}
