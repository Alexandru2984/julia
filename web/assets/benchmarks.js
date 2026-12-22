import { $, notice, request, sleep } from "./common.js";
import { renderOutcome, time } from "./strip.js";

const TITLES = {
  matrix: "Matrix multiplication",
  "monte-carlo-pi": "Monte Carlo pi",
  "heat-diffusion": "2D heat diffusion",
  "random-walk": "Random walk",
  dataframe: "DataFrame",
};

const say = (node, text, kind = "waiting") => {
  const message = document.createElement("p");
  message.className = kind;
  message.textContent = text;
  node.replaceChildren(message);
};

async function finished(job) {
  for (let attempt = 0; attempt < 150; attempt += 1) {
    const response = await request(`/api/jobs/${job.job_id}`, { headers: { "X-Job-Token": job.job_token } });
    const { job: state } = await response.json();
    if (state.status === "done") return state.result;
    if (state.status === "failed") throw new Error("The test stopped with an error. Try it again.");
    await sleep(attempt < 10 ? 300 : 700);
  }
  throw new Error("The test is taking too long. The server may be busy, so try again in a minute.");
}

for (const section of document.querySelectorAll(".bench")) {
  const form = section.querySelector("form");
  const outcome = section.querySelector(".outcome");
  form.addEventListener("submit", async (event) => {
    event.preventDefault();
    const button = form.querySelector("button");
    const values = Object.fromEntries([...new FormData(form)].map(([key, value]) => [key, Number(value)]));
    button.disabled = true;
    button.textContent = "Running";
    outcome.setAttribute("aria-busy", "true");
    say(outcome, "Julia is timing each version for about half a second.");
    try {
      const response = await request(`/api/benchmark/${section.id}`, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify(values),
      });
      const result = await finished(await response.json());
      renderOutcome(outcome, result);
      const share = document.createElement("a");
      share.href = `/r/${result.run_id}`;
      share.textContent = "Open a page for this result";
      const holder = document.createElement("p");
      holder.append(share);
      outcome.append(holder);
      recent().catch(() => {});
    } catch (error) {
      say(outcome, error.message, "error");
    } finally {
      button.disabled = false;
      button.textContent = "Run the test";
      outcome.removeAttribute("aria-busy");
    }
  });
}

async function recent() {
  const { runs } = await (await request("/api/runs")).json();
  const rows = runs.map((run) => {
    const row = document.createElement("tr");
    const cell = (content, className = "") => {
      const td = document.createElement("td");
      td.className = className;
      td.append(content);
      row.append(td);
    };
    const title = TITLES[run.benchmark_type] ?? run.benchmark_type;
    if (run.public_id) {
      const link = document.createElement("a");
      link.href = `/r/${run.public_id}`;
      link.textContent = title;
      cell(link);
    } else cell(title);
    cell(run.input_size);
    cell(time(run.duration_ms), "num");
    cell(new Date(run.created_at).toLocaleString(undefined, { dateStyle: "medium", timeStyle: "short" }));
    return row;
  });
  if (!rows.length) {
    const row = document.createElement("tr");
    const cell = document.createElement("td");
    cell.colSpan = 4;
    cell.textContent = "No runs yet. Start one above and it will show up here.";
    row.append(cell);
    rows.push(row);
  }
  $("runs").replaceChildren(...rows);
}
recent().catch((error) => notice(error.message));
