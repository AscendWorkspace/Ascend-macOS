#!/usr/bin/env python3
from pathlib import Path
import re
root = Path(__file__).resolve().parents[2] / 'native/Sources'
scroll = (root / 'WorkspaceScrolling.swift').read_text()
assert 'view.scrollerStyle = .overlay' in scroll
assert 'view.autohidesScrollers = true' in scroll
assert 'view.verticalScroller?.controlSize = .mini' in scroll
assert 'view.horizontalScroller?.controlSize = .mini' in scroll
assert 'scrollEdgeEffectHidden(true, for: .all)' in scroll
assert 'NSWindow.didUpdateNotification' in scroll
assert 'NSScroller.preferredScrollerStyleDidChangeNotification' in scroll
assert 'override func viewWillDraw()' in scroll
assert scroll.index('applyScrollerStyle(to: view)') < scroll.index('guard scroll !== view')
for tree in ['SkillTreeView.swift', 'QuestTreeView.swift']:
    assert 'PageFrame(showsIndicators: false)' in (root / tree).read_text()
forms = (root / 'Forms.swift').read_text()
dialog = (root / 'WorkspaceForm.swift').read_text()
assert 'WorkspaceDialogBody(maxHeight: height)' in forms
assert 'WorkspaceDialogBody(maxHeight: bodyLimit' in dialog
assert '.padding(.horizontal, 22).padding(.vertical, 16)' in dialog
assert 'WorkspaceDialogSizing.height(measured: measuredHeight' in dialog
for path in root.glob('*.swift'):
    if path.name == 'WorkspaceScrolling.swift': continue
    assert not re.search(r'\bScrollView\s*[({]', path.read_text()), path.name
assert 'WorkspaceScrollView(.vertical, showsIndicators: false)' in (root/'Screens.swift').read_text()
assert 'decoration.attach(to: scroll)' in (root/'AINativePromptEditor.swift').read_text()
assert 'WorkspaceMultilineEditor(' in (root/'Forms.swift').read_text()
assert 'CFBundleShortVersionString' not in (root/'SettingsView.swift').read_text()
sidebar = (root/'SidebarIsland.swift').read_text()
assert 'versionGesture.press(at:' in sidebar and 'ASCENDProductVersion' in sidebar
assert '2_500_000_000' in sidebar and 'versionVisible = false' in sidebar
assert 'Answer directly, concisely and neutrally' in (root/'AIService.swift').read_text()
assert 'DashboardTopSizing.orbDiameter(compact: compact)' in (root/'SessionHeroView.swift').read_text()
print('Workspace polish source wiring passed (not a macOS runtime test)')

# The dashboard contributes only an anchor; the same renderer serves other pages.
app = (root/'ASCENDApp.swift').read_text()
orb = (root/'WorkspaceOrb.swift').read_text()
hero = (root/'SessionHeroView.swift').read_text()
views = (root/'AIViews.swift').read_text()
editor = (root/'AINativePromptEditor.swift').read_text()
assert 'DashboardOrbSlot()' in hero and 'FocusOrb(' not in hero
assert sum(p.read_text().count('FocusOrb(dynamics:') for p in root.glob('*.swift')) == 1
assert 'TrayOrb(state: phase' in app and 'OrbParticle.cloud[index].project(projection)' in app
assert 'if page == .dashboard || (page != .settings && floatingOrb)' in app
assert 'onSnap: dashboard ? onSnap : nil' in orb
assert '.animation(animated ? .easeInOut(duration: 0.42) : nil, value: dashboard)' in orb
assert app.count('@AppStorage("ai.floatingOrb.v1")') == 1
assert views.count('@AppStorage("ai.floatingOrb.v1")') == 1
assert 'Toggle(isOn: $floatingOrb)' in views
assert 'placeholder: L("Ask ASCEND")' in views and 'placeholder: L("Ask ASCEND…")' not in views
assert 'scroll.hasVerticalScroller = false' in editor and 'hasVerticalScroller = geometry.scrolls' in editor
assert 'verticalScroller?.controlSize = .mini' in editor
assert 'cornerRadius: 18, style: .continuous' in views
print('Floating orb and composer source wiring passed (not a macOS runtime test)')

# Compact launcher keeps the particles and click interaction, not the dashboard effects.
focus = (root/'FocusOrb.swift').read_text()
assert 'strokeBorder' not in orb
assert 'if !compactLauncher, animate, timer != nil, !dragTension.broken, !interactionBlocked {' in focus
mode_change = focus.split('var compactLauncher = false {', 1)[1].split('var interactionBlocked', 1)[0]
for expected in ['lightning = OrbLightning()', 'boltLayers?.clear()', 'lightningTarget?.surface?.clear(from: self)', 'renderFrame(elapsed: 0)']:
    assert expected in mode_change, expected
assert 'dynamics?.step(toward: state, elapsed: elapsed)' in focus
print('Compact launcher visual isolation source wiring passed (not a macOS runtime test)')
