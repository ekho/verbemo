"""Cross-check the documented workspace contract against both native registries."""
import json
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[2]
MAC = ROOT / "Sources/verbemo/MCP"
WIN = ROOT / "windows/src/Verbemo.App/MCP"
CATALOG = ROOT / "docs/mcp-workspace.md"
MAC_ONLY = set("""
start_calendar_recording list_calendars search_calendar_events suggest_user_emails set_meeting_event
get_ktalk_status request_ktalk_setup preview_merge merge_recordings preview_cleanup
apply_cleanup get_cleanup_report list_processing_operations cancel_job
""".split())


def registry(mac):
    actions = (MAC / "MCPActions.swift" if mac else WIN / "McpActions.cs").read_text()
    workspace = (MAC / "MCPWorkspace.swift" if mac else WIN / "McpWorkspace.cs").read_text()
    scopes = dict(re.findall(r'^        "(\w+)": "(\w+)"' if mac else
                             r'^        \["(\w+)"\] = "(\w+)"', workspace, re.M))
    pattern = (r'Command\(name: "(\w+)", description: .*?, required: (\[.*?\]), optional: (\[.*?\])\)'
               if mac else r'\["(\w+)"\] = new\(".*?", (\[.*?\]), (\[.*?\])(?:, false)?\)')
    commands = {key: (json.loads(req), json.loads(opt)) for key, req, opt in re.findall(pattern, actions)}
    for key in ["get_capabilities", "get_app_status", "get_recording_status", "list_jobs", "get_job"]:
        scopes[key] = "base"
    scopes["test_webhook_draft"] = "allow_event_changes"
    return {key: (scope, *commands[key]) for key, scope in scopes.items()}


def table():
    rows = ["| Tool | Access | Required | Optional | OS |", "|---|---|---|---|---|"]
    for key, (scope, req, opt) in sorted(registry(True).items()):
        system = "macOS" if key in MAC_ONLY else "both"
        rows.append(f"| `{key}` | {scope} | {', '.join(req)} | {', '.join(opt)} | {system} |")
    return "\n".join(rows)


class WorkspaceContract(unittest.TestCase):
    def test_platforms(self):
        mac, win = registry(True), registry(False)
        self.assertEqual(mac.keys() - win.keys(), MAC_ONLY)
        self.assertEqual({k: v for k, v in mac.items() if k not in MAC_ONLY}, win)
        self.assertIn(table(), CATALOG.read_text())
        for entries, view in [(win, WIN / "McpSettingsView.cs"), (mac, MAC.parent / "UI/MCPSettingsView.swift")]:
            for scope, _, _ in entries.values():
                if scope not in {"base", "allow_event_changes"}:
                    self.assertIn(f'("{scope}",', view.read_text())
