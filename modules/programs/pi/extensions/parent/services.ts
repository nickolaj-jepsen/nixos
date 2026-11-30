/**
 * What parent features share, built once per load before any feature
 * registers, so every handler a service registers runs ahead of the features'
 * own handlers for the same event.
 *
 * The editor's hooks (the bridge spellfix decorates the prompt through) are not
 * here: the frame that publishes them is `apps/chrome`, which offers them itself.
 */
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { createUserWait } from "./lib/user-wait.ts";

export const createServices = (pi: ExtensionAPI) => ({
  userWait: createUserWait(pi),
});

export type Services = ReturnType<typeof createServices>;
