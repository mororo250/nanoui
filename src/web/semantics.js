// DOM projection of the current Zig frame. The canvas owns layout and paint.
const button = new Set(["combobox", "button", "tab", "checkbox", "switch_toggle", "radio_button", "row", "option", "menu_button", "menu_item", "menu_item_checkbox", "menu_item_radio", "link"]);
const roles = { checkbox: "checkbox", switch_toggle: "switch", radio_button: "radio", tab: "tab", option: "option", link: "link", menu_button: "button", progress_indicator: "progressbar", menu: "menu", menu_item: "menuitem", menu_item_checkbox: "menuitemcheckbox", menu_item_radio: "menuitemradio", dialog: "dialog", status: "status", alert: "alert", combobox: "combobox", complementary: "complementary", navigation: "navigation", main: "main", item_list: "list", list_item: "listitem" };
const containers = new Set(["list", "listbox", "menu", "dialog", "complementary", "navigation", "main", "item_list", "list_item"]);
const liveRegions = new Set(["status", "alert"]);
// Whether an item is to be a real link: a link or a menu item with an address
// that leads to a page. Not to a script (`javascript:`, `data:`), as the
// browser's own parser reads it, which drops leading spaces and control
// characters, and tabs and line breaks anywhere.
const linkable = item => {
  if (!item.href || !item.enabled || (item.role !== "link" && item.role !== "menu_item")) return false;
  try { return !["javascript:", "data:"].includes(new URL(item.href, document.baseURI).protocol); } catch { return false; }
};
const tagFor = (item, combobox) => item.role === "text_field" ? (item.password || combobox ? "input" : "textarea") :
  containers.has(item.role) ? "div" : linkable(item) ? "a" :
  button.has(item.role) ? "button" : "span";
let nextProjection = 0;
const isEditor = node => node?.tagName === "TEXTAREA" || node?.tagName === "INPUT";
const takesFocus = node => node?.tagName === "BUTTON" || node?.tagName === "A" || isEditor(node);

