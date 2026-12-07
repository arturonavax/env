import { View, div } from "gpui-kit";
import { h_flex } from "gpui-base";
import { run, props, closeOverlay, theme, focused, panes, terminalRows } from "herdr";

const isWordChar = ch => ch !== "" && /[\p{L}\p{N}_]/u.test(ch);
const isBlank = ch => ch === "" || /\s/u.test(ch);
const charClass = ch => (isBlank(ch) ? 0 : isWordChar(ch) ? 1 : 2);

export default class CopyMode extends View {
  init(_props, cx) {
    this.visual = null; // null (NORMAL) | "cell" (VISUAL) | "line" (V-LINE)
    this.anchor = null;
    this.cursor = null;
    this.desiredCol = null;
    this.pendingKey = null;
    this.handle = cx.focus_handle();
    this.handle.focus();
    // Position a 1-cell block cursor at the terminal's active cursor (no selection range).
    run("terminal.select", { at: "cursor", mode: "cell" });
  }

  _termInfo() {
    const f = focused();
    const term = f?.terminal ?? null;
    const meta = term ? terminalRows(term, 0, 1) : null;
    const total = meta?.total ?? 0;
    const pane = panes().find(p => p.focused);
    const scroll = pane?.scroll ?? null;
    const pageRows = scroll?.len ?? Math.min(total || 24, 40);
    return { f, term, total, scroll, pageRows };
  }

  _rowCells(term, row) {
    const cells = terminalRows(term, row, 1)?.rows?.[0]?.cells ?? [];
    const cols = [];
    let col = 0;
    for (const c of cells) {
      cols.push({ col, text: c.text ?? "", wide: Boolean(c.wide) });
      col += c.wide ? 2 : 1;
    }
    const maxCol = Math.max(0, col - 1);
    return { cols, maxCol };
  }

  _charAt(cols, targetCol) {
    for (let i = cols.length - 1; i >= 0; i--) {
      if (cols[i].col <= targetCol) return cols[i].text;
    }
    return "";
  }

  _firstNonBlank(cols) {
    for (const c of cols) {
      if (!isBlank(c.text)) return c.col;
    }
    return 0;
  }

  _lastNonBlank(cols) {
    for (let i = cols.length - 1; i >= 0; i--) {
      if (!isBlank(cols[i].text)) return cols[i].col;
    }
    return 0;
  }

  _ensureCursor() {
    if (this.cursor) return this.cursor;
    const end = focused()?.selection?.end;
    if (!end) return null;
    this.cursor = { row: end.row, col: end.col };
    this.desiredCol = end.col;
    return this.cursor;
  }

  _apply() {
    if (!this.cursor) return;
    if (!this.visual) {
      run("terminal.select", { at: this.cursor, to: this.cursor, mode: "cell" });
    } else if (this.visual === "line") {
      run("terminal.select", { at: this.anchor ?? this.cursor, to: this.cursor, mode: "line" });
    } else {
      run("terminal.select", { at: this.anchor ?? this.cursor, to: this.cursor, mode: "cell" });
    }
  }

  _moveTo(row, col, keepDesired = false) {
    const { term, total } = this._termInfo();
    if (!term || total <= 0) return;
    const r = Math.max(0, Math.min(total - 1, row));
    const { maxCol } = this._rowCells(term, r);
    const targetCol = keepDesired && this.desiredCol !== null ? this.desiredCol : col;
    const c = Math.max(0, Math.min(maxCol, targetCol));
    this.cursor = { row: r, col: c };
    if (!keepDesired) this.desiredCol = c;
    this._apply();
  }

  _moveBy(dr, dc, keepDesired = false) {
    const cur = this._ensureCursor();
    if (!cur) {
      run("terminal.select", { at: "cursor", mode: "cell" });
      return;
    }
    this._moveTo(cur.row + dr, cur.col + dc, keepDesired);
  }

