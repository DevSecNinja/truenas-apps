# One-time migration of ./data/openclaw.json to the tracked agent and MCP
# configuration (README "Agent and MCP Configuration as Code"). Replaces only
# the managed paths with $include pointers into /opt/openclaw-config; every
# other key, such as bindings, gateway, channels, models and the agents'
# identities, stays as OpenClaw wrote it. Idempotent. Keep the paths in step
# with INCLUDES in check.mjs.
.tools.agentToAgent = {"$include": "/opt/openclaw-config/policy/agent-to-agent.json5"}
| .tools.sessions = {"$include": "/opt/openclaw-config/policy/sessions.json5"}
| .agents.ownership = "explicit"
| .agents.defaults.systemAgent = {"$include": "/opt/openclaw-config/policy/system-agent.json5"}
| .agents.entries.main.tools = {"$include": "/opt/openclaw-config/agents/main-tools.json5"}
| .agents.entries["home-assistant"].tools = {"$include": "/opt/openclaw-config/agents/home-assistant-tools.json5"}
| .agents.entries.karakeep.tools = {"$include": "/opt/openclaw-config/agents/karakeep-tools.json5"}
| .agents.entries.trek = {"$include": "/opt/openclaw-config/agents/trek.json5"}
| .mcp.servers = {"$include": "/opt/openclaw-config/mcp-servers.json5"}
