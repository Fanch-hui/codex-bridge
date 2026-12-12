(function (global) {
  "use strict";
  var S = global.CodexBridgeDesktopPageSupport, Progress = global.CodexBridgeDesktopProjectProgress, shell;
  var ProgressDetail = global.CodexBridgeDesktopProjectProgressDetail;
  var details = new Map(), detailSequence = 0;
  // `view` is local to this page: the 全部项目 board or one project's detail. The board is the default
  // until the user opens a project; `awaiting` is a project opened here that the host has not selected yet.
  var context = { page: null, emit: null, filter: "", view: "detail", touched: false, awaiting: null, feedbackID: null };

  function createShell() {
    var root = S.node("div", "project-library"), library = S.node("aside", "project-library-sidebar");
    library.setAttribute("aria-label", "工作文件夹");
    var toolbar = S.node("div", "project-library-toolbar");
    var search = S.node("input", "project-library-search");
    search.type = "search"; search.placeholder = "查找项目"; search.setAttribute("aria-label", "查找项目");
    search.addEventListener("input", function () { context.filter = search.value; renderList(); });
    var add = S.button("打开文件夹…", null, {}, null, "small");
    add.addEventListener("click", function () { context.emit("registerProject", {}); });
    toolbar.appendChild(search); toolbar.appendChild(add); library.appendChild(toolbar);
    var all = S.node("div", "project-library-all"), allRow = S.node("button", "project-library-row"), allTitle = S.node("span", "row-main");
    allRow.type = "button"; all.hidden = true;
    allRow.appendChild(S.icon("square.grid.2x2", "project-library-icon")); allTitle.appendChild(S.node("span", "row-title", "全部项目"));
    allRow.appendChild(allTitle); allRow.addEventListener("click", showOverview); all.appendChild(allRow); library.appendChild(all);
    var list = S.node("div", "project-library-list"), count = S.node("div", "project-library-count");
    library.appendChild(list); library.appendChild(count);
    var detailHost = S.node("div", "project-library-detail"), empty = S.node("div", "project-library-empty");
    var overview = Progress.createOverview(function (projectID) { openProject(projectID, true); });
    overview.root.hidden = true; detailHost.appendChild(overview.root);
    empty.appendChild(S.icon("folder.fill", "project-empty-icon"));
    empty.appendChild(S.node("h2", null, "打开工作文件夹"));
    empty.appendChild(S.node("p", null, "选择项目，查看会话、技能和验证命令。"));
    var emptyAdd = S.button("打开文件夹…", null, {}, null, "primary");
    emptyAdd.addEventListener("click", function () { context.emit("registerProject", {}); });
    empty.appendChild(emptyAdd); detailHost.appendChild(empty);
    root.appendChild(library); root.appendChild(detailHost);
    document.getElementById("projects-content").appendChild(root);
    return { add: add, emptyAdd: emptyAdd, all: all, allRow: allRow, list: list, count: count, detailHost: detailHost,
      empty: empty, overview: overview };
  }

  function render(page, emit, appUpdate, state) {
    context.page = page; context.emit = emit; context.awaiting = null;
    context.feedbackID = state && state.feedback && state.feedback.id || null;
    draw();
  }

  function openProject(projectID, showProgress) {
    var detail = details.get(projectID);
    context.touched = true; context.view = "detail";
    context.awaiting = context.page && context.page.selectedProjectID !== projectID ? projectID : null;
    if (detail && showProgress) detail.showProgress();
    context.emit("selectProject", { projectID: projectID });
    draw();
  }

  function showOverview() {
    context.touched = true; context.view = "overview"; context.awaiting = null;
    draw();
  }

  function draw() {
    var page = context.page;
    if (!shell) shell = createShell();
    shell.add.disabled = shell.emptyAdd.disabled = !page || !page.canRegister;
    if (!page) { details.forEach(function (detail) { detail.setAvailable(false); }); return; }
    var rows = S.safeArray(page.rows), ids = new Set(rows.map(function (row) { return row.projectID; }));
    var selected = rows.find(function (row) { return row.projectID === page.selectedProjectID; });
    var board = Progress.available(page) && rows.length > 0;
    if (!board) context.view = "detail";
    else if (!context.touched || (context.view === "detail" && !selected && !context.awaiting)) context.view = "overview";
    var overview = context.view === "overview", waiting = !!context.awaiting;
    shell.all.hidden = !board; renderList();
    shell.overview.root.hidden = !overview;
    if (overview) shell.overview.update(page);
    shell.empty.hidden = !!selected || overview || waiting;
    details.forEach(function (detail, id) {
      if (!ids.has(id)) { detail.root.remove(); details.delete(id); }
      else detail.root.hidden = overview || waiting || !selected || id !== selected.projectID;
    });
    if (!selected || overview || waiting) return;
    var detail = details.get(selected.projectID);
    if (!detail) {
      detail = createDetail(selected.projectID); details.set(selected.projectID, detail);
      shell.detailHost.appendChild(detail.root);
    }
    detail.root.hidden = false; detail.update(page, selected);
  }

  function renderList() {
    var page = context.page, rows = S.safeArray(page && page.rows), query = context.filter.trim().toLocaleLowerCase();
    var filtered = rows.filter(function (project) {
      return !query || [project.name, project.path, project.projectID].join(" ").toLocaleLowerCase().includes(query);
    });
    var summaries = Progress.summaryMap(page), board = !shell.all.hidden;
    var current = context.view === "detail" ? context.awaiting || page.selectedProjectID : null;
    shell.count.textContent = rows.length + " 个项目";
    shell.allRow.className = "project-library-row" + (board && context.view === "overview" ? " selected" : "");
    shell.allRow.setAttribute("aria-current", String(board && context.view === "overview"));
    var update = function () {
      var active = document.activeElement, focusID = active && active.dataset && shell.list.contains(active) ? active.dataset.projectId : null;
      var buttons = new Map();
      S.clear(shell.list);
      filtered.forEach(function (project) {
        var selected = project.projectID === current, summary = summaries.get(project.projectID);
        var row = S.node("button", "project-library-row" + (selected ? " selected" : "")); row.type = "button";
        row.dataset.projectId = project.projectID; buttons.set(project.projectID, row);
        row.setAttribute("aria-current", selected ? "true" : "false");
        row.appendChild(S.icon(selected ? "folder.fill" : "folder", "project-library-icon"));
        var copy = S.node("span", "row-main"); copy.appendChild(S.node("span", "row-title", project.name));
        var path = S.node("span", "row-detail", compactPath(project.path || project.detail || project.projectID));
        path.title = project.path || ""; copy.appendChild(path);
        var bar = summary && Progress.planBar(summary), mark = summary && Progress.indicator(summary);
        if (bar) copy.appendChild(bar);
        row.appendChild(copy);
        if (mark) row.appendChild(mark);
        row.addEventListener("click", function () { openProject(project.projectID, false); });
        shell.list.appendChild(row);
      });
      if (!filtered.length) shell.list.appendChild(S.node("p", "list-empty", query ? "没有匹配的项目" : "还没有项目"));
      if (focusID && buttons.has(focusID)) buttons.get(focusID).focus();
    };
    var stable = global.CodexBridgeDesktopStableRender;
    var signature = JSON.stringify([filtered, current, filtered.map(function (project) { return summaries.get(project.projectID); })]);
    if (stable) stable(shell.list, signature, update, true); else update();
  }

  function compactPath(value) {
    var parts = value.split(/[\\/]/).filter(Boolean);
    return parts.length > 2 ? "…/" + parts.slice(-2).join("/") : value;
  }

  function createDetail(projectID) {
    var current = { project: null }, signatures = {}, activeTab = "progress", chosen = false;
    var root = S.node("section", "project-workspace"), header = S.node("header", "project-workspace-heading");
    var copy = S.node("div", "project-workspace-title"), name = S.node("h2"), path = S.node("p", "project-path");
    copy.appendChild(name); copy.appendChild(path); header.appendChild(copy);
    var actions = S.node("div", "project-detail-actions"), start = S.button("新建对话", null, {}, null, "primary small");
    start.addEventListener("click", function () { global.CodexBridgeDesktopDSHWorkbench.openConversation(projectID); });
    actions.appendChild(start);
    var more = S.node("details", "project-maintenance"), remove = S.button("移除项目…", null, {}, null, "small danger");
    more.dataset.popup = "";
    more.appendChild(S.node("summary", null, "更多")); more.appendChild(remove);
    more.addEventListener("keydown", function (event) {
      if (event.key !== "Escape" || !more.open) return;
      event.preventDefault(); more.open = false; more.firstChild.focus();
    });
    remove.addEventListener("click", function () {
      if (remove.disabled || !global.confirm("从 Codex Bridge 移除项目“" + current.project.name + "”？\n本地磁盘文件会保留。")) return;
      S.setButtonPending(remove, true, "移除中…", "移除项目…");
      context.emit("removeProject", { projectID: projectID });
    });
    actions.appendChild(more); header.appendChild(actions); root.appendChild(header);
    var tabBar = S.node("div", "project-tabs"), paneHost = S.node("div", "project-tab-content");
    tabBar.setAttribute("role", "tablist"); tabBar.setAttribute("aria-label", "项目内容");
    var tabs = {}, panes = {}, baseID = "project-view-" + (++detailSequence);
    [ ["progress", "进度"], ["overview", "工作区"], ["sessions", "会话"], ["skills", "技能"] ].forEach(function (entry, index, entries) {
      var key = entry[0], tab = S.node("button", "project-tab", entry[1]); tab.type = "button";
      tab.id = baseID + "-tab-" + key; tab.setAttribute("role", "tab"); tab.setAttribute("aria-controls", baseID + "-" + key);
      var pane = S.node("section", "project-tab-pane"); pane.id = baseID + "-" + key;
      pane.setAttribute("role", "tabpanel"); pane.setAttribute("aria-labelledby", tab.id); pane.tabIndex = 0;
      tab.addEventListener("click", function () { choose(key); });
      tab.addEventListener("keydown", function (event) {
        var order = entries.map(function (item) { return item[0]; }).filter(function (id) { return !tabs[id].hidden; });
        var position = order.indexOf(key), next = -1;
        if (event.key === "ArrowRight") next = (position + 1) % order.length;
        if (event.key === "ArrowLeft") next = (position + order.length - 1) % order.length;
        if (event.key === "Home") next = 0;
        if (event.key === "End") next = order.length - 1;
        if (next < 0) return;
        event.preventDefault(); choose(order[next]); tabs[order[next]].focus();
      });
      tabs[key] = tab; panes[key] = pane; tabBar.appendChild(tab); paneHost.appendChild(pane);
    });
    root.appendChild(tabBar); root.appendChild(paneHost); selectTab(activeTab);
    var info = S.node("dl", "project-workspace-facts"), status = S.node("dd"), description = S.node("p", "project-workspace-description");
    info.appendChild(S.node("dt", null, "Git 状态")); info.appendChild(status);
    panes.overview.appendChild(info); panes.overview.appendChild(description);
    var identity = S.node("div", "project-identity-warning");
    var identityMessage = S.node("p"), identityDetails = S.node("p", "row-detail");
    identity.appendChild(identityMessage); identity.appendChild(identityDetails);
    var rebind = S.button("检查并重新验证…", null, {}, null, "small");
    identity.appendChild(rebind); panes.overview.appendChild(identity);
    rebind.addEventListener("click", function () {
      if (rebind.disabled || !current.project.rootChange) return;
      var change = current.project.rootChange;
      S.confirmDialog({
        title: "重新验证项目文件夹",
        message: "请确认当前文件夹是原项目。项目会话和权限将保留。",
        details: [["文件夹", change.path], ["原设备编号", change.registeredDevice],
          ["当前设备编号", change.currentDevice], ["目录编号", change.currentInode]],
        confirmTitle: "确认并重新验证",
        fallbackText: "确认当前文件夹是原项目？\n" + change.path + "\n设备编号：" +
          change.registeredDevice + " → " + change.currentDevice + "\n目录编号：" + change.currentInode
      }).then(function (confirmed) {
        if (!confirmed || !current.project || JSON.stringify(current.project.rootChange) !== JSON.stringify(change)) return;
        S.setButtonPending(rebind, true, "验证中…", "检查并重新验证…");
        context.emit("confirmProjectRootChange", { projectID: projectID, rootChange: change, confirmed: true });
      });
    });
    var commands = S.node("div", "project-verification"); panes.overview.appendChild(commands);

    var progress = ProgressDetail.create({ projectID: projectID, pane: panes.progress,
      emit: function (command, payload) { context.emit(command, payload); }, showSessions: function () { choose("sessions"); } });

    function choose(key) { chosen = true; selectTab(key); }
    function selectTab(key) {
      activeTab = key;
      Object.keys(tabs).forEach(function (id) {
        var selected = key === id; tabs[id].setAttribute("aria-selected", String(selected));
        tabs[id].tabIndex = selected ? 0 : -1; panes[id].hidden = !selected;
      });
    }
    function updateCollection(key, target, page, value) {
      var signature = JSON.stringify(value);
      if (signature === signatures[key]) return;
      var update = function () {
        S.clear(target); global.CodexBridgeDesktopProjectCollections.render(target, page, context.emit, key);
      };
      if (global.CodexBridgeDesktopStableRender) global.CodexBridgeDesktopStableRender(target, signature, update); else update();
      signatures[key] = signature;
    }
    return {
      root: root,
      showProgress: function () { if (!tabs.progress.hidden) choose("progress"); },
      setAvailable: function (available) {
        remove.disabled = start.disabled = rebind.disabled = !available;
        if (!available) progress.setAvailable(false);
      },
      update: function (page, project) {
        current.project = project; name.textContent = project.name;
        path.textContent = project.path || ""; path.title = project.path || ""; path.hidden = !project.path;
        var git = S.gitStateBadge(project.gitState);
        status.textContent = git ? git.label : "未检查";
        description.textContent = page.selectedProjectDetail || ""; description.hidden = !page.selectedProjectDetail;
        identity.hidden = !project.rootChange;
        if (project.rootChange) {
          var change = project.rootChange;
          identityMessage.textContent = change.canRebind ? "项目文件夹的设备编号发生变化，请确认当前文件夹。"
            : "项目文件夹身份发生变化，请恢复原来的文件夹后刷新项目。";
          identityDetails.textContent = "设备编号：" + change.registeredDevice + " → " + change.currentDevice
            + " · 目录编号：" + change.registeredInode + " → " + change.currentInode;
        }
        rebind.hidden = !project.rootChange || !project.rootChange.canRebind || !!project.isDefault;
        S.setButtonPending(rebind, false, null, "检查并重新验证…");
        rebind.disabled = !page.canRegister;
        // The default workspace is managed by Bridge itself and cannot be removed.
        more.hidden = !!project.isDefault;
        S.setButtonPending(remove, false, null, "移除项目…");
        remove.disabled = !page.canRemove || !!project.isDefault;
        start.disabled = !page.canRegister || !!project.rootChange;
        tabs.sessions.textContent = "会话 " + S.safeArray(page.sessions).length;
        tabs.skills.textContent = "技能 " + S.safeArray(page.skills).length;
        updateCollection("verification", commands, page, page.verificationCommands);
        updateCollection("sessions", panes.sessions, page, page.sessions);
        updateCollection("skills", panes.skills, page, page.skills);
        var hasProgress = Progress.available(page);
        tabs.progress.hidden = !hasProgress;
        if (!hasProgress && activeTab === "progress") selectTab("overview");
        else if (hasProgress && !chosen && activeTab !== "progress") selectTab("progress");
        if (hasProgress) progress.update(page, context.feedbackID);
      }
    };
  }

  global.CodexBridgeDesktopProjectsPage = { render: render };
}(window));
