/**
 * The features only the session you started needs; subagent children never
 * load this package. One entry, so the features share one copy of each module
 * they import.
 *
 * Spellfix, questions, worktree, the frame around the prompt (chrome) and the
 * link to Herdr (herdr-bridge) are agents plugins (`plugins/<name>`). This
 * package keeps the parent-only features.
 */
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import delegation from "./delegation.ts";

const FEATURES: [string, (pi: ExtensionAPI) => void][] = [
  ["delegation", delegation],
];

const message = (error: unknown) => (error instanceof Error ? error.message : String(error));

export default function (pi: ExtensionAPI) {
  const failed: string[] = [];
  // One broken feature must not take the rest down with it.
  for (const [name, feature] of FEATURES) {
    try {
      feature(pi);
    } catch (error) {
      failed.push(`${name}: ${message(error)}`);
    }
  }
  if (failed.length === 0) return;
  pi.on("session_start", (_event, ctx) => {
    ctx.ui.notify(`Extensions failed to load:\n${failed.join("\n")}`, "error");
  });
}
