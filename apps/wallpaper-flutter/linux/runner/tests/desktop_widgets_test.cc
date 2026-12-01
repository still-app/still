// Opt-in GTK/X11 integration: compile against the actual overlay implementation
// and execute under a real window manager, e.g. i3 or Xfwm4 in an isolated Xvfb.
#include "../desktop_widgets.cc"
#include <gdk/gdkx.h>
#include <X11/Xlib.h>
#include <X11/extensions/shape.h>
#include <chrono>
#include <iostream>
#include <thread>

namespace {
[[noreturn]] void Fail(const char* label) {
  std::cerr << "FAIL " << label << std::endl;
  std::exit(1);
}
void Check(bool value, const char* label) {
  if (!value) Fail(label);
  std::cout << "PASS " << label << std::endl;
}
void Settle() {
  const auto end = std::chrono::steady_clock::now() + std::chrono::milliseconds(350);
  do {
    while (gtk_events_pending()) gtk_main_iteration();
    std::this_thread::sleep_for(std::chrono::milliseconds(5));
  } while (std::chrono::steady_clock::now() < end);
  gdk_display_sync(gdk_display_get_default());
}
Window RootChild(Display* display, Window id) {
  const Window root = DefaultRootWindow(display);
  while (id != root) {
    Window actual_root, parent, *children = nullptr;
    unsigned count = 0;
    if (!XQueryTree(display, id, &actual_root, &parent, &children, &count))
      Fail("XQueryTree window unavailable");
    if (children) XFree(children);
    if (parent == root) return id;
    id = parent;
  }
  Fail("Window has no root child");
}
int StackIndex(GtkWidget* widget) {
  Display* display = GDK_DISPLAY_XDISPLAY(gtk_widget_get_display(widget));
  const Window target = RootChild(display, GDK_WINDOW_XID(gtk_widget_get_window(widget)));
  Window root, parent, *children = nullptr;
  unsigned count = 0;
  if (!XQueryTree(display, DefaultRootWindow(display), &root, &parent, &children, &count))
    Fail("XQueryTree root unavailable");
  int result = -1;
  for (unsigned i = 0; i < count; ++i) if (children[i] == target) result = static_cast<int>(i);
  if (children) XFree(children);
  if (result < 0) Fail("Root stacking entry missing");
  return result;
}
int InputRectangles(GtkWidget* widget) {
  Display* display = GDK_DISPLAY_XDISPLAY(gtk_widget_get_display(widget));
  int count = 0, order = 0;
  XRectangle* rectangles = XShapeGetRectangles(display,
      GDK_WINDOW_XID(gtk_widget_get_window(widget)), ShapeInput, &count, &order);
  if (rectangles) XFree(rectangles);
  return count;
}
uint32_t Pixel(cairo_surface_t* surface, int x, int y) {
  cairo_surface_flush(surface);
  return reinterpret_cast<uint32_t*>(cairo_image_surface_get_data(surface) +
      y * cairo_image_surface_get_stride(surface))[x];
}
void CheckRendering() {
  WidgetPayload payload;
  payload.background_color = 0xFF182029;
  payload.background_opacity = 0.42;
  payload.has_background_opacity = true;
  payload.border_width = 0;
  payload.border_radius = 24;
  auto* surface = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, 200, 100);
  auto* cr = cairo_create(surface);
  DrawWidget(cr, 200, 100, payload, true);
  Check((Pixel(surface, 0, 0) >> 24) == 0, "composited rounded corner remains transparent");
  const auto alpha = Pixel(surface, 100, 50) >> 24;
  Check(alpha >= 106 && alpha <= 108, "composited background uses explicit 42 percent opacity");
  DrawWidget(cr, 200, 100, payload, false);
  Check((Pixel(surface, 0, 0) >> 24) == 255 && (Pixel(surface, 100, 50) >> 24) == 255,
        "non-composited background uses intentional opaque rectangular fallback");
  cairo_destroy(cr);
  cairo_surface_destroy(surface);
}
}  // namespace

