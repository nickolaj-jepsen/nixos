import assert from "node:assert/strict";
import { test } from "node:test";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import type { Services } from "./services.ts";
import peerRegistry from "./peer-registry.ts";

const APPROVAL = "agents:claude-peers:approval-state";

test("a peer's approval dialog holds one user wait until the last one closes", () => {
  const hooks = new Map<string, (event?: unknown, ctx?: unknown) => void>();
  const listeners = new Map<string, (event: unknown) => void>();
  const pi = {
    on: (name: string, handler: (event?: unknown, ctx?: unknown) => void) =>
      hooks.set(name, handler),
    events: {
      on: (channel: string, handler: (event: unknown) => void) => {
        listeners.set(channel, handler);
        return () => listeners.delete(channel);
      },
    },
  };
  let approvals = 0;
  const services = {
    userWait: {
      beginAgentPrompt: () => {
        approvals++;
        return () => {
          approvals--;
        };
      },
    },
  };
  peerRegistry(pi as unknown as ExtensionAPI, services as unknown as Services);
  hooks.get("session_start")!({}, {});
  const approval = listeners.get(APPROVAL)!;
  approval({ protocol: 99, waiting: true });
  assert.equal(approvals, 0);
  approval({ protocol: 1, waiting: true });
  approval({ protocol: 1, waiting: true });
  assert.equal(approvals, 1);
  approval({ protocol: 1, waiting: false });
  approval({ protocol: 1, waiting: false });
  assert.equal(approvals, 0);
  approval({ protocol: 1, waiting: true });
  hooks.get("session_shutdown")!();
  assert.equal(approvals, 0);
  assert.equal(listeners.has(APPROVAL), false);
});
