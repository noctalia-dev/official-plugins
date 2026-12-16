"""Wayland area picker for the recorder. Print a GSR target, default, or cancel."""
import os
import sys

os.environ["GDK_BACKEND"] = "wayland"
import cairo
import gi

gi.require_version("Gdk", "3.0")
gi.require_version("Gtk", "3.0")
gi.require_version("GtkLayerShell", "0.1")
from gi.repository import Gdk, GLib, Gtk, GtkLayerShell as Layer

MODIFIERS = {
    "shift": Gdk.ModifierType.SHIFT_MASK,
    "ctrl": Gdk.ModifierType.CONTROL_MASK,
    "alt": Gdk.ModifierType.MOD1_MASK,
}


def rectangle(start, end, width, height):
    x, y = start
    x2, y2 = end
    x2 = max(0, min(width, x2))
    y2 = max(0, min(height, y2))
    return min(x, x2), min(y, y2), abs(x2 - x), abs(y2 - y)


class Picker:
    def __init__(self, mode):
        self.mode = mode
        self.windows = []
        self.active = None
        self.result = "cancel"
        self.ready = False
        self.display = Gdk.Display.get_default()
        if not self.display or not Layer.is_supported():
            raise RuntimeError("Wayland layer shell is unavailable")
        for index in range(self.display.get_n_monitors()):
            monitor = self.display.get_monitor(index)
            window = Gtk.Window()
            Layer.init_for_window(window)
            Layer.set_namespace(window, "noctalia-recorder-region")
            Layer.set_layer(window, Layer.Layer.OVERLAY)
            Layer.set_monitor(window, monitor)
            Layer.set_exclusive_zone(window, -1)
            Layer.set_keyboard_mode(window, Layer.KeyboardMode.EXCLUSIVE)
            for edge in (Layer.Edge.TOP, Layer.Edge.BOTTOM, Layer.Edge.LEFT, Layer.Edge.RIGHT):
                Layer.set_anchor(window, edge, True)
            window.set_visual(window.get_screen().get_rgba_visual())
            window.set_app_paintable(True)
            window.add_events(Gdk.EventMask.BUTTON_PRESS_MASK | Gdk.EventMask.BUTTON_RELEASE_MASK
                              | Gdk.EventMask.POINTER_MOTION_MASK)
            window.connect("focus-in-event", self.focus)
            window.connect("key-press-event", self.key)
            window.connect("button-press-event", self.press)
            window.connect("motion-notify-event", self.move)
            window.connect("button-release-event", self.release, monitor)
            window.connect("draw", self.draw)
            window.connect("destroy", lambda *_: self.finish())
            self.windows.append(window)
            window.show()
            window.get_window().set_cursor(Gdk.Cursor.new_from_name(self.display, "crosshair"))
        GLib.timeout_add_seconds(60, self.finish)

    def finish(self, result="cancel"):
        if Gtk.main_level():
            self.result = result
            Gtk.main_quit()
        return False

    def focus(self, *_):
        # Wayland sends modifiers immediately after keyboard enter.
        GLib.idle_add(self.check_modifier)

    def check_modifier(self):
        if self.ready:
            return False
        self.ready = True
        held = Gdk.Keymap.get_for_display(self.display).get_modifier_state()
        if self.mode != "region" and not held & MODIFIERS[self.mode]:
            return self.finish("default")
        for window in self.windows:
            window.queue_draw()
        return False

    def key(self, window, event):
        if event.keyval == Gdk.KEY_Escape:
            self.finish()

    def press(self, window, event):
        if event.button == 3:
            self.finish()
        elif self.ready and event.button == 1:
            self.active = window
            self.start = int(event.x), int(event.y)
            self.move(window, event)

    def move(self, window, event):
        if window is self.active:
            self.rect = rectangle(self.start, (int(event.x), int(event.y)),
                                  window.get_allocated_width(), window.get_allocated_height())
            window.queue_draw()

    def release(self, window, event, monitor):
        if window is not self.active or event.button != 1:
            return
        self.move(window, event)
        x, y, w, h = self.rect
        if w < 2 or h < 2:
            self.finish()
            return
        geom = monitor.get_geometry()
        # Match slurp and the indicator layer's global layout coordinates.
        self.finish(f"{w}x{h}+{geom.x+x}+{geom.y+y}")

    def draw(self, window, cr):
        cr.set_operator(cairo.OPERATOR_CLEAR)
        cr.paint()
        cr.set_operator(cairo.OPERATOR_OVER)
        if not self.ready:
            return
        cr.set_source_rgba(0, 0, 0, 0.36)
        if window is not self.active:
            cr.paint()
            if not self.active:
                self.label(cr, window.get_allocated_width() / 2, 60,
                           sys.argv[2])
            return
        x, y, w, h = self.rect
        cr.rectangle(0, 0, window.get_allocated_width(), window.get_allocated_height())
        cr.rectangle(x+w, y, -w, h)
        cr.fill()
        cr.set_source_rgb(1, 1, 1)
        cr.rectangle(x-1, y-1, w+2, h+2)
        cr.stroke()
        self.label(cr, x + w/2, y - 25 if y > 48 else y + 25, f"{w} × {h}")

    @staticmethod
    def label(cr, cx, cy, text):
        cr.set_font_size(15)
        ext = cr.text_extents(text)
        left = max(12, min(cx - ext.width/2, cr.clip_extents()[2] - ext.width - 12))
        cr.set_source_rgba(0.07, 0.08, 0.10, 0.92)
        cr.rectangle(left - 10, cy - 17, ext.width + 20, 34)
        cr.fill()
        cr.set_source_rgb(1, 1, 1)
        cr.move_to(left, cy + 5)
        cr.show_text(text)


if __name__ == "__main__":
    picker = Picker(sys.argv[1])
    Gtk.main()
    for surface in picker.windows:
        surface.destroy()
    picker.display.sync()
    print(picker.result)
