#!/usr/bin/env python3
"""Source-level guards for the panel/service lifetime boundary.

These complement Swift tests but do not simulate macOS window rendering or
network traffic. A hidden panel must not cancel or re-open the app-owned chat.
"""
from pathlib import Path
import re

root = Path(__file__).resolve().parents[2]
views = (root / "native/Sources/AIViews.swift").read_text()
app = (root / "native/Sources/ASCENDApp.swift").read_text()
service = (root / "native/Sources/AIService.swift").read_text()

assert "@StateObject private var ai = AIService()" in app
assert "@EnvironmentObject private var ai: AIService" in views
# The only cancellation from the chat view is the explicit composer button.
assert views.count("ai.cancelRequest()") == 1
assert re.search(r"private func performComposerAction\(\)\s*\{\s*if ai\.working \{ ai\.cancelRequest\(\) \}", views)
assert "} else { voice.stop(); voice.clearError(); choosingModel = false }" in views
assert re.search(r"\.onDisappear \{\s*(?://[^\n]*\n\s*)*chatScroll\.hide\(\)\s*voice\.stop\(\)\s*\}", views)
# The service persists results; visibility is not an output of a request.
assert "request = Task {" in service and "private var request: Task<Void, Never>?" in service
assert re.search(r"private func add\([^\n]*\)\s*\{[\s\S]*?saveConversation\(\)[\s\S]*?responseRevision \+= 1", service)
assert "orbPanelVisible" not in service and "showAIPanel" not in service
# The two explicit user actions remain the only entry points to panel opening.
for function in ("showOrbPanel", "showAIPanel"):
    assert re.search(r"private func " + function + r"\([^\n]*\) \{[\s\S]*?orbPanelVisible = true\s*\}", app)
assert app.count("orbPanelVisible = true") == 2
# A fresh launch replaces the old native surface; mode is immutable per launch.
assert 'OrbPanelLaunch(windowPoint: point, isAI: false)' in app
assert 'OrbPanelLaunch(windowPoint: point, isAI: true)' in app
assert 'private var isAI: Bool { launch.isAI }' in app
assert re.search(r'\.id\(launch.id\)\s*\.transition\(\.identity\)', app)
assert 'orbAI' not in app
assert '.onAppear { presented = visible }' in app
assert '.onChange(of: visible) { shown in\n      presented = shown' in app
editor = (root / "native/Sources/AINativePromptEditor.swift").read_text()
assert 'coordinator.detached = true' in editor
assert editor.count('!self.detached') == 2
# Closing a panel must not weaken explicit cancellation or profile isolation.
assert "func cancelRequest() { stopRequest(" in service
assert "func prepareToTerminate() async {\n    cancelRequest()" in service
assert re.search(r"private func restoreConversation\([\s\S]*?requestID = UUID\(\)\s*watchdog\?\.cancel\(\); watchdog = nil\s*request\?\.cancel\(\); request = nil", service)
assert "guard requestID == id, store?.aiWorkspace?.scope == workspace.scope" in service
print("AI panel lifecycle source guards passed (not a macOS UI runtime test)")
