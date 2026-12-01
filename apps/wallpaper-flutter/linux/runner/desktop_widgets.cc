#include "desktop_widgets.h"
#include <cairo.h>
#include <gdk/gdk.h>
#ifdef GDK_WINDOWING_X11
#include <gdk/gdkx.h>
#endif
#ifdef GDK_WINDOWING_WAYLAND
#include <gdk/gdkwayland.h>
#endif
#include <pango/pangocairo.h>
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdlib>
#include <initializer_list>
#include <unordered_set>
#include <vector>

namespace {
template <typename T> T Clamp(T v, T lo, T hi) { return v < lo ? lo : (v > hi ? hi : v); }

struct WidgetBlock {
  std::string type, text, attribution, label, value, alignment;
  int max_lines = 0; double font_size = 14.0; uint32_t text_color = 0xFFFFFFFFu;
  bool has_font_size = false, has_text_color = false, has_alignment = false;
};
struct WidgetPayload {
  std::string id, render_hash, layer = "desktop_bottom", font_family, alignment = "left", empty_title, empty_detail;
  int x = 0, y = 0, width = 240, height = 120;
  double dpi_scale = 1.0, shadow_blur = 20.0, shadow_opacity = 0.24, background_opacity = 0.68, border_radius = 0.0, border_width = 1.0, font_size = 16.0, padding = 24.0;
  uint32_t background_color = 0xAD182029u, border_color = 0x2EFFFFFFu, text_color = 0xFFF4F6F8u;
  bool locked = false, click_through = false, shadow_enabled = false, glass = false, has_background_opacity = false, has_empty_state = false;
  std::vector<WidgetBlock> blocks;
};

FlValue* FindVal(FlValue* m, const char* k, const char* alt = nullptr) {
  if (!m || fl_value_get_type(m) != FL_VALUE_TYPE_MAP) return nullptr;
  FlValue* v = fl_value_lookup_string(m, k);
  if (!v || fl_value_get_type(v) == FL_VALUE_TYPE_NULL) v = alt ? fl_value_lookup_string(m, alt) : nullptr;
  return (v && fl_value_get_type(v) != FL_VALUE_TYPE_NULL) ? v : nullptr;
}
FlValue* FindMap(FlValue* m, const char* k, const char* alt = nullptr) {
  FlValue* v = FindVal(m, k, alt);
  return (v && fl_value_get_type(v) == FL_VALUE_TYPE_MAP) ? v : nullptr;
}
bool ReadStr(FlValue* v, std::string* o, bool allow_empty = true) {
  const char* s = (v && fl_value_get_type(v) == FL_VALUE_TYPE_STRING) ? fl_value_get_string(v) : nullptr;
  return s && (allow_empty || s[0]) ? (*o = s, true) : false;
}
bool ReadBool(FlValue* v, bool* o) {
  return (v && fl_value_get_type(v) == FL_VALUE_TYPE_BOOL) ? (*o = fl_value_get_bool(v) != FALSE, true) : false;
}
bool ReadNum(FlValue* v, double* o) {
  if (!v) return false;
  if (fl_value_get_type(v) == FL_VALUE_TYPE_FLOAT) { *o = fl_value_get_float(v); return true; }
  if (fl_value_get_type(v) == FL_VALUE_TYPE_INT) { *o = static_cast<double>(fl_value_get_int(v)); return true; }
  return false;
}
bool ReadColor(FlValue* v, uint32_t* o) {
  if (!v) return false;
  if (fl_value_get_type(v) == FL_VALUE_TYPE_INT) { *o = static_cast<uint32_t>(fl_value_get_int(v)); return true; }
  std::string s;
  if (!ReadStr(v, &s, false)) return false;
  const size_t pos = s[0] == '#' ? 1 : (s.size() > 2 && s[0] == '0' && (s[1] == 'x' || s[1] == 'X') ? 2 : 0);
  const size_t digits = s.size() - pos;
  char* end = nullptr;
  if (digits != 6 && digits != 8) return false;
  const unsigned long val = std::strtoul(s.c_str() + pos, &end, 16);
  if (end != s.c_str() + s.size()) return false;
  *o = digits == 6 ? (0xFF000000u | static_cast<uint32_t>(val)) : static_cast<uint32_t>(val);
  return true;
}
FlValue* MakeStrList(std::initializer_list<const char*> items) {
  FlValue* list = fl_value_new_list();
  for (const char* item : items) fl_value_append_take(list, fl_value_new_string(item));
  return list;
}
void SetInt(FlValue* m, const char* k, int64_t v) { fl_value_set_string_take(m, k, fl_value_new_int(v)); }
void SetStr(FlValue* m, const char* k, const char* v) { fl_value_set_string_take(m, k, fl_value_new_string(v)); }
void SetBool(FlValue* m, const char* k, bool v) { fl_value_set_string_take(m, k, fl_value_new_bool(v)); }

bool ParsePayload(FlValue* map, WidgetPayload* out, bool* has_explicit_dpi) {
  if (!map || fl_value_get_type(map) != FL_VALUE_TYPE_MAP) return false;
  WidgetPayload p;
  if (!ReadStr(FindVal(map, "id"), &p.id, false)) return false;
  FlValue *style = FindMap(map, "style"), *rect = FindMap(map, "rect"), *content = FindMap(map, "content");
  auto get = [&](const char* k, const char* alt = nullptr) -> FlValue* {
    if (FlValue* v = FindVal(map, k, alt)) return v;
    if (FlValue* v = FindVal(style, k, alt)) return v;
    return FindVal(rect, k, alt);
  };
  double num = 0.0;
  ReadStr(get("renderHash", "render_hash"), &p.render_hash);
  if (ReadNum(get("x"), &num)) p.x = static_cast<int>(std::lround(num));
  if (ReadNum(get("y"), &num)) p.y = static_cast<int>(std::lround(num));
  if (ReadNum(get("width"), &num)) p.width = std::max(1, static_cast<int>(std::lround(num)));
  if (ReadNum(get("height"), &num)) p.height = std::max(1, static_cast<int>(std::lround(num)));
  *has_explicit_dpi = ReadNum(get("dpiScale", "dpi_scale"), &num) && num > 0.0;
  if (*has_explicit_dpi) p.dpi_scale = num;
  ReadStr(get("layer"), &p.layer, false); ReadBool(get("locked"), &p.locked);
  ReadBool(get("clickThrough", "click_through"), &p.click_through); ReadBool(get("shadowEnabled", "shadow_enabled"), &p.shadow_enabled);
  ReadNum(get("shadowBlur", "shadow_blur"), &p.shadow_blur); ReadNum(get("shadowOpacity", "shadow_opacity"), &p.shadow_opacity);
  ReadColor(get("backgroundColor", "background_color"), &p.background_color);
  p.has_background_opacity = ReadNum(get("backgroundOpacity", "background_opacity"), &p.background_opacity);
  ReadNum(get("borderRadius", "border_radius"), &p.border_radius); ReadBool(get("glass"), &p.glass);
  ReadNum(get("borderWidth", "border_width"), &p.border_width); ReadColor(get("borderColor", "border_color"), &p.border_color);
  ReadStr(get("fontFamily", "font_family"), &p.font_family, false); ReadNum(get("fontSize", "font_size"), &p.font_size);
  ReadColor(get("textColor", "text_color"), &p.text_color); ReadNum(get("padding"), &p.padding); ReadStr(get("alignment"), &p.alignment, false);
  FlValue* bv = content ? FindVal(content, "blocks", "contentBlocks") : nullptr;
  if (!bv) bv = FindVal(map, "blocks", "contentBlocks");
  if (bv && fl_value_get_type(bv) == FL_VALUE_TYPE_LIST) {
    for (size_t i = 0, n = fl_value_get_length(bv); i < n; ++i) {
      FlValue* bm = fl_value_get_list_value(bv, i);
      if (!bm || fl_value_get_type(bm) != FL_VALUE_TYPE_MAP) continue;
      WidgetBlock b;
      ReadStr(FindVal(bm, "type", "kind"), &b.type); ReadStr(FindVal(bm, "text", "content"), &b.text);
      ReadStr(FindVal(bm, "attribution"), &b.attribution); ReadStr(FindVal(bm, "label"), &b.label); ReadStr(FindVal(bm, "value"), &b.value);
      if (ReadNum(FindVal(bm, "max_lines", "maxLines"), &num)) b.max_lines = static_cast<int>(std::lround(num));
      b.has_font_size = ReadNum(FindVal(bm, "fontSize", "font_size"), &b.font_size);
      b.has_text_color = ReadColor(FindVal(bm, "textColor", "text_color"), &b.text_color);
      b.has_alignment = ReadStr(FindVal(bm, "alignment"), &b.alignment, false);
      p.blocks.push_back(std::move(b));
    }
  }
  FlValue* em = content ? FindMap(content, "emptyState", "empty_state") : nullptr;
  if (!em) em = FindMap(map, "emptyState", "empty_state");
  if (em) { p.has_empty_state = true; ReadStr(FindVal(em, "title"), &p.empty_title); ReadStr(FindVal(em, "detail", "subtitle"), &p.empty_detail); }
  *out = std::move(p);
  return true;
}

void SetSourceColor(cairo_t* cr, uint32_t argb, double alpha_mul = 1.0, bool replace_alpha = false) {
  const double base = replace_alpha ? 1.0 : static_cast<double>((argb >> 24) & 0xFFu) / 255.0;
  cairo_set_source_rgba(cr, ((argb >> 16) & 0xFFu) / 255.0, ((argb >> 8) & 0xFFu) / 255.0,
                        (argb & 0xFFu) / 255.0, Clamp(base * Clamp(alpha_mul, 0.0, 1.0), 0.0, 1.0));
}
void AddRoundedRect(cairo_t* cr, double x, double y, double w, double h, double radius) {
  const double r = Clamp(radius, 0.0, std::min(w, h) * 0.5);
  if (r <= 0.5) { cairo_rectangle(cr, x, y, w, h); return; }
  constexpr double kH = 1.5707963267948966;
  cairo_new_sub_path(cr);
  cairo_arc(cr, x + w - r, y + r, r, -kH, 0.0); cairo_arc(cr, x + w - r, y + h - r, r, 0.0, kH);
  cairo_arc(cr, x + r, y + h - r, r, kH, 2.0 * kH); cairo_arc(cr, x + r, y + r, r, 2.0 * kH, 3.0 * kH);
  cairo_close_path(cr);
}

double DrawWrappedText(cairo_t* cr, const std::string& family, const std::string& text,
                       double font_px, bool bold, bool italic, uint32_t color, double alpha_mul,
                       const std::string& align, int max_lines, double x, double y, double max_w, double max_h,
                       bool paint = true) {
  if (text.empty() || max_w <= 1.0 || max_h <= 1.0) return 0.0;
  PangoLayout* layout = pango_cairo_create_layout(cr);
  PangoFontDescription* desc = pango_font_description_new();
  pango_font_description_set_family(desc, family.empty() || family == "system" ? "Sans" : family.c_str());
  pango_font_description_set_absolute_size(desc, std::max(6.0, font_px) * PANGO_SCALE);
  pango_font_description_set_weight(desc, bold ? PANGO_WEIGHT_BOLD : PANGO_WEIGHT_NORMAL);
  pango_font_description_set_style(desc, italic ? PANGO_STYLE_ITALIC : PANGO_STYLE_NORMAL);
  pango_layout_set_font_description(layout, desc);
  PangoFontMetrics* metrics = pango_context_get_metrics(pango_layout_get_context(layout), desc, nullptr);
  const double line_h = static_cast<double>(pango_font_metrics_get_ascent(metrics) +
      pango_font_metrics_get_descent(metrics)) / PANGO_SCALE;
  pango_font_metrics_unref(metrics);
  pango_font_description_free(desc);
  pango_layout_set_width(layout, static_cast<int>(std::floor(max_w * PANGO_SCALE)));
  pango_layout_set_wrap(layout, PANGO_WRAP_WORD_CHAR); pango_layout_set_ellipsize(layout, PANGO_ELLIPSIZE_END);
  const double limit_h = max_lines > 0 ? std::min(max_h, std::ceil(line_h * max_lines)) : max_h;
  pango_layout_set_height(layout, static_cast<int>(std::floor(limit_h * PANGO_SCALE)));
  pango_layout_set_alignment(layout, align == "center" ? PANGO_ALIGN_CENTER : (align == "right" ? PANGO_ALIGN_RIGHT : PANGO_ALIGN_LEFT));
  pango_layout_set_text(layout, text.c_str(), static_cast<int>(text.size()));
  int th = 0; pango_layout_get_pixel_size(layout, nullptr, &th);
  const double draw_h = std::min(limit_h, static_cast<double>(th));
  if (paint && draw_h > 0.5) {
    cairo_save(cr); cairo_rectangle(cr, x, y, max_w, draw_h); cairo_clip(cr);
    SetSourceColor(cr, color, alpha_mul); cairo_move_to(cr, x, y); pango_cairo_show_layout(cr, layout); cairo_restore(cr);
  }
  g_object_unref(layout);
  return draw_h;
}
struct BlockStyle { double mul, alpha; bool bold, italic; double gap; };
BlockStyle StyleForBlock(const std::string& t) {
  if (t == "heading") return {1.10, 1.0, true, false, 10.0};
  if (t == "quote") return {1.12, 1.0, false, false, 10.0};
  if (t == "caption" || t == "metadata") return {0.82, 0.92, false, false, 6.0};
  return {1.0, 1.0, false, false, 8.0};
}

std::string BlockText(const WidgetBlock& block) {
  if (block.type != "metadata" || !block.text.empty()) return block.text;
  if (!block.label.empty() && !block.value.empty()) return block.label + ": " + block.value;
  return !block.value.empty() ? block.value : block.label;
}

void DrawWidget(cairo_t* cr, double w, double h, const WidgetPayload& p, bool composited) {
  cairo_save(cr);
  cairo_set_operator(cr, CAIRO_OPERATOR_SOURCE); cairo_set_source_rgba(cr, 0, 0, 0, 0); cairo_paint(cr);
  cairo_set_operator(cr, CAIRO_OPERATOR_OVER);
  const double blur = Clamp(p.shadow_blur, 0.0, 24.0), border_w = Clamp(p.border_width, 0.0, 12.0);
  const double shadow_pad = (composited && p.shadow_enabled && p.shadow_opacity > 0.01 && blur > 0.5)
      ? std::min(blur * 0.75, std::min(w, h) * 0.15) : 0.0;
  const double inset = shadow_pad + border_w * 0.5, cx = inset, cy = inset;
  const double cw = std::max(1.0, w - inset * 2.0), ch = std::max(1.0, h - inset * 2.0);
  const double radius = composited ? std::max(0.0, p.border_radius) : 0.0;
  if (shadow_pad > 0.5) {
    const double op = Clamp(p.shadow_opacity, 0.0, 1.0);
    for (int i = 6; i >= 1; --i) {
      const double t = i / 6.0, exp = blur * 0.60 * t, a = op * (1.0 - t * 0.76) * 0.28;
      if (a <= 0.002) continue;
      AddRoundedRect(cr, cx - exp, cy - exp * 0.35 + blur * 0.22, cw + exp * 2.0, ch + exp * 1.45, radius + exp * 0.4);
      cairo_set_source_rgba(cr, 0, 0, 0, a); cairo_fill(cr);
    }
  }
  AddRoundedRect(cr, cx, cy, cw, ch, radius);
  const double bg_opacity = composited ? (p.has_background_opacity ? p.background_opacity : 1.0) : 1.0;
  SetSourceColor(cr, p.background_color, bg_opacity, composited ? p.has_background_opacity : true);
  cairo_fill(cr);
  if (border_w > 0.05) {
    AddRoundedRect(cr, cx, cy, cw, ch, radius); SetSourceColor(cr, p.border_color);
    cairo_set_line_width(cr, border_w); cairo_stroke(cr);
  }
  const double pad = std::max(0.0, p.padding), tx = cx + pad, ty = cy + pad;
  const double tw = std::max(0.0, cw - pad * 2.0), th = std::max(0.0, ch - pad * 2.0);
  if (tw > 2.0 && th > 2.0) {
    cairo_save(cr); cairo_rectangle(cr, tx, ty, tw, th); cairo_clip(cr);
    const double base_px = Clamp(p.font_size, 8.0, 144.0), bottom = ty + th;
    const std::string family = p.font_family.empty() || p.font_family == "system" ? "Sans" : p.font_family;
    double y = ty;
    if (p.blocks.empty() && p.has_empty_state) {
      if (!p.empty_title.empty())
        y += DrawWrappedText(cr, family, p.empty_title, base_px * 1.10, true, false, p.text_color, 1.0, p.alignment, 0, tx, y, tw, bottom - y) + 6.0;
      if (!p.empty_detail.empty() && y < bottom)
        DrawWrappedText(cr, family, p.empty_detail, base_px * 0.82, false, false, p.text_color, 0.92, p.alignment, 0, tx, y, tw, bottom - y);
    } else {
      auto tail_height = [&](size_t start) {
        double height = 0;
        for (size_t i = start; i < p.blocks.size(); ++i) {
          const auto& tail = p.blocks[i];
          if (tail.type == "divider") { height += 11.0; continue; }
          const auto style = StyleForBlock(tail.type);
          const double px = tail.has_font_size ? tail.font_size : base_px * style.mul;
          const int lines = tail.type == "caption" || tail.type == "metadata" ? 2 : 1;
          const double measured = DrawWrappedText(cr, family, BlockText(tail), px, style.bold, false,
              p.text_color, 1, p.alignment, tail.max_lines > 0 ? std::min(lines, tail.max_lines) : lines,
              0, 0, tw, th, false);
          if (measured > 0.5) height += measured + style.gap;
        }
        return height;
      };
      for (size_t index = 0; index < p.blocks.size(); ++index) {
        const auto& b = p.blocks[index];
        if (y >= bottom - 1.0) break;
        if (b.type == "divider") {
          if (y + 5.0 < bottom) {
            SetSourceColor(cr, p.text_color, 0.16); cairo_set_line_width(cr, 1.0);
            cairo_move_to(cr, tx, y + 5.0); cairo_line_to(cr, tx + tw, y + 5.0); cairo_stroke(cr);
          }
          y += 11.0; continue;
        }
        const BlockStyle bs = StyleForBlock(b.type);
        const double px = b.has_font_size ? b.font_size : base_px * bs.mul;
        const uint32_t col = b.has_text_color ? b.text_color : p.text_color;
        const std::string& align = b.has_alignment ? b.alignment : p.alignment;
        const std::string text = BlockText(b);
        const double following = tail_height(index + 1);
        const bool has_author = b.type == "quote" && !b.attribution.empty();
        const double author_height = has_author ? 10.0 + DrawWrappedText(cr, family, b.attribution,
            base_px * 0.82, false, false, col, 1, align, 2, 0, 0, tw, th, false) : 0;
        const double reserve = std::min(following + author_height + (following > 0 ? bs.gap : 0),
                                        (bottom - y) * 0.65);
        const double drawn = DrawWrappedText(cr, family, text, px, bs.bold, bs.italic, col,
                                             b.has_text_color ? 1.0 : bs.alpha, align, b.max_lines, tx, y, tw, bottom - y - reserve);
        if (drawn <= 0.5) continue;
        y += drawn;
        if (has_author && y + 10.0 < bottom) {
          y += 10.0;
          y += DrawWrappedText(cr, family, b.attribution, base_px * 0.82, false, false, col,
              b.has_text_color ? 1.0 : 0.92, align, 2, tx, y, tw,
              std::max(0.0, bottom - y - std::min(following, (bottom - y) * 0.65)));
        }
        y += bs.gap;
      }
    }
    cairo_restore(cr);
  }
  cairo_restore(cr);
}
void ApplyInputShape(GtkWidget* win, bool click_through) {
  if (!win) return;
  cairo_region_t* empty = click_through ? cairo_region_create() : nullptr;
  gtk_widget_input_shape_combine_region(win, empty);
  if (empty) cairo_region_destroy(empty);
}
void LowerUnmanagedDesktop(GtkWidget* win, gpointer) {
  GdkWindow* window = gtk_widget_get_window(win);
  if (window && gtk_window_get_type_hint(GTK_WINDOW(win)) == GDK_WINDOW_TYPE_HINT_DESKTOP &&
      g_object_get_data(G_OBJECT(win), "still-unmanaged-desktop")) gdk_window_lower(window);
}
void ApplyLayer(GtkWidget* win, const std::string& layer) {
  if (!win) return;
  const bool above = (layer == "always_on_top");
  const bool desktop = (layer != "normal" && !above);
  const auto hint = desktop ? GDK_WINDOW_TYPE_HINT_DESKTOP : GDK_WINDOW_TYPE_HINT_UTILITY;
  // Tiling WMs may ignore BELOW for floating utility windows. Give desktop
  // widgets their actual semantic type, and remap when switching type because
  // GTK/WM type hints must be set before the window becomes visible.
  const bool remap = gtk_widget_get_visible(win) && gtk_window_get_type_hint(GTK_WINDOW(win)) != hint;
  if (remap) {
    gtk_widget_hide(win);
    // Recreate the native window so a WM cannot keep the old managed frame
    // while processing an asynchronous managed/unmanaged type transition.
    gtk_widget_unrealize(win);
  }
  gtk_window_set_type_hint(GTK_WINDOW(win), hint);
  gtk_widget_realize(win);
  GdkWindow* window = gtk_widget_get_window(win);
  bool unmanaged_desktop = false;
#ifdef GDK_WINDOWING_X11
  GdkScreen* screen = gtk_widget_get_screen(win);
  if (desktop && screen && GDK_IS_X11_SCREEN(screen)) {
    // i3, for example, supports neither desktop windows nor BELOW. An ordinary
    // managed window would be tiled/floated above applications there. Keep only
    // this desktop surface unmanaged and lower it after GTK maps the window.
    unmanaged_desktop = !gdk_x11_screen_supports_net_wm_hint(screen,
        gdk_atom_intern_static_string("_NET_WM_WINDOW_TYPE_DESKTOP"));
  }
#endif
  if (window) gdk_window_set_override_redirect(window, unmanaged_desktop);
  g_object_set_data(G_OBJECT(win), "still-unmanaged-desktop", GINT_TO_POINTER(unmanaged_desktop));
  g_signal_handlers_disconnect_by_func(win, reinterpret_cast<gpointer>(LowerUnmanagedDesktop), nullptr);
  g_signal_connect_after(win, "map", G_CALLBACK(LowerUnmanagedDesktop), nullptr);
  gtk_window_set_keep_below(GTK_WINDOW(win), desktop ? TRUE : FALSE);
  gtk_window_set_keep_above(GTK_WINDOW(win), above ? TRUE : FALSE);
  if (remap) gtk_widget_show(win);
  if (gtk_widget_get_visible(win)) LowerUnmanagedDesktop(win, nullptr);
}
void SetX11SurfaceCapabilities(FlValue* result, GdkDisplay* display) {
  GdkScreen* screen = display ? gdk_display_get_default_screen(display) : nullptr;
  const bool composited = screen && gdk_screen_is_composited(screen) != FALSE;
  SetBool(result, "supported", true);
  SetStr(result, "backend", "linux_gtk_cairo");
  fl_value_set_string_take(result, "surfaces", MakeStrList({"in_app", "desktop"}));
  SetBool(result, "supportsClickThrough", true);
  SetBool(result, "supportsGlass", composited);
  SetStr(result, "glassMode", composited ? "cairo_tint" : "none");
  if (!composited) SetStr(result, "limitation",
      "Transparent widget backgrounds require an X11 compositing manager; using an opaque rectangular background.");
  fl_value_set_string_take(result, "supportsLayers", MakeStrList({"desktop_bottom", "normal", "always_on_top"}));
}
}  // namespace

