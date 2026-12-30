/**
 * Keeps a session on a `local/*` model from reaching other model providers: no subagents
 * or Claude peers, and a prompt before each MCP call. Exa stays, for web search. A
 * guardrail, not a sandbox: bash and codemode's `models` still have the network.
 */
import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";

const HOSTED_TOOL = /^agent_|^(list_agents|send_message)$/;
// Same test as pi's isMcpToolName, which it does not export.
const MCP_TOOL = /^mcp__|^(list_mcp_resources|list_mcp_resource_templates|read_mcp_resource)$/;
const MAX_ARGS = 600;

export const isLocal = (model: ExtensionContext["model"]) => model?.provider === "local";

export default function localModels(pi: ExtensionAPI) {
  const sync = (model: ExtensionContext["model"]) => {
    const active = pi.getActiveTools();
    const others = active.filter((name) => !HOSTED_TOOL.test(name));
    // From the registry, not from what was turned off here: a session resumed from a
    // local model restores its reduced tool set.
    const hosted = isLocal(model)
      ? []
      : pi
          .getAllTools()
          .map((tool) => tool.name)
          .filter((name) => HOSTED_TOOL.test(name));
    if (others.length + hosted.length !== active.length) pi.setActiveTools([...others, ...hosted]);
  };

  pi.on("model_select", (event) => sync(event.model));
  // Resuming a session and /tree restore tools without a model_select.
  pi.on("before_agent_start", (_event, ctx) => sync(ctx.model));

  // Codemode scripts reach MCP tools whether active or not, so gate the call itself.
  pi.on("tool_call", async (event, ctx) => {
    if (!isLocal(ctx.model) || !MCP_TOOL.test(event.toolName)) return;
    if (!ctx.hasUI) {
      return { block: true, reason: "MCP calls from a local model need the user's approval" };
    }
    const args = JSON.stringify(event.input, null, 2);
    const shown = args.length > MAX_ARGS ? `${args.slice(0, MAX_ARGS)}…` : args;
    const allowed = await ctx.ui.confirm(`Allow ${event.toolName}?`, shown, { signal: ctx.signal });
    if (!allowed) return { block: true, reason: "The user declined this MCP call" };
  });
}
