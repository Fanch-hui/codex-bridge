(function (global) {
  "use strict";
  function selection(value) {
    return value === null || !!value && typeof value === "object" &&
      typeof value.provider === "string" && !!value.provider && typeof value.model === "string" && !!value.model &&
      (value.reasoningEffort === undefined || typeof value.reasoningEffort === "string" && !!value.reasoningEffort);
  }
  function normalize(value) {
    if (!value || typeof value.enabled !== "boolean" || !["plan", "execute"].includes(value.mode) ||
      !selection(value.planner) || !selection(value.executor)) return null;
    return { enabled: value.enabled, mode: value.mode, planner: value.planner, executor: value.executor };
  }
  function fold(projections, records) {
    var state = normalize(projections && projections.values && projections.values.orchestrator);
    if (!state) return null;
    var baseline = Number.isSafeInteger(projections.asOfSeq) ? projections.asOfSeq : -1;
    (records || []).map(function (row) { return row && row.event; })
      .filter(function (event) { return event && Number.isSafeInteger(event.seq) && event.seq > baseline; })
      .sort(function (a, b) { return a.seq - b.seq; }).forEach(function (event) {
        if (event.type !== "plugin:dsh-plugin-orchestrator/state") return;
        var next = normalize(event.data);
        if (next) state = next;
      });
    return state;
  }
  var api = { fold: fold };
  global.CodexBridgeDesktopEmbeddedDSHOrchestratorState = api;
  if (typeof module !== "undefined" && module.exports) module.exports = api;
}(typeof window === "undefined" ? globalThis : window));
