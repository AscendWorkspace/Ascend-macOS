import SwiftUI
import AppKit

struct AISettingsSection: View {
  @EnvironmentObject private var ai: AIService
  @State private var key = ""
  @State private var confirmSignOut = false
  @AppStorage("ai.floatingOrb.v1") private var floatingOrb = true
  var body: some View {
    SettingsGroup(title: "Artificial intelligence") {
      WorkspaceRow(title: "Provider", symbol: "sparkles") {
        WorkspacePicker(title: "Provider", selection: Binding(get: { ai.provider }, set: { ai.selectProvider($0) }),
          choices: AIService.Provider.allCases.map { WorkspaceChoice($0, Text(verbatim: L($0.rawValue))) })
      }.disabled(ai.connecting || ai.working || ai.applying)
      RowDivider()
      if ai.provider == .chatGPT {
        HStack {
          VStack(alignment: .leading, spacing: 4) {
            Text("ChatGPT")
            Text(verbatim: ai.connected ? (ai.credentials.flatMap { $0.email.isEmpty ? nil : $0.email } ?? L("Connected")) : L("Not connected"))
              .font(.caption).foregroundStyle(.secondary)
          }
          Spacer()
          if ai.connecting { ProgressView().controlSize(.small); Button("Cancel") { ai.cancelConnection() }.pointingHandCursor() }
          else if ai.connected {
            Button("Sign out", role: .destructive) { confirmSignOut = true }
              .buttonStyle(.borderedProminent).tint(.red).pointingHandCursor().disabled(ai.working || ai.applying)
          } else {
            Button(L(ai.credentials == nil ? "Continue with ChatGPT" : (ai.credentials?.accessToken.isEmpty == false ? "Enable ChatGPT plan usage" : "Reconnect ChatGPT"))) { ai.signIn() }.pointingHandCursor().disabled(ai.working || ai.applying)
            if ai.credentials != nil {
              Button("Use another account") { ai.signIn(switchAccount: true) }.pointingHandCursor().disabled(ai.working || ai.applying)
            }
          }
        }
        Link("Manage ChatGPT usage", destination: URL(string: "https://chatgpt.com/#settings/Usage")!)
          .font(.caption).pointingHandCursor()
      } else {
        HStack {
          SecureField("OpenAI API key", text: $key).textFieldStyle(.roundedBorder)
          Button("Save") { ai.saveAPIKey(key); key = "" }.pointingHandCursor()
            .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || ai.connecting || ai.working || ai.applying)
          if ai.hasKey { Button("Remove", role: .destructive) { ai.removeAPIKey() }.pointingHandCursor().disabled(ai.connecting || ai.working || ai.applying) }
        }
        Text(verbatim: L(ai.hasKey ? "Key saved in Keychain" : "API requests are billed separately."))
          .font(.caption).foregroundStyle(.secondary)
        if ai.connecting { ProgressView().controlSize(.small) }
      }
      Toggle(isOn: $floatingOrb) {
        SettingsLabel("Show AI orb on other pages", symbol: "circle.dotted")
      }
      RowDivider()
      Toggle(isOn: $ai.fastLargeTrees) {
        SettingsLabel("Fast large trees", symbol: "point.3.connected.trianglepath.dotted")
      }.disabled(ai.working || ai.applying)
      Text("Create the full dependency tree first. Generate study details on demand for each quest.").font(.caption).foregroundStyle(.secondary)
      if let error = ai.error { Text(verbatim: error).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }

    }
    .disabled(ai.loadingCredentials)
    .alert("Sign out of ChatGPT?", isPresented: $confirmSignOut) {
      Button("Cancel", role: .cancel) {}
      Button("Sign out", role: .destructive) { ai.signOut() }
    } message: {
      Text("This removes the local ChatGPT conversation and disconnects your account.")
    }
  }
}

