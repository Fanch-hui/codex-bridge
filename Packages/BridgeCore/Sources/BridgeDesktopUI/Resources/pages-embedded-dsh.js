(function (global) {
  "use strict";
  var S = global.CodexBridgeDesktopPageSupport, D = global.CodexBridgeDesktopFormDraft;
  var T = global.CodexBridgeDesktopEmbeddedDSHTransport, P = global.CodexBridgeDesktopEmbeddedDSHProjection;
  var M = global.CodexBridgeDesktopEmbeddedDSHModels;
  var O = global.CodexBridgeDesktopEmbeddedDSHOperations;
  var AgentMentions = global.CodexBridgeDesktopEmbeddedDSHAgentMentions, Dispatch = global.CodexBridgeDesktopEmbeddedDSHDispatch;
  var AgentCards = global.CodexBridgeDesktopEmbeddedDSHAgentCards, noDispatch = { active: false, blocked: false };
  var Team = global.CodexBridgeDesktopEmbeddedDSHTeam;
  var key = "codexbridge.dsh.embedded.v1";
  var startupSequence = 0;
  function readState(storageKey) {
    try { return JSON.parse(global.localStorage.getItem(storageKey || key) || "null") || {}; } catch (_) { return {}; }
  }
  function requireManualRecovery(job) {
    if (!job || typeof job.requestId !== "string" || !job.requestId) return false;
    if (job.requiresManualRecovery && !job.verifying) return false;
    job.requiresManualRecovery = true; job.verifying = false;
    return true;
  }
  function pauseSavedOperations() {
    var saved = readState(), changed = false;
    (Array.isArray(saved.pendingJobs) ? saved.pendingJobs : []).forEach(function (job) {
      if (requireManualRecovery(job)) changed = true;
    });
    if (requireManualRecovery(saved.pending)) changed = true;
    if (changed) {
      try { global.localStorage.setItem(key, JSON.stringify(saved)); } catch (_) {}
    }
  }
  function create(onSelect, openSettings, openExternalResult, onProjectChange, configuration) {
    configuration = configuration || {};
    var storageKey = configuration.storageKey || key;
    var startupScope = ++startupSequence;
    var saved = readState(storageKey), page = {}, emit = null, active = false, serviceConnected = false, connected = false, engineFailed = false;
    var serviceGeneration = 0;
    var lastModel = M.cachedSelection(saved);
    var models = M.cachedGroups(lastModel), catalogFailures = [], selected = saved.selected || {}, drafts = saved.drafts || {};
    var modelsLoaded = false, modelRequest = 0, modelRefresh = null, catalogDefault = null, defaultRevision = 0;
    var auth = { authenticated: false, signingIn: false }, authRevision = 0, authKnown = false;
    var sessionID = null, projectID = null, pending = null, running = false, projectInitialized = false;
    var draftSlot = typeof saved.activeDraftSlot === "string" ? saved.activeDraftSlot : "new";
    // The draft keeps its storage identity while the service is still resolving its project.
    var draftProjectID = !saved.activeSessionID && M.retainsDraft(drafts[JSON.stringify([saved.activeProjectID, draftSlot])])
      ? saved.activeProjectID || null : null;
    var jobs = O.create(saved), inFlight = new Set();
    var workspaceRequests = global.CodexBridgeDesktopEmbeddedDSHWorkspaceRequests.create(saved.workspaceBindIDs, T.requestID, persist);
    var bindingSessions = new Set();
    var restoredPending = jobs.list().length > 0;
    var cursor = 0, generation = 0, loading = false, started = false, pollingGeneration = -1;
    var pollTimer = null;
    var eventListener = null, subagentsListener = null, paneObserver = null, sessionChoiceHandler = null, newSessionChoiceHandler = null, sidebarSessionID = undefined;
    var sessionNavigation = 0, pendingOpenSession = null;
    var deferredHistorySession = null;
    var startupFinished = false, loadFailures = {}, loadComplete = {}, loadingReads = {};
    var restarting = false, chatModelRefresh = null, commandPreparing = false;
    var message = "", attachmentPaths = [], attachmentRefs = [], attachmentItems = [], attachmentError = "";
    var attachmentDraft = null, attachmentView = null, attachmentScope = "";
    var composing = false, deferredUpdate = null;
    var navigationActive = true, navigationRevision = 0, inputRevision = 0;
    var renderFrame = 0, fullFrame = false, persistTimer = null;
    var root = S.node("section", "dsh-embedded-root");
    var directory = global.CodexBridgeDesktopEmbeddedDSHSessionDirectory.create(P.navigationIndex(saved.sessions, selected), {
      generation: function () { return generation; }, connected: function () { return connected; },
      active: function () { return active; }, pending: function () { return jobs.list(); },
      onSelect: function (id) {
        if (sessionChoiceHandler && sessionChoiceHandler(id)) return;
        select(id); if (onSelect) onSelect();
      },
      onNew: function (id) {
        if (newSessionChoiceHandler && newSessionChoiceHandler(id)) return;
        newSession(id); if (onSelect) onSelect();
      },
      onChange: function () {
        delete loadFailures.sessions;
        var selectedSession = directory.get(sessionID);
        if (selectedSession) running = !!selectedSession.running;
        persist(); render();
        if (paneObserver && paneObserver.directoryChanged) paneObserver.directoryChanged(directory.items());
      },
      onError: function (error) { loadFailure("sessions", error); showError(error); }
    });
    var history = global.CodexBridgeDesktopEmbeddedDSHHistoryController.create({
      createHistory: global.CodexBridgeDesktopEmbeddedDSHHistory.create, transport: T,
      generation: function () { return generation; }, connected: function () { return connected; },
      onLoaded: function (value, previousFailure) {
        delete loadFailures.history;
        if (message === previousFailure || message === "正在重新加载对话…") message = "";
        if (restoringSelection) {
          var selection = value && value.modelSelection;
          chosenModel = selection && selection.provider && selection.model ? JSON.stringify([selection.provider, selection.model]) : "";
          chosenEffort = selection && selection.reasoningEffort || ""; chosenExplicit = !!chosenModel;
          restoringSelection = false; updateModels(); saveDraft();
        }
        if (pending && !pending.requiresManualRecovery && restoredPending && pending.phase !== "prompt" && !pending.error) sendPending(pending);
      },
      onChange: render, onError: showError,
      onReadFailure: function (error) { if (active) { loadFailure("history", error); render(); } }
    });
    var sidebar = directory.root;
    var toolbarContext = S.node("div", "dsh-toolbar-context");
    var toolbarActions = S.node("div", "dsh-toolbar-actions");
    var stop = S.button("停止", null, {}, null, "small");
    var restart = S.button("重启引擎", null, {}, null, "small");
    var reconnect = S.button("使用 ChatGPT 登录", null, {}, null, "small");
    var customAPI = S.button("连接自定义 API", null, {}, null, "small");
    var cancelLogin = S.button("取消登录", null, {}, null, "small");
    [reconnect, customAPI, cancelLogin, restart, stop].forEach(function (item) { toolbarActions.appendChild(item); });
    var welcome = global.CodexBridgeDesktopEmbeddedDSHWelcome.create({
      openSettings: function (kind) { if (openSettings) openSettings(kind); },
      chooseProject: function () { if (emit) emit("registerProject", {}); },
      cancelLogin: function () { T.call("auth.cancel", {}).catch(showError); },
      retryModels: refreshChatModels
    });
    root.appendChild(welcome.root);
    // Agents the user can hand a task to directly, and the conversation cards that follow those tasks.
    var agentDirectory = AgentMentions ? AgentMentions.createDirectory() : null;
    var agentCards = AgentCards && AgentCards.create({
      open: function (id) { return !!interactions.showChild && interactions.showChild(id); },
      stop: function (id) { if (interactions.stopChild) interactions.stopChild(id); },
      openPane: function (id) { if (paneObserver && paneObserver.openChild) paneObserver.openChild(sessionID, id); },
      agentName: function (id) { return agentDirectory ? agentDirectory.name(id) : ""; }
    });
    var conversation = global.CodexBridgeDesktopEmbeddedDSHConversation.create({ agentCards: agentCards, draft: true });
    var search = global.CodexBridgeDesktopEmbeddedDSHSearch && global.CodexBridgeDesktopEmbeddedDSHSearch.create(function (item) {
      if (!item.source || item.source === "workbench") {
        var seq = item.matchAnchor && item.matchAnchor.seq != null ? item.matchAnchor.seq : item.seq;
        if (!sessionChoiceHandler || !sessionChoiceHandler(item.sessionId, seq)) openSessionAt(item.sessionId, seq);
        return;
      }
      if (openExternalResult) openExternalResult(item);
    });
    var actions = global.CodexBridgeDesktopEmbeddedDSHActions.create({
      openSettings: openSettings, getSessionTitle: function (id) {
        return directory.label(id);
      }, onSessionsChanged: function () { return Promise.all([listSessions(), loadHistory()]); }, onOpenSession: openSession,
      ensureCommandSession: ensureCommandSession, onCommandStatus: function (id, value) {
        if (id === sessionID) { message = value; render(); }
      }, onError: showError
    });
    root.appendChild(conversation.root); root.appendChild(actions.root);
    var subagents = S.node("div", "dsh-embedded-subagents"); subagents.hidden = true;
    var interaction = S.node("div", "dsh-embedded-interaction"); root.appendChild(interaction);
    var workspaceRecovery = global.CodexBridgeDesktopEmbeddedDSHRecovery.create(interaction, openSession);
    var interactions = global.CodexBridgeDesktopEmbeddedDSHInteractions.create(interaction, subagents, showError, function (count, added) {
      if (subagentsListener) subagentsListener(count, added);
    }, function () { workspaceRecovery.reveal(); }, agentCards && agentCards.feed, { locateConversation: locateAgent,
      agentName: function (id) { return agentDirectory ? agentDirectory.name(id) : ""; },
      childrenChanged: function (id, items) { if (paneObserver && paneObserver.childrenChanged) paneObserver.childrenChanged(id, items); },
      focusPane: function (id) { if (paneObserver && paneObserver.focusChild) paneObserver.focusChild(sessionID, id); } });
    var workspacePrompt = S.node("section", "dsh-embedded-request dsh-workspace-request");
    var workspacePromptText = S.node("span", null, "选择工作文件夹以继续。");
    var workspaceButton = S.button("选择文件夹", null, {}, null, "small");
    workspacePrompt.appendChild(workspacePromptText); workspacePrompt.appendChild(workspaceButton);
    workspacePrompt.hidden = true; root.appendChild(workspacePrompt);
    var view = global.CodexBridgeDesktopDSHComposerView.create({ detachedFeedback: true });
    root.appendChild(view.root);
    var queue = global.CodexBridgeDesktopEmbeddedDSHQueue.create(); view.queueSlot.appendChild(queue.root);
    var team = Team ? Team.create({ transport: T, onError: showError }) : null;
    if (team) view.teamSlot.appendChild(team.toggle);
    var orchestrator = global.CodexBridgeDesktopEmbeddedDSHOrchestrator && global.CodexBridgeDesktopEmbeddedDSHOrchestrator.create({
      transport: T, onError: showError, ensureSession: function () { return ensureCommandSession(true); }, onChange: render,
      onRestored: function (selection) {
        chosenModel = selection && selection.provider && selection.model ? JSON.stringify([selection.provider, selection.model]) : "";
        chosenEffort = selection && selection.reasoningEffort || ""; chosenExplicit = !!chosenModel;
        updateModels(); saveDraft();
      }
    });
    if (orchestrator) { view.teamSlot.appendChild(orchestrator.toggle); view.roleSlot.appendChild(orchestrator.roles); }
    var mentions = global.CodexBridgeDesktopEmbeddedDSHMentions && global.CodexBridgeDesktopEmbeddedDSHMentions.create(
      view.input, root, function () { return { sessionID: sessionID, projectID: projectID, connected: connected }; },
      function () { saveDraft(); S.autoGrowTextArea(view.input); validate(); }, agentDirectory);
    var dispatcher = Dispatch && agentDirectory ? Dispatch.create({
      directory: agentDirectory, ensureSession: function () { return ensureCommandSession(true); }, setMessage: showMessage,
      context: function () { return { sessionID: sessionID, projectID: projectID }; },
      capture: captureDispatch, attempt: dispatchAttempt, finish: finishDispatch
    }) : null;
    if (agentDirectory) agentDirectory.subscribe(validate);
    var slashCommands = actions.bindComposer && actions.bindComposer(view.input, root, function (row) {
      saveDraft(); S.autoGrowTextArea(view.input);
      if (row && (row.description || row.input && row.input.hint)) message = row.description || row.input.hint;
      validate();
    });
    function canStartDraft() {
      return active && connected && projectID && !sessionID && !pending && !composing
        && !running && !commandPreparing && !attachmentPaths.length && !attachmentRefs.length;
    }
    var draftShortcuts = conversation.empty && mentions && slashCommands &&
      global.CodexBridgeDesktopDSHComposerView.draftShortcuts(conversation.empty, view.input, inputChanged, canStartDraft);
    view.input.id = "dsh-embedded-session-input" + (configuration.inputSuffix || "");
    view.input.parentNode.querySelector("label").htmlFor = view.input.id;
    view.modeWrapper.hidden = true; view.effortWrapper.hidden = true;
    var permissionState = { selected: "", draftPreset: "", choices: [], ready: false, loading: false, writing: false, error: "" };
    var permissions = global.CodexBridgeDesktopEmbeddedDSHPermissions.create(T, function (state) {
      permissionState = state; updatePermissions();
    });
    var modelChoices = [];
    var options = [{ id: "queue", title: "结束后发送" }, { id: "steer", title: "立即插入" }];
    D.selectOptions(view.mode, options, false); view.mode.value = "queue";
    var chosenModel = "", chosenEffort = "", chosenExplicit = false, restoringSelection = false, draftSelectionEdited = false;
    var recovery = O.createRecovery({ transport: T, jobs: jobs, inFlight: inFlight, importLegacy: submitPromptOperation,
      isReady: function () { return active && connected; },
      onAccepted: finishJob, onFailed: operationFailed,
      onReconciling: function (job) {
        if (pending === job && message === "正在发送…") message = "";
        refreshPending(); persist(); render();
      },
      onUpdate: function () { refreshPending(); render(); }
    });
    var stopManager = global.CodexBridgeDesktopEmbeddedDSHStop.create({
      isReady: function () { return active && connected; }, listSessions: listSessions,
      onChange: function (id, state, error) {
        if (state === "stopped") workspaceRequests.remove(id);
        if (id === sessionID) {
          if (state === "stopping") message = "正在停止会话…";
          else if (state === "stopped") { running = false; message = "会话已停止。"; }
          else if (state === "failed") message = error && error.message || "停止失败，请重试。";
          else if (state === "checking" && error) message = "正在确认停止状态。";
        }
        render();
      }
    });

    // Writes everything now (jobs, selection, sessions and the drafts held in memory).
    function persist() {
      if (persistTimer !== null) { global.clearTimeout(persistTimer); persistTimer = null; }
      var snapshot = { selected: selected, drafts: drafts, pendingJobs: jobs.list(),
        activeSessionID: sessionID, activeProjectID: sessionID ? projectID : draftProjectID,
        activeDraftSlot: sessionID ? null : draftSlot, lastModel: lastModel,
        sessions: P.navigationIndex(directory.items()), workspaceBindIDs: workspaceRequests.savedIDs() };
      var legacy = jobs.list().find(function (job) { return job.legacyPending; });
      if (legacy) snapshot.pending = legacy;
      try { global.localStorage.setItem(storageKey, JSON.stringify(snapshot)); } catch (_) {}
    }
    // Draft edits stay live in memory; the storage write waits for a quiet moment and is
    // flushed on submit, session or page switches, blur and when the page is hidden.
    function persistSoon() {
      if (persistTimer !== null) global.clearTimeout(persistTimer);
      persistTimer = global.setTimeout(persist, 250);
    }
    function flushPersist() { if (persistTimer !== null) persist(); }
    function projectKey(id) { return id == null ? "" : id; }
    // A new conversation starts in the default workspace unless a project was picked for it.
    function draftProject(choice) {
      var projects = S.safeArray(page.projects);
      return choice && projects.some(function (item) { return item.id === choice; }) ? choice : S.defaultProjectID(page);
    }
    // Changing the project of the draft keeps its text and selections; project files stay behind.
    function moveDraftToProject(nextProject) {
      var previous = currentDraftKey(), draft = drafts[previous];
      projectID = nextProject;
      if (nextProject) draftProjectID = nextProject;
      navigationRevision++; sessionNavigation++; refreshPending();
      if (previous !== currentDraftKey()) {
        attachmentPaths = [];
        if (draft) draft.attachmentPaths = attachmentPaths;
        delete drafts[previous];
        if (M.retainsDraft(draft)) {
          if (M.retainsDraft(drafts[currentDraftKey()])) draftSlot = "draft:" + T.requestID();
          drafts[currentDraftKey()] = draft;
        } else if (M.retainsDraft(drafts[currentDraftKey()])) {
          loadDraft();
        }
      }
      persist(); updateAttachments();
    }
    function chooseDraftProject(id) {
      if (sessionID || pending || !id || id === projectID) return;
      moveDraftToProject(id); message = ""; render();
      if (onProjectChange) onProjectChange(id);
    }
    function updateProjectPicker() {
      var projects = S.safeArray(page.projects);
      D.selectOptions(view.project, projects.map(function (item) { return { id: item.id, title: item.title }; }), false);
      view.project.value = projectID || "";
      view.projectWrapper.hidden = !!sessionID || projects.length < 2;
    }
    function refreshPending() {
      pending = sessionID ? jobs.current(projectID, sessionID) : null;
      loading = !!pending && inFlight.has(pending.requestId);
      restoredPending = !!pending && !loading && !pending.error;
    }
    function currentDraftKey() { return JSON.stringify([sessionID ? projectID : draftProjectID, sessionID || draftSlot]); }
    function saveDraft(debounce) {
      var draft = { text: view.input.value, model: chosenModel, effort: chosenEffort,
        attachmentPaths: attachmentPaths.slice(), attachmentRefs: attachmentRefs.slice(),
        attachmentItems: attachmentItems.slice(), attachmentError: attachmentError, selectionEdited: draftSelectionEdited };
      var previous = drafts[currentDraftKey()];
      if (previous && previous.dispatchAttempts) draft.dispatchAttempts = previous.dispatchAttempts;
      if (!sessionID && permissionState.draftPreset) draft.permissionPreset = permissionState.draftPreset;
      if (!sessionID && !M.retainsDraft(draft)) delete drafts[currentDraftKey()];
      else drafts[currentDraftKey()] = draft;
      var modelChanged = rememberModel();
      if (debounce && !modelChanged && typeof global.setTimeout === "function") persistSoon();
      else persist();
    }
    function rememberModel() {
      var choice = modelChoices.find(function (item) { return item.id === chosenModel; });
      var value = M.rememberSelection(choice, chosenEffort, models);
      if (!value || JSON.stringify(value) === JSON.stringify(lastModel)) return false;
      lastModel = value;
      return true;
    }
    function loadDraft() {
      var draft = drafts[currentDraftKey()] || {};
      if (!sessionID && !M.retainsDraft(draft)) draft = {};
      view.input.value = draft.text || ""; attachmentPaths = S.safeArray(draft.attachmentPaths).slice();
      attachmentRefs = S.safeArray(draft.attachmentRefs).slice(); attachmentItems = S.safeArray(draft.attachmentItems).slice();
      attachmentError = draft.attachmentError || "";
      draftSelectionEdited = M.hasUserSelection(draft);
      var choice = M.initialSelection(draft, !!sessionID, lastModel || catalogDefault);
      chosenModel = choice.model; chosenExplicit = choice.explicit; chosenEffort = choice.effort;
      restoringSelection = !!sessionID && !chosenModel;
      updateModels(); S.autoGrowTextArea(view.input); updateAttachments();
      permissions.open(sessionID, draft.permissionPreset, connected && !creatingSession());
    }
    function followCatalogDefault() {
      if (!catalogDefault || lastModel || !M.followsDefault({ text: view.input.value,
        attachmentPaths: attachmentPaths, attachmentRefs: attachmentRefs, selectionEdited: draftSelectionEdited }, !!sessionID)) return;
      chosenModel = catalogDefault.model; chosenEffort = catalogDefault.effort; chosenExplicit = catalogDefault.explicit;
      updateModels(); saveDraft();
    }
    function loadFailure(kind, error) {
      loadFailures[kind] = error && error.message || "工作台加载失败，请重试。";
    }
    function loadingRead(kind, read) {
      if (loadingReads[kind]) return loadingReads[kind];
      var tracked = read().finally(function () { if (loadingReads[kind] === tracked) delete loadingReads[kind]; });
      loadingReads[kind] = tracked;
      return tracked;
    }
    function retryLoading() {
      var refreshModels = !!loadFailures.models || catalogFailures.length > 0;
      var refreshSessions = !!loadFailures.sessions;
      loadFailures = {}; message = "";
      if (!serviceConnected) {
        if (emit) emit("refresh", {});
      } else if (!connected) {
        if (!started) { engineFailed = false; activate(); }
      } else {
        if (refreshSessions || !directory.ready()) loadState("sessions", listSessions);
        if (!history.ready()) loadState("history", loadHistory);
        if (!loadComplete.models || refreshModels) loadState("models", function () { return listModels(undefined, refreshModels, !modelsLoaded); });
        if (!loadComplete.auth) loadState("auth", loadAuthentication);
        if (!loadComplete.pending) loadState("pending", loadPending);
        if (!loadComplete.permissions || !permissionState.ready) loadState("permissions", permissions.refresh);
      }
      render();
    }
    function loadState(kind, read) {
      var token = generation, authenticationRevision = authRevision;
      return loadingRead(kind, read).then(function () {
        if (!active || token !== generation) return;
        if (kind === "permissions" && permissionState.loading) return;
        if (kind === "permissions" && !permissionState.ready) {
          throw new Error(permissionState.error || "权限设置尚未就绪，请重试。");
        }
        loadComplete[kind] = true; delete loadFailures[kind];
      }).catch(function (error) {
        if (!active || token !== generation) return;
        if (kind === "auth" && authenticationRevision !== authRevision) return;
        loadComplete[kind] = false; loadFailure(kind, error); showError(error);
      }).finally(function () { if (active && token === generation) render(); });
    }
    function hasLoadFailure() {
      if (Object.keys(loadFailures).length) return true;
      var model = modelChoices.find(function (item) { return item.id === view.model.value; });
      return !!(model && model.pending && catalogFailures.some(function (item) { return item.id === model.provider; }));
    }
    function updateStartup() {
      if (!active || !projectInitialized || startupFinished) return;
      startupFinished = true;
      if (!configuration.storageKey && global.CodexBridgeDesktopStartup) global.CodexBridgeDesktopStartup.update({ status: "ready" });
    }
    function updateModels() {
      if (!modelsLoaded && !models.length && !chosenModel) return;
      modelChoices = M.choices(models, catalogFailures, chosenModel, Object.assign({ known: authKnown }, auth), chosenExplicit);
      D.selectOptions(view.model, modelChoices.map(function (choice) { return { id: choice.id, title: choice.title }; }), false);
      chosenModel = restoringSelection ? "" : M.selectedModel(modelChoices, chosenModel);
      view.model.value = chosenModel;
      var model = modelChoices.find(function (choice) { return choice.id === chosenModel; });
      if (model && !model.pending) chosenExplicit = true;
      var effort = M.efforts(model, chosenEffort); chosenEffort = effort.selected;
      D.selectOptions(view.effort, global.CodexBridgeDesktopDSHComposerView.localizeEfforts(effort.choices), false); view.effort.value = chosenEffort;
      view.effortWrapper.hidden = !effort.choices.length;
      if (rememberModel()) persist();
    }
    function updatePermissions() {
      var choices = permissionState.choices.length ? permissionState.choices : [{ id: "", title: "权限加载中" }];
      D.selectOptions(view.permission, choices, false); view.permission.value = permissionState.selected;
      view.permissionWrapper.hidden = false; validate();
      if (active && connected && !permissionState.loading) {
        if (permissionState.ready) { loadComplete.permissions = true; delete loadFailures.permissions; }
        else if (permissionState.error) loadFailure("permissions", new Error(permissionState.error));
        render();
      }
    }
    function updateAttachments() {
      var scope = JSON.stringify([projectID, sessionID, navigationRevision]);
      if (!attachmentView || attachmentScope !== scope) {
        var id = projectID, session = sessionID, revision = navigationRevision;
        var draftKey = currentDraftKey();
        attachmentScope = scope; attachmentDraft = { attachmentPaths: attachmentPaths, attachmentRefs: attachmentRefs,
          attachmentItems: attachmentItems, attachmentError: attachmentError, attachmentBusy: false };
        var draft = attachmentDraft;
        attachmentView = global.CodexBridgeDesktopDSHComposerView.attachments(view.attachmentSlot, draft, true, function () {
          if (id === projectID && session === sessionID && revision === navigationRevision) {
            attachmentPaths = draft.attachmentPaths; attachmentRefs = draft.attachmentRefs;
            attachmentItems = draft.attachmentItems; attachmentError = draft.attachmentError; saveDraft(); validate();
          } else {
            var savedDraft = drafts[draftKey] || {};
            savedDraft.attachmentPaths = draft.attachmentPaths.slice(); savedDraft.attachmentRefs = draft.attachmentRefs.slice();
            savedDraft.attachmentItems = draft.attachmentItems.slice(); savedDraft.attachmentError = draft.attachmentError;
            drafts[draftKey] = savedDraft; persist();
          }
        }, { projectID: id, list: view.attachmentList });
      } else {
        attachmentDraft.attachmentPaths = attachmentPaths; attachmentDraft.attachmentRefs = attachmentRefs;
        attachmentDraft.attachmentItems = attachmentItems; attachmentDraft.attachmentError = attachmentError;
        attachmentView.update();
      }
      if (attachmentView) attachmentView.setDisabled(!!pending);
    }
    function draftProjectIssue() {
      if (sessionID || !page.projectListIssue) return "";
      var known = S.safeArray(page.projects).some(function (item) { return item.id === projectID; });
      return known ? "" : page.projectListIssue;
    }
    function validate() {
      if (draftShortcuts) draftShortcuts.hidden = !canStartDraft() || !!view.input.value;
      var projectIssue = draftProjectIssue();
      var blocked = !!pending, invalid = view.input.value.indexOf("\u0000") >= 0 || new TextEncoder().encode(view.input.value).length > 32768;
      var model = modelChoices.find(function (choice) { return choice.id === view.model.value; });
      var modelPending = !!(!(orchestrator && orchestrator.active()) && model && model.pending);
      var loadingAuth = !!(!(orchestrator && orchestrator.active()) && model && model.provider === "chatgpt-siwc" && !loadComplete.auth);
      var offerChat = modelPending && (!auth.authenticated || !auth.planEnabled || model.provider === "chatgpt-siwc");
      var isSlashCommand = !running && !attachmentPaths.length && !attachmentRefs.length
        && actions.isCommand && actions.isCommand(view.input.value);
      var dispatch = dispatcher ? dispatcher.inspect(view.input.value, attachmentRefs.length) : noDispatch;
      view.send.disabled = blocked || loading || commandPreparing || !dispatch.active && (restoringSelection || loadingAuth)
        || !connected || !history.ready() || !permissionState.ready
        || !!sessionID && !directory.ready() || !sessionID && (!projectID || !!projectIssue)
        || permissionState.loading || permissionState.writing || !!permissionState.error || !!attachmentError
        || !!(attachmentDraft && attachmentDraft.attachmentBusy)
        || !isSlashCommand && !dispatch.active && !(orchestrator && orchestrator.active()) && (!view.model.value || !!(model && model.pending))
        || (!view.input.value.trim() && !attachmentPaths.length && !attachmentRefs.length) || invalid || dispatch.blocked;
      view.input.readOnly = !!dispatcher && dispatcher.busy(); view.model.disabled = blocked || running; view.effort.disabled = blocked || running;
      view.project.disabled = blocked || running;
      view.permission.disabled = !connected || blocked || running || permissionState.loading || permissionState.writing
        || !permissionState.choices.length || !!sessionID && !directory.get(sessionID);
      updateAttachments();
      view.modeWrapper.hidden = !running; view.mode.disabled = blocked;
      var recoverable = !!pending && !pending.verifying && !loading && (!!pending.error || restoredPending);
      var reloadConversation = !!history.failure(), retryLoad = hasLoadFailure();
      view.recovery.hidden = !recoverable && !reloadConversation && !retryLoad && !projectIssue; view.recover.hidden = view.recovery.hidden;
      view.recover.textContent = "恢复提交";
      if (reloadConversation) view.recover.textContent = "重新加载对话";
      else if (projectIssue) view.recover.textContent = "重新读取项目";
      else if (retryLoad) view.recover.textContent = "重试加载";
      view.edit.hidden = !recoverable || pending.phase === "prompt" && !pending.error;
      view.recover.disabled = reloadConversation ? !serviceConnected
        : !projectIssue && !retryLoad && (!recoverable || !connected || !history.ready() && pending.phase !== "create");
      view.edit.disabled = !recoverable;
      var hint = projectIssue || message;
      if (!hint && recoverable) hint = pending.error || "上一次提交尚未确认。";
      var invalidHint = "消息不能包含 NUL，且不能超过 32768 字节。";
      if (!hint && !serviceConnected) hint = "正在等待后台服务…";
      else if (!hint && !connected) hint = "正在连接工作台…";
      else if (!hint && !history.ready()) hint = "正在载入对话…";
      else if (!hint && !sessionID && !projectID) hint = "正在读取默认工作区…";
      else if (!hint && permissionState.error) hint = permissionState.error;
      else if (!hint && attachmentError) hint = attachmentError;
      else if (!hint && permissionState.loading) hint = "正在载入权限…";
      else if (!hint && dispatch.active) hint = invalid ? invalidHint : dispatch.hint || "";
      else if (!hint && !modelsLoaded) hint = "正在载入模型…";
      else if (!hint && loadingAuth) hint = "正在读取账号状态…";
      else if (!hint && !(orchestrator && orchestrator.active()) && !view.model.value) hint = "请连接模型。";
      else if (!hint && !(orchestrator && orchestrator.active()) && model && model.pending) hint = "所选模型暂不可用，请重新连接或选择其他模型。";
      else if (!hint && invalid) hint = invalidHint;
      view.setHint(hint); view.feedback.hidden = view.root.hidden;
      stop.hidden = !sessionID || !running;
      stop.disabled = !connected || stopManager.has(sessionID);
      stop.textContent = stopManager.has(sessionID) ? "停止中…" : "停止";
      restart.hidden = !engineFailed;
      restart.disabled = restarting; restart.textContent = restarting ? "重启中…" : "重启引擎";
      reconnect.hidden = !connected || !offerChat || auth.signingIn;
      customAPI.hidden = !connected || !modelPending;
      cancelLogin.hidden = !connected || !offerChat || !auth.signingIn;
      reconnect.disabled = !!chatModelRefresh;
      if (chatModelRefresh) reconnect.textContent = "刷新中…";
      else if (!auth.authenticated) reconnect.textContent = "使用 ChatGPT 登录";
      else if (!auth.planEnabled) reconnect.textContent = "切换 ChatGPT 账号";
      else reconnect.textContent = "刷新模型";
    }
    // Event batches and page patches arrive faster than frames; they share one render per frame.
    // Callers that need the result straight away (or leave the page) call render() itself,
    // which also settles a frame that is still waiting.
    function scheduleRender(streamOnly) {
      if (!active) return;
      if (!streamOnly) fullFrame = true;
      if (renderFrame) return;
      function flush() {
        renderFrame = 0;
        if (!active) return;
        if (fullFrame) render();
        else renderConversation();
      }
      if (typeof global.requestAnimationFrame !== "function") { flush(); return; }
      renderFrame = global.requestAnimationFrame(flush);
    }
    function renderConversation() {
      var transcript = history.snapshot();
      var project = S.safeArray(page.projects).find(function (item) { return item.id === projectID; });
      var queuedPending = pending && pending.wasRunning && pending.mode === "queue";
      var visiblePending = pending && !queuedPending && pending.projectID === projectID && (!sessionID || pending.sessionId === sessionID) ? pending : null;
      conversation.update(sessionID, project && project.title || "", transcript.records, transcript.streamText,
        visiblePending, transcript.streamReasoning, { projections: transcript.projections, running: running,
          streamTools: transcript.streamTools, hasMore: transcript.hasMore, loadingEarlier: history.loadingEarlier(), onLoadEarlier: loadEarlier });
      return transcript;
    }
    function render() {
      if (renderFrame) { global.cancelAnimationFrame(renderFrame); renderFrame = 0; }
      fullFrame = false;
      workspaceRecovery.setContext(projectID, sessionID, active && serviceConnected);
      directory.render({ projectID: projectID, sessionID: sidebarSessionID === undefined ? sessionID : sidebarSessionID, navigationActive: navigationActive,
        connected: connected, engineFailed: engineFailed, projects: page.projects, defaultProjectID: S.defaultProjectID(page) });
      updateProjectPicker();
      queue.setSession(sessionID, active && connected && !creatingSession() && history.ready() && directory.ready());
      var needsModel = !modelChoices.length;
      var showWelcome = connected && modelsLoaded && !sessionID && !pending && needsModel;
      welcome.update(showWelcome, needsModel, auth, message);
      conversation.root.hidden = showWelcome;
      view.root.hidden = false;
      var workspace = workspaceRequests.get(sessionID);
      workspacePrompt.hidden = !workspace;
      workspacePromptText.textContent = "此任务需要工作文件夹，选择后继续。";
      workspaceButton.disabled = bindingSessions.has(sessionID) || stopManager.has(sessionID);
      workspaceButton.textContent = bindingSessions.has(sessionID) ? "正在选择…" : "选择文件夹";
      var transcript = renderConversation();
      if (team) team.update({ sessionID: sessionID, root: !!sessionID && directory.ready() && (directory.get(sessionID) || {}).origin !== "subagent",
        ready: connected && history.ready() && !creatingSession(), running: running,
        projections: transcript.projections, records: transcript.records });
      if (orchestrator) {
        orchestrator.update({ sessionID: sessionID, draft: !sessionID, root: !!sessionID && directory.ready() && (directory.get(sessionID) || {}).origin !== "subagent",
          ready: connected && history.ready() && !creatingSession(), running: running, projections: transcript.projections,
          records: transcript.records, modelChoices: modelChoices, chosenModel: chosenModel });
        view.modelWrapper.hidden = orchestrator.active();
        view.effortWrapper.hidden = orchestrator.active() || !M.efforts(modelChoices.find(function (item) { return item.id === chosenModel; }), chosenEffort).choices.length;
      }
      // A draft's session doesn't exist in the service until session.create returns; reading its commands earlier is refused.
      actions.update({ sessionID: creatingSession() ? null : sessionID, projectID: projectID, connected: connected, running: running, pending: !!pending,
        title: directory.label(sessionID) });
      validate();
      updateStartup();
    }
    function listSessions() { return directory.list(); }
    function listModels(providerID, force, initial) {
      var request = ++modelRequest, requestedDefaultRevision = defaultRevision, requestGeneration = generation;
      var input = force ? { refresh: true } : {};
      if (initial) {
        var provider = null;
        try { provider = JSON.parse(chosenModel)[0]; } catch (_) {}
        input.priorityProvider = typeof provider === "string" ? provider : null;
      }
      modelRefresh = T.read("models.list:" + startupScope + ":" + requestGeneration, function () { return T.call("models.list", input); }).then(function (value) {
        if (request !== modelRequest || requestGeneration !== generation || !connected) return;
        models = M.mergedGroups(models, value);
        catalogFailures = S.safeArray(value && value.failures);
        modelsLoaded = true;
        loadComplete.models = true; delete loadFailures.models;
        if (requestedDefaultRevision === defaultRevision) {
          catalogDefault = M.defaultSelection(value, models, catalogFailures); followCatalogDefault();
        }
        if (!chosenModel && !restoringSelection && catalogDefault) {
          chosenModel = catalogDefault.model; chosenEffort = catalogDefault.effort; chosenExplicit = catalogDefault.explicit;
        }
        updateModels(); render();
      });
      function awaitCurrent(revision, pendingRefresh) {
        return pendingRefresh.then(function () {
          if (revision !== modelRequest) return awaitCurrent(modelRequest, modelRefresh);
          return modelChoices.filter(function (item) { return !item.pending && (typeof providerID !== "string" || item.provider === providerID); }).length;
        }, function (failure) {
          if (revision !== modelRequest) return awaitCurrent(modelRequest, modelRefresh);
          throw failure;
        });
      }
      return awaitCurrent(request, modelRefresh);
    }
    function loadPending() {
      var requestGeneration = generation, revision = workspaceRequests.version();
      return T.read("pending.list", function () { return T.call("pending.list", {}); }).then(function (value) {
        if (requestGeneration !== generation || !connected) return;
        var items = S.safeArray(value && value.items);
        interactions.replacePending(items.filter(function (item) { return item.type !== "workspace"; }));
        var workspaces = value && Array.isArray(value.workspaceRequests) ? value.workspaceRequests
          : items.filter(function (item) { return item.type === "workspace"; });
        if (workspaceRequests.replace(workspaces, revision)) render();
      });
    }
    function loadAuthentication() {
      var revision = authRevision, requestGeneration = generation;
      return T.read("auth.status:" + startupScope + ":" + requestGeneration, function () { return T.call("auth.status", {}); }).then(function (value) {
        if (revision !== authRevision || requestGeneration !== generation || !connected) return;
        var state = value && value.chatgpt || {};
        authKnown = true;
        auth = { authenticated: !!state.authenticated, signingIn: !!state.signingIn, planEnabled: !!state.planEnabled,
          availability: state.availability || "ready" };
        loadComplete.auth = true; delete loadFailures.auth;
        updateModels();
        render();
      });
    }
    function refreshChatModels() {
      if (chatModelRefresh) return chatModelRefresh;
      welcome.setRefreshing(true); message = "正在刷新模型…";
      chatModelRefresh = T.call("auth.refreshModels", {}).then(function () { return listModels(undefined, true); }).then(function () {
        if (message === "正在刷新模型…") message = "模型已刷新。";
      }).catch(showError).finally(function () {
        chatModelRefresh = null; welcome.setRefreshing(false); render();
      });
      render(); return chatModelRefresh;
    }
    function creatingSession() {
      return jobs.list().some(function (job) { return job.sessionId === sessionID && job.phase === "create"; });
    }
    function loadHistory(recoveryAttempt) {
      if (creatingSession()) { deferredHistorySession = sessionID; return Promise.resolve(); }
      return history.load(recoveryAttempt);
    }
    function loadEarlier() { return history.loadEarlier(); }
    function select(id, nextDraftProjectID, nextDraftSlot) {
      var target = directory.get(id);
      var nextProject = id ? target && target.projectID || null : draftProject(nextDraftProjectID);
      var slot = id ? "new" : nextDraftSlot || "new";
      var owner = nextProject || nextDraftProjectID || null;
      if (id === sessionID && nextProject === projectID && (id || slot === draftSlot && owner === draftProjectID)) return Promise.resolve();
      navigationRevision++; sessionNavigation++;
      if (mentions) mentions.hide();
      if (slashCommands) slashCommands.hide();
      saveDraft(); sessionID = id || null; projectID = nextProject; draftProjectID = owner; draftSlot = slot;
      refreshPending(); history.setSession(sessionID);
      delete loadFailures.history;
      running = !!(directory.get(sessionID) || {}).running;
      interactions.setSession(creatingSession() ? null : sessionID);
      if (sessionID && connected && !creatingSession()) stopManager.restore(sessionID);
      message = "";
      if (pending && pending.projectID === projectID && pending.sessionId === sessionID && pending.error) message = pending.error;
      selected[projectKey(projectID)] = sessionID; persist(); loadDraft(); render();
      if (paneObserver && paneObserver.sessionChanged) paneObserver.sessionChanged(sessionID);
      if (sessionID) return loadHistory().catch(showError);
      return Promise.resolve();
    }
    function openSession(id) {
      if (!active) return Promise.resolve();
      if (!connected) { pendingOpenSession = id; return Promise.resolve(); }
      if (id === sessionID) return history.ready() ? Promise.resolve() : loadHistory();
      if (!id) return select(null);
      var ticket = ++sessionNavigation, revision = navigationRevision;
      return listSessions().then(function () {
        if (!active || ticket !== sessionNavigation || revision !== navigationRevision) return;
        var item = directory.get(id);
        if (!item) throw new Error("找不到此会话，请刷新后重试。");
        return select(id);
      }).catch(function (error) {
        if (ticket === sessionNavigation) showError(error);
      });
    }
    function locateInConversation(id, reveal, missing) {
      function locate(attempt) {
        if (id !== sessionID) return;
        if (reveal()) return;
        if (attempt >= 10 || !history.snapshot().hasMore) {
          message = missing; render(); return;
        }
        var before = history.snapshot().beforeSeq;
        return loadEarlier().then(function () {
          if (history.snapshot().beforeSeq === before) return;
          return locate(attempt + 1);
        });
      }
      return locate(0);
    }
    function openSessionAt(id, seq) {
      return openSession(id).then(function () {
        return locateInConversation(id, function () { return conversation.revealSequence(seq); },
          "请继续加载更早的消息以查看匹配位置。");
      });
    }
    function locateAgent(id) {
      return locateInConversation(sessionID, function () { return conversation.revealAgent(id); },
        "当前历史中未找到该 Agent 的派发记录，请加载更早的消息。");
    }
    function newSession(nextProjectID, slot) {
      select(null, nextProjectID || null, slot);
      message = ""; render(); view.input.focus();
    }
    function newAgentDraft(options) {
      options = options || {};
      var project = options.projectID || S.defaultProjectID(page);
      var incoming = typeof options.input === "string" ? options.input : "";
      var available = agentDirectory && agentDirectory.list({ sessionID: null, projectID: project }) || [];
      var target = AgentMentions && AgentMentions.labels(available).find(function (entry) {
        return options.installationID ? entry.agent.installationID === options.installationID
          : options.providerID && entry.agent.providerID === options.providerID;
      });
      var requested = options.installationID || options.providerID || "";
      var fallback = String(options.providerID || options.installationID || "").replace(/[\]\n\r]/g, " ").trim();
      var token = target ? AgentMentions.tokenOf(target) : requested && fallback ? "@[" + fallback + "]" : "";
      var text = [token, incoming].filter(Boolean).join(" ");
      var current = drafts[JSON.stringify([project, "new"])];
      if (!sessionID && projectID === project && draftSlot === "new") {
        saveDraft(); current = drafts[JSON.stringify([project, "new"])];
      }
      var slot = current && M.retainsDraft(current) ? "agent:" + T.requestID() : "new";
      newSession(project, slot);
      view.input.value = text;
      if (options.permissionMode === "read-only" || options.permissionMode === "full") permissions.choose(options.permissionMode);
      if (requested && !target) message = "该 Agent 当前不可用，请在 @ 列表中重新选择。";
      saveDraft(); S.autoGrowTextArea(view.input); validate(); view.input.focus();
    }
    function selectProvider(providerID) {
      if (running || pending) return false;
      var model = M.firstAvailableForProvider(modelChoices, providerID);
      if (!model) return false;
      chosenModel = model.id; chosenEffort = ""; chosenExplicit = true; restoringSelection = false; draftSelectionEdited = true;
      updateModels(); saveDraft(); render();
      return true;
    }
    function showError(error) { message = error && error.message || "工作台操作失败。"; render(); }
    function showMessage(text) { message = text; render(); }
    function captureDispatch() {
      saveDraft();
      return { projectID: projectID, paths: attachmentPaths.slice() };
    }
    function dispatchAttempt(project, id, attemptKey, label) {
      var key = JSON.stringify([project, id]), draft = drafts[key] || {};
      var attempts = draft.dispatchAttempts || (draft.dispatchAttempts = {}), attempt = attempts[attemptKey];
      if (!attempt) {
        attempt = { operationID: T.requestID(), childID: T.requestID(), label: label };
        attempts[attemptKey] = attempt; drafts[key] = draft; persist();
      }
      return attempt;
    }
    // After a message to Agents: what remains of the draft (nothing, when every Agent took it).
    function finishDispatch(remaining, clearAttachments, settled) {
      var draft = drafts[currentDraftKey()];
      if (draft && draft.dispatchAttempts) {
        settled.forEach(function (key) { delete draft.dispatchAttempts[key]; });
        if (!Object.keys(draft.dispatchAttempts).length) delete draft.dispatchAttempts;
      }
      view.input.value = remaining;
      if (clearAttachments) { attachmentPaths = []; attachmentRefs = []; attachmentItems = []; attachmentError = ""; draftSelectionEdited = false; }
      saveDraft(); S.autoGrowTextArea(view.input); updateAttachments(); validate();
    }
    function modelSelection() {
      try { var values = JSON.parse(view.model.value); return { provider: values[0], model: values[1], reasoningEffort: view.effort.value || undefined }; }
      catch (_) { return null; }
    }
    async function ensureCommandSession(skipModel) {
      if (sessionID) return sessionID;
      if (!connected || commandPreparing || pending) throw new Error("会话正在准备中，请稍后重试。");
      var projectIssue = draftProjectIssue();
      if (projectIssue || !projectID) throw new Error(projectIssue || "默认工作区尚未就绪，请稍后重试。");
      var id = T.requestID(), project = projectID, revision = navigationRevision, slot = draftSlot;
      var preset = permissionState.selected, selection = modelSelection();
      commandPreparing = true; message = "正在准备会话…"; render();
      try {
        var created = await T.call("session.create", { sessionId: id, projectID: project });
        if (!created || created.sessionId !== id) throw new Error("会话身份未能确认，请重试。");
        if (preset) await permissions.apply(id, preset);
        if (selection && !skipModel) await T.call("session.selectModel", Object.assign({ sessionId: id }, selection));
        directory.upsert(id, project);
        var followsDraft = revision === navigationRevision && project === projectID && !sessionID;
        if (followsDraft) saveDraft();
        var oldKey = JSON.stringify([project, slot]), newKey = JSON.stringify([project, id]);
        if (drafts[oldKey]) { drafts[newKey] = drafts[oldKey]; delete drafts[oldKey]; }
        if (followsDraft) {
          sessionID = id;
          if (paneObserver && paneObserver.sessionChanged) paneObserver.sessionChanged(sessionID);
          selected[projectKey(projectID)] = id; history.setSession(id, true);
          interactions.setSession(id); permissions.open(id, null, connected); refreshPending();
          if (orchestrator) loadHistory().catch(showError);
          message = ""; persist(); render();
        }
        persist(); listSessions().catch(showError); return id;
      } finally { commandPreparing = false; render(); }
    }
    function ownsPendingView(job, origin) {
      return P.ownsJobView(job, origin, { projectID: projectID, sessionID: sessionID, revision: navigationRevision });
    }
    function followPendingSession(job, origin) {
      if (!ownsPendingView(job, origin) || sessionID === job.sessionId) return;
      sessionID = job.sessionId; history.setSession(sessionID, true); selected[projectKey(projectID)] = sessionID;
      if (paneObserver && paneObserver.sessionChanged) paneObserver.sessionChanged(sessionID);
      interactions.setSession(creatingSession() ? null : sessionID);
      refreshPending();
      permissions.open(sessionID, null, job.phase !== "permission" && job.phase !== "create" && connected); persist();
    }
    function finishJob(job) {
      if (!jobs.has(job)) return;
      jobs.remove(job); inFlight.delete(job.requestId);
      var showing = job.projectID === projectID && job.sessionId === sessionID;
      if (showing) { running = true; message = ""; }
      refreshPending(); persist(); render();
      listSessions().catch(showError);
      if (showing) { loadHistory().catch(showError); queue.refresh(); }
    }
    function operationFailed(job, operation) {
      job.verifying = false;
      job.error = operation && operation.phase === "cancelled" ? "消息已停止。" : "消息发送失败，请查看会话状态。";
      inFlight.delete(job.requestId); refreshPending(); persist(); render();
    }
    function submitPromptOperation(job) {
      var input = { sessionId: job.sessionId, requestId: job.requestId, text: job.text,
        mode: job.mode, attachmentPaths: job.attachmentPaths, attachmentRefs: job.attachmentRefs || [] };
      return T.call("operations.submit", { operationID: job.requestId, kind: "session.prompt", legacyPending: !!job.legacyPending,
        sessionID: job.sessionId, requestID: job.requestId, input: input }, { timeoutMs: 10000 }).then(function (result) {
        if (job.legacyPending && O.snapshot(result, job.requestId)) { delete job.legacyPending; persist(); }
        return result;
      });
    }
    function inspectOperation(job, result) { return recovery.inspect(job, result); }
    function reconcileJob(job, delay) { recovery.schedule(job, delay); }
    function sendPending(nextJob) {
      var job = nextJob || pending;
      if (!job || inFlight.has(job.requestId) || job === pending && !history.ready() && job.phase !== "create") return;
      var origin = { sessionID: sessionID, revision: navigationRevision,
        follow: projectID === job.projectID && sessionID === job.sessionId };
      delete job.error;
      inFlight.add(job.requestId); refreshPending();
      if (origin.follow) message = "正在发送…"; render();
      Promise.resolve().then(async function () {
        if (job.phase === "create") {
          var created = await T.call("session.create", { projectID: job.projectID, sessionId: job.sessionId });
          if (!created || created.sessionId !== job.sessionId) throw new Error("会话身份未能确认，请重试。");
          job.sessionId = created.sessionId; job.phase = job.permissionPreset ? "permission" : "select"; persist();
          directory.invalidateRead(); directory.upsert(job.sessionId, job.projectID);
          var jobKey = JSON.stringify([job.projectID, job.sessionId]);
          if (job.selection && !drafts[jobKey]) drafts[jobKey] = { text: "", model: JSON.stringify([job.selection.provider, job.selection.model]),
            effort: job.selection.reasoningEffort || "", attachmentPaths: [] };
          followPendingSession(job, origin);
          if (job.sessionId === sessionID) {
            interactions.setSession(sessionID);
            permissions.open(sessionID, null, job.phase !== "permission" && connected);
          }
          persist(); render(); listSessions().catch(showError);
          if (deferredHistorySession === job.sessionId) {
            deferredHistorySession = null;
            if (job.sessionId === sessionID) loadHistory().catch(showError);
          }
        }
        followPendingSession(job, origin);
        if (job.phase === "permission") {
          await permissions.apply(job.sessionId, job.permissionPreset);
          job.phase = "select"; persist();
        }
        if (job.phase === "select") {
          if (job.selection) {
            var result = await T.call("session.selectModel", Object.assign({ sessionId: job.sessionId }, job.selection));
            var selection = result && result.selected || job.selection;
            if (!result || !result.orchestrated) {
              defaultRevision++;
              catalogDefault = { model: JSON.stringify([selection.provider, selection.model]),
                effort: selection.reasoningEffort || "", explicit: true };
              followCatalogDefault(); render();
            }
          }
          job.phase = "prompt"; persist();
        }
        var result = await submitPromptOperation(job);
        if (!inspectOperation(job, result)) reconcileJob(job, 10000);
      }).catch(function (error) {
        if (job.phase === "prompt" && (!error.code || ["embedded_dsh_transport_timeout", "embedded_dsh_runtime", "service_unavailable"].includes(error.code))) {
          if (ownsPendingView(job, origin)) message = "";
          reconcileJob(job, 0); return;
        }
        if (jobs.has(job)) { job.error = error && error.message || "工作台操作失败。"; persist(); }
        if (ownsPendingView(job, origin) || job.projectID === projectID && job.sessionId === sessionID) showError(error);
        else if (message === "正在发送…") message = "";
      })
        .finally(function () { inFlight.delete(job.requestId); refreshPending(); render(); });
    }
    function submit() {
      if (view.send.disabled || pending) return;
      var text = view.input.value;
      inputRevision++;
      if (dispatcher && dispatcher.submit(text, attachmentRefs.length)) return;
      if (!running && !attachmentPaths.length && !attachmentRefs.length && actions.isCommand && actions.isCommand(text)) {
        view.input.value = ""; saveDraft(); S.autoGrowTextArea(view.input); validate();
        var origin = navigationRevision, submitted = inputRevision;
        actions.executeCommand(text).then(function (accepted) {
          if (accepted || origin !== navigationRevision || submitted !== inputRevision
              || view.input.value || composing || pending || attachmentPaths.length || attachmentRefs.length) return;
          view.input.value = text; saveDraft(); S.autoGrowTextArea(view.input); validate();
        });
        return;
      }
      var selection = running || orchestrator && orchestrator.active() ? null : modelSelection();
      pending = { projectID: projectID, sessionId: sessionID || T.requestID(), requestId: T.requestID(),
        text: text, selection: selection, mode: running ? view.mode.value : "queue",
        wasRunning: running, attachmentPaths: attachmentPaths.slice(), attachmentRefs: attachmentRefs.slice(),
        attachmentItems: attachmentItems.slice(), permissionPreset: sessionID ? null : permissionState.selected,
        phase: sessionID ? selection ? "select" : "prompt" : "create", originDraft: !sessionID };
      jobs.add(pending);
      restoredPending = false;
      view.input.value = ""; attachmentPaths = []; attachmentRefs = []; attachmentItems = []; attachmentError = ""; draftSelectionEdited = false;
      permissions.releaseDraft();
      saveDraft();
      if (!sessionID) {
        var job = pending;
        directory.upsert(job.sessionId, job.projectID);
        followPendingSession(job, { sessionID: null, revision: navigationRevision, follow: true });
        job.originDraft = false;
      }
      updateAttachments(); persist(); sendPending();
    }
    function applyEvents(value, resynchronize) {
      if (!value || typeof value.cursor !== "number") return;
      cursor = value.cursor;
      var refreshSessions = !!value.reset || resynchronize, refreshHistory = refreshSessions;
      var refreshModels = false, refreshPermissions = false, refreshQueue = false, refreshPendingList = false;
      var streamOnly = !refreshSessions, streamChanged = false;
      S.safeArray(value.events).forEach(function (item) {
        if (item.type !== "assistant-stream") streamOnly = false;
        if (item.type === "recovery.pending" || /^workspace\.(recovery|merge)/.test(item.type || "")) workspaceRecovery.refresh();
        if (item.type === "runtime.failed") {
          failEngine(new Error(item.payload && item.payload.message || "工作台引擎已退出。"));
          return;
        }
        interactions.receive(item);
        if (conversation.receive) conversation.receive(item);
        if (item.type === "workspace.required" && item.payload) {
          workspaceRequests.apply(item);
        }
        if (item.type === "pending.changed") refreshPendingList = true;
        if (eventListener) eventListener(item);
        if (item.type === "auth.changed") {
          authRevision++;
          authKnown = true;
          loadComplete.auth = true; delete loadFailures.auth;
          auth = { authenticated: !!(item.payload && item.payload.authenticated), signingIn: !!(item.payload && item.payload.signingIn),
            planEnabled: !!(item.payload && item.payload.planEnabled), availability: item.payload && item.payload.availability || "ready" };
          if (!auth.authenticated && !auth.signingIn) {
            models = models.filter(function (group) { return group.id !== "chatgpt-siwc"; });
          }
          updateModels();
          if (item.payload && item.payload.error) message = item.payload.error;
          else message = "";
          if (!eventListener || configuration.storageKey) refreshModels = true;
        }
        if ((item.type === "models.changed" || item.type === "community.models.changed")
            && (!eventListener || configuration.storageKey)) refreshModels = true;
        if (item.type === "models.refreshFailed" && item.payload && item.payload.message) message = item.payload.message;
        if (item.type === "session/title" || item.type === "session/created" || item.type === "status") refreshSessions = true;
        if (!item.sessionID || item.sessionID === sessionID) {
          var change = history.receive(item);
          if (change.resync) refreshHistory = true;
          if (change.changed) streamChanged = true;
          if (item.type === "context.changed") refreshHistory = true;
          if (item.type === "model/selection" && !pending && item.payload && item.payload.provider && item.payload.model) {
            chosenModel = JSON.stringify([item.payload.provider, item.payload.model]);
            chosenEffort = item.payload.reasoningEffort || ""; chosenExplicit = true; restoringSelection = false;
            draftSelectionEdited = false; updateModels(); saveDraft();
          }
          if (item.type === "permission/preset" || item.type === "sandbox/mode" || item.type === "approval/policy") refreshPermissions = true;
          if (["turn/end", "agent/inbox/spliced"].includes(item.type)
            || item.type === "assistant-stream" && item.payload && item.payload.type === "end") refreshHistory = true;
          if (item.type === "agent/inbox/spliced") refreshQueue = true;
          if (item.type === "status") {
            running = item.payload && item.payload.status === "running";
            if (!running) stopManager.observe(sessionID, running);
          }
        }
      });
      // The queue reads the connection state that render() hands it, so it needs the sync render.
      if (refreshQueue) render();
      else if (!streamOnly || refreshHistory) scheduleRender(false);
      else if (streamChanged) scheduleRender(true);
      if (refreshHistory && sessionID) loadHistory().catch(showError);
      if (refreshQueue) queue.refresh();
      if (refreshSessions) listSessions().catch(showError);
      if (refreshModels) listModels().catch(showError);
      if (refreshPermissions && !pending) permissions.refresh().catch(showError);
      if (value.reset || resynchronize || refreshPendingList) loadPending().catch(showError);
    }
    function clearPollRetry() {
      if (pollTimer) global.clearTimeout(pollTimer);
      pollTimer = null;
    }
    function clearRecoveryTimers() {
      recovery.clearTimers();
    }
    function beginPolling() {
      if (!connected || pollingGeneration === generation) return;
      pollingGeneration = generation; poll(generation);
    }
    function poll(token, retries) {
      if (!active || token !== generation) return;
      retries = retries || 0;
      var request = paneObserver ? paneObserver.pollEvents(cursor)
        : T.call("events", { after: cursor, timeoutMs: 20000 }, { timeoutMs: 30000 });
      request.then(function (value) {
        if (!active || token !== generation) return;
        applyEvents(value, retries > 0); poll(token);
      }).catch(function (error) {
        if (!active || token !== generation) return;
        if (error.code === "busy" && error.retryable === true) {
          pollTimer = global.setTimeout(function () {
            pollTimer = null; poll(token, Math.min(retries + 1, 5));
          }, Math.min(4000, 250 * Math.pow(2, retries)));
          return;
        }
        failEngine(error);
      });
    }
    function failEngine(error) {
      clearPollRetry();
      loadFailure("engine", error);
      started = false; connected = false; directory.invalidate(); engineFailed = true; generation++; showError(error);
    }
    function activate() {
      if (started || !active || !serviceConnected) return;
      started = true; var token = ++generation;
      T.read("startup.status:" + startupScope + ":" + token, function () {
        if (!active || token !== generation) return null;
        return T.call("status", {}, { startup: true });
      }).then(function () {
        if (!active || token !== generation) return;
        connected = true; engineFailed = false; delete loadFailures.engine; message = "";
        loadComplete = {}; render();
        var historyRead = loadState("history", loadHistory);
        function initialModels() {
          if (active && token === generation) return loadState("models", function () { return listModels(undefined, false, true); });
        }
        if (sessionID && !chosenModel) historyRead.then(initialModels);
        else initialModels();
        if (!creatingSession()) loadState("permissions", permissions.refresh);
        loadState("sessions", listSessions);
        if (pendingOpenSession) {
          var requestedSession = pendingOpenSession; pendingOpenSession = null;
          openSession(requestedSession).catch(showError);
        }
        global.setTimeout(function () {
          if (!active || token !== generation) return;
          loadState("auth", loadAuthentication); loadState("pending", loadPending);
          jobs.list().forEach(function (job) {
            if (job.requiresManualRecovery) return;
            if (job.phase === "prompt" && !job.legacyPending) reconcileJob(job, 0);
            else if (!inFlight.has(job.requestId)) sendPending(job);
          });
          stopManager.resume();
          if (sessionID && !creatingSession()) stopManager.restore(sessionID);
          beginPolling();
        }, 0);
      }).catch(function (error) {
        if (token !== generation) return;
        failEngine(error);
      });
    }
    function update(nextPage, nextEmit, enabled, nextServiceConnected, workbenchDisabled, connections) {
      page = nextPage || {}; emit = nextEmit; T.configure(emit);
      if (agentDirectory) agentDirectory.setDraft(connections);
      if (workbenchDisabled) {
        var changed = false;
        jobs.list().forEach(function (job) {
          if (requireManualRecovery(job)) changed = true;
        });
        if (changed) persist();
      }
      nextServiceConnected = !!nextServiceConnected;
      if (serviceConnected !== nextServiceConnected) serviceGeneration++;
      if (serviceConnected && !nextServiceConnected) {
        if (T.invalidateStartup) T.invalidateStartup();
        clearPollRetry(); clearRecoveryTimers(); generation++; started = false; connected = false; directory.invalidate();
        loadFailures = {}; loadingReads = {}; loadComplete = {};
        if (engineFailed) message = "";
        engineFailed = false; history.disconnect();
      }
      serviceConnected = nextServiceConnected;
      var activeChanged = active !== enabled;
      var nextProject = draftProject(draftProjectID);
      if (!projectInitialized) {
        projectInitialized = true;
        history.setSession(null); loadDraft(); interactions.setSession(null);
      }
      if (!sessionID && nextProject !== projectID) {
        if (composing) {
          deferredUpdate = [nextPage, nextEmit, enabled, nextServiceConnected, workbenchDisabled, connections];
          if (!activeChanged) return;
        } else {
          moveDraftToProject(nextProject);
        }
      }
      if (activeChanged) {
        flushPersist();
        clearPollRetry(); if (!enabled) clearRecoveryTimers();
        active = enabled; generation++; started = false;
        loadingReads = {};
        interactions.setActive(active);
      }
      if (active && serviceConnected && !engineFailed && !restarting) { activate(); }
      if (activeChanged || active) render();
    }
    function addAttachment(id, path) {
      if (id !== projectID || pending || running || !/\.(png|jpe?g|webp)$/i.test(path)) return false;
      if (attachmentPaths.indexOf(path) < 0) {
        if (attachmentPaths.length >= 8) return false;
        attachmentPaths.push(path);
      }
      attachmentError = "";
      updateAttachments(); saveDraft(); validate(); return true;
    }
    function inputChanged() {
      inputRevision++; message = ""; saveDraft(true); S.autoGrowTextArea(view.input); validate();
      if (mentions) mentions.update();
      if (slashCommands) slashCommands.update();
    }
    view.input.addEventListener("input", inputChanged);
    view.input.addEventListener("click", function () { if (mentions) mentions.update(); if (slashCommands) slashCommands.update(); });
    view.input.addEventListener("paste", function (event) {
      var files = Array.from(event.clipboardData && event.clipboardData.files || []);
      if (!files.length || !attachmentView || !attachmentView.importFiles) return;
      event.preventDefault();
      var text = event.clipboardData.getData("text/plain");
      if (text) {
        view.input.setRangeText(text, view.input.selectionStart, view.input.selectionEnd, "end");
        saveDraft(true); S.autoGrowTextArea(view.input); validate();
      }
      attachmentView.importFiles(files);
    });
    view.root.addEventListener("dragover", function (event) {
      if (event.dataTransfer && Array.from(event.dataTransfer.types || []).includes("Files")) event.preventDefault();
    });
    view.root.addEventListener("drop", function (event) {
      var files = Array.from(event.dataTransfer && event.dataTransfer.files || []);
      if (!files.length || !attachmentView || !attachmentView.importFiles) return;
      event.preventDefault(); attachmentView.importFiles(files);
    });
    view.input.addEventListener("blur", flushPersist);
    if (typeof global.addEventListener === "function") {
      global.addEventListener("blur", flushPersist);
      global.addEventListener("pagehide", flushPersist);
    }
    if (global.document && typeof global.document.addEventListener === "function") {
      global.document.addEventListener("visibilitychange", function () {
        if (global.document.visibilityState === "hidden") flushPersist();
      });
    }
    view.input.addEventListener("compositionstart", function () { composing = true; });
    view.input.addEventListener("compositionend", function () {
      composing = false; saveDraft();
      if (draftShortcuts) draftShortcuts.hidden = !canStartDraft() || !!view.input.value;
      if (deferredUpdate) { var next = deferredUpdate; deferredUpdate = null; update(next[0], next[1], next[2], next[3], next[4], next[5]); }
    });
    view.input.addEventListener("keydown", function (event) {
      if (mentions && mentions.keydown(event)) return;
      if (slashCommands && slashCommands.keydown(event)) return;
      if (event.key === "Enter" && !event.shiftKey && !composing && !global.CodexBridgeDesktopPageSupport.isIMEKeyEvent(event)) { event.preventDefault(); submit(); }
    });
    view.model.addEventListener("change", function () { chosenModel = view.model.value; chosenEffort = ""; chosenExplicit = !!chosenModel; restoringSelection = false; draftSelectionEdited = true; updateModels(); saveDraft(); validate(); });
    view.effort.addEventListener("change", function () { chosenEffort = view.effort.value; draftSelectionEdited = true; saveDraft(); });
    view.project.addEventListener("change", function () { chooseDraftProject(view.project.value); });
    view.permission.addEventListener("change", function () {
      permissions.choose(view.permission.value); if (!sessionID) saveDraft();
    });
    view.send.addEventListener("click", submit);
    workspaceButton.addEventListener("click", function () {
      var id = sessionID, request = workspaceRequests.get(id);
      if (!id || !request || bindingSessions.has(id)) return;
      bindingSessions.add(id); render();
      T.call("workspace.pick", { sessionId: id }, { timeoutMs: 3600000 }).then(function (result) {
        if (!result || result.cancelled) {
          return T.call("session.cancelProjectSelection", { sessionId: id, requestId: request.requestId,
            toolCallId: request.toolCallId }).then(function () { workspaceRequests.remove(id); });
        }
        if (!result.projectID) throw new Error("未取得工作文件夹，请重试。");
        return T.call("session.bindProject", { sessionId: id, projectID: result.projectID,
          requestId: request.bindRequestId, toolCallId: request.toolCallId }).then(function () {
          directory.setProject(id, result.projectID);
          jobs.list().forEach(function (job) { if (job.sessionId === id) job.projectID = result.projectID; });
          workspaceRequests.remove(id);
          if (id === sessionID) {
            saveDraft();
            var previous = currentDraftKey(), draft = drafts[previous], oldProject = projectID;
            projectID = result.projectID;
            if (draft) { drafts[currentDraftKey()] = draft; delete drafts[previous]; }
            if (selected[projectKey(oldProject)] === id) delete selected[projectKey(oldProject)];
            selected[projectKey(projectID)] = id; message = "正在继续任务…"; refreshPending();
          }
          persist(); listSessions().catch(showError);
        });
      }).catch(function (error) { if (id === sessionID) showError(error); }).finally(function () {
        bindingSessions.delete(id); render();
      });
    });
    view.recover.addEventListener("click", function () {
      if (!history.failure()) {
        if (draftProjectIssue()) { if (emit) emit("refresh", {}); return; }
        if (hasLoadFailure()) { retryLoading(); return; }
        if (pending && pending.requiresManualRecovery) { delete pending.requiresManualRecovery; persist(); }
        if (pending && pending.phase === "prompt" && !pending.error) reconcileJob(pending, 0);
        else sendPending();
        return;
      }
      if (!serviceConnected) return;
      history.clearFailure(); message = "正在重新加载对话…";
      loadHistory().catch(showError); render();
    });
    view.edit.addEventListener("click", function () {
      if (!pending || pending.phase === "prompt" && !pending.error) return;
      var job = pending, target = job.phase === "create" ? null : job.sessionId;
      var draftKey = JSON.stringify([job.projectID, target || "new"]), draft = drafts[draftKey] || {};
      draft.text = job.text; draft.attachmentPaths = S.safeArray(job.attachmentPaths).slice();
      draft.attachmentRefs = S.safeArray(job.attachmentRefs).slice(); draft.attachmentItems = S.safeArray(job.attachmentItems).slice(); draft.attachmentError = "";
      if (job.selection) { draft.model = JSON.stringify([job.selection.provider, job.selection.model]); draft.effort = job.selection.reasoningEffort || ""; draft.selectionEdited = true; }
      if (!target && job.permissionPreset) draft.permissionPreset = job.permissionPreset;
      drafts[draftKey] = draft; jobs.remove(job); message = ""; refreshPending(); persist();
      if (job.projectID !== projectID) {
        selected[projectKey(job.projectID)] = target; persist(); select(target, job.projectID);
      } else if (target !== sessionID) select(target);
      else loadDraft();
      render(); view.input.focus();
    });
    stop.addEventListener("click", function () { stopManager.stop(sessionID); });
    reconnect.addEventListener("click", function () {
      if (auth.authenticated && auth.planEnabled) { refreshChatModels(); return; }
      if (openSettings) openSettings(auth.authenticated ? "chatgpt-add" : "chatgpt");
    });
    customAPI.addEventListener("click", function () { if (openSettings) openSettings("api"); });
    cancelLogin.addEventListener("click", function () { T.call("auth.cancel", {}).catch(showError); });
    function restartEngine() {
      if (restarting) return Promise.resolve(false);
      restarting = true;
      var serviceToken = serviceGeneration;
      clearPollRetry();
      generation++; started = false; connected = false; directory.invalidate(); history.disconnect();
      message = "正在重启工作台引擎…"; render();
      return T.call("runtime.restart", {}, { timeoutMs: 60000 }).then(function () {
        cursor = 0; started = false; engineFailed = false;
        if (active && serviceConnected) { activate(); }
      }).catch(function (failure) {
        if (serviceToken === serviceGeneration) failEngine(failure);
        throw failure;
      }).finally(function () {
        restarting = false;
        if (active && serviceConnected && !engineFailed) { activate(); }
        render();
      });
    }
    restart.addEventListener("click", function () { restartEngine().catch(function () {}); });
    updateAttachments();
    return { root: root, sidebar: sidebar, toolbarContext: toolbarContext, toolbarActions: toolbarActions, searchRoot: search && search.root,
      update: update, newSession: newSession, newAgentDraft: newAgentDraft,
      addAttachment: addAttachment, refreshModels: listModels, refreshSessions: listSessions,
      currentSessionID: function () { return sessionID; }, showError: showError,
      navigationIdentity: function () { return JSON.stringify([sessionID, projectID, navigationRevision]); },
      currentProjectID: function () { return projectID; }, openSession: openSession,
      toggleSearch: function () { if (search) search.toggle(); },
      setNavigationActive: function (value) { navigationActive = value; },
      selectProvider: selectProvider,

      setBottomInset: function (value) { conversation.setBottomInset(value); },
      focus: function () { if (!view.root.hidden) view.input.focus(); },
      restart: restartEngine,
      setEventListener: function (listener) { eventListener = listener; },
      setSubagentsListener: function (listener) { subagentsListener = listener; },
      setPaneObserver: function (observer) { paneObserver = observer; },
      setSessionChoiceHandler: function (handler) { sessionChoiceHandler = handler; },
      setNewSessionChoiceHandler: function (handler) { newSessionChoiceHandler = handler; },
      savedSessionID: function () { return saved.activeSessionID; },
      sessionDirectoryReady: directory.ready,
      selectPaneSession: function (item) {
        pendingOpenSession = null;
        directory.seed(item);
        return select(item.sessionId);
      },
      revealPaneSequence: openSessionAt,
      showPaneDraft: function () {
        pendingOpenSession = null; sessionNavigation++;
        if (sessionID) select(null);
      },
      resetPaneDraft: function () {
        select(null, null, draftSlot);
        delete drafts[currentDraftKey()];
        loadDraft(); persist(); render(); view.input.focus();
      },
      setSidebarSession: function (id) { if (sidebarSessionID !== id) { sidebarSessionID = id; render(); } },
      sessionItems: function () { return directory.items(); },
      childItems: function () { return interactions.children ? interactions.children() : []; },
      mountChildPane: function (id, host) { return interactions.mountChild && interactions.mountChild(id, host); },
      releaseChildPane: function (id) { if (interactions.releaseChild) interactions.releaseChild(id); },
      interaction: interaction, subagents: subagents, teamBoard: team && team.board };
  }
  global.CodexBridgeDesktopEmbeddedDSH = { create: create, pauseSavedOperations: pauseSavedOperations };
}(window));
