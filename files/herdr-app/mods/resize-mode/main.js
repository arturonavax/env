import { View, div } from "gpui-kit";
import { h_flex } from "gpui-base";
import { run, props, closeOverlay, theme } from "herdr";

export default class ResizeMode extends View {
  init(_props, cx) {
    this.handle = cx.focus_handle();
    this.handle.focus();
  }

  render() {
    const t = theme();
    const px = (e) => (e.modifiers?.shift ? 100 : 40);
    return h_flex()
      .id("resize-mode")
      .track_focus(this.handle)
      .on_key_down((e, cx) => {
        const step = px(e);
        if (e.key === "h" || e.key === "left") run("pane.resize", { direction: "left", px: step });
        else if (e.key === "l" || e.key === "right") run("pane.resize", { direction: "right", px: step });
        else if (e.key === "k" || e.key === "up") run("pane.resize", { direction: "up", px: step });
        else if (e.key === "j" || e.key === "down") run("pane.resize", { direction: "down", px: step });
        else if (e.key === "escape" || e.key === "enter" || e.key === "q") closeOverlay(props().overlay);
        else return;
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
          .child("RESIZE"),
      )
      .child(div().text_color(t.muted).child("h/j/k/l or arrows (Shift=fast) · Esc/Enter/q exit"));
  }
}
