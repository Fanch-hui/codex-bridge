(function (global) {
  "use strict";
  var S = global.CodexBridgeDesktopPageSupport;

  function read(control) { return control.type === "checkbox" ? control.checked : control.value; }
  function write(control, value) {
    if (control.type === "checkbox") control.checked = !!value;
    else control.value = value == null ? "" : value;
  }

  function bind(controls) {
    var fields = {};
    Object.keys(controls).forEach(function (key) {
      var control = controls[key];
      var field = { control: control, baseline: read(control), server: read(control), composing: false };
      fields[key] = field;
      control.addEventListener("compositionstart", function () { field.composing = true; });
      control.addEventListener("compositionend", function () {
        field.composing = false;
        sync(field, field.server);
      });
    });
    function sync(field, value) {
      field.server = value;
      if (field.composing) return;
      if (read(field.control) === field.baseline && read(field.control) !== value) write(field.control, value);
      field.baseline = value;
    }
    return {
      update: function (values) {
        Object.keys(fields).forEach(function (key) { sync(fields[key], values[key]); });
      },
      reset: function (values) {
        Object.keys(fields).forEach(function (key) {
          var field = fields[key];
          var value = values[key];
          field.composing = false;
          field.server = value;
          field.baseline = value;
          write(field.control, value);
        });
      },
      values: function () {
        var values = {};
        Object.keys(fields).forEach(function (key) { values[key] = read(fields[key].control); });
        return values;
      }
    };
  }

  function selectOptions(control, choices, preserveMissing) {
    var value = control.value;
    var options = preserveMissing === false ? S.safeArray(choices) : S.choices(value, choices);
    // The native picker can remain open while another provider finishes loading.
    // Retain its options and patch only rows whose displayed fields actually changed.
    var rows = control.__choiceRows;
    if (!rows) {
      rows = control.__choiceRows = Array.from(control.children).map(function (node) {
        return { node: node, id: node.value, title: node.textContent, disabled: node.disabled, detail: node.title };
      });
    }
    var changed = rows.length !== options.length;
    while (rows.length > options.length) rows.pop().node.remove();
    options.forEach(function (choice, index) {
      var old = rows[index], disabled = choice.enabled === false, detail = choice.detail || "";
      if (old && old.id === choice.id && old.title === choice.title
          && old.disabled === disabled && old.detail === detail) return;
      var node = old ? old.node : S.node("option");
      if (!old || old.id !== choice.id) node.value = choice.id;
      if (!old || old.title !== choice.title) node.textContent = choice.title == null ? "" : choice.title;
      if (!old || old.disabled !== disabled) node.disabled = disabled;
      if (!old || old.detail !== detail) node.title = detail;
      if (!old) control.appendChild(node);
      rows[index] = { node: node, id: choice.id, title: choice.title, disabled: disabled, detail: detail };
      changed = true;
    });
    if (!changed) return;
    control.value = value;
  }

  global.CodexBridgeDesktopFormDraft = { bind: bind, selectOptions: selectOptions };
}(window));
