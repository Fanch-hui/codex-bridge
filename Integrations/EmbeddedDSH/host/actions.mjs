import { RuntimeAdmission } from './runtime-admission.mjs';
import { Events } from './events.mjs';
import { ModelSettings } from './settings.mjs';
import { Sessions } from './sessions.mjs';
import { McpServers } from './mcp.mjs';
import { BridgeAgents } from './bridge-agents.mjs';
import { listingFor } from './agent-listing.mjs';
import { AuthState } from './auth-state.mjs';
import { ModelCatalog, ModelSelectionProvenance } from './model-catalog.mjs';
import { randomUUID } from 'node:crypto';
import { ClientTransport } from './client-transport.mjs';
import { ClientEventResponder } from './client-event-responder.mjs';
import { ClientActivity } from './client-activity.mjs';
import { SessionScopes } from './session-scopes.mjs';
import { SessionProjectBinding } from './session-project-binding.mjs';
import { PendingQuestions } from './pending-questions.mjs';
import { sessionContent } from './session-content.mjs';
import { SessionContentCache } from './session-content-cache.mjs';
import { importSkills } from './skill-import.mjs';
import { invalidateBridgeSkills } from './bridge-skills.mjs';
import { SessionSearch } from './session-search.mjs';
import { ConfigurationActivation, pluginApplication } from './configuration-activation.mjs';
import { PluginOperations } from './plugin-operations.mjs';
import { ScheduleOperations } from './schedule-operations.mjs';
import { WorkspaceWrites } from './workspace-writes.mjs';
import { ExternalWriteLeases } from './external-write-leases.mjs';
import { ExternalRootHolds } from './external-root-holds.mjs';
import { WorkspaceRecoveryActions } from './workspace-recovery-actions.mjs';
import { ProviderConnections } from './provider-connections.mjs';
import { ContextPolicy, contextPolicySymbol } from './context-policy.mjs';
import { cancelNativeSubagentInput } from './native-subagent-inputs.mjs';
import { stopWithScopes } from './session-stop.mjs';
import { setTeamMode } from './team-mode.mjs';
import { orchestratorSettings, saveOrchestratorSettings, setOrchestrator, setOrchestratorRole, orchestratorEnabled } from './orchestrator.mjs';
import { importTask } from './task-import.mjs';
import { confirmedResponses } from '../node_modules/dsh-plugin-chatgpt-siwc/lib/provider/durability.js';

const providerNamespaces = new Set(['llm-pi-ai', 'llm-deepseek', 'llm-deepseek-account', 'deepseek-account']);

const nativePluginWrites = new Set(['pluginManager/installBundle', 'pluginManager/setBundleEnabled',
  'pluginManager/setPluginEnabled', 'pluginManager/removeBundle', 'pluginManager/setVersionExemption']);

