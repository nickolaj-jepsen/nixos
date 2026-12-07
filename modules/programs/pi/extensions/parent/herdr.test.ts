import assert from "node:assert/strict";
import { chmodSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";
import herdr from "./herdr.ts";

// The real `hc` must never run: this shell may carry a live HC_TERMINAL_ID.
const run = async (
  terminal: string | undefined,
  drive: (log: () => string[][]) => Promise<void>,
) => {
  const dir = mkdtempSync(join(tmpdir(), "herdr-wiring-"));
  const saved = { ...process.env };
  const logFile = join(dir, "log");
  const script = join(dir, "hc");
  writeFileSync(script, `#!/bin/sh\nprintf '%s\\n' "$*" >> '${logFile}'\necho '[]'\n`);
  chmodSync(script, 0o755);
  writeFileSync(logFile, "");
  process.env.PI_HERDR_HC = script;
  delete process.env.HC_TERMINAL_SOCKET;
  if (terminal) process.env.HC_TERMINAL_ID = terminal;
  else delete process.env.HC_TERMINAL_ID;
  try {
    await drive(() =>
      readFileSync(logFile, "utf8")
        .split("\n")
        .filter(Boolean)
        .map((l) => l.split(" ")),
    );
  } finally {
    for (const k of Object.keys(process.env)) if (!(k in saved)) delete process.env[k];
    Object.assign(process.env, saved);
    rmSync(dir, { recursive: true, force: true });
  }
};

const fakePi = () => {
  const handlers = new Map<string, (event: unknown, ctx: unknown) => unknown>();
  const pi = {
    on: (name: string, fn: (event: unknown, ctx: unknown) => unknown) => handlers.set(name, fn),
    registerCommand: () => {},
    events: { emit: () => {}, on: () => () => {} },
  };
  const ctx = {
    mode: "tui",
    cwd: "/tmp",
    ui: { notify: () => {} },
    sessionManager: { getBranch: () => [], getSessionId: () => "s1" },
  };
  return { pi, ctx, fire: (name: string, event: unknown = {}) => handlers.get(name)!(event, ctx) };
};
// The clear and the label are fire-and-forget: poll for them, so a slow machine waits longer instead of failing.
const until = async (done: () => boolean) => {
  for (let i = 0; i < 500 && !done(); i++) await new Promise((r) => setTimeout(r, 10));
};
const questions = { questions: [{ header: "H", question: "Q", options: [{ label: "A" }] }] };

test("outside Herdr nothing runs", async () => {
  await run(undefined, async (log) => {
    const { pi, fire } = fakePi();
    herdr(pi as never);
    await fire("session_start");
    await fire("tool_execution_start", {
      toolCallId: "c1",
      toolName: "ask_user_question",
      args: questions,
    });
    await fire("session_shutdown");
    assert.deepEqual(log(), []);
  });
});

test("inside Herdr: start clears, a question labels, shutdown clears", async () => {
  await run("fake-terminal", async (log) => {
    const { pi, fire } = fakePi();
    herdr(pi as never);
    await fire("session_start");
    const asks = () =>
      log().filter((a) => a[0] === "label" && a[2]?.startsWith("fireproof.pi-ask="));
    await until(() => asks().length > 0);
    assert.deepEqual(asks()[0], ["label", "fake-terminal", "fireproof.pi-ask="]);
    await fire("tool_execution_start", {
      toolCallId: "c1",
      toolName: "ask_user_question",
      args: questions,
    });
    await until(() => asks().length > 1);
    assert.match(asks().at(-1)![2]!, /^fireproof\.pi-ask=\{"v":1,"id":"c1"/);
    await fire("session_shutdown");
    assert.deepEqual(asks().at(-1), ["label", "fake-terminal", "fireproof.pi-ask="]);
  });
});