export function createSemantics(canvas, send, pickFile, hitAt) {
  const prefix = `nanoui-${++nextProjection}-`;
  const domId = id => `${prefix}${id}`;
  const root = document.createElement("div");
  root.dataset.nanouiSemantics = "";
  const live = document.createElement("span");
  live.setAttribute("role", "status");
  live.style.cssText = "position:fixed;width:1px;height:1px;overflow:hidden;clip-path:inset(50%)";
  // Holds what `aria-describedby` points at. Before `live`, so that placing
  // the elements after it leaves it be.
  const notes = document.createElement("div");
  notes.hidden = true;
  // What an input method is composing. The editor cannot show it: it holds
  // the field's whole text.
  const preedit = document.createElement("span");
  preedit.dataset.nanouiPreedit = "";
  preedit.setAttribute("aria-hidden", "true");
  preedit.style.cssText = "position:fixed;display:none;pointer-events:none;white-space:pre;font:16px sans-serif;background:#fff;color:#000;text-decoration:underline";
  root.append(preedit, notes, live);
  canvas.after(root);
  const descriptions = new Map();
  // The browser's own Tab would leave a modal dialog for the page.
  const trap = e => {
    if (e.key !== "Tab" || e.defaultPrevented || e.ctrlKey || e.altKey || e.metaKey) return;
    const modal = [...root.querySelectorAll('[aria-modal="true"]')].at(-1);
    if (!modal) return;
    const stops = [...modal.querySelectorAll("a[href], button, input, textarea")].filter(node =>
      node.tabIndex >= 0 && node.getAttribute("aria-disabled") !== "true");
    e.preventDefault();
    if (!stops.length) return;
    const at = stops.indexOf(document.activeElement);
    stops[e.shiftKey ? (at <= 0 ? stops.length - 1 : at - 1) : (at + 1) % stops.length].focus({ preventScroll: true });
  };
  root.addEventListener("keydown", trap);
  canvas.addEventListener("keydown", trap);
  const nodes = new Map();
  const fileButtons = new Map();
  let lastJson, focused, editor;
  let focusedId = "0";
  let reconciling = false;
  const encoder = new TextEncoder();

  const describe = (node, id, text) => {
    let note = descriptions.get(id);
    if (!text) {
      note?.remove();
      descriptions.delete(id);
      node.removeAttribute("aria-describedby");
      return;
    }
    if (!note) {
      note = document.createElement("span");
      note.id = `${domId(id)}-hint`;
      notes.append(note);
      descriptions.set(id, note);
    }
    if (note.textContent !== text) note.textContent = text;
    node.setAttribute("aria-describedby", note.id);
  };

  // `box` is the control's area; `anchor` is where its node sits, which for
  // the focused editor is the caret, so IME candidates appear beside it.
  // `b` is the canvas's place in the window, read once for a whole pass: asked
  // after a style write, the browser lays the page out again to answer.
  const place = (node, rect, b) => {
    node.anchor = rect;
    Object.assign(node.style, {
      left: `${b.left + rect.x}px`, top: `${b.top + rect.y}px`,
      width: `${Math.max(1, rect.w)}px`, height: `${Math.max(1, rect.h)}px`,
    });
  };
  // An editor holds its field's text and selection, for assistive technology
  // to read; a password's stays empty. Zig owns both: whatever the browser
  // changed in the element is put back.
  const settle = node => {
    const { value, start, end, direction } = node.mirror;
    if (node.value !== value) node.value = value;
    if (document.activeElement === node &&
        (node.selectionStart !== start || node.selectionEnd !== end || (start !== end && node.selectionDirection !== direction)))
      node.setSelectionRange(start, end, direction);
  };
  // The DOM keeps one kind of line break, so offsets are counted without the others.
  const plain = text => text.replace(/\r\n?/g, "\n");
  const mirror = (node, item, focus) => {
    const text = item.password ? "" : item.value ?? "";
    const own = focus && !item.password && focus.id === item.id;
    const at = offset => plain(text.slice(0, offset)).length;
    node.mirror = {
      value: plain(text),
      start: own ? at(focus.start) : node.mirror.start,
      end: own ? at(focus.end) : node.mirror.end,
      direction: own && focus.backward ? "backward" : "forward",
    };
    // Changing the value would end a composition.
    if (!node.composing) settle(node);
  };
  // `kind`: 0 typed, 1 cut, 2 pasted.
  const sendText = (id, value, kind = 0) => {
    // Encode at delivery to keep the reusable WASM buffer scoped to one frame.
    if (!value || value.length > 65536) return;
    const bytes = encoder.encode(value);
    if (bytes.length <= 65536) send(["text", id, bytes, kind]);
  };
  function create(item, id, tag) {
    const password = item.password;
    const node = document.createElement(tag);
    // 16px keeps iOS from zooming the page when the editor takes focus.
    node.style.cssText = "position:fixed;opacity:0;pointer-events:none;margin:0;box-sizing:border-box;font-size:16px";
    node.id = domId(id);
    node.box = item.rect;
    if (password) node.type = "password";
    if (tag === "button") {
      node.type = "button";
      node.addEventListener("click", () => {
        const file = fileButtons.get(id);
        if (file) {
          if (node.getAttribute("aria-disabled") !== "true") pickFile(id, file);
        }
        else send(["access", id, true]);
      });
    }
    if (tag === "a") {
      // Unlike the other elements, a link takes the pointer, so that the
      // browser offers its own menu and opens tabs on a middle or modified
      // click. A plain press goes to the canvas (input.js), which activates
      // the box; the link itself is never followed by one.
      node.draggable = false;
      node.style.touchAction = "none";
      node.style.cursor = "pointer";
      let pressed = false;
      node.addEventListener("pointerdown", () => { pressed = true; });
      // A press's own click goes to the canvas, so the mark stays. A key or a
      // screen reader's keystroke comes before the next click that counts:
      // Firefox gives Return's a `detail` of 1.
      node.addEventListener("keydown", () => { pressed = false; });
      node.addEventListener("click", e => {
        if (e.ctrlKey || e.metaKey || e.shiftKey || e.altKey) return;
        e.preventDefault();
        // Without a press it is Return or a screen reader.
        if (e.detail === 0 || !pressed) send(["access", id, true]);
        pressed = false;
      });
    }
    if (tag !== "span") node.addEventListener("focus", () => {
      if (!reconciling) send(["access", id, false]);
    });
    if (tag === "textarea" || tag === "input") {
      node.mirror = { value: "", start: 0, end: 0, direction: "forward" };
      // The caret stays within the box, however long the text.
      node.style.whiteSpace = "pre";
      node.style.overflow = "hidden";
      const endComposition = () => {
        node.composing = false;
        preedit.style.display = "none";
        preedit.textContent = "";
      };
      // Zig's focus, or the DOM's before a frame has passed it on: the
      // events reach Zig in order, and it drops what is not its field's.
      const takes = () => focused?.id === id || document.activeElement === node;
      node.spellcheck = false;
      // Corrections would rewrite text Zig already holds.
      node.setAttribute("autocapitalize", "off");
      node.setAttribute("autocorrect", "off");
      node.addEventListener("compositionstart", () => {
        node.composing = true;
        if (focused?.id !== id || focused.password) return;
        Object.assign(preedit.style, { display: "block", left: node.style.left, top: node.style.top });
      });
      node.addEventListener("compositionupdate", e => {
        if (node.composing && !password) preedit.textContent = e.data;
      });
      node.addEventListener("compositionend", e => {
        endComposition();
        // A password's too. The browser keeps input methods out of one itself:
        // what still composes there is a dead key's letter.
        if (takes()) sendText(id, e.data);
        settle(node);
      });
      node.addEventListener("blur", () => {
        endComposition();
        settle(node);
      });
      node.addEventListener("input", e => {
        if (node.composing || e.isComposing) return;
        // compositionend sent what an input method made; Firefox says so again.
        // Deleting and undoing are Zig's, by their keys.
        if (takes() && e.inputType !== "insertFromComposition" && e.inputType !== "insertCompositionText" &&
            !/^(delete|history|format)/.test(e.inputType ?? "")) {
          // Without `data`, what was put in place of the selection.
          const { value, start, end } = node.mirror;
          sendText(id, e.data ?? node.value.slice(start, node.value.length - (value.length - end)));
        }
        settle(node);
      });
      node.addEventListener("paste", e => {
        if (!takes() || !e.clipboardData) return;
        e.preventDefault();
        sendText(id, e.clipboardData.getData("text/plain"), 2);
      });
      for (const type of ["copy", "cut"]) node.addEventListener(type, e => {
        if (password) {
          e.preventDefault();
          return;
        }
        if (focused?.id !== id || !focused.selection || !e.clipboardData) return;
        e.clipboardData.setData("text/plain", focused.selection);
        e.preventDefault();
        if (type === "cut" && focused.selection.length <= 65536) {
          const bytes = encoder.encode(focused.selection);
          if (bytes.length <= 65536) send(["text", id, bytes, 1]);
        }
      });
    }
    return node;
  }

  function publish(json) {
    if (json === lastJson) return;
    lastJson = json;
    const snapshot = JSON.parse(json);
    const active = document.activeElement;
    const owned = active === canvas || root.contains(active);
    const ids = new Set();
    // The element Zig had the focus on.
    const held = nodes.get(BigInt(focusedId));
    const created = new Set();
    reconciling = true;
    try {
      const at = canvas.getBoundingClientRect();
      // Each parent's last placed child: the root's starts after the live region.
      const previous = new Map([[root, live]]);
      const lists = new Map();
      const itemsById = new Map(snapshot.items.map(item => [item.id, item]));
      const hasId = id => id && id !== "0";
      const isCombobox = item => item.role === "text_field" && !item.password && hasId(item.controls) &&
        (!itemsById.has(item.controls) || itemsById.get(item.controls).role === "listbox");
      const popups = new Set(snapshot.items.filter(isCombobox).map(item => item.controls));
      for (const item of snapshot.items) {
        const id = BigInt(item.id);
        ids.add(id);
        let node = nodes.get(id);
        const combobox = isCombobox(item);
        const tag = tagFor(item, combobox);
        if (node && (node.localName !== tag || (tag === "input" && (node.type === "password") !== !!item.password))) {
          node.remove();
          nodes.delete(id);
          node = undefined;
        }
        if (!node) {
          node = create(item, id, tag);
          created.add(node);
          nodes.set(id, node);
          root.append(node);
        }
        // A container's elements live inside its node.
        const list = item.container && item.container !== "0" ? nodes.get(BigInt(item.container)) : null;
        const parent = list?.tagName === "DIV" ? list : root;
        if (list && parent === list) {
          const kinds = lists.get(list) ?? new Set();
          kinds.add(item.role);
          lists.set(list, kinds);
        }
        const last = previous.get(parent);
        const want = last ? last.nextSibling : parent.firstChild;
        // Leave the active node in place within its parent; moving other
        // siblings restores their order without blurring it. A change of
        // parent must still establish the new ownership before using siblings.
        if (node !== want && (node !== active || node.parentNode !== parent))
          parent.insertBefore(node, want);
        previous.set(parent, node);
        node.box = item.rect;
        place(node, item.rect, at);
        if (isEditor(node)) {
          // Said on every pass: another field can take this node's place. A
          // masked field asks for a new password unless it says otherwise, so
          // that a manager does not put the login password into a secret.
          const autocomplete = !item.password ? "off" : item.purpose === "current_password" ? "current-password" : "new-password";
          if (node.getAttribute("autocomplete") !== autocomplete) node.setAttribute("autocomplete", autocomplete);
          if (item.purpose === "numeric") node.setAttribute("inputmode", "numeric");
          else node.removeAttribute("inputmode");
          mirror(node, item, snapshot.focus);
          if (!item.placeholder) node.removeAttribute("placeholder");
          else if (node.placeholder !== item.placeholder) node.placeholder = item.placeholder;
        }
        if (tag === "a") {
          if (node.getAttribute("href") !== item.href) node.setAttribute("href", item.href);
          // Under a popup, the pointer is the popup's: it goes to the canvas.
          node.style.pointerEvents = item.covered ? "none" : "auto";
        }
        if (item.file_picker) {
          fileButtons.set(id, item.file_picker);
          // Under a popup, the pointer is the popup's: it goes to the canvas.
          node.style.pointerEvents = item.covered ? "none" : "auto";
          node.style.cursor = "pointer";
        } else if (fileButtons.delete(id)) {
          node.style.pointerEvents = "none";
          node.style.cursor = "";
        }
        if (node.tagName === "SPAN") {
          if (node.textContent !== item.label) node.textContent = item.label;
          if (liveRegions.has(item.role)) {
            node.setAttribute("role", item.role);
            node.removeAttribute("aria-level");
          } else if (item.header) {
            node.setAttribute("role", "heading");
            node.setAttribute("aria-level", String(item.level || 2));
          } else {
            node.removeAttribute("role");
            node.removeAttribute("aria-level");
          }
        } else {
          if (node.getAttribute("aria-label") !== item.label) node.setAttribute("aria-label", item.label);
          if (item.modal) node.setAttribute("aria-modal", "true");
          else node.removeAttribute("aria-modal");
          // 4. a combobox shows its value; a search field says what it is for.
          if (item.role === "combobox" && node.textContent !== item.value) node.textContent = item.value;
          // What the element opens.
          const popup = item.role === "combobox" ? "listbox" : item.role === "menu_button" ? "menu" : null;
          if (popup) node.setAttribute("aria-haspopup", popup);
          else node.removeAttribute("aria-haspopup");
          if (item.search) node.setAttribute("role", "searchbox");
          if (item.invalid) node.setAttribute("aria-invalid", "true");
          else node.removeAttribute("aria-invalid");
          // aria-disabled keeps disabled controls in screen-reader navigation;
          // Zig ignores actions on them.
          if (item.enabled) node.removeAttribute("aria-disabled");
          else node.setAttribute("aria-disabled", "true");
          // A list of tabs becomes a tab list below. Other lists are labelled groups.
          const role = combobox ? "combobox" : item.role === "list" ? "group" : item.role === "listbox" ? "listbox" : roles[item.role];
          if (role) node.setAttribute("role", role);
          else if (!item.search) node.removeAttribute("role");
          if (item.role === "progress_indicator" && item.progress_percent != null) {
            const value = String(item.progress_percent);
            if (node.getAttribute("aria-valuenow") !== value) node.setAttribute("aria-valuenow", value);
          } else node.removeAttribute("aria-valuenow");
          const checked = ["checkbox", "switch_toggle", "radio_button", "menu_item_checkbox", "menu_item_radio"].includes(item.role);
          const selectable = item.role === "tab" || item.role === "option";
          if (checked) node.setAttribute("aria-checked", String(item.selected));
          else node.removeAttribute("aria-checked");
          if (selectable) node.setAttribute("aria-selected", String(item.selected));
          else node.removeAttribute("aria-selected");
          if (!checked && !selectable && item.selected) node.setAttribute("aria-current", "true");
          else node.removeAttribute("aria-current");
          for (const [name, value] of [["aria-posinset", item.position], ["aria-setsize", item.set_size]]) {
            if (item.role === "option" && value) node.setAttribute(name, String(value));
            else node.removeAttribute(name);
          }
          const controls = itemsById.get(item.controls);
          const descendant = itemsById.get(item.active_descendant);
          // Focus stays in the query while its listbox options are active descendants.
          if (combobox) {
            node.setAttribute("aria-expanded", String(!!controls));
            node.setAttribute("aria-autocomplete", "list");
          } else {
            if (item.expanded == null) node.removeAttribute("aria-expanded");
            else node.setAttribute("aria-expanded", String(item.expanded));
            node.removeAttribute("aria-autocomplete");
          }
          if (controls) node.setAttribute("aria-controls", domId(BigInt(controls.id)));
          else node.removeAttribute("aria-controls");
          if (controls && descendant?.container === controls.id)
            node.setAttribute("aria-activedescendant", domId(BigInt(descendant.id)));
          else node.removeAttribute("aria-activedescendant");
          if (item.role === "option" && popups.has(item.container)) node.tabIndex = -1;
          else node.removeAttribute("tabindex");
        }
      }
      for (const item of snapshot.items) {
        const id = BigInt(item.id);
        describe(nodes.get(id), id, item.hint);
      }
      for (const [list, kinds] of lists) if (kinds.has("tab") && list.getAttribute("role") === "group") list.setAttribute("role", "tablist");
      for (const [id, node] of nodes) if (!ids.has(id)) {
        node.remove();
        nodes.delete(id);
        fileButtons.delete(id);
        descriptions.get(id)?.remove();
        descriptions.delete(id);
      }
      focused = snapshot.focus ? { ...snapshot.focus, id: BigInt(snapshot.focus.id) } : null;
      const nextEditor = focused ? nodes.get(focused.id) : null;
      const now = snapshot.focused_id ?? "0";
      const target = nodes.get(BigInt(now));
      const moved = now !== focusedId || created.has(target);
      focusedId = now;
      if (isEditor(nextEditor)) {
        place(nextEditor, focused.rect, at);
        if (owned && document.activeElement !== nextEditor) nextEditor.focus({ preventScroll: true });
      } else if (owned) {
        // Return and Space press the DOM's focused element, so it goes where
        // Zig's focus goes. What cannot take it leaves the canvas the keys.
        const lost = active === editor || document.activeElement !== active;
        if (lost || (moved && (takesFocus(target) || document.activeElement === held))) {
          const next = takesFocus(target) ? target : canvas;
          if (document.activeElement !== next) next.focus({ preventScroll: true });
        }
      }
      // A field focused just now takes its selection.
      if (isEditor(nextEditor) && !nextEditor.composing) settle(nextEditor);
      editor = nextEditor;
      if (snapshot.announcement) live.textContent = snapshot.announcement;
    } finally {
      reconciling = false;
    }
  }

  // The canvas moves with page scroll, resizes and the on-screen keyboard.
  const relayout = () => {
    const b = canvas.getBoundingClientRect();
    for (const node of nodes.values()) if (node.anchor) place(node, node.anchor, b);
  };
  const view = globalThis.visualViewport;
  globalThis.addEventListener("scroll", relayout, { capture: true, passive: true });
  globalThis.addEventListener("resize", relayout);
  view?.addEventListener("resize", relayout);
  view?.addEventListener("scroll", relayout);

  // The enabled editor on top at a canvas point, so a tap can focus it while
  // the browser still treats the event as a user gesture (iOS shows its
  // keyboard only then). One under a popup or a dialog is not there.
  function editorAt(x, y) {
    const node = nodes.get(hitAt(x, y));
    return isEditor(node) && node.getAttribute("aria-disabled") !== "true" ? node : null;
  }

  return { root, publish, editorAt, setCanvas(next) {
    canvas.removeEventListener("keydown", trap);
    next.addEventListener("keydown", trap);
    canvas = next;
    lastJson = undefined;
  }, destroy() {
    globalThis.removeEventListener("scroll", relayout, { capture: true });
    globalThis.removeEventListener("resize", relayout);
    view?.removeEventListener("resize", relayout);
    view?.removeEventListener("scroll", relayout);
    canvas.removeEventListener("keydown", trap);
    root.remove();
    nodes.clear();
    fileButtons.clear();
    lastJson = focused = editor = undefined;
  } };
}