struct DesktopWidgetHost::OverlayEntry {
  DesktopWidgetHost* host = nullptr; GtkWidget* window = nullptr; WidgetPayload payload;
  gint last_gx = 0, last_gy = 0; guint move_timer_id = 0; bool dragging = false;
  gint drag_gx = 0, drag_gy = 0;
  double drag_root_x = 0, drag_root_y = 0;
  static gboolean OnDraw(GtkWidget* w, cairo_t* cr, gpointer data) {
    auto* e = static_cast<OverlayEntry*>(data);
    GdkScreen* screen = gtk_widget_get_screen(w);
    const bool composited = screen && gdk_screen_is_composited(screen) != FALSE;
    DrawWidget(cr, std::max(1.0, static_cast<double>(gtk_widget_get_allocated_width(w))),
               std::max(1.0, static_cast<double>(gtk_widget_get_allocated_height(w))),
               e->payload, composited);
    return TRUE;
  }
  static gboolean OnButtonPress(GtkWidget* w, GdkEventButton* ev, gpointer data) {
    auto* e = static_cast<OverlayEntry*>(data);
    if (!e || e->payload.locked || e->payload.click_through || ev->type != GDK_BUTTON_PRESS || ev->button != 1u) return FALSE;
    e->dragging = true;
    if (g_object_get_data(G_OBJECT(w), "still-unmanaged-desktop")) {
      // EWMH move requests go to the WM, which intentionally does not manage
      // this fallback window. X11's implicit button grab supplies motion until
      // release; move the unmanaged surface directly and reuse persistence.
      gtk_window_get_position(GTK_WINDOW(w), &e->drag_gx, &e->drag_gy);
      e->drag_root_x = ev->x_root; e->drag_root_y = ev->y_root;
      return TRUE;
    }
    gtk_window_begin_move_drag(GTK_WINDOW(w), static_cast<gint>(ev->button),
                               static_cast<gint>(std::lround(ev->x_root)), static_cast<gint>(std::lround(ev->y_root)), ev->time);
    return TRUE;
  }
  static gboolean OnMotion(GtkWidget* w, GdkEventMotion* ev, gpointer data) {
    auto* e = static_cast<OverlayEntry*>(data);
    if (!e || !e->dragging || e->payload.locked || e->payload.click_through ||
        !(ev->state & GDK_BUTTON1_MASK) ||
        !g_object_get_data(G_OBJECT(w), "still-unmanaged-desktop")) return FALSE;
    gtk_window_move(GTK_WINDOW(w), e->drag_gx + static_cast<gint>(std::lround(ev->x_root - e->drag_root_x)),
                    e->drag_gy + static_cast<gint>(std::lround(ev->y_root - e->drag_root_y)));
    return TRUE;
  }
  static gboolean OnMoveDebounce(gpointer data) {
    auto* e = static_cast<OverlayEntry*>(data);
    if (!e->window || !e->host) { e->move_timer_id = 0; return G_SOURCE_REMOVE; }
    GdkDisplay* d = gtk_widget_get_display(e->window);
    GdkSeat* seat = d ? gdk_display_get_default_seat(d) : nullptr;
    GdkDevice* ptr = seat ? gdk_seat_get_pointer(seat) : nullptr;
    GdkModifierType mask = static_cast<GdkModifierType>(0);
    if (GdkWindow* gw = gtk_widget_get_window(e->window)) if (ptr) gdk_window_get_device_position(gw, ptr, nullptr, nullptr, &mask);
    if (mask & GDK_BUTTON1_MASK) return G_SOURCE_CONTINUE;
    e->move_timer_id = 0; e->dragging = false;
    gint gx = 0, gy = 0; gtk_window_get_position(GTK_WINDOW(e->window), &gx, &gy);
    if (gx != e->last_gx || gy != e->last_gy) { e->last_gx = gx; e->last_gy = gy; e->host->EmitWidgetMoved(*e); }
    return G_SOURCE_REMOVE;
  }
  static gboolean OnConfigure(GtkWidget* w, GdkEventConfigure*, gpointer data) {
    auto* e = static_cast<OverlayEntry*>(data);
    if (!e || !e->dragging || e->payload.locked || e->payload.click_through) return FALSE;
    gint gx = 0, gy = 0; gtk_window_get_position(GTK_WINDOW(w), &gx, &gy);
    if (gx == e->last_gx && gy == e->last_gy) return FALSE;
    if (e->move_timer_id != 0) g_source_remove(e->move_timer_id);
    e->move_timer_id = g_timeout_add(120, OnMoveDebounce, e);
    return FALSE;
  }
  static gboolean OnDelete(GtkWidget*, GdkEvent*, gpointer) { return TRUE; }
};

