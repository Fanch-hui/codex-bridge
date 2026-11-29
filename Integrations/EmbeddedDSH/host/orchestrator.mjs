function service(ctx) {
  const value = ctx.get('orchestrator');
  if (!value) throw new Error('当前引擎不支持双模型编排。');
  return value;
}

export function orchestratorSettings(ctx) {
  return service(ctx).getSettings();
}

export async function saveOrchestratorSettings(ctx, payload) {
  const orchestrator = service(ctx);
  try {
    return await orchestrator.saveSettings({
      planner: payload?.planner, executor: payload?.executor,
      enableForNewSessions: payload?.enableForNewSessions, reviewInterval: payload?.reviewInterval,
      planRefusedTools: orchestrator.getSettings().planRefusedTools
    });
  } catch (error) {
    if (error?.name === 'ZodError') throw new Error('双模型编排设置无效，请检查后重试。', { cause: error });
    throw error;
  }
}

export async function setOrchestrator(ctx, sessions, payload) {
  if (typeof payload?.sessionId !== 'string' || !payload.sessionId || typeof payload.enabled !== 'boolean') {
    throw new Error('双模型编排设置无效，请重试。');
  }
  const orchestrator = service(ctx), agent = await sessions.agent(payload.sessionId);
  try {
    await orchestrator.setEnabled(agent, payload.enabled);
  } catch (error) {
    const messages = {
      '请先在 Orchestrator 插件设置里选择规划模型和执行模型。': '请先选择规划模型和执行模型。',
      '请等当前回合结束后再开启 Orchestrator。': '请等当前回合结束后再开启双模型编排。'
    };
    if (messages[error?.message]) throw new Error(messages[error.message], { cause: error });
    throw error;
  }
  return { enabled: payload.enabled, modelSelection: { ...agent.model.current() } };
}

export async function setOrchestratorRole(ctx, sessions, payload) {
  const selection = payload?.selection;
  if (typeof payload?.sessionId !== 'string' || !payload.sessionId ||
      !['planner', 'executor'].includes(payload.role) || !selection || typeof selection !== 'object' ||
      typeof selection.provider !== 'string' || !selection.provider || typeof selection.model !== 'string' || !selection.model ||
      (selection.reasoningEffort !== undefined && (typeof selection.reasoningEffort !== 'string' || !selection.reasoningEffort)) ||
      Object.keys(selection).some(key => !['provider', 'model', 'reasoningEffort'].includes(key))) {
    throw new Error('双模型编排设置无效，请重试。');
  }
  const orchestrator = service(ctx), agent = await sessions.agent(payload.sessionId);
  return orchestrator.setRole(agent, payload.role, selection);
}

export async function orchestratorEnabled(ctx, sessionId, signal) {
  if (!ctx.get('orchestrator')) return false;
  const projections = await ctx.sessionController.projections({ sessionId }, signal);
  return projections.values.orchestrator?.enabled === true;
}
