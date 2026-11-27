import assert from "node:assert/strict";
import { test } from "node:test";
import { createAgentTracker, parseSnapshot } from "./hub.ts";
import type { AgentLifecycle, AgentsSnapshot } from "./hub.ts";

type LifecycleState = AgentLifecycle["state"];

const agent = (id: string, state: LifecycleState, closed = false): AgentLifecycle => ({
  id,
  name: id,
  state,
  closed,
});

type SnapshotOptions = {
  type?: AgentsSnapshot["type"];
  sessionId?: string;
  instanceId?: string;
  sequence?: number;
  agents?: readonly AgentLifecycle[];
};

const snapshot = ({
  type = "snapshot",
  sessionId = "session-1",
  instanceId = "instance-1",
  sequence = 1,
  agents = [],
}: SnapshotOptions = {}): AgentsSnapshot => ({
  protocol: 1,
  sessionId,
  instanceId,
  sequence,
  type,
  agents,
});

test("empty session: no counts", () => {
  const tracker = createAgentTracker();
  assert.deepEqual(tracker.counts(), { working: 0, waiting: 0 });
});

test("running agents: counting only working agents", () => {
  const tracker = createAgentTracker();
  assert.equal(
    tracker.accept(
      snapshot({
        agents: [
          agent("a", "working"),
          agent("b", "working"),
          agent("c", "idle"),
          agent("d", "failed"),
        ],
      }),
    ),
    true,
  );
  assert.deepEqual(tracker.counts(), { working: 2, waiting: 0 });
});

test("waiting agents: dependency waits count beside running ones, never as queued", () => {
  const tracker = createAgentTracker();
  assert.equal(
    tracker.accept(
      snapshot({
        agents: [agent("a", "working"), agent("b", "waiting"), agent("c", "waiting")],
      }),
    ),
    true,
  );
  assert.deepEqual(tracker.counts(), { working: 1, waiting: 2 });

  assert.equal(tracker.accept(snapshot({ sequence: 2, agents: [agent("a", "waiting")] })), true);
  assert.deepEqual(tracker.counts(), { working: 0, waiting: 1 });
});

test("closed agents: closed non-working ones drop out, closed working ones still count", () => {
  const tracker = createAgentTracker();
  assert.equal(
    tracker.accept(
      snapshot({
        agents: [
          agent("a", "working", true),
          agent("b", "waiting", true),
          agent("c", "idle", true),
          agent("d", "failed", true),
        ],
      }),
    ),
    true,
  );
  assert.deepEqual(tracker.counts(), { working: 1, waiting: 0 });
});

test("malformed snapshots are ignored whole, including legacy queued states", () => {
  const tracker = createAgentTracker();
  tracker.accept(snapshot({ agents: [agent("a", "working")] }));
  const cases: unknown[] = [
    null,
    "snapshot",
    { ...snapshot(), protocol: 2 },
    { ...snapshot({ sequence: 2 }), agents: "not an array" },
    snapshot({
      sequence: 2,
      agents: [{ id: "a", name: "a", state: "queued", closed: false }] as never,
    }),
    snapshot({ sequence: 2, agents: [{ id: "a", name: "a", state: "idle" }] as never }),
    snapshot({ sequence: 0 }),
    snapshot({ sequence: 1.5 }),
    { ...snapshot({ sequence: 2 }), sequence: "2" },
    snapshot({ sequence: 2, instanceId: "" }),
    snapshot({ sequence: 2, sessionId: "" }),
    { ...snapshot({ sequence: 2 }), type: "replaced" },
  ];
  for (const value of cases) assert.equal(tracker.accept(value), false);
  assert.deepEqual(tracker.counts(), { working: 1, waiting: 0 });
  assert.equal(parseSnapshot(cases[4]), undefined);
});

test("snapshots replace state; duplicates and stale sequences are ignored", () => {
  const tracker = createAgentTracker();
  assert.equal(tracker.accept(snapshot({ sequence: 1, agents: [agent("a", "working")] })), true);
  assert.equal(
    tracker.accept(snapshot({ sequence: 3, agents: [agent("a", "idle"), agent("b", "working")] })),
    true,
  );
  assert.deepEqual(tracker.counts(), { working: 1, waiting: 0 });

  assert.equal(
    tracker.accept(
      snapshot({ sequence: 2, agents: [agent("a", "working"), agent("b", "working")] }),
    ),
    false,
  );
  assert.equal(tracker.accept(snapshot({ sequence: 3, agents: [agent("a", "waiting")] })), false);
  assert.deepEqual(tracker.counts(), { working: 1, waiting: 0 });
});

test("a new publisher instance starts its own sequence again", () => {
  const tracker = createAgentTracker();
  tracker.accept(snapshot({ instanceId: "first", sequence: 7, agents: [agent("a", "working")] }));
  assert.equal(
    tracker.accept(
      snapshot({ instanceId: "second", sequence: 1, agents: [agent("b", "waiting")] }),
    ),
    true,
  );
  assert.deepEqual(tracker.counts(), { working: 0, waiting: 1 });
});

test("a replaced session neither receives nor resurrects another session's counts", () => {
  let current = "session-1";
  const tracker = createAgentTracker(() => current);
  assert.equal(
    tracker.accept(
      snapshot({ sessionId: "session-1", sequence: 1, agents: [agent("a", "working")] }),
    ),
    true,
  );
  current = "session-2";
  assert.equal(
    tracker.accept(
      snapshot({
        sessionId: "session-1",
        instanceId: "old",
        sequence: 2,
        agents: [agent("b", "waiting")],
      }),
    ),
    false,
  );
  assert.deepEqual(tracker.counts(), { working: 1, waiting: 0 });
  assert.equal(
    tracker.accept(
      snapshot({
        sessionId: "session-2",
        instanceId: "new",
        sequence: 1,
        agents: [agent("c", "waiting")],
      }),
    ),
    true,
  );
  assert.deepEqual(tracker.counts(), { working: 0, waiting: 1 });
});

test("stopped clears ownership without claiming the durable work finished", () => {
  const tracker = createAgentTracker();
  tracker.accept(snapshot({ sequence: 1, agents: [agent("a", "working"), agent("b", "waiting")] }));
  assert.equal(tracker.accept(snapshot({ sequence: 2, type: "stopped" })), true);
  assert.deepEqual(tracker.counts(), { working: 0, waiting: 0 });

  // A late snapshot of the stopped instance cannot bring the counts back.
  assert.equal(tracker.accept(snapshot({ sequence: 2, agents: [agent("a", "working")] })), false);
  assert.equal(tracker.accept(snapshot({ sequence: 3, agents: [agent("c", "working")] })), true);
  assert.deepEqual(tracker.counts(), { working: 1, waiting: 0 });
});

test("reset forgets the publisher and its sequence", () => {
  const tracker = createAgentTracker();
  tracker.accept(snapshot({ sequence: 5, agents: [agent("a", "working")] }));
  tracker.reset();
  assert.deepEqual(tracker.counts(), { working: 0, waiting: 0 });
  assert.equal(tracker.accept(snapshot({ sequence: 1, agents: [agent("a", "waiting")] })), true);
  assert.deepEqual(tracker.counts(), { working: 0, waiting: 1 });
});