struct AIPromptPanel: View {
  @EnvironmentObject private var ai: AIService
  @EnvironmentObject private var store: Store
  @State private var focused = false
  @Environment(\.accessibilityReduceMotion) private var systemReducedMotion
  @AppStorage("motionEffects") private var motionPreference = MotionPreference.system
  private var reduceMotion: Bool { !motionPreference.allowsAnimation(systemReduced: systemReducedMotion) }
  @Environment(\.colorScheme) private var scheme
  @Environment(\.locale) private var locale
  @State private var chatScroll = AIChatScrollController()
  @StateObject private var voice = AIVoiceInput()
  @State private var choosingModel = false
  let visible: Bool
  let onSettings: () -> Void
  var body: some View {
    let messages = ai.messages
    let latestUserIndex = messages.lastIndex(where: { $0.role == "user" })
    let language = AppLanguage.resolved(String(locale.identifier.prefix(2)))
    VStack(alignment: .leading, spacing: 12) {
      if ai.conversationLoadFailed {
        Text("Cannot restore AI conversation or operation status.").foregroundStyle(.secondary)
        Button("Retry") { ai.retryConversation() }.pointingHandCursor()
        Spacer(minLength: 0)
      } else if !ai.connected {
        Spacer(minLength: 0)
        Text("Connect AI in Settings first.").foregroundStyle(.secondary)
        Button("Open AI settings", action: onSettings).pointingHandCursor()
        Spacer(minLength: 0)
      } else {
        GeometryReader { viewport in
          ScrollViewReader { proxy in
            WorkspaceScrollView(.vertical) {
              LazyVStack(alignment: .leading, spacing: 18) {
                if !ai.messages.isEmpty {
                  ForEach(messages.indices, id: \.self) { index in
                    if !(ai.hasProposal && index == messages.count - 1 && messages[index].questEvent == .proposed) {
                      AIChatMessageRow(message: messages[index], width: max(1, viewport.size.width - 12),
                        revealStarted: ai.answerReveal?.index == index ? ai.answerReveal?.started : nil, language: language).equatable()
                    }
                    if index == latestUserIndex, !ai.activity.isEmpty {
                      AIAgentActivityView(language: language, visible: visible)
                        .id(ai.activityStarted)
                    }
                  }
                } else {
                  Text("Ask about your plan, skills or next steps.").foregroundStyle(.secondary)
                }
                if latestUserIndex == nil, !ai.activity.isEmpty {
                  AIAgentActivityView(language: language, visible: visible)
                    .id(ai.activityStarted)
                }
                if let batch = ai.batch {
                  planCard {
                    planHeading(created: batch.creates.count, updated: batch.updates.count,
                                deleted: batch.deletes.count - ai.batchArchives.count, retained: ai.batchArchives.count)
                    if batch.creates.contains(where: { $0.outcome.isEmpty || $0.steps.isEmpty }) {
                      Text("Some new quests have deferred details. Generate them in quest cards after confirming this plan.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    if !batch.creates.isEmpty {
                      planSection("New quests", symbol: "plus.circle")
                      if ai.pending?.compactOutline == true {
                        ForEach(Array(batch.creates.enumerated()), id: \.offset) { index, quest in
                          outlineQuestPreview(quest, index: index + 1, dependencies: quest.dependencies.map { ai.batchReferenceTitle($0) })
                        }
                      } else {
                        ForEach(batch.creates, id: \.ref) { quest in
                          questPreview(quest, dependencies: quest.dependencies.map { ai.batchReferenceTitle($0) })
                        }
                      }
                    }
                    if !batch.updates.isEmpty {
                      planSection("Quest changes", symbol: "pencil")
                      ForEach(batch.updates, id: \.id) { edit in
                        VStack(alignment: .leading, spacing: 7) {
                          Text(verbatim: ai.batchReferenceTitle(edit.id)).font(.system(size: 14, weight: .semibold))
                          ForEach(Array(edit.changes.enumerated()), id: \.offset) { _, change in
                            Text(verbatim: change)
                          }
                          if let skill = edit.skill_id { Text(verbatim: L("Skill") + ": " + ai.batchReferenceTitle("skill:" + skill)) }
                          if let steps = edit.steps { previewList("Steps", items: steps) }
                          if let indices = edit.completed_step_indices { previewCompletion(indices) }
                          if let deps = edit.dependencies {
                            if let old = store.state?.quests.first(where: { $0.id == edit.id })?.dependencies {
                              previewList("Previous prerequisites", items: old.map { ai.batchReferenceTitle($0) })
                            }
                            previewList("Prerequisites after changes", items: deps.map { ai.batchReferenceTitle($0) })
                          }
                        }.modifier(AIPlanItemStyle())
                      }
                    }
                    if batch.deletes.count > ai.batchArchives.count {
                      planSection("Delete quests", symbol: "trash")
                      if ai.pending?.bulkDeleteAll == true {
                        DisclosureGroup {
                          ForEach(batch.deletes.filter { !ai.batchArchives.contains($0) }, id: \.self) { id in
                            Text(verbatim: ai.batchReferenceTitle(id)).modifier(AIPlanItemStyle())
                          }
                        } label: { Text(verbatim: language == .russian ? "Показать удаляемые квесты" : "Show quests to delete") }
                      } else {
                        ForEach(batch.deletes.filter { !ai.batchArchives.contains($0) }, id: \.self) { id in
                          Text(verbatim: ai.batchReferenceTitle(id)).modifier(AIPlanItemStyle())
                        }
                      }
                      Text("Deletion is permanent.").font(.caption).foregroundStyle(.red)
                    }
                    if !ai.batchArchives.isEmpty {
                      planSection("Retain for history", symbol: "archivebox")
                      if ai.pending?.bulkDeleteAll == true {
                        DisclosureGroup {
                          ForEach(batch.deletes.filter { ai.batchArchives.contains($0) }, id: \.self) { id in
                            Text(verbatim: ai.batchReferenceTitle(id)).modifier(AIPlanItemStyle())
                          }
                        } label: { Text(verbatim: language == .russian ? "Показать сохраняемые квесты" : "Show quests to retain") }
                      } else {
                        ForEach(batch.deletes.filter { ai.batchArchives.contains($0) }, id: \.self) { id in
                          Text(verbatim: ai.batchReferenceTitle(id)).modifier(AIPlanItemStyle())
                        }
                      }
                      Text("Quests with sessions, plans, or completed steps are retained as closed records. Their prerequisites are cleared.")
                        .font(.caption).foregroundStyle(.secondary)
                    }
                  }
                }
                if ai.working && !ai.hasProposal && messages.last?.role == "user" &&
                    (ai.streamProgress.argumentBytes > 0 || !ai.streamProgress.preview.isEmpty) {
                  VStack(alignment: .leading, spacing: 5) {
                    Label("ASCEND AI", systemImage: "sparkles").font(.caption).foregroundStyle(.secondary)
                    if ai.streamProgress.argumentBytes > 0 {
                      AILiveQuestPreview(progress: ai.streamProgress, language: language)
                    } else if !ai.streamProgress.preview.isEmpty {
                      // Cheap native text while streaming. Render Markdown only after
                      // the terminal response passes the existing protocol validator.
                      Text(verbatim: ai.streamProgress.preview)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                  }.frame(maxWidth: .infinity, alignment: .leading)
                }
                Color.clear.frame(height: 1).id("ai-bottom")
              }.padding(.trailing, 12).padding(.top, 16).padding(.bottom, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(AIChatScrollProbe(controller: chatScroll).allowsHitTesting(false))
            }
            .onAppear {
              if visible { chatScroll.show(proxy, reduceMotion: reduceMotion) }
            }
            .onChange(of: ai.responseRevision) { _ in
              chatScroll.changed(proxy, visible: visible, reduceMotion: reduceMotion)
            }
            .onChange(of: visible) { shown in
              if shown { chatScroll.show(proxy, reduceMotion: reduceMotion) }
              else { chatScroll.hide() }
            }
            .onDisappear { chatScroll.reset() }
          }
        }.frame(minHeight: 0, maxHeight: .infinity)
        if ai.hasProposal { confirmationBar }
        if let error = ai.error, !(messages.last?.requestOutcome != nil && messages.last?.content == error) {
          Text(verbatim: error).font(.caption).foregroundStyle(.red).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
        }
        if !ai.includeContext {
          Toggle("Include skills, quests and progress", isOn: $ai.includeContext).font(.caption).disabled(ai.working || ai.applying)
        }
        if voice.checkingWhisper {
          HStack {
            ProgressView().controlSize(.small)
            Text("Verifying Whisper model…").font(.caption)
            Spacer()
            Button("Cancel") { voice.stop() }.font(.caption).pointingHandCursor()
          }
        }
        if voice.downloading {
          VStack(alignment: .leading, spacing: 6) {
            HStack {
              Text(verbatim: L(voice.downloadProgress >= 1 ? "Verifying Whisper model…" : "Downloading Whisper…"))
              Spacer()
              Text(verbatim: "\(Int(voice.downloadProgress * 100))%").monospacedDigit()
            }.font(.caption)
            ProgressView(value: voice.downloadProgress)
            HStack {
              Button("Cancel") { voice.stop() }.pointingHandCursor()
              Button("Use Apple dictation") { voice.useApple() }.pointingHandCursor()
            }.font(.caption)
          }
        }
        if voice.installationComplete {
          Text("Whisper is ready. Press the microphone to record.").font(.caption).foregroundStyle(.secondary)
        }
        if voice.transcribing {
          HStack {
            ProgressView().controlSize(.small)
            Text("Transcribing…").font(.caption)
            Spacer()
            Button("Cancel") { voice.stop() }.font(.caption).pointingHandCursor()
          }
        }
        if let error = voice.error {
          VStack(alignment: .leading, spacing: 5) {
            Text(verbatim: error).font(.caption).foregroundStyle(.red)
            if UserDefaults.standard.string(forKey: "ai.dictationEngine.v1") == "whisper" {
              Button("Use Apple dictation") { voice.useApple() }.font(.caption).pointingHandCursor()
            }
            if voice.systemDictationSuggested {
              Text("Enable dictation in System Settings → Keyboard → Dictation, then use the Dictation shortcut in the prompt field.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
              Button("Focus prompt for system dictation") { voice.clearError(); focused = true }
                .buttonStyle(.plain).font(.caption).foregroundStyle(Color.accentColor).pointingHandCursor()
            }
          }.frame(maxWidth: .infinity, alignment: .leading)
        }
        HStack(alignment: .center, spacing: 8) {
          AINativePromptEditor(text: $ai.draft, focused: $focused, enabled: !voice.busy && visible && !ai.loadingConversation,
                               placeholder: L("Ask ASCEND"), onSubmit: submit)
            .frame(maxWidth: .infinity)
            .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
          Button(action: performComposerAction) {
            Image(systemName: composerSymbol)
              .font(.system(size: 16, weight: .semibold))
              .frame(width: 36, height: 36)
              .background(Color.primary.opacity(canSend || ai.working || voice.active ? 0.18 : 0.055), in: Circle())
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain).pointingHandCursor().disabled(!composerEnabled)
          .accessibilityLabel(Text(verbatim: L(composerLabel)))
          .background {
            AISendOptionsTarget(enabled: visible && ai.connected) { setModelMenu(!choosingModel) }
              .frame(width: 36, height: 36)
          }
          .anchorPreference(key: AIModelMenuAnchor.self, value: .bounds) { $0 }
          .help(Text(verbatim: L(composerLabel) + " · " + L("Right-click for AI options")))
        }
        if ai.connecting { ProgressView().controlSize(.small) }
      }
    }.padding(22)
      .overlayPreferenceValue(AIModelMenuAnchor.self) { anchor in
        if choosingModel && visible && ai.connected, let anchor {
          GeometryReader { geometry in
            let button = geometry[anchor]
            let availableHeight = max(29, button.minY - 260)
            ZStack(alignment: .bottomTrailing) {
              Color.clear.contentShape(Rectangle()).onTapGesture { setModelMenu(false) }
                .accessibilityHidden(true)
              modelMenu(maxListHeight: availableHeight)
                .padding(.trailing, max(0, geometry.size.width - button.maxX))
                .padding(.bottom, max(0, geometry.size.height - button.minY + 8))
            }
          }.transition(.opacity.combined(with: .offset(y: 4)))
        }
      }
      .onChange(of: visible) { shown in
        focused = shown && ai.connected
        if shown {
          if ai.error == nil { ai.loadModels() }
        } else { voice.stop(); voice.clearError(); choosingModel = false }
      }
      .onChange(of: ai.loadingCredentials) { loading in
        if !loading && visible {
          focused = ai.connected
          if ai.error == nil { ai.loadModels() }
        }
      }
      .onChange(of: store.aiWorkspace?.scope) { _ in voice.stop() }
      .alert("Install Whisper?", isPresented: $voice.offerWhisper) {
        Button("Install Whisper") { voice.chooseWhisper(true) }
        Button("Use Apple dictation", role: .cancel) { voice.chooseWhisper(false) }
      } message: {
        Text("Whisper recognizes multilingual speech locally, including mixed Russian and English. The model requires a one-time download of about 574 MB. Without it, ASCEND uses Apple dictation.")
      }
      .alert("Allow Apple cloud dictation?", isPresented: $voice.offerAppleCloud) {
        Button("Allow once") { voice.chooseAppleCloud(true) }
        Button("Cancel", role: .cancel) { voice.chooseAppleCloud(false) }
      } message: {
        Text("On-device speech recognition is unavailable for this language. Apple may receive this recording for transcription.")
      }
      .onDisappear {
        // The app-owned AIService keeps its request and saves its result.
        // Hiding this view only stops view-owned resources.
        chatScroll.hide()
        voice.stop()
      }
      .onAppear {
        focused = visible && ai.connected
        if visible, ai.error == nil { ai.loadModels() }
      }
  }
  private func planCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
    LazyVStack(alignment: .leading, spacing: 12, content: content)
      .font(.system(size: 13)).lineSpacing(3)
      .padding(14).frame(maxWidth: .infinity, alignment: .leading)
      .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 13))
      .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(Color.primary.opacity(0.09), lineWidth: 1) }
  }
  private func planHeading(created: Int, updated: Int, deleted: Int, retained: Int) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Label("Quest plan", systemImage: "list.bullet.clipboard").font(.system(size: 16, weight: .semibold))
      Text(verbatim: aiPlanSummary(created: created, updated: updated, deleted: deleted, retained: retained))
        .font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
    }.frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 3)
  }
  private func planSection(_ title: String, symbol: String) -> some View {
    Label { Text(verbatim: L(title)) } icon: { Image(systemName: symbol) }
      .font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
      .padding(.top, 3)
  }
  private func outlineQuestPreview(_ quest: AIQuestBatchCreate, index: Int, dependencies: [String]) -> some View {
    HStack(alignment: .top, spacing: 10) {
      Text(verbatim: String(index)).font(.system(size: 11, weight: .medium, design: .monospaced))
        .foregroundStyle(.secondary).frame(width: 27, height: 23, alignment: .center)
        .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 6))
      VStack(alignment: .leading, spacing: 5) {
        Text(verbatim: quest.title).font(.system(size: 13, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
        Text(verbatim: ai.pending?.referenceTitles["skill:" + quest.skill_id] ?? quest.skill_id)
          .font(.caption2).foregroundStyle(.secondary)
        Text(verbatim: L("%d min × %d sessions", quest.minutes, quest.planned_sessions) + " · " + L("Priority %d · Difficulty %.1f", quest.priority, quest.difficulty))
          .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        if let kind = quest.kind { Text(verbatim: L("How it repeats") + ": " + L(QuestRepeatMode(rawValue: kind)?.label ?? kind)).font(.caption2).foregroundStyle(.secondary) }
        if let deadline = quest.deadline { Text(verbatim: L("Deadline") + ": " + deadline).font(.caption) }
        if let bonus = quest.bonus_milli, bonus != 0 { Text(verbatim: L("Bonus XP") + ": " + String(Double(bonus) / 1000)).font(.caption) }
        if !dependencies.isEmpty {
          HStack(alignment: .firstTextBaseline, spacing: 5) {
            Image(systemName: "arrow.turn.down.right").font(.caption2).foregroundStyle(.secondary)
            Text(verbatim: dependencies.joined(separator: " · ")).font(.caption).fixedSize(horizontal: false, vertical: true)
          }
        }
        if !quest.outcome.isEmpty { Text(verbatim: quest.outcome).font(.caption).fixedSize(horizontal: false, vertical: true) }
        if !quest.steps.isEmpty { previewList("Steps", items: quest.steps) }
        if let indices = quest.completed_step_indices { previewCompletion(indices) }
      }
      Spacer(minLength: 0)
    }
    .padding(9).frame(maxWidth: .infinity, alignment: .leading)
    .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8))
    .textSelection(.enabled)
  }
  private func questPreview(_ quest: AIQuestBatchCreate, dependencies: [String]) -> some View {
    VStack(alignment: .leading, spacing: 9) {
      Text(verbatim: quest.title).font(.system(size: 15, weight: .semibold))
      Text(verbatim: ai.pending?.referenceTitles["skill:" + quest.skill_id] ?? quest.skill_id)
        .font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
      HStack(spacing: 8) {
        Label { Text(verbatim: L("%d min × %d sessions", quest.minutes, quest.planned_sessions)) } icon: { Image(systemName: "clock") }
        Spacer(minLength: 0)
      }.font(.system(size: 13, weight: .medium))
      Text(verbatim: L("Priority %d · Difficulty %.1f", quest.priority, quest.difficulty))
        .font(.caption).foregroundStyle(.secondary)
      if let bonus = quest.bonus_milli { Text(verbatim: L("Bonus XP") + ": " + String(Double(bonus) / 1000)).font(.caption) }
      if let kind = quest.kind { Text(verbatim: L("How it repeats") + ": " + L(QuestRepeatMode(rawValue: kind)?.label ?? kind)).font(.caption) }
      if let deadline = quest.deadline { Text(verbatim: L("Deadline") + ": " + deadline).font(.caption) }
      if !quest.outcome.isEmpty {
        VStack(alignment: .leading, spacing: 4) {
          Text("Outcome").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
          Text(verbatim: quest.outcome).fixedSize(horizontal: false, vertical: true)
        }
      }
      if !quest.steps.isEmpty { previewList("Steps", items: quest.steps) }
      if let indices = quest.completed_step_indices { previewCompletion(indices) }
      if !dependencies.isEmpty { previewList("Prerequisites", items: dependencies) }
    }.modifier(AIPlanItemStyle())
  }
  private func previewCompletion(_ indices: [Int]) -> some View {
    Text(verbatim: L("Completed step numbers") + ": " + (indices.isEmpty ? L("None") : indices.sorted().map { String($0 + 1) }.joined(separator: ", ")))
      .font(.caption)
  }
  private func previewList(_ title: String, items: [String]) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(verbatim: L(title)).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
      if items.isEmpty { Text("None").foregroundStyle(.secondary) }
      ForEach(Array(items.enumerated()), id: \.offset) { index, item in
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          Text(verbatim: "\(index + 1).").monospacedDigit().foregroundStyle(.secondary)
          Text(verbatim: item).fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, alignment: .leading)
      }
    }
  }
  private var confirmationBar: some View {
    VStack(alignment: .leading, spacing: 8) {
      Label("Apply these quest and tree changes?", systemImage: "checkmark.shield")
        .font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      HStack(spacing: 10) {
        Spacer(minLength: 0)
        if ai.applying { ProgressView().controlSize(.small) }
        Button("Reject changes") { ai.discardProposal() }.pointingHandCursor().disabled(ai.applying || ai.loadingConversation)
        Button("Allow changes") { ai.applyBatch(store: store) }
          .buttonStyle(.borderedProminent)
          .tint(ai.batch?.deletes.isEmpty == false ? Color.red : Color.accentColor).pointingHandCursor()
          .disabled(ai.loadingConversation || ai.applying || ai.working || store.busy || !ai.includeContext)
      }
    }.padding(10).background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
  }
  private func setModelMenu(_ open: Bool) {
    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.14)) { choosingModel = open }
  }
  private func modelMenu(maxListHeight: CGFloat) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("AI model").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
      if ai.models.isEmpty {
        Button("Load models") { ai.loadModels() }.pointingHandCursor().disabled(ai.connecting || ai.working || ai.applying)
      } else {
        ScrollViewReader { proxy in
          WorkspaceScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: 2) {
              ForEach(ai.models) { model in
                Button { ai.chooseModel(model.id) } label: {
                  HStack(spacing: 8) {
                    Text(verbatim: model.name).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    if ai.selectedModel == model.id {
                      Image(systemName: "checkmark").font(.system(size: 10, weight: .semibold))
                    }
                  }.padding(.horizontal, 8).frame(height: 27)
                    .background(Color.primary.opacity(ai.selectedModel == model.id ? 0.09 : 0), in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
                }.buttonStyle(.plain).pointingHandCursor().disabled(ai.working || ai.connecting || ai.applying)
                  .id(model.id)
              }
            }
          }.frame(height: min(174, maxListHeight, CGFloat(ai.models.count) * 29))
            .onAppear { proxy.scrollTo(ai.selectedModel, anchor: .center) }
        }
      }
      if !ai.availableReasoning.isEmpty {
        Divider()
        HStack(spacing: 6) {
          Text("Reasoning effort").font(.caption).foregroundStyle(.secondary)
          Spacer(minLength: 0)
          AIReasoningPicker(compact: true)
        }
      }
      Divider()
      Text("Dictation engine").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
      ForEach(["whisper", "apple"], id: \.self) { engine in
        Button { voice.selectEngine(engine) } label: {
          HStack {
            Text(verbatim: L(engine == "whisper" ? "Whisper (local)" : "Apple dictation")).font(.system(size: 12))
            Spacer(minLength: 4)
            if voice.selectedEngine == engine { Image(systemName: "checkmark").font(.system(size: 10, weight: .semibold)) }
          }.frame(height: 24).contentShape(Rectangle())
        }.buttonStyle(.plain).pointingHandCursor().disabled(voice.busy)
      }
      Divider()
      Toggle("Include skills, quests and progress", isOn: $ai.includeContext)
        .font(.caption).disabled(ai.working || ai.applying || ai.hasProposal)
      Text("Prompts and optional context are sent to OpenAI.").font(.caption).foregroundStyle(.secondary)

    }.padding(10).frame(width: 248)
      .background(AppChrome.sessionSurface(scheme: scheme), in: RoundedRectangle(cornerRadius: 12))
      .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.12), lineWidth: 1) }
      .shadow(color: .black.opacity(0.25), radius: 12, x: 0, y: 5)
  }
  private var hasPrompt: Bool { !ai.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
  private var canSend: Bool { ai.connected && !ai.conversationLoadFailed && !ai.loadingConversation && !ai.working && !ai.connecting && !ai.applying && !store.busy && !ai.hasProposal && !voice.busy && hasPrompt }
  private var composerSymbol: String {
    if ai.working { return "xmark" }
    if voice.active { return "stop.fill" }
    return hasPrompt ? "arrow.up" : "mic"
  }
  private var composerLabel: String {
    if ai.working { return "Cancel AI request" }
    if voice.active { return "Stop dictation" }
    return hasPrompt ? "Send prompt" : "Start dictation"
  }
  private var composerEnabled: Bool {
    if ai.working || voice.active { return true }
    if hasPrompt { return canSend }
    return ai.connected && !ai.conversationLoadFailed && !ai.loadingConversation && !ai.connecting && !ai.applying && !ai.hasProposal && !voice.busy
  }
  private func performComposerAction() {
    if ai.working { ai.cancelRequest() }
    else if voice.active { voice.finish() }
    else if hasPrompt { submit() }
    else if composerEnabled { toggleVoice() }
  }
  private func toggleVoice() {
    if voice.active { voice.finish(); return }
    let base = ai.draft
    let separator = base.isEmpty || base.last?.isWhitespace == true ? "" : " "
    voice.begin { text in
      ai.draft = aiBoundedText(base + separator + text, bytes: 16_000)
    }
  }
  private func submit() {
    guard canSend else { return }
    if ai.send(ai.draft, store: store) {
      setModelMenu(false)
      chatScroll.followNewMessage()
      focused = true
    }
  }
}

