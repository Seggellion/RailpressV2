(() => {
  "use strict";
  const field = document.querySelector("[data-member-verification-token]");
  const discard = document.querySelector("[data-discard-member-verification-fragment]");
  if ((!field && !discard) || !location.hash) return;
  const fragment = new URLSearchParams(location.hash.slice(1));
  const token = fragment.get("verification_token");
  history.replaceState(null, "", location.pathname);
  if (field && token && token.length >= 64 && token.length <= 2048) field.value = token;
})();