export class Actions {
  constructor(ctx, rpc, home, contextPolicy, sharedProviders) {
    this.ctx = ctx;
    this.rpc = rpc;
    this.sharedProviders = sharedProviders;
    this.events = new Events(ctx, rpc);
    this.contextPolicy = contextPolicy ?? new ContextPolicy(ctx, home, () => {});
    this.contextPolicy.attach(ctx, (id, type, payload) => this.events.emit(id, type, payload));
    globalThis[contextPolicySymbol] = this.contextPolicy;
    this.removeContextModelListener = ctx.on('session/event', (session, event) => {
      if (event.type === 'model/selection') this.contextPolicy.modelChanged(session.id);
    }, { global: true });
    this.activation = new ConfigurationActivation(home, (id, type, payload) => this.events.emit(id, type, payload));
    this.pluginOperations = new PluginOperations(ctx, home, this.activation,
      (id, type, payload) => this.events.emit(id, type, payload));
    this.modelSelection = new ModelSelectionProvenance(ctx);
    this.settings = new ModelSettings(ctx);
    this.connections = sharedProviders ? { start() {}, invalidate() {}, dispose() {} } : new ProviderConnections(ctx, this.settings, providerID => {
      this.catalog.invalidate();
      this.events.emit(undefined, 'models.changed', { providerID: providerID ?? '' });
    });
    this.catalog = sharedProviders ? { invalidate() {}, dispose() {} } : new ModelCatalog(ctx, providerID => this.events.emit(undefined, 'models.changed', { providerID }),
      { defaultIsExplicit: () => this.modelSelection.isExplicit(), modelDefaults: () => this.settings.modelDefaults(),
        prepareProvider: id => this.connections.prepareProvider(id),
        providerPending: id => this.connections.isProviderPending(id) });
    this.auth = sharedProviders ? { stop() {} } : new AuthState(ctx.chatgptSiwc, state => {
      if (!state.signingIn) this.catalog.invalidate();
      this.events.emit(undefined, 'auth.changed', state);
    });
    this.removeCatalogListener = ctx.on('llm/adapters-updated', () => {
      this.catalog.invalidate();
      this.events.emit(undefined, 'models.changed', { providerID: '' });
    }, { global: true });
    this.removeModelListener = ctx.on('llm/models-updated', providerID => {
      this.connections.invalidate(providerID);
      this.catalog.invalidate();
      this.events.emit(undefined, 'models.changed', { providerID: providerID ?? '' });
    }, { global: true });
    this.sessions = new Sessions(ctx, rpc, home);
    this.sessions.contextPolicy = this.contextPolicy;
    this.writes = new WorkspaceWrites(ctx, this.sessions, home,
      id => this.events.emit(id, 'workspace.writeAvailable', {}),
      (id, status) => this.events.emit(id, 'workspace.recovery.changed', { status }));
    this.sessions.writes = this.writes;
    this.runtimeAdmission = new RuntimeAdmission(ctx, this.sessions);
    this.writes.runtimeAdmission = this.runtimeAdmission;
    this.externalLeases = new ExternalWriteLeases(this.writes, (id, type, payload) => this.events.emit(id, type, payload));
    this.externalRoots = new ExternalRootHolds(this.sessions);
    this.writes.checkProjectWrite = sessionID => this.rpc.request('bridge/workspaceWrite', { sessionID });
    this.workspaceRecovery = new WorkspaceRecoveryActions(this.writes, this.sessions);
    this.contentCache = new SessionContentCache(home);
    this.sessionSearch = new SessionSearch(ctx, this.sessions);
    this.scopes = new SessionScopes(ctx, home, (id, type, payload) => this.events.emit(id, type, payload));
    this.sessions.scopes = this.scopes;
    this.scheduleOperations = new ScheduleOperations(ctx, this.sessions, home);
    this.projectBinding = new SessionProjectBinding(ctx, this.sessions, this.scopes, this.scheduleOperations);
    this.client = new ClientTransport(ctx, this.scopes);
    this.client.contextPolicy = this.contextPolicy;
    this.client.streams.contextPolicy = this.contextPolicy;
    this.activity = new ClientActivity(ctx, this.sessions, this.client,
      (id, type, payload) => this.events.emit(id, type, payload), this.scheduleOperations);
    this.clientEvents = new ClientEventResponder(ctx);
    this.mcp = new McpServers(ctx, rpc, home);
    this.bridgeAgents = new BridgeAgents(ctx, rpc, home, this.sessions);
    this.sessions.bridgeAgents = this.bridgeAgents;
    this.persistedQuestions = new PendingQuestions(ctx, home, (id, type, payload) => this.events.emit(id, type, payload));
  }
  async call(action, p = {}, signal) {
    const ctx = this.ctx;
    if (this.sharedProviders) {
      if (action === 'provider.refresh') return this.sharedProviders.refresh();
      if (action === 'providerSession.confirmedResponses') {
        if (!p.sessionID || p.options?.sessionId !== p.sessionID || !ctx.sessions.get(p.sessionID)) {
          throw new Error('Workbench session is unavailable.');
        }
        return { ids: [...await confirmedResponses(ctx.sessions, { ...p.options, signal }, p.context)] };
      }
      if (action === 'configuration.status') {
        await this.verifyRestartedPlugins();
        const provider = await this.sharedProviders.call('settings.get', {}, signal);
        return { ...this.activation.snapshot(), models: provider.activation,
          activePluginInstalls: this.pluginOperations.activeCount(), pluginOperations: this.pluginOperations.recoverable() };
      }
      if (action === 'models.list') return this.listSharedModels(p, signal);
      if (action.startsWith('connections.') || action.startsWith('auth.') ||
          ['models.discover', 'settings.get', 'settings.save', 'settings.remove'].includes(action)) {
        return this.sharedProviders.call(action, p, signal);
      }
      if (action === 'client.rpc' && (p.endpoint?.startsWith('settings/') || p.endpoint?.startsWith('credentials/'))) {
        this.client.updateScope(p.scope);
        return this.sharedClientRpc(p, signal);
      }
    }
    if (action.startsWith('connections.')) return this.connections.call(action, p);
    if (action.startsWith('workspace.recovery.')) return this.workspaceRecovery.call(action, p);
    if (action.startsWith('client.')) this.client.updateScope(p.scope);
    switch (action) {
      case 'client.graph': return this.client.graph();
      case 'client.workspacePath': return this.client.scope.workspacePath(p.workspaceId);
      case 'client.workspaceSessionPath': return this.client.workspaceSessionPath(p.sessionId);
      case 'client.workspaceMutate': return this.client.workspaceMutate(p);
      case 'client.bundle': return this.client.bundle(p);
      case 'client.rpc': {
        if (!nativePluginWrites.has(p.endpoint)) return this.client.rpc(p, signal);
        return this.activation.run('plugins', () => this.client.rpc(p, signal),
          result => result.ok ? pluginApplication(result.value) : 'failed');
      }
      case 'client.activity': return this.activity.call(p, signal);
      case 'client.stream.open': return this.client.streams.open(p);
      case 'client.stream.send': return this.client.streams.send(p);
      case 'client.stream.close': return this.client.streams.close(p);
      case 'client.stream.poll': return this.client.streams.poll(p, signal);
      case 'status': return { ready: true, engineVersion: '0.2.2-rc.5',
        capabilities: { durableAdmission: globalThis[Symbol.for('codex-bridge.durable-session-admission')] === true,
          boundedContentRead: typeof ctx.get('sessionPersistence')?.bridgeReadEvent === 'function', titleSearch: true } };
      case 'events': return this.events.poll(p, signal);
      case 'context.get': return this.contextPolicy.get(p, signal);
      case 'context.set': return this.contextPolicy.set(p);
      case 'context.bind': return this.contextPolicy.bind(p);
      case 'runtime.reserve': return this.runtimeAdmission.reserve(p);
      case 'runtime.release': return this.runtimeAdmission.cancel(p);
      case 'workspace.acquire': return this.writes.acquireForSession(p, signal);
      case 'workspace.release': return this.writes.releaseForSession(p);
      case 'workspace.cancel': return this.writes.cancelForSession(p);
      case 'workspace.status': return this.writes.statusForSession(p);
      case 'subagent.lease': return this.externalLeases.call(p);
      case 'subagent.root': return this.externalRoots.call(p);
      case 'subagent.deliveries': return this.announceDeliveries(p);
      case 'pending.list': return this.pending(signal);
      case 'configuration.status': {
        await this.verifyRestartedPlugins();
        return { ...this.activation.snapshot(), activePluginInstalls: this.pluginOperations.activeCount(),
          pluginOperations: this.pluginOperations.recoverable() };
      }
      case 'schedule.preview': return this.activity.preview(p.change);
      case 'schedule.create': return this.scheduleOperations.create(p);
      case 'schedule.createStatus': return this.scheduleOperations.createStatus(p);
      case 'schedule.pause': return this.scheduleOperations.pause(p);
      case 'schedule.resume': return this.scheduleOperations.resume(p);
      case 'schedule.catchUp': return this.scheduleOperations.catchUp(p);
      case 'schedule.discardMissed': return this.scheduleOperations.discardMissed(p);
      case 'session.list': return this.sessions.list(signal);
      case 'session.importTask': return importTask(ctx, this.contextPolicy, p);
      case 'session.create': {
        if (p.scope === 'chatOnly') await this.scopes.set(p.sessionId, p.scope);
        const result = await ctx.sessionController.create({ cwd: p.cwd, ...(p.sessionId ? { sessionId: p.sessionId } : {}),
          ...(p.agentPreset ? { agentPreset: p.agentPreset } : {}) });
        if (p.scope === 'chatOnly' && result.sessionId !== p.sessionId) {
          await this.scopes.set(result.sessionId, 'chatOnly');
          throw new Error('Session creation returned an unexpected identity');
        }
        await this.contextPolicy.bind({ sessionId: result.sessionId,
          contextSessionId: p.contextSessionId === undefined ? result.sessionId : p.contextSessionId });
        return result;
      }
      case 'session.scope': {
        if (p.contextSessionId !== undefined) await this.contextPolicy.bind({ sessionId: p.sessionId, contextSessionId: p.contextSessionId });
        return this.scopes.set(p.sessionId, p.scope);
      }
      case 'session.bindingSnapshot': {
        const agent = await this.sessions.agent(p.sessionId);
        const selection = agent.model.current();
        return { modelSelection: { ...selection }, permissionPreset: ctx.permissionPresets.current(agent.session),
          scope: this.scopes.isChatOnly(p.sessionId) ? 'chatOnly' : 'project', cwd: agent.session.header.cwd };
      }
      case 'session.bindProject': {
        if (p.contextSessionId !== undefined) {
          await this.contextPolicy.bind({ sessionId: p.sessionId, contextSessionId: p.contextSessionId });
          await this.contextPolicy.bind({ sessionId: p.targetSessionId, contextSessionId: p.contextSessionId });
        }
        return this.projectBinding.bind(p);
      }
      case 'session.cancelBinding': return this.projectBinding.cancel(p);
      case 'session.continueProject': return this.projectBinding.continue(p);
      case 'session.cancelProjectSelection': {
        await stopWithScopes(this.sessions, this.scopes, p.sessionId);
        return { accepted: true };
      }
      case 'session.rename': return ctx.sessionController.rename(p);
      case 'session.fork': {
        const fork = await ctx.sessionController.fork(p);
        await this.contextPolicy.bind({ sessionId: fork.sessionId, contextSessionId: fork.sessionId });
        return fork;
      }
      case 'session.history': return this.sessions.history(p, signal);
      case 'session.queue': return this.sessions.queue(p.sessionId);
      case 'session.content': return sessionContent(ctx, p, signal, this.contentCache);
      case 'session.search': return this.sessionSearch.search(p, signal);
      case 'session.receipt': return this.sessions.receipt(p);
      case 'session.resumePending': return this.sessions.resumePending(p);
      case 'session.selectModel': return this.selectModel(p, signal);
      case 'session.setTeamMode': return setTeamMode(ctx, this.sessions, p);
      case 'session.setOrchestrator': return setOrchestrator(ctx, this.sessions, p);
      case 'session.setOrchestratorRole': return setOrchestratorRole(ctx, this.sessions, p);
      case 'orchestrator.settings.get': return orchestratorSettings(ctx);
      case 'orchestrator.settings.save': return saveOrchestratorSettings(ctx, p);
      case 'session.updateQueue':
        return this.sessions.withExecution(p.sessionId, () => ctx.sessionController.updateQueue(p));
      case 'commands.list': return { items: ctx.commands.list(p.sessionId ? await this.sessions.agent(p.sessionId) : undefined) };
      case 'commands.execute': {
        const value = await this.sessions.withExecution(p.sessionId,
          agent => ctx.commands.execute(agent, p.line, p.submittedAttachments ?? [], signal));
        return value === undefined ? {} : { value };
      }
      case 'session.prompt': {
        const result = await this.sessions.prompt(p, signal);
        this.reconcile(p.sessionId);
        return result;
      }
      case 'session.stop': return stopWithScopes(this.sessions, this.scopes, p.sessionId);
      case 'session.stopStatus': return this.sessions.stopStatus(p.sessionId);
      case 'models.list': return this.catalog.list({ refresh: p.refresh === true, priorityProvider: p.priorityProvider });
      case 'models.discover': return { models: await ctx.llm.discoverModels('llm-pi-ai', {
        ...(p.provider ? { provider: p.provider } : {}), baseURL: p.baseURL,
        api: p.protocol === 'responses' ? 'openai-responses' : 'openai-completions',
        ...(p.apiKey ? { apiKey: p.apiKey } : {})
      }, signal) };
      case 'skills.list': return ctx.sessionSkillCatalog.list({ sessionId: p.sessionId }, signal);
      case 'skills.import': return importSkills(p);
      case 'skills.invalidate': invalidateBridgeSkills(); return { invalidated: true };
      case 'settings.get': return { ...await this.settings.get(), activation: this.activation.get('models') };
      case 'settings.save': return { ...await this.activation.run('models', () => this.updateModels(() => this.settings.save(p))),
        activation: this.activation.get('models') };
      case 'settings.remove': return { ...await this.activation.run('models', () => this.updateModels(() => this.settings.remove(p.id))),
        activation: this.activation.get('models') };
      case 'mcp.list': return { ...this.mcp.list(), activation: this.activation.get('mcp') };
      case 'mcp.save': return { ...await this.activation.run('mcp', () => this.mcp.save(p)), activation: this.activation.get('mcp') };
      case 'mcp.remove': return { ...await this.activation.run('mcp', () => this.mcp.remove(p.id)), activation: this.activation.get('mcp') };
      case 'mcp.setEnabled': return { ...await this.activation.run('mcp', () => this.mcp.setEnabled(p.id, p.enabled)), activation: this.activation.get('mcp') };
      case 'auth.status': return { chatgpt: await this.auth.snapshot() };
      case 'auth.begin': return this.beginAuth(() => ctx.chatgptSiwc.beginSignIn());
      case 'auth.addAccount': return this.beginAuth(() => ctx.chatgptSiwc.addAccount());
      case 'auth.cancel': return this.finishAuth(() => ctx.chatgptSiwc.cancelSignIn());
      case 'auth.signOut': return this.finishAuth(() => ctx.chatgptSiwc.signOut());
      case 'auth.switchAccount': return this.finishAuth(() => ctx.chatgptSiwc.switchAccount(p.accountId));
      case 'auth.removeAccount': return this.finishAuth(() => ctx.chatgptSiwc.removeAccount(p.accountId));
      case 'auth.refreshModels': return this.refreshAuth();
      case 'auth.setBackgroundAllowed': {
        if (typeof p.allowed !== 'boolean') throw new Error('Invalid background access choice.');
        const status = await ctx.chatgptSiwc.setBackgroundAllowed(p.allowed);
        this.auth.publish(status);
        return status;
      }
      case 'plugins.list': {
        await this.verifyRestartedPlugins();
        return { bundles: await ctx.pluginManager.listBundles(), plugins: await ctx.pluginManager.listPlugins(),
          activation: this.activation.get('plugins') };
      }
      case 'plugins.beginInstall': return this.pluginOperations.begin(p);
      case 'plugins.installStatus': return this.pluginOperations.snapshot(p.requestId);
      case 'plugins.cancelInstall': return this.pluginOperations.cancel(p.requestId);
      case 'plugins.dismissInstall': return this.pluginOperations.dismiss(p.requestId);
      case 'plugins.install': return this.activation.run('plugins', () => this.installPlugin(p.spec, p.requestId, signal), pluginApplication);
      case 'plugins.update': return this.activation.run('plugins', () => this.installPlugin(`${p.name}@latest`, p.requestId, signal), pluginApplication);
      case 'plugins.enable': return this.activation.run('plugins', () => p.kind === 'bundle'
        ? ctx.pluginManager.setBundleEnabled(p.id, p.enabled) : ctx.pluginManager.setPluginEnabled(p.id, p.enabled), pluginApplication);
      case 'plugins.remove': return this.activation.run('plugins', () => ctx.pluginManager.removeBundle(p.name), pluginApplication);
      case 'approval.answer': return this.events.answer('approval', p);
      case 'question.answer': return this.answerQuestion(p);
      case 'subagents.list': return this.subagents(p.sessionId, signal);
      case 'subagents.history': return this.subagentHistory(p);
      case 'subagents.agents': return this.bridgeAgents.agentsFor(await this.sessions.rootID(p.sessionId));
      case 'subagents.receipt': return this.bridgeAgents.receipt(p.sessionId, p.childId, p.requestId);
      case 'subagents.cancelInput': return this.cancelSubagentInput(p, signal);
      case 'subagents.control': return this.controlSubagent(p, signal, this.sessions.stopGate.revision(p.sessionId));
      case 'permissions.get': return this.permissions(p.sessionId, signal);
      case 'permissions.set': {
        const agent = await this.sessions.agent(p.sessionId);
        const rootID = await this.sessions.rootID(p.sessionId);
        if (this.sessions.groups.has(rootID) || agent.status !== 'idle') throw new Error('Cannot change permissions while the session is running');
        ctx.permissionPresets.set(agent.session, p.presetId);
        return this.permissions(p.sessionId);
      }
      default: throw new Error(`Unknown action: ${action}`);
    }
  }
  async listSharedModels(p, signal) {
    if (p?.refresh === true) await this.sharedProviders.refresh();
    const initialCommunity = this.sharedProviders.communityGroups();
    const initialCommunityIDs = new Set(initialCommunity.map(group => group.id));
    const request = typeof p?.priorityProvider === 'string'
      && (initialCommunityIDs.has(p.priorityProvider) || p.priorityProvider.startsWith('community.'))
      ? { ...p, priorityProvider: undefined } : p;
    const result = await this.sharedProviders.call('models.list', request, signal);
    const community = this.sharedProviders.communityGroups();
    const communityIDs = new Set(community.map(group => group.id));
    return {
      ...result,
      failures: Array.isArray(result.failures)
        ? result.failures.filter(item => !communityIDs.has(item?.id))
        : result.failures,
      groups: [...result.groups, ...community],
      routableProviders: [...result.routableProviders, ...community.map(group => group.id)],
      default: { ...this.ctx.agentDefaultModel.currentSelection() },
      defaultIsExplicit: await this.modelSelection.isExplicit()
    };
  }
  async sharedClientRpc(p, signal) {
    const { endpoint, payload, channel, scope } = p;
    if (channel !== '/api' || scope?.globalOnly === true) return this.client.rpc(p, signal);
    if (endpoint === 'settings/openSettingsDocument') throw new Error('请在 Bridge 中管理供应商设置。');
    if (endpoint === 'settings/describe') {
      const [local, remote] = await Promise.all([this.client.rpc(p, signal),
        this.sharedProviders.call('provider.client.rpc', { endpoint, payload }, signal)]);
      if (!local.ok || !remote.ok) return local.ok ? remote : local;
      local.value.namespaces = [...local.value.namespaces.filter(item => !providerNamespaces.has(item.ns)),
        ...remote.value.namespaces.filter(item => providerNamespaces.has(item.ns))];
      return local;
    }
    if (endpoint.startsWith('credentials/') || endpoint.startsWith('settings/') && providerNamespaces.has(payload?.args?.ns)) {
      const result = await this.sharedProviders.call('provider.client.rpc', { endpoint, payload }, signal);
      if (result.ok && ['credentials/set', 'credentials/unset'].includes(endpoint)) {
        this.ctx.credentials.notifyUpdated(payload.args.ref);
      }
      return result;
    }
    return this.client.rpc(p, signal);
  }
  async selectModel(params, signal) {
    if (await orchestratorEnabled(this.ctx, params.sessionId, signal)) {
      const agent = await this.sessions.agent(params.sessionId);
      return { selected: { ...agent.model.current() }, orchestrated: true };
    }
    const result = await this.ctx.sessionController.selectModel(params);
    // The upstream session operation persists the default asynchronously.
    await this.ctx.agentDefaultModel.saveSelection(result.selected);
    await this.modelSelection.markExplicit();
    return result;
  }
  async beginAuth(operation) {
    this.auth.stop();
    const status = await operation();
    this.auth.start(status);
    return status;
  }
  async finishAuth(operation) {
    this.auth.stop();
    const status = await operation();
    this.auth.stop();
    this.auth.publish(status);
    return status;
  }
  async refreshAuth() {
    const status = await this.ctx.chatgptSiwc.refreshModels();
    if (!this.auth.isWatching) this.auth.publish(status);
    return status;
  }
  async updateModels(operation) {
    const result = await operation();
    this.catalog.invalidate();
    return result;
  }
  async verifyRestartedPlugins() {
    const state = this.activation.get('plugins');
    if (state.status !== 'restart-required' && !(state.status === 'unknown' && state.verificationPending)) return;
    if (this.pluginVerification) return this.pluginVerification;
    const task = this.verifyPluginInventory();
    this.pluginVerification = task;
    try { await task; } finally { if (this.pluginVerification === task) this.pluginVerification = undefined; }
  }
  async verifyPluginInventory() {
    try {
      const [bundles, plugins] = await Promise.all([this.ctx.pluginManager.listBundles(), this.ctx.pluginManager.listPlugins()]);
      const failed = bundles.some(bundle => bundle.enabled && bundle.error) ||
        plugins.some(plugin => plugin.enabled && plugin.fiberPhase === 'failed');
      const pending = plugins.some(plugin => plugin.enabled && ['loading', 'pending'].includes(plugin.fiberPhase));
      let status = 'applied';
      if (failed) status = 'failed';
      else if (pending) status = 'unknown';
      await this.activation.completeRestart('plugins', status);
    } catch (error) {
      await this.activation.completeRestart('plugins', 'unknown');
      process.stderr.write(`Plugin activation verification failed: ${error.message}\n`);
    }
  }
  async dispose() {
    this.bridgeAgents.delivery.dispose();
    this.bridgeAgents.removeNoticeHook?.();
    await this.activity.dispose();
    await this.contentCache.dispose();
    this.scopes.dispose();
    this.externalLeases.dispose();
    this.runtimeAdmission.dispose();
    this.writes.dispose();
    await this.persistedQuestions.dispose();
    await this.pluginOperations.dispose();
    await this.connections.dispose();
    this.sharedProviders?.dispose();
    this.removeCatalogListener(); this.removeModelListener(); this.auth.stop(); this.catalog.dispose(); this.client.dispose(); this.clientEvents.dispose();
    this.removeContextModelListener();
    if (globalThis[contextPolicySymbol] === this.contextPolicy) delete globalThis[contextPolicySymbol];
  }
  async installPlugin(spec, requestId = randomUUID(), signal) {
    signal?.throwIfAborted();
    const cancel = () => { void this.ctx.pluginManager.cancelInstall(requestId).catch(error => process.stderr.write(`DSH plugin cancellation failed: ${error.message}\n`)); };
    signal.addEventListener('abort', cancel, { once: true });
    try { return await this.ctx.pluginManager.installBundle(spec, { requestId }); }
    finally { signal.removeEventListener('abort', cancel); }
  }
  reconcile(sessionId) { void this.bridgeAgents.reconcile(sessionId); }
  async pending(signal) {
    const items = [...this.events.pending.values()].map(({ sessionID, type, payload }) => ({ sessionID, type, payload }));
    items.push(...this.scopes.items());
    signal?.throwIfAborted();
    for (const item of this.persistedQuestions.items()) {
      if (!items.some(other => other.sessionID === item.sessionID && other.type === 'question' && other.payload.callId === item.payload.callId)) items.push(item);
    }
    return { items };
  }
  async answerQuestion(p) {
    if (this.events.pending.has(p.requestId)) return this.events.answer('question', p);
    const pending = this.persistedQuestions.find(p.requestId);
    if (!pending) throw new Error('Question is no longer pending');
    const agent = await this.sessions.agent(pending.sessionID);
    let meta = (await this.sessions.inspect(pending.sessionID)).meta;
    while (meta.origin === 'subagent' && meta.parentSession) meta = (await this.sessions.inspect(meta.parentSession)).meta;
    const rootAgent = meta.id === pending.sessionID ? agent : await this.sessions.agent(meta.id);
    const { group, generation } = await this.sessions.begin(meta.id, rootAgent);
    try {
      if (!this.ctx.userQuestions.answer(agent, pending.callId, { answers: p.answers })) throw new Error('Question is no longer pending');
      this.persistedQuestions.remove(pending.sessionID, pending.callId);
      return { accepted: true };
    } finally {
      setImmediate(() => void agent.whenIdle().then(() => this.sessions.settle(meta.id, rootAgent, group, generation)));
    }
  }
  async subagents(id, signal) {
    const result = await this.sessions.listChildren(id, signal);
    const connected = result.items.some(item => item.mode === 'external')
      ? new Map((await this.bridgeAgents.list(id)).children.map(child => [child.childID, child])) : new Map();
    for (const item of result.items) {
      const child = connected.get(item.childId);
      if (child) Object.assign(item, listingFor(child));
      else {
        item.workspaceMode = 'shared';
        if (item.mode === 'continuable') item.capabilities = { canSend: true, canSteer: true,
          canQueue: true, canContinue: true, canStop: item.status === 'running', canAnswer: false };
      }
    }
    return result;
  }
  /** The Service announced finished results of a root; they are handed to the session now. */
  announceDeliveries(p) {
    if (typeof p.rootSessionID !== 'string' || !p.rootSessionID) throw new Error('A root session is required');
    this.reconcile(p.rootSessionID);
    return { accepted: true };
  }
  async subagentHistory(p) {
    const { rounds } = await this.bridgeAgents.list(p.sessionId);
    const round = [...rounds].reverse().find(row => row.childID === p.childId && row.kind !== 'steer' &&
      row.taskID && (!p.taskID || row.taskID === p.taskID));
    if (!round) throw new Error('Bridge subagent not found');
    return this.rpc.request('bridge/subagent', { operation: 'get', rootSessionID: p.sessionId,
      childID: p.childId, requestID: round.requestID, taskID: round.taskID,
      ...(p.limit === undefined ? {} : { limit: p.limit }),
      ...(p.beforeMessageID === undefined ? {} : { beforeMessageID: p.beforeMessageID }) });
  }
  async cancelSubagentInput(p, signal) {
    if (![p.sessionId, p.childId, p.requestId].every(value => typeof value === 'string' && value)) {
      throw new Error('Session, child, and request IDs are required');
    }
    const child = (await this.sessions.listChildren(p.sessionId, signal)).items.find(item => item.childId === p.childId);
    if (!child) {
      const receipt = await this.bridgeAgents.receipt(p.sessionId, p.childId, p.requestId);
      if (receipt.state === 'notFound') return { state: 'unknown' };
      return this.bridgeAgents.cancelInput(p.sessionId, p.childId, p.requestId);
    }
    if (child.mode === 'external') return this.bridgeAgents.cancelInput(p.sessionId, p.childId, p.requestId);
    if (child.mode !== 'continuable') return { state: 'unknown' };
    return cancelNativeSubagentInput(this.ctx, this.sessions, p.childId, p.requestId);
  }
  async permissions(id, signal) {
    const catalog = this.ctx.permissionPresets.catalog();
    let selected = catalog.defaultPreset;
    if (id) {
      const observation = await this.ctx.sessionQuery.observeSession(id, { projectionMode: 'all', signal });
      try {
        selected = observation.projections?.values?.permissions?.currentValue;
        if (typeof selected !== 'string' || !selected) throw new Error('Session permissions are unavailable');
      } finally { observation[Symbol.dispose](); }
    }
    return { presets: catalog.options.map(option => ({ id: option.value, name: option.name })),
      selected };
  }
  async assertCurrentRun(p) {
    const child = (await this.bridgeAgents.list(p.sessionId)).children.find(item => item.childID === p.childId);
    if (!child?.taskID || (p.taskID && p.taskID !== child.taskID) || (p.runID && p.runID !== child.snapshot?.runID)) {
      throw new Error('The subagent has moved to a different task or run');
    }
  }
  async controlSubagent(p, signal, revision) {
    // The child does not exist yet: the user is handing a message to a connected agent.
    if (p.operation === 'dispatch') return this.bridgeAgents.dispatch(p, revision);
    const items = (await this.sessions.listChildren(p.sessionId, signal)).items;
    const child = items.find(item => item.childId === p.childId);
    if (!child) throw new Error('Subagent not found');
    if (child.mode === 'external' && p.operation === 'send' && p.requestId &&
        (await this.bridgeAgents.receipt(p.sessionId, p.childId, p.requestId)).state !== 'notFound') {
      return this.bridgeAgents.send(p.childId, p.text, p.requestId, p.sessionId,
        { delivery: p.delivery, attachmentPaths: p.attachmentPaths, repairConflict: p.repairConflict,
          expectedTaskID: p.taskID, expectedRunID: p.runID });
    }
    // Before a stopped session resumes for a send, so a stale one does not wake it.
    if (child.mode === 'external' && (p.taskID || p.runID)) await this.assertCurrentRun(p);
    if (p.operation === 'send') await this.sessions.stopGate.resume(p.sessionId, revision);
    if (child.mode === 'external') {
      if (p.operation === 'stop') return this.bridgeAgents.stop(p.childId, p.sessionId,
        { expectedTaskID: p.taskID, expectedRunID: p.runID });
      if (p.operation === 'send') return this.bridgeAgents.send(p.childId, p.text, p.requestId, p.sessionId,
        { delivery: p.delivery, attachmentPaths: p.attachmentPaths, repairConflict: p.repairConflict,
          expectedTaskID: p.taskID, expectedRunID: p.runID });
    }
    if (p.operation === 'stop') {
      this.ctx.subagents.interrupt(p.childId, { kind: 'user', parentSessionId: child.parentSessionId });
      return { accepted: true };
    }
    if (p.operation === 'send') {
      if (p.attachmentPaths?.length) throw new Error('Native subagents do not support attachment paths');
      const agent = await this.sessions.agent(child.parentSessionId);
      const rootAgent = p.sessionId === child.parentSessionId ? agent : await this.sessions.agent(p.sessionId);
      const { group, generation } = await this.sessions.begin(p.sessionId, rootAgent);
      try {
        await this.ctx.subagents.prompt({ parentSessionId: child.parentSessionId, childSessionId: p.childId,
          mode: 'continuable', delivery: p.delivery ?? 'steer', requestId: p.requestId ?? randomUUID(),
          content: [{ type: 'text', text: p.text }] }, signal);
        this.reconcile(p.sessionId);
        return { accepted: true };
      } finally { setImmediate(() => void this.sessions.settle(p.sessionId, rootAgent, group, generation)); }
    }
    throw new Error('Unknown subagent operation');
  }
}
