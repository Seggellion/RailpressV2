(() => {
  "use strict";
  const panel = document.querySelector("[data-railpress-measurement]");
  if (!panel) return;
  const key = "railpress-public-measurement";
  const {railpressMeasurement: category, consentVersion: version} = panel.dataset;
  const status = panel.querySelector("[data-measurement-status]");
  const deny = panel.querySelector('[data-measurement-choice="denied"]');
  let sent = false;

  function choice() {
    try {
      const value = JSON.parse(localStorage.getItem(key));
      return value?.version === version ? value.choice : null;
    } catch {
      return null;
    }
  }

  function apply() {
    const value = choice();
    deny.textContent = value === "granted" ? "Revoke measurement" : "Decline measurement";
    status.textContent = value === "granted" ? "Measurement allowed." :
      value === "denied" ? "Measurement off." : "";
    if (value !== "granted" || sent || location.hash || document.visibilityState === "hidden") return;
    sent = true;
    fetch("/__railpress/measure", {
      method: "POST",
      headers: {"Content-Type": "application/json"},
      body: JSON.stringify({event: "page_view", category}),
      credentials: "omit",
      cache: "no-store",
      redirect: "error",
      referrerPolicy: "no-referrer"
    }).catch(() => {});
  }

  panel.addEventListener("click", (event) => {
    const button = event.target.closest("[data-measurement-choice]");
    if (!button) return;
    try {
      localStorage.setItem(key, JSON.stringify({version, choice: button.dataset.measurementChoice}));
    } catch {
      status.textContent = "Measurement preferences are unavailable.";
      return;
    }
    apply();
  });
  addEventListener("storage", (event) => { if (event.key === key || event.key === null) apply(); });
  addEventListener("pageshow", apply);
  document.addEventListener("visibilitychange", apply);
  apply();
})();

