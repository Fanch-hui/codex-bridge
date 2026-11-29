(function (global) {
  "use strict";
  var S = global.CodexBridgeDesktopPageSupport, D = global.CodexBridgeDesktopFormDraft;
  var M = global.CodexBridgeDesktopEmbeddedDSHModels, State = global.CodexBridgeDesktopEmbeddedDSHOrchestratorState;
  function key(selection) { return selection ? JSON.stringify([selection.provider, selection.model]) : ""; }
  function create(options) {
    var toggle = S.button("", null, {}, null, "small message-composer-icon dsh-composer-team");
    toggle.appendChild(S.icon("point.3.connected.trianglepath.dotted"));
    toggle.setAttribute("aria-label", "双模型编排");
    var roles = S.node("div", "dsh-composer-orchestrator-roles");
    var fields = {};
    var context = {}, settings = null, state = null, busy = false, readSequence = 0, currentKey = null;
    ["planner", "executor"].forEach(function (role) {
      var field = S.selectField(role === "planner" ? "规划模型" : "执行模型", "", [], function () { changeRole(role); }, "dsh-composer-choice");
      field.wrapper.querySelector("label").hidden = true;
      field.control.setAttribute("aria-label", role === "planner" ? "规划模型" : "执行模型");
      fields[role] = field; roles.appendChild(field.wrapper);
    });
    function active() {
      return context.draft ? !!(settings && settings.enableForNewSessions && settings.planner && settings.executor)
        : !!(state && state.enabled);
    }
    function choices(selected) {
      var list = (context.modelChoices || []).filter(function (item) { return !item.pending; })
        .map(function (item) { return { id: item.id, title: item.title }; });
      if (selected && !list.some(function (item) { return item.id === selected; })) {
        var ids = JSON.parse(selected); list.push({ id: selected, title: ids[1] + " · 暂不可用" });
      }
      return list;
    }
    function selection(value) {
      var ids = JSON.parse(value), model = (context.modelChoices || []).find(function (item) { return item.id === value; });
      var effort = M.efforts(model, "").selected;
      return { provider: ids[0], model: ids[1], ...(effort ? { reasoningEffort: effort } : {}) };
    }
    function sync() {
      var enabled = active();
      toggle.hidden = !(context.draft || context.root);
      toggle.disabled = !context.ready || !!context.running || busy || (!context.draft && !state);
      toggle.title = context.running ? "回合结束后可切换" : "双模型编排";
      toggle.setAttribute("aria-pressed", String(enabled)); toggle.setAttribute("aria-busy", String(busy));
      roles.hidden = !enabled;
      ["planner", "executor"].forEach(function (role) {
        var selected = key(state && state[role] || settings && settings[role]);
        D.selectOptions(fields[role].control, choices(selected), false);
        fields[role].control.value = selected; fields[role].control.disabled = !context.ready || !!context.running || busy;
        fields[role].wrapper.dataset.active = String(!!context.running && !!state &&
          (role === "planner" ? state.mode === "plan" : state.mode === "execute"));
      });
    }
    function refresh() {
      var seq = ++readSequence;
      return options.transport.call("orchestrator.settings.get", {}).then(function (result) {
        if (seq === readSequence) { settings = result; sync(); if (options.onChange) options.onChange(); }
        return result;
      });
    }
    function fail(error) {
      options.onError(new Error("双模型编排设置未能保存：" + (error && error.message || "请重试。")));
    }
    function session(id) {
      if (id !== context.sessionID) return Promise.reject(new Error("当前会话已切换，请重试。"));
      return id ? Promise.resolve(id) : options.ensureSession();
    }
    function changeRole(role) {
      if (busy || context.running || !fields[role].control.value) return;
      var selected = selection(fields[role].control.value), target = context.sessionID;
      busy = true; sync();
      session(target).then(function (id) {
        return options.transport.call("session.setOrchestratorRole", { sessionId: id, role: role, selection: selected });
      }).then(function (result) { settings = result; ++readSequence; }).catch(fail)
        .finally(function () { busy = false; sync(); if (options.onChange) options.onChange(); });
    }
    function openSetup() {
      var target = context.sessionID;
      var dialog = S.node("dialog", "component-dialog"), header = S.node("div", "dialog-header");
      dialog.setAttribute("aria-label", "双模型编排"); header.appendChild(S.node("h2", null, "双模型编排"));
      var body = S.node("div", "dialog-body"), footer = S.node("div", "dialog-footer");
      body.appendChild(S.node("p", "hint", "规划模型负责调查和制定计划，执行模型按计划动手。"));
      var planner = S.selectField("规划模型", "", [], update), executor = S.selectField("执行模型", "", [], update);
      D.selectOptions(planner.control, [{ id: "", title: "请选择" }].concat(choices("")), false);
      D.selectOptions(executor.control, [{ id: "", title: "请选择" }].concat(choices("")), false);
      planner.control.value = context.chosenModel || ""; executor.control.value = "";
      var error = S.node("p", "page-message"); error.setAttribute("role", "alert");
      var cancel = S.button("取消", null, {}, null, "small"), confirm = S.button("开启", null, {}, null, "small primary");
      body.appendChild(planner.wrapper); body.appendChild(executor.wrapper); body.appendChild(error);
      footer.appendChild(cancel); footer.appendChild(confirm); dialog.append(header, body, footer);
      global.document.body.appendChild(dialog);
      function update() {
        confirm.disabled = busy || !planner.control.value || !executor.control.value;
        cancel.disabled = planner.control.disabled = executor.control.disabled = busy;
      }
      function close() { if (dialog.open) dialog.close(); dialog.remove(); toggle.focus(); }
      cancel.addEventListener("click", close);
      dialog.addEventListener("cancel", function (event) { if (busy) event.preventDefault(); });
      dialog.addEventListener("close", function () { dialog.remove(); toggle.focus(); });
      confirm.addEventListener("click", function () {
        if (confirm.disabled) return;
        busy = true; update(); sync(); error.textContent = "";
        var input = { ...settings, planner: selection(planner.control.value), executor: selection(executor.control.value) };
        options.transport.call("orchestrator.settings.save", input).then(function (result) {
          settings = result; ++readSequence; return session(target);
        }).then(function (id) {
          target = id;
          return options.transport.call("session.setOrchestrator", { sessionId: id, enabled: true });
        }).then(close).catch(function (failure) { error.textContent = failure && failure.message || "请重试。"; })
          .finally(function () { busy = false; update(); sync(); if (options.onChange) options.onChange(); });
      });
      update(); dialog.showModal(); planner.control.focus();
    }
    toggle.addEventListener("click", function () {
      if (toggle.disabled) return;
      var enabled = !active(), target = context.sessionID;
      busy = true; sync();
      refresh().then(function () {
        if (target !== context.sessionID) return;
        if (enabled && (!settings.planner || !settings.executor)) { busy = false; sync(); openSetup(); return; }
        return session(target).then(function (id) {
          return options.transport.call("session.setOrchestrator", { sessionId: id, enabled: enabled })
            .then(function (result) { if (!enabled && id === context.sessionID) options.onRestored(result.modelSelection); });
        });
      }).catch(fail).finally(function () { busy = false; sync(); if (options.onChange) options.onChange(); });
    });
    function update(next) {
      context = next;
      state = !next.draft && next.root ? State.fold(next.projections, next.records) : null;
      var identity = next.ready ? String(next.sessionID || "draft") : null;
      if (identity !== currentKey) {
        currentKey = identity;
        if (identity) void refresh().catch(fail); else ++readSequence;
      }
      sync();
    }
    sync();
    return { toggle: toggle, roles: roles, update: update, active: active };
  }
  global.CodexBridgeDesktopEmbeddedDSHOrchestrator = { create: create };
}(window));
