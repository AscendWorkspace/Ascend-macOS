#!/usr/bin/env python3
"""Source wiring guards complement portable proposal/context unit tests.
These are not a macOS UI, Keychain, network or Rust integration test.
"""
from pathlib import Path

root = Path(__file__).resolve().parents[2]
service = (root / 'native/Sources/AIService.swift').read_text()
conversation = (root / 'native/Sources/AIConversation.swift').read_text()
transport = (root / 'native/Sources/AIRequestWire.swift').read_text()
context = (root / 'native/Sources/AIContext.swift').read_text()

# The raw model result must go through the portable production validator;
# only the normalized batch is given to the engine and to confirmation UI.
start = service.index('guard let rawBatch = parsed.batch')
end = service.index('pending = plan', start)
path = service[start:end]
assert path.index('AIContext.prepareProposal(rawBatch') < path.index('let batch = prepared.batch')
assert path.index('let batch = prepared.batch') < path.index('AIPendingPlan(id: UUID()')
assert 'batch: batch, archives: archives' in path
assert path.index('store.validateAIQuestPlan(plan)') < path.rindex('guard store.aiWorkspace == snapshotWorkspace else')
assert 'repairingDeletedPrerequisites' in context and 'scope?.validate(batch' in context
# Only confirmed creation receipts are attached to historical schedule evidence.
start = service.index('private func finishApply(')
end = service.index('func saveAPIKey(', start)
receipt = service[start:end]
assert 'AICommittedQuestSchedule.created(in: $0.batch, receipt: receipt)' in receipt
assert 'questEvent: .applied' in receipt and 'createdSchedules: schedules' in receipt
assert 'message.createdSchedules?.reduce' in conversation
# The deterministic read helpers run before remote routing, with context enabled.
assert 'if share, let state = store.state,' in service
assert service.index('AIContext.deterministicReadReply(prompt: clean') < service.index('let result = try await infer(')
assert 'let permissions: AIQuestPermissions? = share ? (sameFieldReference == nil ? .all : .update) : nil' in service
assert 'editReference: sameFieldReference' in path
assert 'editReference.plannerGuidance' in service
assert 'classifyRemotely(' not in service and 'let intent = route' in service
assert 'AIContext.plannerSnapshot' in service
assert 'questDetails: proposalDetails.map' in service
assert service.count('store.applyAIQuestPlan(plan)') == 1
assert 'func applyBatch(store: Store)' in service
assert 'Button("Allow changes") { ai.applyBatch(store: store) }' in (root / 'native/Sources/AIViews.swift').read_text()
assert 'minutes_per_session' in context and 'planned_minutes_total' in context
assert transport.count('Minutes per single session') == 2
# The former blocking parallel detail worker stage must not return.
assert 'expandOutline(' not in service and 'withThrowingTaskGroup' not in service
assert 'let prepared = initial' in path and 'parsed.outlineOnly' in path
assert 'aiValidateDetailPlan(rawBatch, quest: detailQuest)' in path
assert 'AIContext.compactTreeSnapshot' in service and 'AIContext.detailSnapshot' in service
assert 'let sharedPrefix: Int? = nil' in service
views = (root / 'native/Sources/AIViews.swift').read_text()
assert 'AIAgentActivityView(language: language, visible: visible)' in views and 'lastReasoningSummary' in views
# Activity follows the latest user turn and uses live provider events, not fake thoughts.
assert 'if index == latestUserIndex, !ai.activity.isEmpty' in views
assert 'ai.activityPhase.title(language: language)' in views
assert 'phase: .reasoning' in service and 'phase: .composingPlan' in service
assert 'DisclosureGroup(isExpanded: $diagnosticsExpanded)' in views
assert 'AIThinkingDots' not in views
assert 'ai.send(prompt, store: store, detailQuestID: quest.id)' in views
assert 'AIDetailQuestButton(quest: quest)' in (root / 'native/Sources/QuestTreeView.swift').read_text()
assert 'AIDetailQuestButton(quest: quest)' in (root / 'native/Sources/Screens.swift').read_text()
print('AI proposal, fast-tree, detail scope, activity and receipt source wiring guards passed (not a macOS runtime test)')

# Explicit deletion and inline editor values are checked locally before provider calls.
start = service.index('let inlineEdit = detailQuestID == nil && share')
local = service[start:service.index('if models.isEmpty {', start)]
assert 'AIContext.bulkDeletion(state: state)' in local and 'bulkDeleteAll: true' in local
assert 'AIQuestLocalEdit.resolve(clean, history: prior, reference: editReference, state: $0)' in local
assert local.index('inlineEdit.rawBatch(in: state)') < local.index('AIContext.validate(batch, state: state)') < local.index('store.validateAIQuestPlan(plan)')
assert 'store.validateAIQuestPlan(plan)' in local and 'store.aiWorkspace == workspace' in local
assert 'pending = plan' in local and 'store.applyAIQuestPlan(plan)' not in local
assert 'AIContext.validateBulkDeletion(plan.batch, state: state)' in service
assert 'delete_all: BulkDeletion' in conversation
assert 'view.verticalScroller?.controlSize = .mini' in (root / 'native/Sources/WorkspaceScrolling.swift').read_text()
assert 'WorkspaceScrollView(.vertical)' in views
print('Bulk deletion and chat scrollbar source wiring guards passed')
