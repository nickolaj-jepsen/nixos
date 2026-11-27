/**
 * What the parent's hub adapter needs from the turn: why it settled on an error,
 * and whether a peer's message woke it. The words a frame paints from these
 * (the session's label, `failed`, `waiting`) belong to `apps/chrome` now, which
 * reads the same events itself.
 *
 * `peer-registry.ts` supplies the failure and whether a peer woke the turn to
 * the standalone claude-peers plugin's registry entry.
 */
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { oneLine } from "./lib/format.ts";

// Public transcript customType shared with the standalone claude-peers plugin.
const PEER_MESSAGE_TYPE = "claude-peer-message";

/**
 * Registers the identity's handlers. Create it before any feature
 * whose handlers read it on the same event.
 */
export const createIdentity = (pi: ExtensionAPI) => {
  /** Why the run ended on an error, "" when it did not. */
  let failed = "";
  /** Whether a peer's message woke the turn about to run. */
  let peerTurn = false;

  pi.on("session_start", () => {
    failed = "";
    peerTurn = false;
  });

  pi.on("before_agent_start", (event) => {
    failed = "";
    peerTurn = event.messageType === "custom" && event.message.customType === PEER_MESSAGE_TYPE;
  });

  pi.on("message_end", (event) => {
    if (event.message.role !== "assistant") return;
    if (event.message.stopReason === "error")
      failed = oneLine(event.message.errorMessage ?? "") || "API error";
  });

  return {
    /** Why the last turn failed, undefined when it did not. */
    failure: () => failed || undefined,
    /** Whether a peer's message woke the turn that is starting or running. */
    peerTurn: () => peerTurn,
  };
};

export type Identity = ReturnType<typeof createIdentity>;
