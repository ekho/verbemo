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


def action_parameters(actions, mac):
    fields = json.loads(re.search(r'\b[Ff]ields = (\[.*?\])', actions)[1])
    if mac:
        actions = actions.replace('["enabled"] + fields.dropFirst(3)', json.dumps(["enabled", *fields[3:]]))
        actions = actions.replace('optional: fields)', 'optional: ' + json.dumps(fields) + ')')
        pattern = r'Command\(name: "(\w+)", description: .*?, required: (\[.*?\]), optional: (\[.*?\])\)'
    else:
        actions = actions.replace('Fields[2..])', json.dumps(fields[2:]) + ')').replace(', Fields)', ', ' + json.dumps(fields) + ')')
        pattern = r'\["(\w+)"\] = new\(".*?",\s*(\[.*?\]), (\[.*?\])(?:, (?:true|false))?\)'
    commands = {key: (json.loads(req), json.loads(opt)) for key, req, opt in re.findall(pattern, actions)}
    count = actions.count('Command(name: "') if mac else actions.count('"] = new("')
    if len(commands) != count:
        raise ValueError(f"Parsed {len(commands)} of {count} actions")
    return commands


def registry(mac):
    actions = (MAC / "MCPActions.swift" if mac else WIN / "McpActions.cs").read_text()
    workspace = (MAC / "MCPWorkspace.swift" if mac else WIN / "McpWorkspace.cs").read_text()
    scopes = dict(re.findall(r'^        "(\w+)": "(\w+)"' if mac else
                             r'^        \["(\w+)"\] = "(\w+)"', workspace, re.M))
    commands = action_parameters(actions, mac)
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
    def test_action_parameters(self):
        mac = action_parameters((MAC / "MCPActions.swift").read_text(), True)
        win = action_parameters((WIN / "McpActions.cs").read_text(), False)
        self.assertEqual({k: v for k, v in mac.items() if k not in MAC_ONLY}, win)

    def test_platforms(self):
        mac, win = registry(True), registry(False)
        self.assertEqual(mac.keys() - win.keys(), MAC_ONLY)
        self.assertEqual({k: v for k, v in mac.items() if k not in MAC_ONLY}, win)
        self.assertIn(table(), CATALOG.read_text())
        for entries, view in [(win, WIN / "McpSettingsView.cs"), (mac, MAC.parent / "UI/MCPSettingsView.swift")]:
            for scope, _, _ in entries.values():
                if scope not in {"base", "allow_event_changes"}:
                    self.assertIn(f'("{scope}",', view.read_text())

COVERAGE = CATALOG.parent / "audits/2026-12-19-ui-mcp/coverage.md"


def routes(mac):
    schema = (MAC.parent / "Settings/SettingsSchema.swift" if mac else
              WIN.parent.parent / "Verbemo.Core/Configuration/SettingsSchema.cs").read_text()
    if mac:
        keys = [".".join(json.loads(path)) for path in re.findall(r'^\s*Entry\((\[[^\]\n]+\])\s*,', schema, re.M)]
        assert len(keys) + 1 == len(re.findall(r'^\s*Entry\(', schema, re.M))
        assert "Entry(Config.Key.ktalkLaunch.path," in schema
        keys.append(re.search(r'case ktalkLaunch = "(.*?)"', (MAC.parent / "Settings/ConfigKeys.swift").read_text())[1])
    else:
        keys = re.findall(r'^\s*new\("([a-z0-9._]+)",', schema, re.M)
    prefs = (MAC / "MCPPreferences.swift" if mac else WIN / "McpPreferences.cs").read_text()
    editable = set(re.findall(r'"([^"]+)"', prefs.split("= [", 1)[1].split("]", 1)[0]))
    result = {}
    for key in keys:
        result[key] = "update_settings" if key in editable else "request_setting_edit"
        if key.endswith("api_key_path"):
            result[key] = "set_provider_secret / request_setting_edit"
        elif key == "event_actions":
            result[key] = "create_event_action / update_event_action / delete_event_action"
        elif key == "event_action_timeout_seconds":
            result[key] = "update_event_settings"
    return result


def coverage():
    mac, win = routes(True), routes(False)
    rows = ["| Параметр | macOS | Windows |", "|---|---|---|"]
    for key in sorted(mac.keys() | win.keys()):
        rows.append(f"| `{key}` | {mac.get(key, '—')} | {win.get(key, '—')} |")
    return "\n".join(rows)


class SettingsAndNavigation(unittest.TestCase):
    def test_settings(self):
        self.assertIn(coverage(), COVERAGE.read_text())

    def test_pages(self):
        swift = (MAC.parent / "UI/ApplicationNavigationState.swift").read_text()
        csharp = (WIN.parent / "ApplicationNavigationState.cs").read_text()
        common = set("allMeetings processing attention general recording eventActions transcription summary storage mcp about".split())
        self.assertEqual(set(swift.split("enum Destination:", 1)[1].split("case ", 1)[1].splitlines()[0].split(", ")),
                         common | {"ktalk", "calendar"})
        pages = csharp.split("enum ApplicationDestination", 1)[1].split("{", 1)[1].split("}", 1)[0].strip()
        self.assertEqual({name[0].lower() + name[1:] for name in pages.split(", ")}, common | {"live"})