int main(int argc, char** argv) {
  if (!gtk_init_check(&argc, &argv)) return 77;
  if (!GDK_IS_X11_DISPLAY(gdk_display_get_default())) return 77;
  const char* expected_composited = std::getenv("STILL_TEST_COMPOSITED");
  if (!expected_composited) Fail("STILL_TEST_COMPOSITED must explicitly describe the isolated session");
  const bool composited = std::string(expected_composited) == "1";
  g_autoptr(FlValue) capabilities = fl_value_new_map();
  SetX11SurfaceCapabilities(capabilities, gdk_display_get_default());
  Check(fl_value_get_bool(FindVal(capabilities, "supportsGlass")) == composited,
        "real compositor state controls advertised glass capability");
  Check(std::string(fl_value_get_string(FindVal(capabilities, "glassMode"))) ==
            (composited ? "cairo_tint" : "none"),
        "glass mode distinguishes compositor tint from opaque fallback");
  GtkWidget* main = gtk_window_new(GTK_WINDOW_TOPLEVEL);
  GtkWidget* overlay = gtk_window_new(GTK_WINDOW_TOPLEVEL);
  gtk_window_set_title(GTK_WINDOW(main), "Still native regression main");
  gtk_window_set_title(GTK_WINDOW(overlay), "Still native regression overlay");
  gtk_window_set_default_size(GTK_WINDOW(main), 700, 450);
  gtk_window_set_default_size(GTK_WINDOW(overlay), 300, 160);
  gtk_window_set_decorated(GTK_WINDOW(overlay), FALSE);
  gtk_window_set_accept_focus(GTK_WINDOW(overlay), FALSE);
  gtk_window_set_skip_taskbar_hint(GTK_WINDOW(overlay), TRUE);
  CheckRendering();
  gtk_widget_show(main);
  Settle();
  // Same initial window type as the actual host before ApplyLayer.
  gtk_window_set_type_hint(GTK_WINDOW(overlay), GDK_WINDOW_TYPE_HINT_UTILITY);
  ApplyLayer(overlay, "desktop_bottom");
  gtk_widget_show(overlay);
  Settle();
  const bool below = StackIndex(overlay) < StackIndex(main);
  std::cout << "OBSERVED desktop_bottom below normal main: " << below << std::endl;
  Check(below, "desktop_bottom is below an actual normal application window");
  Check(gtk_window_get_type_hint(GTK_WINDOW(overlay)) == GDK_WINDOW_TYPE_HINT_DESKTOP,
        "desktop_bottom uses a desktop window type");
  ApplyLayer(overlay, "normal");
  Settle();
  Check(gtk_widget_get_visible(overlay) &&
            gtk_window_get_type_hint(GTK_WINDOW(overlay)) == GDK_WINDOW_TYPE_HINT_UTILITY,
        "desktop to normal remaps a visible utility window");
  ApplyLayer(overlay, "always_on_top");
  Settle();
  Check(StackIndex(overlay) > StackIndex(main), "always_on_top is above a normal application window");
  ApplyInputShape(overlay, true);
  Settle();
  Check(InputRectangles(overlay) == 0, "click-through removes actual X11 input region");
  ApplyInputShape(overlay, false);
  Settle();
  Check(InputRectangles(overlay) > 0, "disabling click-through restores actual X11 input region");
  ApplyLayer(overlay, "desktop_bottom");
  Settle();
  Check(gtk_widget_get_visible(overlay) && StackIndex(overlay) < StackIndex(main),
        "always_on_top to desktop remaps below normal windows");
  gtk_widget_destroy(main);
  Settle();
  Check(gtk_widget_get_visible(overlay), "desktop window survives unrelated main window destruction");
  gtk_widget_destroy(overlay);
  Settle();
  return 0;
}
