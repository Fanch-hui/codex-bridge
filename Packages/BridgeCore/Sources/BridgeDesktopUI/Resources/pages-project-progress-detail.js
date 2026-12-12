(function (global) {
  "use strict";
  var S = global.CodexBridgeDesktopPageSupport, P = global.CodexBridgeDesktopProjectProgress;
  var Plan = global.CodexBridgeDesktopProjectPlan;
  var dayLength = 24 * 60 * 60 * 1000;

  // Opens a workbench draft in the project, prefilled when the workbench can take one.
  function openDraft(projectID, text) {
    var workbench = global.CodexBridgeDesktopDSHWorkbench;
    if (!workbench) return false;
    if (text && workbench.openAgentDraft && workbench.openAgentDraft({ projectID: projectID, input: text })) return true;
    return !!workbench.openConversation && !!workbench.openConversation(projectID);
  }

  function pad(value) { return value < 10 ? "0" + value : String(value); }
  function startOfDay(date) { return new Date(date.getFullYear(), date.getMonth(), date.getDate()).getTime(); }
  function dayLabel(date, now) {
    var days = Math.round((startOfDay(now) - startOfDay(date)) / dayLength);
    if (days === 0) return "今天";
    return days === 1 ? "昨天" : (date.getMonth() + 1) + "月" + date.getDate() + "日";
  }

  function groupByDay(entries, now) {
    var groups = [];
    entries.map(function (entry) { return { entry: entry, date: new Date(Date.parse(entry.updated_at)) }; })
      .filter(function (item) { return !isNaN(item.date.getTime()); })
      .sort(function (a, b) { return b.date.getTime() - a.date.getTime(); })
      .forEach(function (item) {
        var label = dayLabel(item.date, now), group = groups[groups.length - 1];
        if (!group || group.label !== label) { group = { label: label, items: [] }; groups.push(group); }
        group.items.push(item);
      });
    return groups;
  }

  function stat(label, value, request) {
    request = request || {};
    var element = S.node(request.open ? "button" : "div",
      "project-stat" + (request.open ? " is-action" : "") + (value === 0 ? " is-zero" : "") + (request.attention ? " is-attention" : ""));
    if (request.open) { element.type = "button"; element.addEventListener("click", request.open); }
    element.appendChild(S.node("span", "project-stat-value", String(value)));
    element.appendChild(S.node("span", "project-stat-label", label));
    if (request.delta) element.appendChild(request.delta);
    return element;
  }

  function changeDelta(changes) {
    if (changes.additions <= 0 && changes.deletions <= 0) return null;
    var delta = S.node("span", "project-stat-delta");
    delta.appendChild(S.node("span", "is-added", "+" + changes.additions));
    delta.appendChild(S.node("span", "is-removed", "−" + changes.deletions));
    return delta;
  }

  function timelineItem(item, emit) {
    var entry = item.entry, info = P.statusInfo(entry.status);
    var button = S.node("button", "project-timeline-item"); button.type = "button"; button.dataset.taskId = entry.task_id;
    button.appendChild(P.labelled(S.icon(info.symbol, "project-status-icon is-" + info.tone), info.label));
    button.appendChild(S.node("span", "project-timeline-title", entry.title || "未命名任务"));
    button.appendChild(S.node("span", "project-timeline-provider", P.providerName(entry.provider_id)));
    button.appendChild(S.node("span", "project-timeline-time", pad(item.date.getHours()) + ":" + pad(item.date.getMinutes())));
    button.addEventListener("click", function () { emit("openTask", { taskID: entry.task_id }); });
    return button;
  }

  // The 进度 tab of a project: headline numbers, the plan and the recent task timeline.
  function create(options) {
    var projectID = options.projectID, emit = options.emit;
    var root = S.node("div", "project-progress"), stats = S.node("div", "project-stats");
    var timeline = S.node("section", "project-timeline");
    var plan = Plan.create({ projectID: projectID, emit: emit,
      handoff: function (text) { openDraft(projectID, text); } });
    [stats, plan.root, timeline].forEach(function (part) { root.appendChild(part); });
    options.pane.appendChild(root);

    function drawStats(summary, changes) {
      S.clear(stats);
      var attention = P.attentionCount(summary);
      stats.appendChild(stat("运行中", P.runningCount(summary), { open: options.showSessions }));
      stats.appendChild(stat("待处理", attention, { open: options.showSessions, attention: attention > 0 }));
      stats.appendChild(stat("本周完成", Number(summary.completed_tasks) || 0));
      if (changes && !changes.not_git_repository) {
        stats.appendChild(stat("未提交改动", changes.changed_files, { delta: changeDelta(changes) }));
      }
    }

    function drawTimeline(groups) {
      S.clear(timeline);
      timeline.appendChild(S.node("h3", null, "时间线"));
      groups.forEach(function (group) {
        timeline.appendChild(S.node("div", "project-timeline-day", group.label));
        group.items.forEach(function (item) { timeline.appendChild(timelineItem(item, emit)); });
      });
    }

    return {
      setAvailable: function (value) { if (!value) plan.update(null, { canEdit: false, available: false }); },
      update: function (page, feedbackID) {
        var detail = page.progressDetail && page.progressDetail.plan
          && page.progressDetail.plan.project_id === projectID ? page.progressDetail : null;
        var summary = detail && detail.summary || P.summaryMap(page).get(projectID) || P.zero(projectID);
        var changes = detail && detail.changes || null;
        P.renderStable(stats, JSON.stringify([summary, changes]), function () { drawStats(summary, changes); });
        plan.update(detail && detail.plan, { canEdit: !!page.canEditPlan, available: true, feedbackID: feedbackID });
        var groups = detail ? groupByDay(S.safeArray(detail.timeline), new Date()) : [];
        timeline.hidden = !groups.length;
        P.renderStable(timeline, JSON.stringify(groups.map(function (group) {
          return [group.label, group.items.map(function (item) { return item.entry; })];
        })), function () { drawTimeline(groups); });
      }
    };
  }

  global.CodexBridgeDesktopProjectProgressDetail = { create: create };
}(window));
