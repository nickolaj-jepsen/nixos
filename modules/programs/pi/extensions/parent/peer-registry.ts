/** Marks the session as waiting on you while the claude-peers plugin shows a peer's approval dialog. */
import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";
import type { Services } from "./services.ts";

const APPROVAL = "agents:claude-peers:approval-state";

export default function peerRegistry(pi: ExtensionAPI, { userWait }: Services) {
  let ctx: ExtensionContext | undefined;
  let endApproval: (() => void) | undefined;
  const unsubscribe = pi.events.on(APPROVAL, (event) => {
    const state = event as { protocol?: unknown; waiting?: unknown } | undefined;
    if (state?.protocol !== 1) return;
    if (state.waiting === true && ctx) endApproval ??= userWait.beginAgentPrompt(ctx);
    else if (state.waiting === false) {
      endApproval?.();
      endApproval = undefined;
    }
  });
  pi.on("session_start", (_event, current) => {
    ctx = current;
  });
  pi.on("session_shutdown", () => {
    endApproval?.();
    endApproval = undefined;
    ctx = undefined;
    unsubscribe();
  });
}