private struct AIPlanItemStyle: ViewModifier {
  func body(content: Content) -> some View {
    content.frame(maxWidth: .infinity, alignment: .leading)
      .padding(12).background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
      .textSelection(.enabled)
  }
}

// Observe the secondary click without a native menu tracking loop or intercepting primary clicks.
private struct AISendOptionsTarget: NSViewRepresentable {
  var enabled: Bool
  var action: () -> Void

  func makeNSView(context: Context) -> TargetView { TargetView() }
  func updateNSView(_ view: TargetView, context: Context) {
    view.enabled = enabled
    view.action = action
  }
  static func dismantleNSView(_ view: TargetView, coordinator: ()) { view.removeMonitor() }

  final class TargetView: NSView {
    var enabled = false
    var action: (() -> Void)?
    private var monitor: Any?
    private var capturedClick = false

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      removeMonitor()
      guard window != nil else { return }
      monitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .rightMouseUp]) { [weak self] event in
        guard let self, self.enabled, let window = self.window, event.window === window else { return event }
        if event.type == .rightMouseUp {
          let captured = self.capturedClick
          self.capturedClick = false
          return captured ? nil : event
        }
        self.capturedClick = false
        guard self.bounds.contains(self.convert(event.locationInWindow, from: nil)) else { return event }
        self.capturedClick = true
        self.action?()
        return nil
      }
    }
    func removeMonitor() {
      if let monitor { NSEvent.removeMonitor(monitor) }
      monitor = nil
      capturedClick = false
    }
    isolated deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
  }
}

