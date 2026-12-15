(function () {
  let state = {
    values: {}, metadata: {}, descriptors: {}, loading: false,
    has_snapshot: false,
    error: "", locale: "zh-CN", mutation_status: "idle"
  };

  const mount = Number(document.getElementById("injector-mount")?.dataset.generation);
  const isZh = () => !String(state.locale || "").toLowerCase().startsWith("en");

  const i18n = {
    searchPlaceholder: () => isZh() ? "搜索字段名或值..." : "Search key or value...",
    fieldsCount: (total, ro) => isZh() ? `共 ${total} 个字段 (${ro} 个只读)` : `${total} fields (${ro} read-only)`,
    loading: () => isZh() ? "正在读取变量…" : "Loading variables…",
    empty: () => isZh() ? "还没有客户端变量" : "No client variables yet",
    noMatches: (q) => isZh() ? `未找到匹配 "${q}" 的变量` : `No variables match "${q}"`,
    clearSearch: () => isZh() ? "清空筛选" : "Clear Filter",
    refresh: () => isZh() ? "刷新" : "Refresh",
    newField: () => isZh() ? "+ 新建变量" : "+ New Variable",
    readOnly: () => isZh() ? "只读受保护" : "Read Only",
    editTitle: (can) => can ? (isZh() ? "编辑此变量" : "Edit variable") : (isZh() ? "当前无法编辑此变量" : "Editing unavailable"),
    deleteTitle: (can) => can ? (isZh() ? "删除此变量" : "Delete variable") : (isZh() ? "当前无法删除此变量" : "Deletion unavailable"),
    save: () => isZh() ? "保存变更" : "Save Changes",
    cancel: () => isZh() ? "取消" : "Cancel",
    confirmDeletePrompt: (key) => isZh() ? `确定要从会话状态中删除变量 ${JSON.stringify(key)} 吗？此操作无法撤销。` : `Are you sure you want to delete variable ${JSON.stringify(key)}? This cannot be undone.`,
    cannotEditReadOnly: () => isZh() ? "此字段受只读保护，不可修改" : "This field is read-only protected"
  };

  const ICONS = {
    edit: `<svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M11 4H4a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h14a2 2 0 0 0 2-2v-7"></path><path d="M18.5 2.5a2.121 2.121 0 0 1 3 3L12 15l-4 1 1-4 9.5-9.5z"></path></svg>`,
    trash: `<svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><polyline points="3 6 5 6 21 6"></polyline><path d="M19 6v14a2 2 0 0 1-2 2H7a2 2 0 0 1-2-2V6m3 0V4a2 2 0 0 1 2-2h4a2 2 0 0 1 2 2v2"></path><line x1="10" y1="11" x2="10" y2="17"></line><line x1="14" y1="11" x2="14" y2="17"></line></svg>`
  };

  // DOM elements
  const el = {
    search: document.getElementById("search"),
    summary: document.getElementById("summary"),
    btnRefresh: document.getElementById("btn-refresh"),
    btnNew: document.getElementById("btn-new"),
    list: document.getElementById("vars-list"),
    // Edit Modal
    modal: document.getElementById("edit-modal"),
    modalTitle: document.getElementById("modal-title"),
    modalKey: document.getElementById("modal-key"),
    modalVal: document.getElementById("modal-val"),
    modalAlert: document.getElementById("modal-alert"),
    btnModalSave: document.getElementById("modal-save"),
    btnModalCancel: document.getElementById("modal-cancel"),
    // Delete Modal
    deleteModal: document.getElementById("delete-modal"),
    deleteMsg: document.getElementById("delete-msg"),
    btnDeleteConfirm: document.getElementById("delete-confirm"),
    btnDeleteCancel: document.getElementById("delete-cancel")
  };

  let activeEditKey = null;
  let isCreatingNew = false;
  let pendingDeleteKey = null;
  let capturedWitness = null;
  let capturedSession = null;
  let submittedOperation = null;
  let draftOperation = null;
  let requestedDraft = null;
  const busy = () => ["pending", "saving", "queued", "unknown"].includes(state.mutation_status);
  const saved = () => Boolean(state.witness?.checkpoint_id);

  function eligible(key) {
    return Object.hasOwn(state.values, key) && state.metadata?.[key]?.owner === "client" &&
      state.metadata[key].visibility === "visible" && state.descriptors?.[key]?.kind === "custom";
  }
  function canEdit(key) {
    return !saved() && eligible(key) && state.descriptors[key].editable === true;
  }
  function canDelete(key) {
    return !saved() && eligible(key) && state.descriptors[key].deletable === true;
  }

  function displayKey(key) {
    return /[\u0000-\u001f\\"]/.test(key) || key !== key.trim() ? JSON.stringify(key) : key;
  }

  function render() {
    const status = document.getElementById("operation-status");
    const observe = document.getElementById("observe-operation");
    const activeModal = el.modal.classList.contains("open") ? el.modal : el.deleteModal.classList.contains("open") ? el.deleteModal : null;
    const restore = document.getElementById("restore-draft");
    restore.hidden = !!activeModal || saved() || !state.has_submitted_draft;
    restore.textContent = isZh() ? "恢复已提交的草稿" : "Restore submitted draft";
    const observeContainer = activeModal ? activeModal.querySelector(".modal-footer") : document.getElementById("operation-controls");
    if (observe.parentElement !== observeContainer) observeContainer.appendChild(observe);
    const detail = state.error === "NewFieldAlreadyExists"
      ? (isZh() ? "变量名已被占用" : "Variable name is already taken")
      : state.error || state.mutation_error;
    const limit = isZh() ? "变量视图超出 64 KiB 或 JSON 结构限制，暂时无法编辑。" : "Variables exceed the 64 KiB or JSON shape limit. Editing unavailable.";
    const error = state.limited ? [limit, detail || state.mutation_status].filter(Boolean).join(" ") : detail;
    status.textContent = error || (busy() ? (isZh() ? "变更状态：" : "Change status: ") + state.mutation_status : "");
    if (saved()) status.textContent = [isZh() ? "上次保存的状态（非实时，只读）" : "Last saved state. Read-only, not live.", status.textContent].filter(Boolean).join(" ");
    if (status.dataset) status.dataset.loading = busy() && !state.mutation_error && !state.error ? "true" : "false";
    observe.disabled = state.observation_generation === mount;
    const pendingElsewhere = state.mutation_generation != null && state.mutation_generation !== mount;
    observe.hidden = !pendingElsewhere && !["unknown", "queued"].includes(state.mutation_status);
    observe.textContent = isZh() ? "查询此操作结果" : "Observe this operation";
    el.btnNew.disabled = saved() || busy() || state.loading || !state.has_snapshot;
    el.btnModalSave.disabled = !state.has_snapshot || saved() || busy() || (!isCreatingNew && activeEditKey !== null && !canEdit(activeEditKey));
    el.btnDeleteConfirm.disabled = busy() || !canDelete(pendingDeleteKey);
    el.modalKey.disabled = !isCreatingNew || busy() || Boolean(state.limited);
    el.modalVal.disabled = busy() || Boolean(state.limited);
    el.btnModalCancel.disabled = busy();
    el.btnDeleteCancel.disabled = busy();
    if (el.modal.classList.contains("open")) el.modalAlert.textContent = error || "";
    if (el.deleteModal.classList.contains("open")) el.deleteMsg.textContent = error || i18n.confirmDeletePrompt(pendingDeleteKey);
    document.getElementById("key-label").textContent = isZh() ? "变量名称" : "Variable name";
    document.getElementById("value-label").textContent = isZh() ? "值（JSON 或文本）" : "Value (JSON or text)";
    document.getElementById("delete-title").textContent = isZh() ? "确认删除变量" : "Delete variable";
    el.btnRefresh.title = i18n.refresh();
    el.search.placeholder = i18n.searchPlaceholder();
    el.btnNew.textContent = i18n.newField();
    el.btnRefresh.disabled = state.loading && state.inspection_generation === mount;
    el.btnRefresh.setAttribute?.("aria-label", i18n.refresh());
    el.btnModalSave.textContent = i18n.save();
    el.btnModalCancel.textContent = el.btnDeleteCancel.textContent = i18n.cancel();
    el.btnDeleteConfirm.textContent = isZh() ? "确认删除" : "Delete";
    const allKeys = Object.keys(state.values || {}).filter(eligible).sort();

    if (state.limited) {
      el.list.textContent = el.summary.textContent = "";
      return;
    }
    if (state.loading && !state.has_snapshot && allKeys.length === 0) {
      el.list.innerHTML = `<div style="display:flex;align-items:center;justify-content:center;gap:8px;padding:24px;color:var(--text-sub);"><span class="du-spinner-ring" aria-hidden="true"></span><span>${i18n.loading()}</span></div>`;
      el.summary.textContent = "";
      return;
    }

    const query = el.search.value.trim().toLowerCase();
    el.summary.textContent = i18n.fieldsCount(allKeys.length, allKeys.filter(key => !canEdit(key)).length);
    if (!allKeys.length) {
      el.list.textContent = i18n.empty();
      return;
    }
    const matchedKeys = allKeys.filter(key => !query || key.toLowerCase().includes(query) ||
      JSON.stringify(state.values[key]).toLowerCase().includes(query));

    if (matchedKeys.length === 0) {
      el.list.innerHTML = `
        <div class="search-empty-box">
          <p>${i18n.noMatches(escapeHtml(query))}</p>
          <button id="btn-clear-search" class="btn btn-sm">${i18n.clearSearch()}</button>
        </div>
      `;
      const btnClear = document.getElementById("btn-clear-search");
      if (btnClear) {
        btnClear.addEventListener("click", () => {
          el.search.value = "";
          render();
        });
      }
      return;
    }

    // HTML normalizes line breaks. Keep the original key for each action.
    let html = "";
    for (const key of matchedKeys) {
      const val = state.values[key];
      const meta = state.metadata[key];
      const editable = canEdit(key) && !busy();
      const deletable = canDelete(key) && !busy();
      const valFormatted = typeof val === "object" ? JSON.stringify(val, null, 2) : String(val);
      const type = val === null ? "null" : Array.isArray(val) ? "array" : typeof val;
      const isPersisted = Boolean(meta.persistence === "persisted");

      const editTitle = i18n.editTitle(editable);
      const deleteTitle = i18n.deleteTitle(deletable);

      html += `
        <div class="var-card" data-key="${escapeHtml(key)}">
          <div class="card-header">
            <div class="card-title">
              <span>${escapeHtml(displayKey(key))}</span>
              <span style="font-size:10px;color:var(--text-sub);">(${type})</span>
            </div>
            <div class="card-badges">
              ${isPersisted ? `<span class="badge badge-persisted">${isZh() ? "已持久化" : "Persisted"}</span>` : ""}
              ${!canEdit(key) ? `<span class="badge badge-locked">🔒 ${i18n.readOnly()}</span>` : ""}
            </div>
          </div>
          <div class="val-preview">${escapeHtml(valFormatted)}</div>
          <div class="card-footer">
            <div style="font-size:11px;color:var(--text-sub);">
              ${isZh() ? "客户端变量" : "Client-owned"}
            </div>
            <div class="action-buttons">
              <button
                class="btn-icon op-edit"
                title="${editTitle}"
                ${!editable ? "disabled" : ""}
              >
                ${ICONS.edit}
              </button>
              <button
                class="btn-icon btn-icon-danger op-del"
                title="${deleteTitle}"
                ${!deletable ? "disabled" : ""}
              >
                ${ICONS.trash}
              </button>
            </div>
          </div>
        </div>
      `;
    }

    el.list.innerHTML = html;

    // Attach buttons with disabled guards
    el.list.querySelectorAll(".op-edit").forEach((btn, index) => {
      const key = matchedKeys[index];
      btn.dataset.key = key;
      btn.addEventListener("click", () => {
        if (btn.disabled) return;
        openEditModal(key, false);
      });
    });
    el.list.querySelectorAll(".op-del").forEach((btn, index) => {
      const key = matchedKeys[index];
      btn.dataset.key = key;
      btn.addEventListener("click", () => {
        if (btn.disabled) return;
        openDeleteModal(key);
      });
    });
  }

  function openEditModal(key, isNew, draft = null) {
    if (saved() || (!draft && busy())) return;
    if (!(draft && state.limited) && (!state.has_snapshot || (!isNew && !canEdit(key)))) return;
    capturedWitness = structuredClone(draft ? draft.expected : state.witness);
    capturedSession = state.session_id;
    submittedOperation = draft ? state.mutation_operation_id : null;
    draftOperation = submittedOperation;
    isCreatingNew = isNew;
    activeEditKey = key;
    el.modalAlert.textContent = "";

    if (isNew) {
      el.modalTitle.textContent = i18n.newField();
      el.modalKey.value = "";
      el.modalKey.disabled = false;
      el.modalVal.value = "{\n  \"example\": true\n}";
      el.btnModalSave.disabled = false;
    } else {
      el.modalTitle.textContent = `${isZh() ? "编辑" : "Edit"}: ${displayKey(key)}`;
      el.modalKey.value = displayKey(key);
      el.modalKey.disabled = true;
      const val = state.values[key];
      el.modalVal.value = JSON.stringify(val, null, 2);

      if (!canEdit(key)) {
        el.modalAlert.textContent = i18n.cannotEditReadOnly();
        el.btnModalSave.disabled = true;
      } else {
        el.btnModalSave.disabled = false;
      }
    }

    if (draft) {
      if (isNew) el.modalKey.value = draft.key;
      el.modalVal.value = draft.text;
    }
    el.modal.classList.add("open");
    render();
    (isNew ? el.modalKey : el.modalVal).focus?.();
  }

  function closeEditModal() {
    activeEditKey = null;
    el.modalKey.value = el.modalVal.value = "";
    el.modal.classList.remove("open");
  }

  // The broker sees a string. Check the decoded value against the same
  // Webview limits, including its surrounding action and witness.
  function fitsJsonBudget(message) {
    let nodes = 0;
    function visit(value, depth) {
      if (++nodes > 4096 || depth > 24) return false;
      if (typeof value === "number") return Number.isFinite(value);
      if (value === null || typeof value !== "object") return true;
      return Object.values(value).every(child => visit(child, depth + 1));
    }
    return visit(message, 0);
  }

  function saveModal() {
    const key = isCreatingNew ? el.modalKey.value.trim() : activeEditKey;
    if (!key) {
      el.modalAlert.textContent = isZh() ? "变量名不可为空" : "Variable name cannot be empty";
      return;
    }
    if ((isCreatingNew && Object.hasOwn(state.values, key)) || (!isCreatingNew && !canEdit(activeEditKey))) {
      el.modalAlert.textContent = i18n.cannotEditReadOnly();
      return;
    }

    if (!state.has_snapshot) return;
    const text = el.modalVal.value;
    let parsed;
    try {
      parsed = JSON.parse(text);
    } catch {
      // Unquoted text is an ordinary string.
    }

    if (saved() || busy() || capturedSession !== state.session_id) return;
    if (!capturedWitness || typeof crypto?.randomUUID !== "function") {
      el.modalAlert.textContent = isZh() ? "缺少状态版本或安全操作标识；请重新打开编辑器。" : "Missing state witness or secure operation identity; reopen the editor.";
      return;
    }
    if (!window.microcrab?.action) return;
    const payload = {
      operation_id: crypto.randomUUID(), expected: capturedWitness,
      key, draft_text: text, is_json: parsed !== undefined, is_new: isCreatingNew
    };
    const message = { type: "action", action: "save-json", payload };
    if (new TextEncoder().encode(JSON.stringify(message)).length > 64 * 1024) {
      el.modalAlert.textContent = isZh() ? "变更超过 64 KiB 消息大小限制，请缩短内容。" : "Edit exceeds the 64 KiB message limit. Shorten the value.";
      return;
    }
    if (payload.is_json && !fitsJsonBudget({ ...message, payload: { ...payload, draft_text: parsed } })) {
      el.modalAlert.textContent = isZh() ? "JSON 层级过深、节点过多或数字超出范围。" : "JSON exceeds depth, node count or numeric limits.";
      return;
    }
    submittedOperation = payload.operation_id;
    state.mutation_status = "saving";
    window.microcrab.action(message.action, payload);
    render();
  }

  // Custom Inline Delete Modal
  function openDeleteModal(key) {
    if (busy() || !canDelete(key)) return;
    capturedWitness = structuredClone(state.witness);
    capturedSession = state.session_id;
    submittedOperation = null;
    pendingDeleteKey = key;
    el.deleteMsg.textContent = i18n.confirmDeletePrompt(key);
    el.deleteModal.classList.add("open");
    el.btnDeleteConfirm.disabled = false;
  }

  function closeDeleteModal() {
    pendingDeleteKey = null;
    el.deleteModal.classList.remove("open");
  }

  function confirmDelete() {
    if (busy() || capturedSession !== state.session_id || !pendingDeleteKey || !canDelete(pendingDeleteKey)) return;
    if (!capturedWitness || typeof crypto?.randomUUID !== "function" || !window.microcrab?.action) return;
    submittedOperation = crypto.randomUUID();
    state.mutation_status = "saving";
    window.microcrab.action("delete-field", {
      operation_id: submittedOperation,
      expected: capturedWitness,
      key: pendingDeleteKey
    });
    render();
  }

  function escapeHtml(str) {
    return String(str)
      .replace(/&/g, "&amp;")
      .replace(/</g, "&lt;")
      .replace(/>/g, "&gt;")
      .replace(/"/g, "&quot;")
      .replace(/'/g, "&#039;");
  }

  // Events
  el.search.addEventListener("input", render);
  el.btnRefresh.addEventListener("click", () => {
    if (window.microcrab && window.microcrab.action) {
      window.microcrab.action("refresh", {});
    }
  });
  el.btnNew.addEventListener("click", () => openEditModal("", true));
  document.getElementById("restore-draft").addEventListener("click", () => {
    if (state.has_submitted_draft && !saved() && !el.modal.classList.contains("open") && !el.deleteModal.classList.contains("open")) {
      requestedDraft = state.mutation_operation_id;
      window.microcrab?.action?.("restore-draft", { operation_id: requestedDraft });
    }
  });
  el.btnModalCancel.addEventListener("click", () => {
    if (busy()) return;
    if (draftOperation && state.mutation_operation_id === draftOperation && state.has_submitted_draft) {
      window.microcrab?.action?.("discard-draft", { operation_id: draftOperation });
    }
    submittedOperation = null;
    closeEditModal();
    render();
  });
  el.btnModalSave.addEventListener("click", saveModal);

  el.btnDeleteCancel.addEventListener("click", closeDeleteModal);
  el.btnDeleteConfirm.addEventListener("click", confirmDelete);

  document.getElementById("observe-operation").addEventListener("click", () => {
    if (state.observation_generation !== mount && window.microcrab?.action) {
      window.microcrab.action("observe-operation", {});
    }
  });

  // microcrab state listener
  if (window.microcrab && window.microcrab.onViewState) {
    window.microcrab.onViewState((next) => {
      if (next && typeof next === "object") {
        if (next.draft_restore) {
          const draft = next.draft_restore;
          if (requestedDraft && draft.operation_id === requestedDraft && requestedDraft === state.mutation_operation_id && state.has_submitted_draft && !el.modal.classList.contains("open") && !el.deleteModal.classList.contains("open")) {
            requestedDraft = null;
            openEditModal(draft.key, draft.is_new, draft);
          }
          return;
        }
        const previousSession = state.session_id;
        state = { ...state, ...next };
        if (submittedOperation && state.mutation_operation_id === submittedOperation && state.has_submitted_draft) {
          draftOperation = submittedOperation;
        }
        if (!state.limited && activeEditKey && !isCreatingNew && !eligible(activeEditKey)) {
          el.modalVal.value = "";
          closeEditModal();
        }
        if (previousSession && previousSession !== state.session_id) {
          closeEditModal();
          closeDeleteModal();
          submittedOperation = null;
        }
        if (submittedOperation && state.mutation_operation_id === submittedOperation && state.mutation_status === "saved") {
          closeEditModal();
          closeDeleteModal();
          submittedOperation = null;
        }
        render();
      }
    });
  }

  // Initial render
  render();
})();
