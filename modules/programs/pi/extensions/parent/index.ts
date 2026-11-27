/**
 * The features only the session you started needs; subagent children never
 * load this package. One entry, so the features share one copy of each module
 * they import, and what they share goes through `Services`.
 *
 * Spellfix, questions and worktree are agents plugins (`apps/<name>`), and so is
 * the frame around the prompt: `apps/chrome` owns the title, the editor's top
 * border and the footer. This package keeps the parent-only features, and the
 * `pi-agents` lifecycle protocol (`hub.ts`) Herdr's child monitors follow.
 */
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import peerRegistry from "./peer-registry.ts";
import delegation from "./delegation.ts";
import notify from "./notify.ts";
import herdr from "./herdr.ts";
import { createServices, type Services } from "./services.ts";

const FEATURES: [string, (pi: ExtensionAPI, services: Services) => void][] = [
  ["delegation", delegation],
  ["peer-registry", peerRegistry],
  ["notify", notify],
  ["herdr", herdr],
];

const message = (error: unknown) => (error instanceof Error ? error.message : String(error));

export default function (pi: ExtensionAPI) {
  const failed: string[] = [];
  let services: Services | undefined;
  try {
    services = createServices(pi);
  } catch (error) {
    failed.push(`services: ${message(error)}`);
  }
  // One broken feature must not take the rest down with it.
  for (const [name, feature] of FEATURES) {
    if (!services) break;
    try {
      feature(pi, services);
    } catch (error) {
      failed.push(`${name}: ${message(error)}`);
    }
  }
  if (failed.length === 0) return;
  pi.on("session_start", (_event, ctx) => {
    ctx.ui.notify(`Extensions failed to load:\n${failed.join("\n")}`, "error");
  });
}
