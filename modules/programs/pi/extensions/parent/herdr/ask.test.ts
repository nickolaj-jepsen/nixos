import assert from "node:assert/strict";
import test from "node:test";
import { askValue, createAskLabel } from "./ask.ts";

const setup = () => {
  const calls: string[][] = [];
  const ask = createAskLabel({
    parent: "t1",
    run: async (args) => {
      calls.push(args);
      return "";
    },
  });
  return { calls, ask };
};
const input = (question: string) => ({
  questions: [
    {
      header: "H",
      question,
      options: [{ label: "A", description: "a" }, { label: "B" }],
    },
  ],
});

test("a start sets the label with the questions; its end removes it", async () => {
  const { calls, ask } = setup();
  await ask.start("c1", "ask_user_question", input("Which?"));
  assert.deepEqual(calls[0]!.slice(0, 2), ["label", "t1"]);
  const [key, ...rest] = calls[0]![2]!.split("=");
  assert.equal(key, "fireproof.pi-ask");
  assert.deepEqual(JSON.parse(rest.join("=")), {
    v: 1,
    id: "c1",
    questions: [
      {
        header: "H",
        question: "Which?",
        multi: false,
        options: [
          { label: "A", description: "a" },
          { label: "B", description: "" },
        ],
      },
    ],
  });
  await ask.end("c1", "ask_user_question");
  assert.deepEqual(calls[1], ["label", "t1", "fireproof.pi-ask="]);
});

test("other tools change nothing", async () => {
  const { calls, ask } = setup();
  await ask.start("c1", "bash", input("x"));
  await ask.end("c1", "bash");
  assert.equal(calls.length, 0);
});

test("a second question replaces the first, and the first's end keeps it", async () => {
  const { calls, ask } = setup();
  await ask.start("c1", "ask_user_question", input("one"));
  await ask.start("c2", "ask_user_question", input("two"));
  await ask.end("c1", "ask_user_question");
  assert.equal(calls.length, 2);
  assert.equal(JSON.parse(calls[1]![2]!.slice("fireproof.pi-ask=".length)).id, "c2");
});

test("clear removes a stale label", async () => {
  const { calls, ask } = setup();
  await ask.clear();
  assert.deepEqual(calls, [["label", "t1", "fireproof.pi-ask="]]);
});

const valueOf = (call: string[]) => call[2]!.slice("fireproof.pi-ask=".length);

test("with two pending, the label names the one in front; it goes only when none is left", async () => {
  const { calls, ask } = setup();
  await ask.start("c1", "ask_user_question", input("one"));
  await ask.start("c2", "ask_user_question", input("two"));
  await ask.end("c2", "ask_user_question");
  assert.equal(JSON.parse(valueOf(calls.at(-1)!)).id, "c1");
  await ask.end("c1", "ask_user_question");
  assert.deepEqual(calls.at(-1), ["label", "t1", "fireproof.pi-ask="]);
  const n = calls.length;
  await ask.end("c1", "ask_user_question");
  await ask.end("c9", "ask_user_question");
  assert.equal(calls.length, n);
});

test("askValue strips, truncates and keeps text intact", () => {
  const long = (n: number) => "x".repeat(n + 50);
  const hostile = "a\x00b\x1bc\u202ed\u2067e\u200bf\u200fg\u061ch\u2028i\u2029j\ufeffk";
  const opt = (label: string) => ({ label, description: long(1000) });
  const value = askValue(long(300), {
    questions: [
      {
        header: long(200),
        question: long(2000),
        options: [opt(long(200)), opt(hostile), opt("-x"), opt('a=b,"c"'), opt("dropped")],
      },
      ...Array.from({ length: 4 }, () => ({ header: "h", question: "q", options: [] })),
    ],
  })!;
  const parsed = JSON.parse(value);
  assert.equal(parsed.id.length, 200);
  assert.equal(parsed.questions.length, 4);
  const q = parsed.questions[0];
  assert.equal(q.header.length, 200);
  assert.equal(q.question.length, 2000);
  assert.equal(q.options.length, 4);
  assert.equal(q.options[0].label.length, 200);
  assert.equal(q.options[0].description.length, 1000);
  assert.equal(q.options[1].label, "a b c d e f g h i j k");
  assert.equal(q.options[2].label, "-x");
  assert.equal(q.options[3].label, 'a=b,"c"');
  assert.equal(JSON.parse(JSON.stringify(parsed)).id, parsed.id);
});
