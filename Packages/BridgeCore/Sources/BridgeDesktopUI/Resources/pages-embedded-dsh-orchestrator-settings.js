(function (global) {
  "use strict";
  var S = global.CodexBridgeDesktopPageSupport, D = global.CodexBridgeDesktopFormDraft;
  var M = global.CodexBridgeDesktopEmbeddedDSHModels;
  function key(value) { return value ? JSON.stringify([value.provider, value.model]) : ""; }
  function create(transport) {
    var root = S.node("div", "dsh-orchestrator-settings"), active = false, busy = false, loaded = false, settings = null;
    var groups = [], failures = [], fields = {};
    var feedback = S.node("p", "page-message"), retry = S.button("重试读取", null, {}, null, "small");
    var save = S.button("保存", null, {}, null, "small primary");
    feedback.setAttribute("role", "status");
    root.appendChild(S.node("p", "hint", "规划模型处理每条消息并制定计划，执行模型按计划修改和验证。在输入框工具栏打开开关后生效。"));
    ["planner", "executor"].forEach(function (role) {
      var name = role === "planner" ? "规划" : "执行";
      var model = S.selectField(name + "模型", "", [], function () { updateEffort(role, ""); });
      var effort = S.selectField(name + "推理强度", "", [], function () {});
      fields[role] = { model: model, effort: effort };
      root.appendChild(model.wrapper); root.appendChild(effort.wrapper);
    });
    var defaultLabel = S.node("label", "check-field"), defaultInput = S.node("input");
    defaultInput.type = "checkbox"; defaultLabel.appendChild(defaultInput);
    defaultLabel.appendChild(global.document.createTextNode("新会话默认开启")); root.appendChild(defaultLabel);
    var interval = S.textField("复核间隔", "", "0–500"); interval.control.type = "number";
    interval.control.min = "0"; interval.control.max = "500"; interval.control.step = "1";
    var hint = S.node("p", "hint", "执行模型每工作这么多步，交回规划模型复核一次；0 表示不定时复核。");
    root.appendChild(interval.wrapper); root.appendChild(hint);
    var actions = S.node("div", "form-actions"); actions.appendChild(save); actions.appendChild(retry);
    root.appendChild(actions); root.appendChild(feedback);
    function modelChoices(selected) { return M.choices(groups, failures, selected, { known: false }, true); }
    function updateEffort(role, current) {
      var field = fields[role], selected = field.model.control.value;
      var model = modelChoices(selected).find(function (item) { return item.id === selected; });
      var efforts = M.efforts(model, current);
      D.selectOptions(field.effort.control, global.CodexBridgeDesktopDSHComposerView.localizeEfforts(efforts.choices), false);
      field.effort.control.value = efforts.selected;
      field.effort.wrapper.hidden = !efforts.choices.length;
    }
    function display() {
      ["planner", "executor"].forEach(function (role) {
        var field = fields[role], selected = key(settings[role]);
        D.selectOptions(field.model.control, [{ id: "", title: "请选择" }].concat(modelChoices(selected)), false);
        field.model.control.value = selected;
        updateEffort(role, settings[role] && settings[role].reasoningEffort || "");
      });
      defaultInput.checked = settings.enableForNewSessions; interval.control.value = String(settings.reviewInterval);
    }
    function sync() {
      save.disabled = busy || !loaded; retry.disabled = busy; retry.hidden = loaded;
      defaultInput.disabled = interval.control.disabled = busy || !loaded;
      ["planner", "executor"].forEach(function (role) {
        fields[role].model.control.disabled = fields[role].effort.control.disabled = busy || !loaded;
      });
    }
    function refresh() {
      if (busy) return;
      busy = true; sync(); feedback.textContent = "正在读取双模型编排设置…";
      return Promise.all([transport.call("orchestrator.settings.get", {}), transport.call("models.list", {})])
        .then(function (results) {
          settings = results[0]; groups = results[1].groups || []; failures = results[1].failures || [];
          loaded = true; display(); feedback.textContent = "";
        }).catch(function (error) { loaded = false; feedback.textContent = error && error.message || "读取失败，请重试。"; })
        .finally(function () { busy = false; sync(); });
    }
    function selected(role) {
      var field = fields[role], value = field.model.control.value;
      if (!value) return null;
      var ids = JSON.parse(value), effort = field.effort.control.value;
      return { provider: ids[0], model: ids[1], ...(effort ? { reasoningEffort: effort } : {}) };
    }
    save.addEventListener("click", function () {
      if (save.disabled) return;
      var value = Number(interval.control.value);
      if (!interval.control.value.trim() || !Number.isInteger(value) || value < 0 || value > 500) {
        feedback.textContent = "复核间隔须为 0 至 500 的整数。"; return;
      }
      busy = true; sync();
      transport.call("orchestrator.settings.save", {
        planner: selected("planner"), executor: selected("executor"),
        enableForNewSessions: defaultInput.checked, reviewInterval: value
      }).then(function (result) { settings = result; display(); feedback.textContent = "双模型编排设置已保存。"; })
        .catch(function (error) { feedback.textContent = error && error.message || "保存失败，请重试。"; })
        .finally(function () { busy = false; sync(); });
    });
    retry.addEventListener("click", refresh); sync();
    return { root: root, setActive: function (value) {
      var opening = !!value && !active; active = !!value;
      if (opening) void refresh();
    } };
  }
  global.CodexBridgeDesktopEmbeddedDSHOrchestratorSettings = { create: create };
}(window));
