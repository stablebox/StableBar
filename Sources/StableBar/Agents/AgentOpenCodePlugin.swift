import Foundation

/// StableBar's plugin for OpenCode 1, which has no command hooks: it runs StableBar's hook for OpenCode's session,
/// prompt, tool and permission events, in Claude Code's names, and answers a permission request with the user's answer
/// on the bar, through OpenCode's own server, while OpenCode asks in its terminal too.
enum AgentOpenCodePlugin {
    static func source(command: String) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let literal = String(decoding: try! encoder.encode(command), as: UTF8.self)
        return #"""
        // Added by StableBar: reports OpenCode's sessions to the Agents widget on the bar, and asks there before a tool
        // runs. Disconnect OpenCode in StableBar's Settings › Labs › Coding agents to remove it.
        import { spawn } from "node:child_process";

        const command = \#(literal);

        // Runs StableBar's hook with `event` on its input, and resolves to what it prints.
        function hook(event, started) {
          return new Promise((resolve) => {
            // exec, so killing the child stops the hook itself.
            const child = spawn("/bin/sh", ["-c", `exec ${command}`], { stdio: ["pipe", "pipe", "ignore"] });
            let output = "";
            child.stdout.on("data", (chunk) => { output += chunk; });
            child.on("close", () => resolve(output));
            child.on("error", () => resolve(""));
            child.stdin.on("error", () => {});
            child.stdin.end(JSON.stringify(event));
            started?.(child);
          });
        }

        export const StableBar = async ({ client, serverUrl }) => {
          const folders = new Map();
          // A subagent's session reports as its parent's.
          const parents = new Map();
          // The hooks waiting for the user's answer, by permission.
          const waiting = new Map();
          const owner = (id) => parents.get(id) ?? id;
          // Each report waits for the one before, so StableBar gets them in OpenCode's order. A permission request
          // waits for the user, so the reports after it don't wait for it.
          let queue = Promise.resolve();
          const report = (id, fields, started) => {
            const event = { session_id: owner(id), cwd: folders.get(owner(id)) ?? process.cwd(), ...fields };
            const sent = queue.then(() => hook(event, started));
            if (!started) queue = sent;
            return sent;
          };
          const post = (path, body) => {
            const send = client?._client?.getConfig?.()?.fetch ?? fetch;
            return send(new Request(new URL(path, serverUrl), {
              method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body),
            }));
          };
          // Runs the hook for a request OpenCode waits on, and gives `reply` the decision it prints.
          const ask = (id, sessionID, fields, reply) => {
            report(sessionID, { hook_event_name: "PermissionRequest", ...fields }, (child) => waiting.set(id, child))
              .then((output) => {
                waiting.delete(id);
                const decision = output ? JSON.parse(output).hookSpecificOutput?.decision : undefined;
                if (decision) return reply(decision);
              })
              .catch(() => {});
          };
          return {
            event: async ({ event }) => {
              const p = event.properties ?? {};
              switch (event.type) {
                case "session.created":
                  if (p.info.parentID) {
                    parents.set(p.info.id, p.info.parentID);
                    report(p.info.id, { hook_event_name: "SubagentStart" });
                  } else {
                    folders.set(p.info.id, p.info.directory);
                    report(p.info.id, { hook_event_name: "SessionStart" });
                  }
                  break;
                case "session.updated":
                  if (!p.info.parentID) folders.set(p.info.id, p.info.directory);
                  break;
                case "session.idle":
                  report(p.sessionID, { hook_event_name: parents.has(p.sessionID) ? "SubagentStop" : "Stop" });
                  break;
                case "session.error":
                  if (p.sessionID && !parents.has(p.sessionID) && p.error?.name !== "MessageAbortedError") {
                    report(p.sessionID, { hook_event_name: "StopFailure", error: p.error?.data?.message ?? p.error?.name });
                  }
                  break;
                case "session.deleted":
                  if (!parents.delete(p.info.id)) report(p.info.id, { hook_event_name: "SessionEnd" });
                  break;
                case "permission.asked": {
                  const input = p.permission === "bash"
                    ? { command: (p.patterns ?? []).join("\n") }
                    : { patterns: p.patterns ?? [], ...(p.metadata ?? {}) };
                  // OpenCode's patterns for "Allow always", as Claude Code suggests its rules.
                  const always = (p.always ?? []).map((pattern) => ({ toolName: p.permission, ruleContent: pattern }));
                  const suggestions = always.length ? [{ type: "addRules", rules: always, behavior: "allow" }] : [];
                  ask(p.id, p.sessionID, { tool_name: p.permission, tool_input: input, permission_suggestions: suggestions },
                      (decision) => post(`/permission/${p.id}/reply`, decision.behavior === "allow"
                        ? { reply: decision.updatedPermissions ? "always" : "once" }
                        : { reply: "reject", message: decision.message }));
                  break;
                }
                case "question.asked": {
                  // As Claude Code's AskUserQuestion, whose answers StableBar gives by question, those of a question
                  // with several joined with commas.
                  const questions = (p.questions ?? []).map((q) => ({
                    question: q.question, header: q.header, multiSelect: q.multiple ?? false,
                    options: (q.options ?? []).map((option) => ({ label: option.label, description: option.description })),
                  }));
                  ask(p.id, p.sessionID, { tool_name: "AskUserQuestion", tool_input: { questions } }, (decision) => {
                    const answers = decision.updatedInput?.answers;
                    if (answers) {
                      return post(`/question/${p.id}/reply`,
                                  { answers: questions.map((q) => {
                                    const answer = answers[q.question] ?? "";
                                    return (q.multiSelect ? answer.split(", ") : [answer]).filter(Boolean);
                                  }) });
                    }
                  });
                  break;
                }
                case "question.replied":
                case "question.rejected":
                case "permission.replied":
                  waiting.get(p.requestID ?? p.permissionID)?.kill();
                  break;
              }
            },
            "chat.message": async (input, output) => {
              if (parents.has(input.sessionID)) return;
              const prompt = (output.parts ?? []).filter((part) => part.type === "text").map((part) => part.text).join("\n");
              report(input.sessionID, { hook_event_name: "UserPromptSubmit", prompt });
            },
            "tool.execute.after": async (input) => {
              report(input.sessionID, { hook_event_name: "PostToolUse", tool_name: input.tool, tool_input: input.args ?? {} });
            },
          };
        };

        """#
    }
}
