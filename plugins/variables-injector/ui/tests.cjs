const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");
const { test } = require("node:test");

// Exercise the authored UI without dependencies or any real credential fixtures.
function surface() {
  function node(attributes = "") {
    const attrs = Object.fromEntries([...attributes.matchAll(/([\w-]+)="([^"]*)"/g)].map(([, key, value]) => [key, value]));
    const classes = new Set((attrs.class || "").split(/\s+/));
    const events = {};
    return {
      id: attrs.id, value: "", textContent: "", innerHTML: "", disabled: /\sdisabled(?:\s|$)/.test(attributes),
      dataset: { key: attrs["data-key"] }, parentElement: null,
      classList: {
        contains: (name) => classes.has(name), add: (name) => classes.add(name), remove: (name) => classes.delete(name),
        toggle(name, on) { if (on) classes.add(name); else classes.delete(name); }
      },
      addEventListener(event, handler) { events[event] = handler; },
      fire(event) { events[event]?.(); },
      appendChild(child) { child.parentElement = this; },
      querySelector() { return this.footer; },
      querySelectorAll(selector) {
        this.buttons ??= [];
        if (this.buttonSource !== this.innerHTML) {
          this.buttonSource = this.innerHTML;
          this.buttons = [...this.innerHTML.matchAll(/<button\b([^>]*)>/g)].map(([, attrs]) => node(attrs));
        }
        return this.buttons.filter((button) => button.classList.contains(selector.slice(1)));
      }
    };
  }
  const html = fs.readFileSync(path.join(__dirname, "index.html"), "utf8");
  const ids = Object.fromEntries([...html.matchAll(/<\w+\b([^>]*\bid="[^"]+"[^>]*)>/g)].map(([, attrs]) => {
    const element = node(attrs);
    return [element.id, element];
  }));
  ids["edit-modal"].footer = node();
  ids["delete-modal"].footer = node();
  const actions = [];
  let update;
  vm.runInNewContext(fs.readFileSync(path.join(__dirname, "app.js"), "utf8"), {
    document: { getElementById: (id) => ids[id] }, structuredClone, TextEncoder,
    crypto: { randomUUID: () => "00000000-0000-4000-8000-000000000001" },
    window: { microcrab: { onViewState: (listener) => { update = listener; }, action: (name, payload) => actions.push({ name, payload }) } }
  });
  const snapshot = (extra = {}) => update({ session_id: "session", has_snapshot: true, witness: { revision: 1 }, ...extra });
  return { ids, actions, update: snapshot, button: (selector, key) => ids["vars-list"].querySelectorAll(selector).find((button) => button.dataset.key === key) };
}

const editable = { kind: "custom", editable: true, deletable: true };

test("saved checkpoints remain read-only even with stale editable descriptors", () => {
  const ui = surface();
  ui.update({ locale: "en", witness: { checkpoint_id: "saved" }, values: { x: 1 }, metadata: { x: { owner: "client" } }, descriptors: { x: editable } });
  assert.match(ui.ids["operation-status"].textContent, /Read-only, not live/);
  assert.equal(ui.ids["btn-new"].disabled, true);
  ui.ids["btn-new"].fire("click");
  assert.equal(ui.ids["edit-modal"].classList.contains("open"), false);
  assert.deepEqual(ui.actions, []);
  ui.update({ locale: "en" });
  assert.equal(ui.ids["btn-new"].disabled, false);
});

const client = { visibility: "visible", owner: "client", persistence: "persisted" };
for (const blocked of [{ owner: "runtime" }, { visibility: "secret" }, { visibility: "invisible" }]) {
  test("only visible permitted values enter the list and search " + JSON.stringify(blocked), () => {
    const ui = surface();
    const values = { allowed: 1 };
    Object.defineProperty(values, "other", { enumerable: true, get() { throw Error("forbidden value read"); } });
    ui.update({ values, metadata: { allowed: client, other: { ...client, ...blocked } }, descriptors: { allowed: editable, other: editable } });
    assert.ok(ui.button(".op-edit", "allowed"));
    assert.equal(ui.button(".op-edit", "other"), undefined);
    assert.equal(ui.button(".op-del", "other"), undefined);
    ui.ids.search.value = "other";
    ui.ids.search.fire("input");
    assert.deepEqual(ui.actions, []);
  });
}
test("descriptor-permitted visible Agent variables are editable and deletable while read-only Agent rows stay hidden", () => {
  const ui = surface();
  const agentMeta = { visibility: "visible", owner: "agent", persistence: "persisted" };
  ui.update({
    values: { agent_rw: 42, agent_ro: 99 },
    metadata: { agent_rw: agentMeta, agent_ro: agentMeta },
    descriptors: {
      agent_rw: editable,
      agent_ro: { kind: "custom", editable: false, deletable: false }
    }
  });
  assert.ok(ui.button(".op-edit", "agent_rw"));
  assert.ok(ui.button(".op-del", "agent_rw"));
  assert.equal(ui.button(".op-edit", "agent_ro"), undefined);
  assert.equal(ui.button(".op-del", "agent_ro"), undefined);
});
test("a draft retains its opening witness when inspection advances", () => {
  const ui = surface();
  ui.update({ values: { field: 1 }, metadata: { field: client }, descriptors: { field: editable } });
  ui.button(".op-edit", "field").fire("click");
  ui.update({ witness: { revision: 2 } });
  ui.ids["modal-val"].value = "false";
  ui.ids["modal-save"].fire("click");
  assert.equal(ui.actions.length, 1);
  assert.equal(ui.actions[0].payload.expected.revision, 1);
  assert.equal(ui.actions[0].payload.draft_text, "false");
  assert.equal(ui.actions[0].payload.is_json, true);
});

test("submitted fields are frozen until the operation resolves and preserved on rejection", () => {
  const ui = surface();
  ui.update();
  ui.ids["btn-new"].fire("click");
  const key = ui.ids["modal-key"], value = ui.ids["modal-val"];
  key.value = "draft";
  value.value = "2";
  ui.ids["modal-save"].fire("click");
  for (const status of ["saving", "queued", "unknown"]) {
    ui.update({ mutation_status: status });
    assert.equal(key.disabled, true);
    assert.equal(value.disabled, true);
  }
  ui.update({ mutation_status: "error", mutation_error: "rejected" });
  assert.equal(key.disabled, false);
  assert.equal(value.disabled, false);
  assert.equal(key.value, "draft");
  assert.equal(value.value, "2");
  assert.equal(ui.actions.length, 1);
});

test("encoded JSON keeps Webview shape limits and leaves rejected input editable", () => {
  const ui = surface();
  ui.update({ locale: "en" });
  ui.ids["btn-new"].fire("click");
  ui.ids["modal-key"].value = "draft";
  for (const text of ["[".repeat(23) + "0" + "]".repeat(23), JSON.stringify(Array(4096).fill(0)), "1e400"]) {
    ui.ids["modal-val"].value = text;
    ui.ids["modal-save"].fire("click");
    assert.match(ui.ids["modal-alert"].textContent, /JSON exceeds/);
    assert.equal(ui.ids["modal-val"].value, text);
    assert.equal(ui.ids["modal-val"].disabled, false);
    assert.deepEqual(ui.actions, []);
  }
});
