// Runs before first paint so a saved palette never flashes the default one.
(() => {
  let saved = null;
  try { saved = localStorage.getItem("theme"); } catch { /* storage blocked */ }
  const linked = new URLSearchParams(location.search).get("p");
  const known = ["plum", "moss", "night", "tide"];
  const theme = [linked, saved].find((name) => known.includes(name));
  if (theme) document.documentElement.dataset.theme = theme;
})();
