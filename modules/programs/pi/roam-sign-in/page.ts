// The scripts that run before anyone is signed in. The sign-in token is kept as Roam's own link
// pages keep it: in localStorage, with no cookie.
import { SIGN_IN_STORAGE } from "@earendil-works/pi-roam/v1";

const STATE = JSON.stringify("fireproof.sign-in.state");
const OPEN = JSON.stringify("fireproof.sign-in.open");

/** Sends a signed-out page at `origin` to `path`, and remembers where it was. */
export function signedOutScript(origin: string, path: string): string {
  return `(() => {
  // A forward to the loopback port has no way back from Kanidm: the owner link is for that.
  if (location.origin !== ${JSON.stringify(origin)}) return;
  const at = location.pathname + location.search + location.hash;
  const go = () => { sessionStorage.setItem(${OPEN}, at); location.replace(${JSON.stringify(path)}); };
  // Sign out reloads the page. Kanidm would sign it straight in again, so that one waits for a click.
  if (performance.getEntriesByType("navigation")[0]?.type !== "reload") return go();
  addEventListener("DOMContentLoaded", () => {
    const button = document.createElement("button");
    button.textContent = "Sign in with Fireproof Auth";
    button.style.cssText = "position:fixed;inset:auto 0 15vh;margin:auto;width:fit-content;padding:12px 20px;font:inherit;cursor:pointer";
    button.onclick = go;
    document.body.append(button);
  });
})();`;
}

/** The page at `path`: starts a login, and ends it when Kanidm sends the browser back. */
export function signInPage(path: string, nonce: string): string {
  return `<!doctype html>
<html lang="en">
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Pi Roam</title>
<link rel="stylesheet" href="/fonts/elanor/niphra-sans.css">
<link rel="stylesheet" href="/tokens.css">
<link rel="stylesheet" href="/_pi-roam/sign-in/owner/link.css">
<main><p id="status">Signing in…</p><p><a id="open" href="${path}" hidden>Try again</a></p></main>
<script nonce="${nonce}">
(async () => {
  const fail = (text) => {
    document.getElementById("status").textContent = text;
    document.getElementById("open").hidden = false;
  };
  const post = async (body) => {
    const answer = await fetch(${JSON.stringify(path)}, {
      method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(body),
    }).catch(() => undefined);
    if (answer?.status === 403) return { refused: true };
    return answer?.ok ? answer.json() : undefined;
  };
  const back = new URLSearchParams(location.search);
  history.replaceState(null, "", ${JSON.stringify(path)});
  if (back.has("error")) return fail("Fireproof Auth refused the sign-in.");
  if (!back.has("code")) {
    const login = await post({});
    if (!login) return fail("Fireproof Auth can't be reached.");
    sessionStorage.setItem(${STATE}, login.state);
    return location.replace(login.to);
  }
  // Only the tab that started a login may end it, so nobody can sign this browser in as themself.
  const state = sessionStorage.getItem(${STATE});
  sessionStorage.removeItem(${STATE});
  if (state === null || state !== back.get("state")) return fail("This sign-in was not started here.");
  const done = await post({ state, code: back.get("code") });
  if (done?.refused) return fail("This Pi belongs to someone else.");
  if (!done?.token) return fail("Something went wrong.");
  localStorage.setItem(${JSON.stringify(SIGN_IN_STORAGE)}, done.token);
  const open = sessionStorage.getItem(${OPEN});
  sessionStorage.removeItem(${OPEN});
  location.replace(open ?? "/");
})();
</script>`;
}