DesktopWidgetHost::DesktopWidgetHost(FlBinaryMessenger* messenger, GdkDisplay* display)
    : display_(display ? GDK_DISPLAY(g_object_ref(display)) : nullptr) {
  if (!messenger) return;
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  channel_ = fl_method_channel_new(messenger, "still/desktop_widgets", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(channel_, MethodCallCb, this, nullptr);
}
DesktopWidgetHost::~DesktopWidgetHost() {
  if (channel_) fl_method_channel_set_method_call_handler(channel_, nullptr, nullptr, nullptr);
  g_clear_object(&channel_); ClearAll(); g_clear_object(&display_);
}
void DesktopWidgetHost::NotifyDisplaysChanged() {
  if (!channel_) return;
  g_autoptr(FlValue) args = fl_value_new_map();
  fl_value_set_string_take(args, "monitors", EnumerateMonitors());
  fl_method_channel_invoke_method(channel_, "displaysMetricsChanged", args, nullptr, nullptr, nullptr);
}
void DesktopWidgetHost::ClearAll() { for (auto& p : entries_) DestroyEntry(*p.second); entries_.clear(); }
void DesktopWidgetHost::DestroyEntry(OverlayEntry& e) {
  if (e.move_timer_id) { g_source_remove(e.move_timer_id); e.move_timer_id = 0; }
  if (e.window) { g_signal_handlers_disconnect_by_data(e.window, &e); gtk_widget_destroy(e.window); e.window = nullptr; }
}
std::string DesktopWidgetHost::MonitorIdAt(int index) const {
  GdkMonitor* mon = display_ ? gdk_display_get_monitor(display_, index) : nullptr;
  const char* model = mon ? gdk_monitor_get_model(mon) : nullptr;
  if (!model || !model[0]) return "monitor_" + std::to_string(index);
  std::string base(model);
  for (int i = 0; i < index; ++i) {
    GdkMonitor* prev = gdk_display_get_monitor(display_, i);
    const char* pm = prev ? gdk_monitor_get_model(prev) : nullptr;
    if (pm && base == pm) return base + "_" + std::to_string(index);
  }
  return base;
}
double DesktopWidgetHost::ScaleAtPoint(int, int) const {
  // GDK monitor geometry, gtk_window_move, and Cairo drawing all share one
  // unified logical coordinate space across mixed-DPI monitors.
  return 1.0;
}
FlValue* DesktopWidgetHost::EnumerateMonitors() const {
  FlValue* monitors = fl_value_new_list();
  if (!display_) return monitors;
  for (int i = 0, count = gdk_display_get_n_monitors(display_); i < count; ++i) {
    GdkMonitor* mon = gdk_display_get_monitor(display_, i);
    if (!mon) continue;
    GdkRectangle g{}, w{}; gdk_monitor_get_geometry(mon, &g); gdk_monitor_get_workarea(mon, &w);
    const std::string id = MonitorIdAt(i);
    const bool primary = gdk_monitor_is_primary(mon) != FALSE;
    FlValue* m = fl_value_new_map();
    SetStr(m, "id", id.c_str()); SetStr(m, "name", id.c_str());
    SetInt(m, "left", g.x); SetInt(m, "top", g.y); SetInt(m, "x", g.x); SetInt(m, "y", g.y);
    SetInt(m, "width", g.width); SetInt(m, "height", g.height);
    SetInt(m, "workLeft", w.x); SetInt(m, "workTop", w.y); SetInt(m, "workX", w.x); SetInt(m, "workY", w.y);
    SetInt(m, "workWidth", w.width); SetInt(m, "workHeight", w.height);
    fl_value_set_string_take(m, "dpiScale", fl_value_new_float(1.0));
    SetBool(m, "primary", primary); SetBool(m, "isPrimary", primary);
    fl_value_append_take(monitors, m);
  }
  return monitors;
}
void DesktopWidgetHost::MethodCallCb(FlMethodChannel*, FlMethodCall* call, gpointer data) { static_cast<DesktopWidgetHost*>(data)->HandleMethodCall(call); }
void DesktopWidgetHost::HandleMethodCall(FlMethodCall* call) {
  const gchar* method = fl_method_call_get_name(call);
  if (g_strcmp0(method, "capabilities") == 0) {
    bool is_wayland = false;
#ifdef GDK_WINDOWING_WAYLAND
    if (display_ && GDK_IS_WAYLAND_DISPLAY(display_)) is_wayland = true;
#endif
    if (!is_wayland) {
      const gchar* session = g_getenv("XDG_SESSION_TYPE");
      if (session && g_ascii_strcasecmp(session, "wayland") == 0) is_wayland = true;
    }
    g_autoptr(FlValue) res = fl_value_new_map();
    if (is_wayland) {
      // Plain GTK_WINDOW_TOPLEVEL cannot position windows globally or pin to
      // the desktop layer on Wayland without zwlr_layer_shell_v1 integration.
      SetBool(res, "supported", false);
      SetStr(res, "backend", "linux_gtk_wayland_unsupported");
      fl_value_set_string_take(res, "surfaces", MakeStrList({"in_app"}));
      SetBool(res, "supportsClickThrough", false);
      SetBool(res, "supportsGlass", false);
      SetStr(res, "glassMode", "none");
      fl_value_set_string_take(res, "supportsLayers", MakeStrList({}));
      SetStr(res, "limitation",
             "Desktop overlay widgets require X11 or Wayland layer-shell support; using the in-app surface on Wayland.");
    } else {
      SetX11SurfaceCapabilities(res, display_);
    }
    fl_value_set_string_take(res, "monitors", EnumerateMonitors());
    fl_method_call_respond_success(call, res, nullptr);
  } else if (g_strcmp0(method, "syncWidgets") == 0) {
    FlValue* args = fl_method_call_get_args(call);
    FlValue* list = (args && fl_value_get_type(args) == FL_VALUE_TYPE_MAP) ? FindVal(args, "widgets") : args;
    if (!list || fl_value_get_type(list) != FL_VALUE_TYPE_LIST) { fl_method_call_respond_error(call, "invalid_arguments", "Expected a widgets list", nullptr, nullptr); return; }
    SyncWidgets(list); fl_method_call_respond_success(call, nullptr, nullptr);
  } else if (g_strcmp0(method, "removeWidget") == 0) {
    FlValue* args = fl_method_call_get_args(call); std::string id;
    if (!ReadStr((args && fl_value_get_type(args) == FL_VALUE_TYPE_MAP) ? FindVal(args, "id") : args, &id, false)) {
      fl_method_call_respond_error(call, "invalid_arguments", "Expected a widget id", nullptr, nullptr); return;
    }
    RemoveWidget(id); fl_method_call_respond_success(call, nullptr, nullptr);
  } else if (g_strcmp0(method, "clearAll") == 0) { ClearAll(); fl_method_call_respond_success(call, nullptr, nullptr); }
  else { fl_method_call_respond_not_implemented(call, nullptr); }
}
void DesktopWidgetHost::SyncWidgets(FlValue* list) {
  std::unordered_set<std::string> active;
  for (size_t i = 0, n = fl_value_get_length(list); i < n; ++i) {
    WidgetPayload p; bool has_dpi = false;
    if (!ParsePayload(fl_value_get_list_value(list, i), &p, &has_dpi)) continue;
    p.dpi_scale = Clamp(has_dpi ? p.dpi_scale : ScaleAtPoint(p.x, p.y), 0.5, 4.0);
    active.insert(p.id);
    auto& slot = entries_[p.id];
    const bool is_new = !slot || !slot->window;
    if (is_new) {
      slot.reset(new OverlayEntry()); slot->host = this;
      GtkWidget* win = gtk_window_new(GTK_WINDOW_TOPLEVEL);
      if (GdkScreen* s = gtk_widget_get_screen(win)) if (GdkVisual* v = gdk_screen_get_rgba_visual(s)) gtk_widget_set_visual(win, v);
      gtk_widget_set_app_paintable(win, TRUE); gtk_window_set_title(GTK_WINDOW(win), "Still Widget");
      gtk_window_set_decorated(GTK_WINDOW(win), FALSE); gtk_window_set_resizable(GTK_WINDOW(win), FALSE);
      gtk_window_set_skip_taskbar_hint(GTK_WINDOW(win), TRUE); gtk_window_set_skip_pager_hint(GTK_WINDOW(win), TRUE);
      gtk_window_set_accept_focus(GTK_WINDOW(win), FALSE); gtk_window_set_focus_on_map(GTK_WINDOW(win), FALSE);
      gtk_window_set_type_hint(GTK_WINDOW(win), GDK_WINDOW_TYPE_HINT_UTILITY);
      gtk_widget_add_events(win, GDK_BUTTON_PRESS_MASK | GDK_BUTTON_MOTION_MASK | GDK_STRUCTURE_MASK);
      g_signal_connect(win, "draw", G_CALLBACK(OverlayEntry::OnDraw), slot.get());
      g_signal_connect(win, "button-press-event", G_CALLBACK(OverlayEntry::OnButtonPress), slot.get());
      g_signal_connect(win, "motion-notify-event", G_CALLBACK(OverlayEntry::OnMotion), slot.get());
      g_signal_connect(win, "configure-event", G_CALLBACK(OverlayEntry::OnConfigure), slot.get());
      g_signal_connect(win, "delete-event", G_CALLBACK(OverlayEntry::OnDelete), slot.get());
      slot->window = win;
    }
    const WidgetPayload& prev = slot->payload;
    const bool same_visual = !is_new && !p.render_hash.empty() && prev.render_hash == p.render_hash &&
                             prev.width == p.width && prev.height == p.height && std::abs(prev.dpi_scale - p.dpi_scale) < 0.001;
    if (same_visual && prev.x == p.x && prev.y == p.y && prev.layer == p.layer && prev.locked == p.locked && prev.click_through == p.click_through) continue;
    const bool layer_changed = is_new || prev.layer != p.layer, click_changed = is_new || prev.click_through != p.click_through;
    const gint gx = static_cast<gint>(std::lround(p.x / p.dpi_scale)), gy = static_cast<gint>(std::lround(p.y / p.dpi_scale));
    const gint gw = std::max<gint>(1, static_cast<gint>(std::lround(p.width / p.dpi_scale))), gh = std::max<gint>(1, static_cast<gint>(std::lround(p.height / p.dpi_scale)));
    slot->payload = std::move(p);
    if (slot->move_timer_id) { g_source_remove(slot->move_timer_id); slot->move_timer_id = 0; }
    slot->dragging = false; slot->last_gx = gx; slot->last_gy = gy;
    if (is_new) gtk_window_set_default_size(GTK_WINDOW(slot->window), gw, gh);
    gtk_widget_set_size_request(slot->window, gw, gh); gtk_window_resize(GTK_WINDOW(slot->window), gw, gh); gtk_window_move(GTK_WINDOW(slot->window), gx, gy);
    if (layer_changed) ApplyLayer(slot->window, slot->payload.layer);
    if (is_new) gtk_widget_show(slot->window);
    if (click_changed || layer_changed) ApplyInputShape(slot->window, slot->payload.click_through);
    if (!same_visual) gtk_widget_queue_draw(slot->window);
  }
  for (auto it = entries_.begin(); it != entries_.end();)
    if (active.find(it->first) == active.end()) { DestroyEntry(*it->second); it = entries_.erase(it); } else ++it;
}
void DesktopWidgetHost::RemoveWidget(const std::string& id) {
  auto it = entries_.find(id);
  if (it != entries_.end()) { DestroyEntry(*it->second); entries_.erase(it); }
}
void DesktopWidgetHost::EmitWidgetMoved(OverlayEntry& entry) {
  if (!entry.window || !channel_) return;
  gint gx = 0, gy = 0; gtk_window_get_position(GTK_WINDOW(entry.window), &gx, &gy);
  std::string monitor_id = "monitor_0";
  if (display_) {
    GdkWindow* gdk_win = gtk_widget_get_window(entry.window);
    GdkMonitor* mon = gdk_win ? gdk_display_get_monitor_at_window(display_, gdk_win) : gdk_display_get_monitor_at_point(display_, gx, gy);
    if (!mon) mon = gdk_display_get_primary_monitor(display_);
    for (int i = 0, count = gdk_display_get_n_monitors(display_); i < count; ++i)
      if (gdk_display_get_monitor(display_, i) == mon) { monitor_id = MonitorIdAt(i); break; }
  }
  entry.payload.x = gx; entry.payload.y = gy;
  g_autoptr(FlValue) args = fl_value_new_map();
  SetStr(args, "id", entry.payload.id.c_str()); SetStr(args, "monitorId", monitor_id.c_str());
  SetInt(args, "x", entry.payload.x); SetInt(args, "y", entry.payload.y);
  fl_method_channel_invoke_method(channel_, "widgetMoved", args, nullptr, nullptr, nullptr);
}
