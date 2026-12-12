(function (global) {
  "use strict";
  var S = global.CodexBridgeDesktopPageSupport;
  var providerNames = { codex: "Codex", "claude-code": "Claude Code", opencode: "OpenCode", pi: "Pi",
    antigravity: "Antigravity", qoder: "Qoder", "deepseek-harness": "DeepSeek Harness",
    "deepseek-harness-desktop": "DeepSeek Harness" };
  var actorNames = { local: "本机", "openai.chatgpt": "ChatGPT", "qwen.studio": "Qwen", "google.gemini": "Gemini" };
  var taskStatuses = {
    awaiting_local_approval: { label: "待审批", symbol: "exclamationmark.circle.fill", tone: "warning" },
    starting: { label: "启动中", symbol: "circle.dashed", tone: "running" },
    running: { label: "运行中", symbol: "circle.dashed", tone: "running" },
    waiting_for_codex_approval: { label: "等待审批", symbol: "exclamationmark.circle.fill", tone: "warning" },
    completed: { label: "已完成", symbol: "checkmark.circle.fill", tone: "success" },
    failed: { label: "失败", symbol: "xmark.circle.fill", tone: "error" },
    interrupted: { label: "已中断", symbol: "minus.circle.fill", tone: "neutral" },
    unknown: { label: "状态未知", symbol: "info.circle", tone: "neutral" }
  };
  var categoryRank = { attention: 0, active: 1, idle: 2 };
  var filters = [["all", "全部"], ["attention", "需要关注"], ["active", "进行中"], ["idle", "空闲"]];
  var minute = 60000, maxPlanLinks = 4;

  function num(value) { return Number(value) || 0; }
  function zero(projectID) {
    return { project_id: projectID, running_tasks: 0, queued_tasks: 0, awaiting_approval: 0, failed_tasks: 0,
      completed_tasks: 0, active_subagents: 0, failed_subagents: 0, conflict_subagents: 0, workbench_sessions: 0,
      active_provider_ids: [], plan_items: 0, plan_done: 0, plan_doing: 0 };
  }
  // An older service sends no summaries at all; every progress surface hides itself then.
  function available(page) { return S.safeArray(page && page.progress).length > 0; }
  function summaryMap(page) {
    var map = new Map();
    S.safeArray(page && page.progress).forEach(function (summary) { map.set(summary.project_id, summary); });
    return map;
  }
  function runningCount(summary) { return num(summary.running_tasks) + num(summary.active_subagents); }
  function attentionCount(summary) {
    return num(summary.awaiting_approval) + num(summary.failed_tasks) + num(summary.conflict_subagents);
  }
  function category(summary) {
    if (attentionCount(summary) > 0) return "attention";
    return runningCount(summary) + num(summary.queued_tasks) > 0 ? "active" : "idle";
  }
  function timeValue(iso) { var value = Date.parse(iso); return isNaN(value) ? 0 : value; }
  function providerName(id) { return providerNames[id] || id || ""; }
  function actorName(id) { return actorNames[id] || id || ""; }
  function statusInfo(status) { return taskStatuses[status] || taskStatuses.unknown; }

  function relativeTime(iso, now) {
    var then = timeValue(iso);
    if (!then) return "";
    var diff = Math.max(0, (now || Date.now()) - then);
    if (diff < minute) return "刚刚";
    if (diff < 60 * minute) return Math.floor(diff / minute) + " 分钟前";
    if (diff < 24 * 60 * minute) return Math.floor(diff / (60 * minute)) + " 小时前";
    var days = Math.floor(diff / (24 * 60 * minute));
    if (days === 1) return "昨天";
    if (days < 30) return days + " 天前";
    var date = new Date(then);
    return (date.getMonth() + 1) + "月" + date.getDate() + "日";
  }

  // Re-renders only when the inputs changed and never under a control the user is operating.
  function renderStable(container, signature, update) {
    var stable = global.CodexBridgeDesktopStableRender;
    if (stable) { stable(container, signature, update, true); return; }
    if (container.__progressSignature === signature) return;
    container.__progressSignature = signature; update();
  }

  function labelled(element, label) {
    element.setAttribute("role", "img"); element.setAttribute("aria-label", label); element.title = label;
    return element;
  }

  function percent(part, total) { return Math.max(0, Math.min(100, Math.round(num(part) / total * 100))); }

  function planBar(summary) {
    var total = num(summary.plan_items);
    if (total <= 0) return null;
    var done = num(summary.plan_done), doing = Math.min(num(summary.plan_doing), Math.max(0, total - done));
    var bar = S.node("span", "project-plan-bar"), doneFill = S.node("span", "project-plan-bar-done");
    var doingFill = S.node("span", "project-plan-bar-doing");
    doneFill.style.width = percent(done, total) + "%"; doingFill.style.width = percent(doing, total) + "%";
    bar.appendChild(doneFill); bar.appendChild(doingFill);
    bar.setAttribute("role", "progressbar"); bar.setAttribute("aria-valuemin", "0");
    bar.setAttribute("aria-valuemax", String(total)); bar.setAttribute("aria-valuenow", String(done));
    bar.setAttribute("aria-label", "计划进度 " + done + "/" + total);
    return bar;
  }

  // Plan items without a milestone come first; the others keep the order they first appear in.
  function groupItems(items) {
    var groups = [], byName = new Map();
    items.forEach(function (item, index) {
      var name = item.milestone || "", group = byName.get(name);
      if (!group) { group = { name: name, entries: [] }; byName.set(name, group); groups.push(group); }
      group.entries.push({ item: item, index: index });
    });
    return groups.sort(function (a, b) { return (a.name === "") === (b.name === "") ? 0 : a.name === "" ? -1 : 1; });
  }

  function updatedLabel(actor, at) {
    var when = relativeTime(at);
    return actor && when ? actorName(actor) + " 更新于 " + when : "";
  }

  function canMarkDone(item) {
    if (item.status !== "todo" && item.status !== "doing") return false;
    var tasks = S.safeArray(item.links).filter(function (link) { return link.kind === "task"; });
    return tasks.length > 0 && tasks.every(function (link) { return link.status === "completed"; });
  }

  function linkIcons(item, emit) {
    var links = S.safeArray(item.links);
    if (!links.length) return null;
    var host = S.node("span", "project-plan-links");
    links.slice(0, maxPlanLinks).forEach(function (link) {
      var info = link.kind !== "task" ? { label: "会话", symbol: "bubble.left.and.bubble.right", tone: "neutral" }
        : link.status ? statusInfo(link.status) : { label: "任务已不存在", symbol: "circle.dashed", tone: "neutral" };
      var openable = link.kind === "task" && !!link.status;
      var element = S.node(openable ? "button" : "span", "project-plan-link is-" + info.tone);
      if (openable) {
        element.type = "button";
        element.addEventListener("click", function () { emit("openTask", { taskID: link.id }); });
      }
      element.setAttribute("aria-label", (link.kind === "task" ? "任务：" : "") + info.label);
      element.title = (link.kind === "task" ? "任务：" : "") + info.label;
      element.appendChild(S.icon(info.symbol)); host.appendChild(element);
    });
    if (links.length > maxPlanLinks) host.appendChild(S.node("span", "project-plan-link-more", "+" + (links.length - maxPlanLinks)));
    return host;
  }

  // The small status marks at the end of a project row in the sidebar.
  function indicator(summary) {
    var running = runningCount(summary) > 0, attention = attentionCount(summary) > 0;
    if (!running && !attention) return null;
    var mark = S.node("span", "project-progress-mark");
    if (attention) mark.appendChild(labelled(S.icon("exclamationmark.circle.fill", "project-attention-mark"), "需要关注"));
    if (running) mark.appendChild(labelled(S.node("span", "project-running-dot"), "运行中"));
    return mark;
  }

  function projectEntries(page) {
    var summaries = summaryMap(page);
    return S.safeArray(page && page.rows).map(function (project) {
      var summary = summaries.get(project.projectID) || zero(project.projectID);
      return { project: project, summary: summary, category: category(summary) };
    }).sort(function (a, b) {
      return categoryRank[a.category] - categoryRank[b.category]
        || timeValue(b.summary.last_activity_at) - timeValue(a.summary.last_activity_at)
        || String(a.project.name).localeCompare(String(b.project.name));
    });
  }

  function progressLine(summary) {
    var bar = planBar(summary), line = S.node("span", "project-card-progress");
    if (bar) {
      line.appendChild(bar);
      line.appendChild(S.node("span", null, num(summary.plan_done) + "/" + num(summary.plan_items)));
      return line;
    }
    if (num(summary.completed_tasks) <= 0) return null;
    line.appendChild(S.node("span", null, "本周完成 " + num(summary.completed_tasks) + " 个任务"));
    return line;
  }

  function attentionChips(summary) {
    var specs = [[summary.awaiting_approval, " 待审批", "warning"], [summary.failed_tasks, " 失败", "error"],
      [summary.conflict_subagents, " 冲突", "warning"]].filter(function (spec) { return num(spec[0]) > 0; });
    if (!specs.length) return null;
    var chips = S.node("span", "project-card-chips");
    specs.forEach(function (spec) { chips.appendChild(S.badge(num(spec[0]) + spec[1], spec[2])); });
    return chips;
  }

  function card(entry, onOpen) {
    var summary = entry.summary, button = S.node("button", "project-overview-card is-" + entry.category);
    button.type = "button"; button.dataset.projectId = entry.project.projectID;
    var head = S.node("span", "project-card-head"), running = runningCount(summary);
    head.appendChild(S.node("span", "project-card-name", entry.project.name));
    if (running > 0) {
      var live = S.node("span", "project-card-live");
      live.appendChild(S.node("span", "project-running-dot")); live.appendChild(S.node("span", null, running + " 运行中"));
      head.appendChild(live);
    }
    button.appendChild(head);
    [progressLine(summary), attentionChips(summary)].forEach(function (part) { if (part) button.appendChild(part); });
    var foot = S.node("span", "project-card-foot");
    foot.appendChild(S.node("span", "project-card-providers",
      S.safeArray(summary.active_provider_ids).map(providerName).join(" · ")));
    foot.appendChild(S.node("span", "project-card-time", relativeTime(summary.last_activity_at)));
    button.appendChild(foot);
    button.addEventListener("click", function () { onOpen(entry.project.projectID); });
    return button;
  }

  // The 全部项目 board: one card per project, most urgent first.
  function createOverview(onOpen) {
    var root = S.node("section", "project-overview"), heading = S.node("header", "project-overview-heading");
    var control = S.node("div", "segmented-control"), buttons = {}, filter = "all", current = null;
    root.setAttribute("aria-label", "全部项目");
    control.setAttribute("role", "group"); control.setAttribute("aria-label", "筛选项目");
    filters.forEach(function (entry) {
      var button = S.node("button", "segmented-btn", entry[1]); button.type = "button";
      button.addEventListener("click", function () { filter = entry[0]; draw(); });
      buttons[entry[0]] = button; control.appendChild(button);
    });
    heading.appendChild(S.node("h2", null, "全部项目")); heading.appendChild(control);
    var grid = S.node("div", "project-overview-grid");
    root.appendChild(heading); root.appendChild(grid);

    function draw() {
      filters.forEach(function (entry) {
        var active = entry[0] === filter;
        buttons[entry[0]].className = "segmented-btn" + (active ? " is-active" : "");
        buttons[entry[0]].setAttribute("aria-pressed", String(active));
      });
      if (!current) return;
      var entries = projectEntries(current).filter(function (entry) { return filter === "all" || entry.category === filter; });
      var signature = JSON.stringify([filter, entries.map(function (entry) {
        return [entry.project.projectID, entry.project.name, entry.summary];
      })]);
      renderStable(grid, signature, function () {
        S.clear(grid);
        entries.forEach(function (entry) { grid.appendChild(card(entry, onOpen)); });
        if (!entries.length) grid.appendChild(S.node("p", "list-empty", "没有符合条件的项目"));
      });
    }
    return { root: root, update: function (page) { current = page; draw(); } };
  }

  global.CodexBridgeDesktopProjectProgress = {
    available: available, summaryMap: summaryMap, zero: zero, runningCount: runningCount,
    attentionCount: attentionCount, category: category, providerName: providerName, actorName: actorName,
    statusInfo: statusInfo, relativeTime: relativeTime, renderStable: renderStable, planBar: planBar,
    indicator: indicator, labelled: labelled, createOverview: createOverview, groupItems: groupItems,
    updatedLabel: updatedLabel, canMarkDone: canMarkDone, linkIcons: linkIcons
  };
}(window));