  _wordNext() {
    const cur = this._ensureCursor();
    const { term, total } = this._termInfo();
    if (!cur || !term || total <= 0) return;
    let r = cur.row;
    let { cols } = this._rowCells(term, r);
    let idx = cols.findIndex(c => c.col >= cur.col);
    if (idx < 0) idx = Math.max(0, cols.length - 1);
    const startCls = charClass(cols[idx]?.text ?? "");
    // Skip current token if on non-blank
    if (startCls !== 0) {
      while (idx < cols.length && charClass(cols[idx].text) === startCls) idx++;
    }
    // Skip whitespace across lines
    while (r < total) {
      while (idx < cols.length && charClass(cols[idx].text) === 0) idx++;
      if (idx < cols.length) {
        this._moveTo(r, cols[idx].col);
        return;
      }
      r++;
      if (r < total) {
        cols = this._rowCells(term, r).cols;
        idx = 0;
      }
    }
    this._moveTo(total - 1, Math.max(0, this._rowCells(term, total - 1).maxCol));
  }

  _wordEnd() {
    const cur = this._ensureCursor();
    const { term, total } = this._termInfo();
    if (!cur || !term || total <= 0) return;
    let r = cur.row;
    let { cols } = this._rowCells(term, r);
    let idx = cols.findIndex(c => c.col >= cur.col);
    if (idx < 0) idx = cols.length;
    idx++;
    while (r < total) {
      while (idx < cols.length && charClass(cols[idx].text) === 0) idx++;
      if (idx < cols.length) {
        const cls = charClass(cols[idx].text);
        while (idx + 1 < cols.length && charClass(cols[idx + 1].text) === cls) idx++;
        this._moveTo(r, cols[idx].col);
        return;
      }
      r++;
      if (r < total) {
        cols = this._rowCells(term, r).cols;
        idx = 0;
      }
    }
  }

  _wordPrev() {
    const cur = this._ensureCursor();
    const { term, total } = this._termInfo();
    if (!cur || !term || total <= 0) return;
    let r = cur.row;
    let { cols } = this._rowCells(term, r);
    let idx = cols.findIndex(c => c.col >= cur.col);
    if (idx < 0) idx = cols.length;
    idx--;
    while (r >= 0) {
      while (idx >= 0 && charClass(cols[idx].text) === 0) idx--;
      if (idx >= 0) {
        const cls = charClass(cols[idx].text);
        while (idx - 1 >= 0 && charClass(cols[idx - 1].text) === cls) idx--;
        this._moveTo(r, cols[idx].col);
        return;
      }
      r--;
      if (r >= 0) {
        cols = this._rowCells(term, r).cols;
        idx = cols.length - 1;
      }
    }
    this._moveTo(0, 0);
  }

  _toggleVisual(mode, cx) {
    const cur = this._ensureCursor();
    if (!cur) return;
    if (this.visual === mode) {
      this.visual = null;
      this.anchor = null;
    } else {
      this.visual = mode;
      this.anchor = { row: cur.row, col: cur.col };
    }
    this._apply();
    cx.notify();
  }

  _yankAndClose() {
    run("terminal.copy", {});
    run("terminal.clear_selection", {});
    closeOverlay(props().overlay);
  }

  _exit() {
    run("terminal.clear_selection", {});
    closeOverlay(props().overlay);
  }

