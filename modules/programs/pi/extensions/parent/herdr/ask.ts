type Run = (args: string[]) => Promise<string>;
const TOOL = "ask_user_question";
const KEY = "fireproof.pi-ask";
// Control, bidi and zero-width characters become spaces; a model wrote this
// text and the sidebar draws it. A label holds 100 KB, so these caps only bound the noise.
const text = (value: unknown, max: number) =>
  typeof value === "string"
    ? value
        .replace(
          /[\x00-\x1f\x7f-\x9f\u061c\u200b-\u200f\u2028\u2029\u202a-\u202e\u2066-\u2069\ufeff]/g,
          " ",
        )
        .slice(0, max)
    : "";

/** The label value of one `ask_user_question` call, or undefined if its input has no usable shape. */
export function askValue(id: string, args: unknown): string | undefined {
  const raw = (args as { questions?: unknown } | null)?.questions;
  if (!Array.isArray(raw)) return undefined;
  const questions = raw.slice(0, 4).map((q) => {
    const options: unknown[] = Array.isArray(q?.options) ? q.options.slice(0, 4) : [];
    return {
      header: text(q?.header, 200),
      question: text(q?.question, 2000),
      multi: q?.multiSelect === true,
      options: options.map((o) => {
        const option = o as { label?: unknown; description?: unknown } | null;
        return { label: text(option?.label, 200), description: text(option?.description, 1000) };
      }),
    };
  });
  if (!questions.length) return undefined;
  return JSON.stringify({ v: 1, id: text(id, 200), questions });
}

/** Publishes pi's pending question as a label on its own terminal. Best effort: a failed `hc` is not pi's problem. */
export function createAskLabel(options: { parent: string; run: Run }) {
  // Insertion order is dialog order: pi stacks each question's dialog on the
  // last (pushExtensionDialog in interactive-mode.js), so the most recently
  // started pending call is the one whose dialog takes the key.
  const pending = new Map<string, string>();
  let queue = Promise.resolve();
  const label = (value: string) => {
    queue = queue
      .then(() => options.run(["label", options.parent, `${KEY}=${value}`]))
      .then(
        () => undefined,
        () => undefined,
      );
    return queue;
  };
  const front = () => [...pending.values()].at(-1) ?? "";
  return {
    start(id: string, name: string, args: unknown) {
      if (name !== TOOL) return;
      const value = askValue(id, args);
      if (!value) return;
      pending.delete(id);
      pending.set(id, value);
      return label(value);
    },
    end(id: string, name: string) {
      if (name !== TOOL || !pending.has(id)) return;
      const wasFront = [...pending.keys()].at(-1) === id;
      pending.delete(id);
      // An end below the front dialog leaves the label as it is.
      return wasFront ? label(front()) : undefined;
    },
    /** Remove whatever is there, even a label an earlier pi left behind. */
    clear() {
      pending.clear();
      return label("");
    },
  };
}
