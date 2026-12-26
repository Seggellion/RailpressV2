(() => {
  "use strict";
  // The link stays usable when scripts are off or the visitor comes back here.
  const link = document.querySelector("a[data-linkedin-handoff]");
  const [navigation] = performance.getEntriesByType("navigation");
  if (link && navigation?.type !== "back_forward") link.click();
})();
