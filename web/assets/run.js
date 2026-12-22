import { $, request, wireCopy } from "./common.js";
import { renderOutcome } from "./strip.js";

wireCopy(() => location.href);
const outcome = $("outcome");
request(`/api/runs/${$("shared-run").dataset.run}`)
  .then((response) => response.json())
  .then(({ run }) => run.details && renderOutcome(outcome, run.details, { headline: false }))
  .catch((error) => { outcome.textContent = error.message; });
