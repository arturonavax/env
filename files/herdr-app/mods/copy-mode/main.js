import { View, div } from "gpui-kit";
import { h_flex } from "gpui-base";
import { run, props, closeOverlay, theme } from "herdr";

export default class CopyMode extends View {
  init(_props, cx) {
    this.handle = cx.focus_handle();
    this.handle.focus();
    run("terminal.select", { at: "cursor", mode: "cell" });
  }

  render() {
    const t = theme();
    return h_flex()
      .id("copy-mode")
      .track_focus(this.handle)
      .on_key_down((e, cx) => {
        if (e.key === "h" || e.key === "left") run("terminal.adjust_selection", { direction: "left" });
        else if (e.key === "l" || e.key === "right") run("terminal.adjust_selection", { direction: "right" });
        else if (e.key === "k" || e.key === "up") run("terminal.adjust_selection", { direction: "up" });
        else if (e.key === "j" || e.key === "down") run("terminal.adjust_selection", { direction: "down" });
        else if (e.key === "0" || e.key === "home") run("terminal.adjust_selection", { direction: "line_start" });
        else if (e.key === "$" || e.key === "end") run("terminal.adjust_selection", { direction: "line_end" });
        else if (e.key === "g") run("terminal.adjust_selection", { direction: e.modifiers?.shift ? "end" : "home" });
        else if (e.key === "pageup" || e.key === "u") run("terminal.adjust_selection", { direction: "page_up" });
        else if (e.key === "pagedown" || e.key === "d") run("terminal.adjust_selection", { direction: "page_down" });
        else if (e.key === "v") run("terminal.select", { at: "cursor", mode: e.modifiers?.shift ? "line" : "cell" });
        else if (e.key === "w") run("terminal.select", { at: "cursor", mode: "word" });
        else if (e.key === "a") run("terminal.select_all", {});
        else if (e.key === "y" || e.key === "enter") {
          run("terminal.copy", {});
          run("terminal.clear_selection", {});
          closeOverlay(props().overlay);
        } else if (e.key === "escape" || e.key === "q") {
          run("terminal.clear_selection", {});
          closeOverlay(props().overlay);
        } else return;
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
          .bg(t.accent)
          .text_color(t.accent_foreground)
          .font_semibold()
          .text_size(11)
          .child("SELECT"),
      )
      .child(div().text_color(t.muted).child("h/j/k/l · 0/$ · u/d · v/V/w/a · y/Enter copy · Esc/q"));
  }
}
