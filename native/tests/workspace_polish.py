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

# The custom menu bar panel uses the same particle track as the dashboard.
assert 'NSStatusBar.system.statusItem(withLength:' in app
assert 'class TrayPanel: NSPanel' in app and 'NSPopover()' not in app
assert 'systemSymbolName: "chevron.up"' not in app
assert 'TrayStatusSelection' not in app and 'statusSelection' not in app
status_update = app.split('private func updateStatusButton()', 1)[1].split('private var allowsMotion', 1)[0]
assert 'let selected = isExpanded || panel.isVisible' in status_update
assert 'compactStatusWidth: CGFloat = 84' in app
assert 'max(Self.compactStatusWidth, 36 + CGFloat(clockTitle.count) * 8)' in status_update and 'item.length = width' in status_update
assert 'button.image = compactIcon' in status_update and 'button.image = nil' not in status_update
assert 'button.imagePosition = .imageLeading' in status_update and 'button.title = clockTitle' in status_update
assert 'if !self.isExpanded && !self.panel.isVisible { self.updateStatusButton() }' not in app
assert 'self.phaseTitle = phase\n        self.updateStatusButton()' in app
opening = app.split('private func showPanel(', 1)[1].split('private func closePanel(', 1)[0]
assert opening.index('updateStatusButton()') < opening.index('let anchor = window.convertToScreen')
assert 'withAnimation(animation, completionCriteria: .logicallyComplete)' in app and 'transitionID == closingID' in app
assert 'transitionID == openingID' in app and 'allowsMotion' in app
assert 'struct TrayReveal: AnimatableModifier' in app
assert '.scaleEffect(x: 0.10 + 0.90 * width, y: 0.025 + 0.975 * height,' in app
assert 'anchor: UnitPoint(x: anchorX, y: 0)' in app
assert 'TrayReveal(progress: presentation.reveal, anchorX: presentation.anchorX)' in app
assert 'sendAction(on: [.leftMouseDown, .rightMouseUp])' in app
assert app.count('statusButtonContains(event, at: point)') == 2
assert 'menuBarStatusHit(point, button: rect, screenTop:' in app
assert 'clickRouting.acceptStatusAction(at: event.timestamp)' in app
assert 'clickRouting.acceptOutsideDismissal(at: event.timestamp)' in app
assert app.count('self.dismissForOutsideClick(event)') == 2
assert 'menuBarClock(snapshot?.active, seconds: seconds)' in app and 'private var clockTitle = "00:00"' in app
assert 'runningMenuBarClock' not in app
assert 'host.sizingOptions = []' in app and 'panel.setContentSize(Self.panelSize)' in app
assert 'let size = Self.panelSize' in app and 'guard clock != self.clockTitle || phase != self.phaseTitle' in app
assert 'withAnimation(.easeInOut(duration: 0.43))' in app and 'let duration = 0.37' in app
assert '.frame(width: 268, height: 40, alignment: .center)' in app
assert '.frame(width: 268, height: 126, alignment: .center)' in app
assert 'Text(verbatim: menuBarDuration(planned))' in app
assert '.frame(width: 34, alignment: .leading)' in app and '.frame(width: 34, alignment: .trailing)' in app
assert 'HStack(spacing: 6) {\n        // Reserve both clock slots' in app
assert 'TrayOrb(state: phase' in app and 'OrbParticle.cloud[index].project(projection)' in app
assert 'SessionParticleTrack(sessionID: active?.id, progress: progress,' in app
assert 'SessionParticleTrack(sessionID: active?.id, progress: progress,' in hero
assert 'cue: store.motionCue' in app and 'isCounting: phase == .running && !store.engineUnavailable, animate: animate' in app
assert 'showContextMenu(button)' in app
tray = app.split('private struct TraySession:', 1)[1].split('private struct TrayOrb:', 1)[0]
assert 'ProgressView(value:' not in tray and 'Open ASCEND' not in tray and 'ellipsis' not in tray
# Press feedback must not change the controls' geometry or use the system
# borderless button style. Keep play/pause in the same centered slot.
controls, press_style = tray.split('private struct TrayControlButtonStyle:', 1)
assert '.buttonStyle(.borderless)' not in controls
assert controls.count('.buttonStyle(TrayControlButtonStyle())') == 3
assert '.frame(width: 48, height: 40, alignment: .center)' in controls
assert '.contentTransition(.identity)' in controls and '.animation(nil, value: active.running)' in controls
assert '.opacity(isEnabled ? (configuration.isPressed ? 0.65 : 1) : 0.4)' in press_style
assert '.animation(nil, value: configuration.isPressed)' in press_style
assert not any(modifier in press_style for modifier in ['.offset(', '.scaleEffect(', '.padding(', '.position(', '.frame('])
assert 'ASCEND_LIVE_ACTIVITIES' not in app and 'SessionLiveActivityController' not in app
assert not (root.parent / 'LiveActivity/SessionLiveActivityWidget.swift').exists()
assert 'ASCENDLiveActivity.appex' in (root.parents[1]/'scripts/build-app.sh').read_text()
print('Custom menu bar panel source wiring passed (not a macOS runtime test)')
