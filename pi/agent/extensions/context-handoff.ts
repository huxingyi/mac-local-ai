// Auto stop: when context reaches ~95% of the window, ask the agent to
// summarize the task, what has been done, and what remains — then stop.
//
// Runs both as an auto trigger (turn_end) and a manual command /context-handoff [goal].

import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

const THRESHOLD = Number(process.env.HANDOFF_THRESHOLD || 0.95); // percent of window

const SUMMARY_REQUEST = `Summarize the current work so it can be resumed later:

1. The task / goal (what the user wants)
2. What has been done so far (decisions, approaches, completed steps)
3. What remains (open tasks, pending work, unresolved concerns)
4. Relevant files discussed or modified

Be concise but include all necessary context. Output the summary as a message — do not start new work. Then stop.`;

export default function (pi: ExtensionAPI) {
	let autoTriggered = false;

	pi.registerCommand("context-handoff", {
		description: "Ask the agent to summarize task/done/remaining and stop (auto-triggered at high context)",
		handler: async (args, ctx) => {
			const goal = args.trim();
			const text = goal
				? `${SUMMARY_REQUEST}\n\nFocus on: ${goal}`
				: SUMMARY_REQUEST;
			pi.sendUserMessage(text, { expandPromptTemplates: true });
		},
	});

	pi.on("turn_end", async (_event, ctx) => {
		if (autoTriggered) return;
		const usage = ctx.getContextUsage();
		if (!usage || usage.tokens == null || usage.percent == null) return;
		if (usage.percent < THRESHOLD * 100) return;

		autoTriggered = true;
		ctx.ui.notify(`Context at ${Math.round(usage.percent)}%. Asking the agent to summarize and stop...`, "info");
		pi.sendUserMessage(SUMMARY_REQUEST, { expandPromptTemplates: true });
	});
}
