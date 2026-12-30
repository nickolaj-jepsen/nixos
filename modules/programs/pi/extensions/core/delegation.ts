import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { isLocal } from "./local-models.ts";

export const DELEGATION_POLICY = `
Keep small tasks and planning with the main agent. Delegate only when independent work,
focused research/context preservation, or verification earns the coordination overhead.
A single focused researcher is useful even when there is nothing to parallelize.

Use explicit profiles: researcher, worker, reviewer, verifier are DeepSeek; expert is Gemini Neon.
Never spawn an unprofiled agent or override a routine profile to inherit the main model.
The one model override: a worker on google-ai-ultra/gemini-helium after a DeepSeek repair has failed.
The main model is the user's choice; it is not part of the subagent allowance.

Use an expert when one of these holds, and say which before spawning:
- A cheaper agent failed twice at the same problem, or reported a blocker you cannot settle quickly.
- A decision is expensive to reverse (architecture, data format, concurrency, security boundary)
  and the evidence leaves real doubt. Ask before building on it, not after.
- A high-risk change needs independent judgment beyond a routine reviewer.
Give it one narrow question with the failing output, the diff and what was already tried.
Experts are not routine planners, workers or reviewers, except where a skill assigns one a review.
Up to FOUR expert agents per overall user task or handoff need no approval; ask the user before
a fifth. Do not reset the count per ticket, retry or session. Follow-ups to an existing expert with
agent_send are preferred and do not count. Track it conversationally, without a budget ledger;
if history no longer shows the count, ask the user.

Only the main agent delegates. Keep spawn:false and never enable nested delegation.
At most six subagents work concurrently. Parallel writers need separate worktrees or
genuinely disjoint owned paths, with shared decisions fixed before they start.
Never let two writers own the same files. Read-only profiles are behavioral contracts,
not security sandboxes: Bash and MCP/extension tools can still mutate state.

Each job must stand alone: objective, necessary decisions/evidence, owned paths and cwd,
constraints, acceptance criteria, and a concise output contract. Agents do not see this
conversation. Share relevant facts, not an entire transcript or your preferred verdict.
Use a fresh reviewer for independent judgment; do not automatically review every tiny edit.

agent_spawn always takes an agents array and returns immediately. Group jobs only when their
results belong together; no ceremonial agent pipelines. Results arrive asynchronously.
Do useful main-agent work while waiting. Use agent_wait directly only when the result is
needed now; it is unavailable inside codemode. Use agent_send to clarify, steer or continue
an existing agent, agent_status to inspect, and agent_stop to end work that is no longer needed.
A timed-out wait does not stop the work. Verify acceptance evidence before integrating;
a missing, capped or failed report is not success.
`.trim();

export default function delegation(pi: ExtensionAPI) {
  pi.on("before_agent_start", (event, ctx) => {
    if (isLocal(ctx.model)) return;
    event.systemPromptOptions.sections.delegation = DELEGATION_POLICY;
  });
}