  render(cx) {
    const t = theme();
    const badge = this.visual === "line" ? "V-LINE" : this.visual === "cell" ? "VISUAL" : "NORMAL";
    return h_flex()
      .id("copy-mode")
      .track_focus(this.handle)
      .on_key_down((e, cx) => {
        const ctrl = Boolean(e.modifiers?.control);
        const shift = Boolean(e.modifiers?.shift);
        const platform = Boolean(e.modifiers?.platform);
        const alt = Boolean(e.modifiers?.alt);
        const prev = this.pendingKey;
        this.pendingKey = null;

        if ((platform && !ctrl && !alt && e.key === "c") || (ctrl && shift && !platform && !alt && e.key === "c")) {
          if (this.visual || focused()?.selection) {
            this._yankAndClose();
          } else {
            this._exit();
          }
          cx.stop_propagation();
          return;
        }
        if ((platform && !ctrl && !alt && e.key === "a") || (ctrl && shift && !platform && !alt && e.key === "a")) {
          this.visual = "cell";
          this.anchor = null;
          run("terminal.select_all", {});
          cx.notify();
          cx.stop_propagation();
          return;
        }
        if (platform || alt) {
          return;
        }

        if (!ctrl && (e.key === "h" || e.key === "left")) this._moveBy(0, -1);
        else if (!ctrl && (e.key === "l" || e.key === "right")) this._moveBy(0, 1);
        else if (!ctrl && (e.key === "k" || e.key === "up")) this._moveBy(-1, 0, true);
        else if (!ctrl && (e.key === "j" || e.key === "down")) this._moveBy(1, 0, true);
        else if (!ctrl && e.key === "w") this._wordNext();
        else if (!ctrl && e.key === "e") this._wordEnd();
        else if (!ctrl && e.key === "b") this._wordPrev();
        else if (!ctrl && (e.key === "0" || e.key === "home")) {
          const cur = this._ensureCursor();
          if (cur) this._moveTo(cur.row, 0);
        } else if (!ctrl && e.key === "^") {
          const cur = this._ensureCursor();
          const { term } = this._termInfo();
          if (cur && term) this._moveTo(cur.row, this._firstNonBlank(this._rowCells(term, cur.row).cols));
        } else if (!ctrl && (e.key === "$" || e.key === "end")) {
          const cur = this._ensureCursor();
          const { term } = this._termInfo();
          if (cur && term) {
            const { cols } = this._rowCells(term, cur.row);
            this._moveTo(cur.row, this._lastNonBlank(cols));
          }
        } else if (!ctrl && e.key === "g" && shift) {
          const { total } = this._termInfo();
          if (total > 0) this._moveTo(total - 1, this.desiredCol ?? 0, true);
        } else if (!ctrl && e.key === "g") {
          if (prev === "g") this._moveTo(0, 0);
          else this.pendingKey = "g";
        } else if (e.key === "pageup" || (!ctrl && e.key === "u") || (ctrl && e.key === "u")) {
          const { pageRows } = this._termInfo();
          this._moveBy(-Math.max(1, Math.floor(pageRows / 2)), 0, true);
        } else if (e.key === "pagedown" || (!ctrl && e.key === "d") || (ctrl && e.key === "d")) {
          const { pageRows } = this._termInfo();
          this._moveBy(Math.max(1, Math.floor(pageRows / 2)), 0, true);
        } else if (!ctrl && (e.key === "h" || e.key === "m" || e.key === "l") && shift) {
          const { total, scroll, pageRows } = this._termInfo();
          const top = scroll ? scroll.offset : Math.max(0, total - pageRows);
          const target = e.key === "h" ? top : e.key === "m" ? top + Math.floor(pageRows / 2) : top + pageRows - 1;
          this._moveTo(target, this.desiredCol ?? 0, true);
        } else if (!ctrl && (e.key === "v" || e.key === "space")) {
          this._toggleVisual(e.key === "v" && shift ? "line" : "cell", cx);
        } else if (!ctrl && e.key === "a") {
          this.visual = "cell";
          this.anchor = null;
          run("terminal.select_all", {});
          cx.notify();
        } else if (!ctrl && (e.key === "y" || e.key === "enter")) {
          if (this.visual) {
            this._yankAndClose();
          } else if (e.key === "y" && (shift || prev === "y")) {
            const cur = this._ensureCursor();
            if (cur) run("terminal.select", { at: cur, to: cur, mode: "line" });
            this._yankAndClose();
          } else if (e.key === "y") {
            this.pendingKey = "y";
          }
        } else if (e.key === "escape") {
          if (this.visual) {
            this.visual = null;
            this.anchor = null;
            this._apply();
            cx.notify();
          } else {
            this._exit();
          }
        } else if ((!ctrl && e.key === "q") || (ctrl && !shift && !platform && e.key === "c")) {
          this._exit();
        } else {
          return;
        }
        cx.stop_propagation();
      })
      .size_full()
      .px(12)
      .gap(10)
      .items_center()
      .rounded(8)
      .border_1()
      .border_color(t.accent)
      .bg(t.popover)
      .text_size(12)
      .child(
        div()
          .px(6)
          .py(2)
          .rounded(4)
          .bg(this.visual ? t.accent : t.raised)
          .text_color(this.visual ? t.accent_foreground : t.foreground)
          .font_semibold()
          .text_size(11)
          .child(badge),
      )
      .child(div().text_color(t.muted).child("h/j/k/l · w/b/e · 0/^/$ · gg/G · u/d · v/V select · yy/y copy · Esc/q"));
  }
}