private struct AIModelMenuAnchor: PreferenceKey {
  static var defaultValue: Anchor<CGRect>? { nil }
  static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
    if let next = nextValue() { value = next }
  }
}

private struct AIChatMessageRow: View, Equatable {
  let message: AIMessage
  let width: CGFloat
  let revealStarted: Date?
  let language: AppLanguage
  var body: some View {
    if message.role == "user" {
      HStack(alignment: .top, spacing: 0) {
        Spacer(minLength: 12)
        VStack(alignment: .trailing, spacing: 5) {
          Text("You").font(.caption).foregroundStyle(.secondary)
          Text(verbatim: message.content)
            .font(.system(size: 14)).lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(Color.primary.opacity(0.085), in: RoundedRectangle(cornerRadius: 12))
        }.frame(maxWidth: width * 0.82, alignment: .trailing)
      }.frame(maxWidth: .infinity, alignment: .trailing)
    } else {
      VStack(alignment: .leading, spacing: 5) {
        Label("ASCEND AI", systemImage: "sparkles").font(.caption).foregroundStyle(.secondary)
        if message.role == "assistant" {
          AIMarkdownView(source: message.localizedContent(language: language))
            .modifier(AIAnswerReveal(started: revealStarted))
        }
        else { Text(verbatim: message.content).font(.system(size: 14)).textSelection(.enabled) }
      }.padding(.trailing, 16).frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}

// The full Markdown is laid out once. Only a presentation mask animates;
// no character-by-character state changes, re-parsing or scroll jumps.
private struct AIAnswerReveal: ViewModifier {
  let started: Date?
  @Environment(\.accessibilityReduceMotion) private var systemReducedMotion
  @AppStorage("motionEffects") private var motionPreference = MotionPreference.system
  private var reduceMotion: Bool { !motionPreference.allowsAnimation(systemReduced: systemReducedMotion) }
  @State private var progress: CGFloat = 0
  private let duration = 0.65

  func body(content: Content) -> some View {
    if let started, !reduceMotion {
      content
        .mask(alignment: .top) {
          Rectangle().scaleEffect(x: 1, y: progress, anchor: .top)
        }
        .opacity(0.65 + 0.35 * progress)
        .onAppear {
          let remaining = duration - Date().timeIntervalSince(started)
          if remaining > 0 {
            withAnimation(.easeOut(duration: remaining)) { progress = 1 }
          } else { progress = 1 }
        }
    } else { content }
  }
}

private struct AIReasoningPicker: View {
  @EnvironmentObject private var ai: AIService
  var compact = false
  private var values: [String] { ["default"] + ai.availableReasoning }
  private func label(_ value: String) -> String {
    L(["default": "Automatic", "none": "None", "minimal": "Minimal", "low": "Low", "medium": "Medium", "high": "High", "xhigh": "Extra high", "max": "Maximum"][value] ?? value)
  }
  var body: some View {
    if !ai.availableReasoning.isEmpty {
      if compact {
        HStack(spacing: 2) {
          Button {
            if let index = values.firstIndex(of: ai.reasoningEffort) { ai.chooseReasoning(values[(index + values.count - 1) % values.count]) }
          } label: { Image(systemName: "chevron.left").font(.system(size: 10, weight: .medium)).frame(width: 18, height: 28).contentShape(Rectangle()) }.buttonStyle(.plain)
            .accessibilityLabel("Decrease reasoning effort").pointingHandCursor()
          Text(verbatim: label(ai.reasoningEffort)).font(.caption.weight(.medium)).lineLimit(1).fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel(Text(verbatim: L("Reasoning effort") + ": " + label(ai.reasoningEffort)))
          Button {
            if let index = values.firstIndex(of: ai.reasoningEffort) { ai.chooseReasoning(values[(index + 1) % values.count]) }
          } label: { Image(systemName: "chevron.right").font(.system(size: 10, weight: .medium)).frame(width: 18, height: 28).contentShape(Rectangle()) }.buttonStyle(.plain)
            .accessibilityLabel("Increase reasoning effort").pointingHandCursor()
        }.padding(.horizontal, 3).frame(height: 28)
          .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
          .help("Reasoning effort").disabled(ai.working || ai.connecting || ai.applying)
      } else {
        WorkspaceRow(title: "Reasoning effort", symbol: "brain") {
          WorkspacePicker(title: "Reasoning effort", selection: Binding(get: { ai.reasoningEffort }, set: { ai.chooseReasoning($0) }),
            choices: values.map { WorkspaceChoice($0, Text(verbatim: label($0))) })
        }.disabled(ai.working || ai.connecting || ai.applying)
      }
    }
  }
}


// Shows only complete rows observed in the stream. This is a draft preview,
// not an operation receipt or an estimate of total progress.
private struct AILiveQuestPreview: View {
  let progress: AIStreamProgress
  let language: AppLanguage
  private var ru: Bool { language == .russian }
  var body: some View {
    VStack(alignment: .leading, spacing: 9) {
      HStack(spacing: 8) {
        Image(systemName: "list.bullet.rectangle").foregroundStyle(.secondary)
        Text(verbatim: ru ? "Черновик плана" : "Draft plan")
          .font(.system(size: 13, weight: .medium))
        Spacer(minLength: 4)
        Text(verbatim: ru ? "Квестов: \(progress.questCount)" : "Quests: \(progress.questCount)")
          .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
      }
      if !progress.recentQuestTitles.isEmpty {
        if progress.questCount > progress.recentQuestTitles.count {
          Text(verbatim: ru ? "Последние квесты" : "Latest quests")
            .font(.caption2.weight(.medium)).foregroundStyle(.secondary)
        }
        ForEach(Array(progress.recentQuestTitles.enumerated()), id: \.offset) { index, title in
          HStack(alignment: .firstTextBaseline, spacing: 9) {
            Text(verbatim: String(progress.questCount - progress.recentQuestTitles.count + index + 1))
              .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
              .frame(width: 27, alignment: .trailing)
            Text(verbatim: title).font(.system(size: 13))
              .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
          }
        }
      } else {
        Text(verbatim: ru ? "Ожидание первой строки плана…" : "Waiting for the first quest row…")
          .font(.caption).foregroundStyle(.secondary)
      }
      Text(verbatim: ru ? "Изменения ещё не применены" : "Changes not applied yet")
        .font(.caption2).foregroundStyle(.secondary)
    }
    .padding(12).frame(maxWidth: .infinity, alignment: .leading)
    .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.10), lineWidth: 1) }
    .accessibilityElement(children: .contain)
  }
}

