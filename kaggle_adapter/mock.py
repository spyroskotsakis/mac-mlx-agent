"""Scripted MCP responses for tests and explicit mock mode.

Never used silently: mock mode is opt-in (config transport.mock / env
KAGGLE_MOCK=1) and reported as such in /kaggle/status. The scripts below mirror
the documented Kaggle MCP shapes (brief §7) so the session/transport logic is
verifiable without live credentials.
"""
from __future__ import annotations

import json


class ScriptedMcp:
    """A stand-in McpClient whose tool answers come from a script.

    script: dict mapping tool name -> list of responses (consumed in order;
    the last response repeats) or a single response dict.
    """

    def __init__(self, script: dict, fail_tools: dict | None = None):
        self.script = {k: (v if isinstance(v, list) else [v]) for k, v in script.items()}
        self.fail_tools = fail_tools or {}
        self.calls: list[tuple[str, dict]] = []
        self._pos: dict[str, int] = {}

    def call_tool(self, name: str, arguments: dict) -> dict:
        self.calls.append((name, arguments))
        if name in self.fail_tools:
            raise self.fail_tools[name]
        responses = self.script.get(name)
        if not responses:
            raise AssertionError(f"ScriptedMcp: no script for tool {name!r}")
        i = self._pos.get(name, 0)
        self._pos[name] = min(i + 1, len(responses) - 1)
        return responses[i]

    # operation surface used by SessionManager
    def create_notebook_session(self, slug, machine_shape="T4x2", docker_image=None):
        return self.call_tool("create_notebook_session",
                              {"slug": slug, "machine_shape": machine_shape})

    def get_notebook_session_status(self, user_name, kernel_slug):
        return self.call_tool("get_notebook_session_status",
                              {"user_name": user_name, "kernel_slug": kernel_slug})

    def cancel_notebook_session(self, kernel_session_id):
        return self.call_tool("cancel_notebook_session",
                              {"kernel_session_id": kernel_session_id})

    def get_notebook_info(self, user_name, kernel_slug):
        return self.call_tool("get_notebook_info",
                              {"user_name": user_name, "kernel_slug": kernel_slug})

    def save_notebook(self, slug, text, machine_shape="T4x2"):
        return self.call_tool("save_notebook", {"slug": slug, "text": text})

    def list_notebook_session_output(self, kernel_session_id):
        return self.call_tool("list_notebook_session_output",
                              {"kernel_session_id": kernel_session_id})

    def download_notebook_output_zip(self, kernel_session_id):
        return self.call_tool("download_notebook_output_zip",
                              {"kernel_session_id": kernel_session_id})


def happy_session_script(session_id: int = 123456) -> dict:
    """create -> QUEUED -> RUNNING -> cancel, per the documented shapes."""
    return {
        "save_notebook": {"slug": "tester/mlserver-inference", "is_private": True},
        "create_notebook_session": {
            "operation": {"name": f"operations/create-{session_id}", "done": False},
            "kernel_session_id": session_id,
        },
        "get_notebook_session_status": [
            {"state": "QUEUED"},
            {"state": "RUNNING", "gpu_count": 2, "kernel_session_id": session_id},
        ],
        "cancel_notebook_session": {"state": "CANCEL_ACKNOWLEDGED"},
        "get_notebook_info": {"machine_shape": "T4x2", "is_private": True,
                              "enable_internet": True},
    }
