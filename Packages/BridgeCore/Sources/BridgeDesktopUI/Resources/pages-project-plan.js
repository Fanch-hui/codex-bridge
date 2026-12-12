(function (global) {
  "use strict";
  var S = global.CodexBridgeDesktopPageSupport, P = global.CodexBridgeDesktopProjectProgress;
  var statuses = {
    todo: { label: "待办", symbol: "circle", next: "doing" },
    doing: { label: "进行中", symbol: "circle.dashed", next: "done" },
    done: { label: "已完成", symbol: "checkmark.circle.fill", next: "todo" },
    dropped: { label: "已放弃", symbol: "xmark.circle", next: "todo" }
  };
  var maxGoal = 2000, maxTitle = 500, maxMilestone = 200;
  // An edit the host never answered must not lock the plan for good.
  var pendingLimit = 30000;

  function create(options) {
    var projectID = options.projectID, emit = options.emit;
    var state = { plan: null, editable: false, pending: null, feedbackID: null, adding: false, restoreKey: null };
    var fixed = [], rowControls = [], keyed = new Map();
    var root = S.node("section", "project-plan");
    root.setAttribute("aria-label", "项目计划");

    var heading = S.node("div", "project-plan-heading"), count = S.node("span", "project-plan-count");
    var barHost = S.node("span", "project-plan-bar-host"), meta = S.node("span", "project-plan-meta");
    heading.appendChild(S.node("h3", null, "计划")); heading.appendChild(count);
    heading.appendChild(barHost); heading.appendChild(meta);
    var goal = S.node("textarea", "project-plan-goal");
    goal.rows = 1; goal.maxLength = maxGoal; goal.placeholder = "项目目标"; goal.setAttribute("aria-label", "项目目标");
    var draft = global.CodexBridgeDesktopFormDraft.bind({ goal: goal });
    var list = S.node("div", "project-plan-list");
    var emptyBlock = S.node("div", "project-plan-empty"), ask = S.button("让 AI 拆解计划", null, {}, null, "small");
    var manual = S.button("手动添加", null, {}, null, "small");
    emptyBlock.appendChild(S.node("span", null, "还没有计划项")); emptyBlock.appendChild(ask); emptyBlock.appendChild(manual);
    var addRow = S.node("div", "project-plan-add"), addInput = S.node("input", "project-plan-title");
    addInput.type = "text"; addInput.maxLength = maxTitle; addInput.placeholder = "添加计划项";
    addInput.setAttribute("aria-label", "添加计划项");
    var addButton = S.button("添加", null, {}, null, "small");
    addRow.appendChild(S.icon("plus", "project-plan-add-icon")); addRow.appendChild(addInput); addRow.appendChild(addButton);
    [heading, goal, list, emptyBlock, addRow].forEach(function (part) { root.appendChild(part); });
    fixed.push(goal, addInput, addButton);

    function editable() { return state.editable; }
    function syncLock() {
      var locked = !!state.pending;
      root.className = "project-plan" + (locked ? " is-pending" : "");
      root.setAttribute("aria-busy", String(locked));
      fixed.concat(rowControls).forEach(function (control) { control.disabled = locked || control.__blocked === true; });
      addButton.disabled = locked || !addInput.value.trim();
      manual.hidden = !state.editable;
    }

    // Edits wait for the host's next state: no optimistic update, the controls stay locked until the
    // plan revision moves on (success) or a new feedback arrives (failure).
    function begin(operations, request) {
      request = request || {};
      if (state.pending || !state.plan || !state.editable) return false;
      state.pending = { revision: state.plan.revision, feedbackID: state.feedbackID, startedAt: Date.now(),
        done: request.done, focusKey: request.focusKey, button: request.button };
      if (request.button) S.setButtonPending(request.button, true, request.pendingLabel);
      syncLock();
      emit("updateProjectPlan", { projectID: projectID, planRevision: state.plan.revision, planOperations: operations });
      return true;
    }

    function resolve(plan) {
      var pending = state.pending;
      if (!pending) return;
      var applied = !!plan && plan.revision !== pending.revision;
      var failed = !!state.feedbackID && state.feedbackID !== pending.feedbackID;
      var abandoned = Date.now() - pending.startedAt > pendingLimit;
      if (!applied && !failed && !abandoned && plan && state.editable) return;
      state.pending = null;
      if (pending.button) S.setButtonPending(pending.button, false);
      if (pending.done) pending.done(applied);
      state.restoreKey = pending.focusKey || null;
    }

    function statusControl(item, info) {
      var label = "状态：" + info.label;
      if (!editable()) {
        var mark = P.labelled(S.node("span", "project-plan-status"), label);
        mark.appendChild(S.icon(info.symbol));
        return mark;
      }
      var button = S.node("button", "project-plan-status"); button.type = "button";
      button.setAttribute("aria-label", label + "，点击切换"); button.title = label;
      button.appendChild(S.icon(info.symbol));
      button.dataset.focusKey = "status:" + item.item_id; keyed.set(button.dataset.focusKey, button);
      button.addEventListener("click", function () {
        begin([{ op: "update", item_id: item.item_id, status: info.next }], { focusKey: button.dataset.focusKey });
      });
      rowControls.push(button);
      return button;
    }

    function commitTitle(item, input) {
      if (state.pending) return;
      var value = input.value.trim();
      if (value === item.title) return;
      if (!value) { input.value = item.title; return; }
      begin([{ op: "update", item_id: item.item_id, title: value }], { focusKey: input.dataset.focusKey });
    }

    function titleInput(item) {
      var input = S.node("input", "project-plan-title"); input.type = "text"; input.value = item.title;
      input.maxLength = maxTitle; input.readOnly = !editable(); input.setAttribute("aria-label", "计划项标题");
      var edited = P.updatedLabel(item.updated_by, item.updated_at);
      if (edited) input.title = edited;
      input.dataset.focusKey = "title:" + item.item_id; keyed.set(input.dataset.focusKey, input);
      input.addEventListener("change", function () { commitTitle(item, input); });
      input.addEventListener("keydown", function (event) {
        if (event.key === "Escape") { input.value = item.title; return; }
        if (event.key !== "Enter" || S.isIMEKeyEvent(event)) return;
        if (event.preventDefault) event.preventDefault();
        commitTitle(item, input);
      });
      if (editable()) rowControls.push(input);
      return input;
    }

    function markDone(item) {
      var hint = S.button("可标记完成", null, {}, null, "small link-button");
      hint.dataset.focusKey = "done:" + item.item_id; keyed.set(hint.dataset.focusKey, hint);
      hint.addEventListener("click", function () {
        begin([{ op: "update", item_id: item.item_id, status: "done" }],
          { button: hint, pendingLabel: "处理中…", focusKey: hint.dataset.focusKey });
      });
      rowControls.push(hint);
      return hint;
    }

    function handoff(text) {
      if (options.handoff) options.handoff(text);
    }

    function setMilestone(item) {
      S.promptDialog({ title: "设置里程碑", label: "里程碑名称", initialValue: item.milestone || "", submitTitle: "设置" })
        .then(function (value) {
          if (value === null || value === undefined || value === item.milestone) return;
          begin([{ op: "update", item_id: item.item_id, milestone: value.slice(0, maxMilestone) }]);
        });
    }

    function remove(item) {
      S.confirmDialog({ title: "删除计划项", message: "删除“" + item.title + "”？", confirmTitle: "删除", danger: true,
        fallbackText: "删除计划项“" + item.title + "”？" }).then(function (confirmed) {
        if (confirmed) begin([{ op: "remove", item_id: item.item_id }]);
      });
    }

    function menuNode(item, group, position) {
      var menu = S.node("details", "project-plan-menu"), actions = S.node("div", "project-plan-menu-actions");
      var summary = S.node("summary", "project-plan-menu-toggle");
      menu.dataset.popup = "";
      summary.setAttribute("aria-label", "计划项操作"); summary.title = "计划项操作"; summary.appendChild(S.icon("ellipsis"));
      function action(label, run, request) {
        request = request || {};
        var button = S.button(label, null, {}, null, "small" + (request.danger ? " danger" : ""), !!request.blocked);
        button.__blocked = !!request.blocked;
        button.addEventListener("click", function (event) {
          if (event && event.stopPropagation) event.stopPropagation();
          menu.open = false; run();
        });
        if (request.edit) rowControls.push(button);
        actions.appendChild(button);
      }
      var previous = group.entries[position - 1], next = group.entries[position + 1];
      function move(target) { begin([{ op: "move", item_id: item.item_id, index: target.index }]); }
      if (editable()) {
        action("上移", function () { move(previous); }, { edit: true, blocked: !previous });
        action("下移", function () { move(next); }, { edit: true, blocked: !next });
        action("设置里程碑…", function () { setMilestone(item); }, { edit: true });
        if (item.milestone) {
          action("移出里程碑", function () { begin([{ op: "update", item_id: item.item_id, milestone: "" }]); }, { edit: true });
        }
        action(item.status === "dropped" ? "恢复" : "放弃", function () {
          begin([{ op: "update", item_id: item.item_id, status: item.status === "dropped" ? "todo" : "dropped" }]);
        }, { edit: true });
      }
      action("交给 @Agent", function () {
        handoff("请处理计划项“" + item.title + "”" + (item.note ? "：\n" + item.note : "。"));
      });
      if (editable()) action("删除…", function () { remove(item); }, { edit: true, danger: true });
      menu.appendChild(summary); menu.appendChild(actions);
      return menu;
    }

    function rowNode(entry, group, position) {
      var item = entry.item, info = statuses[item.status] || statuses.todo;
      var row = S.node("div", "project-plan-item is-" + (statuses[item.status] ? item.status : "todo"));
      row.dataset.itemId = item.item_id;
      row.appendChild(statusControl(item, info));
      var main = S.node("div", "project-plan-main"); main.appendChild(titleInput(item));
      if (item.note) main.appendChild(S.node("div", "project-plan-note", item.note));
      row.appendChild(main);
      if (editable() && P.canMarkDone(item)) row.appendChild(markDone(item));
      var links = P.linkIcons(item, emit); if (links) row.appendChild(links);
      row.appendChild(menuNode(item, group, position));
      return row;
    }

    function groupNode(group) {
      var section = S.node("div", "project-plan-group");
      if (group.name) {
        var done = group.entries.filter(function (entry) { return entry.item.status === "done"; }).length;
        var title = S.node("div", "project-plan-group-title");
        title.appendChild(S.node("span", null, group.name));
        title.appendChild(S.node("span", "project-plan-count", done + "/" + group.entries.length));
        section.appendChild(title);
      }
      group.entries.forEach(function (entry, position) { section.appendChild(rowNode(entry, group, position)); });
      return section;
    }

    function drawItems() {
      var active = document.activeElement;
      var focused = active && active.dataset && list.contains(active) ? active.dataset.focusKey : null;
      S.clear(list); rowControls = []; keyed.clear();
      P.groupItems(S.safeArray(state.plan.items)).forEach(function (group) { list.appendChild(groupNode(group)); });
      syncLock(); focusKey(state.restoreKey || focused); state.restoreKey = null;
    }

    function focusKey(key) {
      var control = key && (keyed.get(key) || (key === "goal" ? goal : key === "add" ? addInput : null));
      if (control && !control.disabled) control.focus();
    }

    function commitGoal() {
      if (state.pending || !state.plan) return;
      var value = goal.value.trim();
      if (value === (state.plan.goal || "")) return;
      begin([{ op: "set_goal", goal: value }], { focusKey: "goal" });
    }
    goal.dataset.focusKey = "goal";
    goal.addEventListener("change", commitGoal);
    goal.addEventListener("input", function () { S.autoGrowTextArea(goal); });
    goal.addEventListener("keydown", function (event) {
      if (event.key === "Escape" && state.plan) { goal.value = state.plan.goal || ""; return; }
      if (event.key !== "Enter" || event.shiftKey || S.isIMEKeyEvent(event)) return;
      if (event.preventDefault) event.preventDefault();
      commitGoal();
    });

    function submitAdd() {
      var title = addInput.value.trim();
      if (!title) return;
      begin([{ op: "add", title: title }], { button: addButton, pendingLabel: "添加中…", focusKey: "add",
        done: function (applied) { if (applied) addInput.value = ""; } });
    }
    addInput.dataset.focusKey = "add";
    addInput.addEventListener("input", syncLock);
    addInput.addEventListener("keydown", function (event) {
      if (event.key !== "Enter" || S.isIMEKeyEvent(event)) return;
      if (event.preventDefault) event.preventDefault();
      submitAdd();
    });
    addButton.addEventListener("click", submitAdd);
    ask.addEventListener("click", function () { handoff("请帮我梳理这个项目的目标，并拆解成可以逐步完成的计划项。"); });
    manual.addEventListener("click", function () {
      state.adding = true; addRow.hidden = false; addInput.focus();
    });

    function updateHeading(plan) {
      var items = S.safeArray(plan.items), active = items.filter(function (item) { return item.status !== "dropped"; });
      var summary = { plan_items: active.length, plan_done: 0, plan_doing: 0 };
      active.forEach(function (item) {
        if (item.status === "done") summary.plan_done += 1;
        if (item.status === "doing") summary.plan_doing += 1;
      });
      count.textContent = active.length ? summary.plan_done + "/" + active.length : "";
      S.clear(barHost);
      var bar = P.planBar(summary); if (bar) barHost.appendChild(bar);
      meta.textContent = plan.revision > 0 ? P.updatedLabel(plan.updated_by, plan.updated_at) : "";
    }

    return {
      root: root,
      // `settings`: canEdit (host permission), available (service reachable), feedbackID (latest feedback).
      update: function (plan, settings) {
        state.plan = plan || null; state.feedbackID = settings.feedbackID || null;
        state.editable = !!plan && !!settings.canEdit && settings.available !== false;
        resolve(plan);
        root.hidden = !plan;
        if (!plan) { syncLock(); return; }
        var items = S.safeArray(plan.items), empty = items.length === 0;
        updateHeading(plan);
        draft.update({ goal: plan.goal || "" });
        goal.readOnly = !state.editable; goal.hidden = !state.editable && !plan.goal;
        S.autoGrowTextArea(goal);
        list.hidden = empty; emptyBlock.hidden = !empty;
        addRow.hidden = !state.editable || (empty && !state.adding);
        P.renderStable(list, JSON.stringify([items, state.editable]), drawItems);
        syncLock();
        if (state.restoreKey) { focusKey(state.restoreKey); state.restoreKey = null; }
      }
    };
  }

  global.CodexBridgeDesktopProjectPlan = { create: create };
}(window));