// A compact, inline activity disclosure, above the assistant's response.
// Live labels follow real stages; model-provided summaries are optional.
private struct AIAgentActivityView: View {
  @EnvironmentObject private var ai: AIService
  @Environment(\.accessibilityReduceMotion) private var systemReducedMotion
  @AppStorage("motionEffects") private var motionPreference = MotionPreference.system
  private var reduceMotion: Bool { !motionPreference.allowsAnimation(systemReduced: systemReducedMotion) }
  @State private var expanded = false
  @State private var diagnosticsExpanded = false
  let language: AppLanguage
  let visible: Bool
  private var ru: Bool { language == .russian }
  private var active: Bool { ai.working || ai.applying }
  private var title: String {
    if active { return ai.activityPhase.title(language: language) }
    if ai.activityPhase == .stopped || ai.activityPhase == .rejected || ai.activityPhase == .applied {
      return ai.activityPhase.title(language: language)
    }
    guard let seconds = ai.lastRequestSeconds else { return ai.activityPhase.title(language: language) }
    let duration = Int(max(0, seconds))
    let formatted = duration < 60 ? (ru ? "\(duration) с" : "\(duration)s")
      : (ru ? "\(duration / 60) мин \(duration % 60) с" : "\(duration / 60)m \(duration % 60)s")
    return ru ? "Обработка заняла \(formatted)" : "Worked for \(formatted)"
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Button {
        if reduceMotion { expanded.toggle() }
        else { withAnimation(.easeInOut(duration: 0.18)) { expanded.toggle() } }
      } label: {
        HStack(spacing: 7) {
          if active && visible && !reduceMotion {
            TimelineView(.animation(minimumInterval: 1.0 / 15.0)) { context in
              let phase = context.date.timeIntervalSinceReferenceDate * 2.8
              Text(verbatim: title)
                .foregroundStyle(Color.secondary.opacity(0.65 + 0.35 * (sin(phase) + 1) / 2))
            }
          } else {
            Text(verbatim: title).foregroundStyle(.secondary)
          }
          Image(systemName: expanded ? "chevron.down" : "chevron.right")
            .font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary)
          Spacer(minLength: 0)
        }
        .font(.system(size: 13, weight: .medium))
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(Text(verbatim: title))
      .accessibilityValue(Text(verbatim: expanded ? (ru ? "Развёрнуто" : "Expanded") : (ru ? "Свёрнуто" : "Collapsed"))).pointingHandCursor()
      if expanded {
        VStack(alignment: .leading, spacing: 11) {
          if !ai.lastReasoningSummary.isEmpty {
            Text(verbatim: ru ? "Сводка модели" : "Model summary")
              .font(.caption.weight(.medium)).foregroundStyle(.secondary)
            Text(verbatim: ai.lastReasoningSummary)
              .font(.system(size: 13)).foregroundStyle(.secondary)
              .lineSpacing(3).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
          } else {
            Text(verbatim: active ? ai.activityPhase.title(language: language)
              : (ru ? "Модель не предоставила сводку." : "The model did not provide a summary."))
              .font(.system(size: 13)).foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
          }
          DisclosureGroup(isExpanded: $diagnosticsExpanded) {
            VStack(alignment: .leading, spacing: 7) {
              ForEach(Array(ai.activity.enumerated()), id: \.offset) { _, event in
                Text(verbatim: event).font(.system(size: 11, design: .monospaced))
                  .foregroundStyle(.secondary).textSelection(.enabled)
                  .fixedSize(horizontal: false, vertical: true)
              }
              if let usage = ai.lastUsage {
                Text(verbatim: ru
                  ? "Вход: \(usage.input) · кэш: \(usage.cachedReported ? String(usage.cached) : "—") · выход: \(usage.output)"
                  : "Input: \(usage.input) · cached: \(usage.cachedReported ? String(usage.cached) : "—") · output: \(usage.output)")
                  .font(.caption2).foregroundStyle(.secondary).textSelection(.enabled)
              }
            }.padding(.top, 6)
          } label: {
            Text(verbatim: ru ? "Технические подробности" : "Technical details")
              .font(.caption.weight(.medium)).foregroundStyle(.secondary)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 13)
        .overlay(alignment: .leading) {
          Rectangle().fill(Color.primary.opacity(0.12)).frame(width: 2)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.leading, 2)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

// No database writes on click: use the same validated proposal and approval UI.
struct AIDetailQuestButton: View {
  @EnvironmentObject private var ai: AIService
  @EnvironmentObject private var store: Store
  @State private var showingChat = false
  let quest: Quest
  var body: some View {
    if quest.outcome.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || quest.questSteps.isEmpty {
      Button {
        if !ai.working && !ai.hasProposal && ai.connected && ai.includeContext && ai.draft.isEmpty {
          let skillName = store.state?.skill(quest.skill_id) ?? quest.skill_id
          let prompt = AppLanguage.current == .russian
            ? "Заполни только отсутствующие описание цели и шаги квеста с ID \(quest.id). Навык: \(skillName). Название: \(quest.title). Сохрани все остальные поля и зависимости. Учитывай историю нашего обучения."
            : "Fill only missing outcome and steps for quest ID \(quest.id). Skill: \(skillName). Title: \(quest.title). Preserve all other fields and dependencies. Use our learning conversation."
          _ = ai.send(prompt, store: store, detailQuestID: quest.id)
        }
        showingChat = true
      } label: {
        Label {
          Text(verbatim: L(ai.working || ai.hasProposal || !ai.draft.isEmpty || !ai.connected || !ai.includeContext ? "Open AI chat" : "Generate quest details with AI"))
        } icon: { Image(systemName: "sparkles") }
          .font(.system(size: 12))
      }
      .buttonStyle(.bordered).pointingHandCursor().disabled(store.busy || ai.applying || ai.loadingConversation)
      .sheet(isPresented: $showingChat) {
        VStack(spacing: 0) {
          HStack {
            Text("ASCEND AI").font(.headline)
            Spacer()
            Button("Close") { showingChat = false }.pointingHandCursor()
          }.padding(.horizontal, 22).padding(.top, 16)
          AIPromptPanel(visible: true, onSettings: {
            showingChat = false
            store.openSettings()
          })
        }.frame(minWidth: 520, idealWidth: 640, minHeight: 540, idealHeight: 720)
      }
    }
  }
}
