#include "desktop_widget_renderer.h"

#include <objidl.h>
#include <algorithm>
#include <cmath>
#include <cstring>
#include <memory>

namespace Gdiplus { using std::max; using std::min; }
#pragma warning(push)
#pragma warning(disable : 4458)
#include <gdiplus.h>
#pragma warning(pop)

namespace {

std::wstring Utf8ToWide(const std::string& value) {
  if (value.empty()) return {};
  const int len = MultiByteToWideChar(
      CP_UTF8, 0, value.data(), static_cast<int>(value.size()), nullptr, 0);
  if (len <= 0) return {};
  std::wstring out(static_cast<size_t>(len), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, value.data(), static_cast<int>(value.size()),
                      out.data(), len);
  return out;
}

Gdiplus::Color MakeColor(uint32_t argb, double alpha_val = 1.0,
                         bool replace_alpha = false) {
  const double base = replace_alpha ? 255.0 : static_cast<double>((argb >> 24) & 0xFF);
  const BYTE a = static_cast<BYTE>(
      std::clamp(std::lround(base * std::clamp(alpha_val, 0.0, 1.0)), 0L, 255L));
  return Gdiplus::Color(a, static_cast<BYTE>((argb >> 16) & 0xFF),
                        static_cast<BYTE>((argb >> 8) & 0xFF),
                        static_cast<BYTE>(argb & 0xFF));
}

Gdiplus::StringAlignment ParseAlignment(const std::string& align) {
  if (align == "center") return Gdiplus::StringAlignmentCenter;
  if (align == "right") return Gdiplus::StringAlignmentFar;
  return Gdiplus::StringAlignmentNear;
}

void AddRoundedRect(Gdiplus::GraphicsPath& path, const Gdiplus::RectF& r, float radius) {
  const float rad = std::clamp(radius, 0.0f, std::min(r.Width, r.Height) * 0.5f);
  if (rad <= 0.5f) { path.AddRectangle(r); return; }
  const float d = rad * 2.0f;
  path.AddArc(r.X, r.Y, d, d, 180.0f, 90.0f);
  path.AddArc(r.GetRight() - d, r.Y, d, d, 270.0f, 90.0f);
  path.AddArc(r.GetRight() - d, r.GetBottom() - d, d, d, 0.0f, 90.0f);
  path.AddArc(r.X, r.GetBottom() - d, d, d, 90.0f, 90.0f);
  path.CloseFigure();
}

std::unique_ptr<Gdiplus::FontFamily> ResolveFontFamily(const std::string& name,
                                                     const std::string& text) {
  if (const std::wstring wide = Utf8ToWide(name); !wide.empty() && name != "system") {
    auto custom = std::make_unique<Gdiplus::FontFamily>(wide.c_str());
    if (custom->IsAvailable()) return custom;
  }
  // GDI+'s Segoe fallback can choose SimSun for Han. Use installed UI families
  // for the actual script, preserving every explicitly requested available font.
  if (name.empty() || name == "system") {
    bool han = false, kana = false, hangul = false;
    const auto wide = Utf8ToWide(text);
    for (size_t i = 0; i < wide.size(); ++i) {
      uint32_t cp = static_cast<uint32_t>(wide[i]);
      if (cp >= 0xD800 && cp <= 0xDBFF && i + 1 < wide.size()) {
        const uint32_t low = static_cast<uint32_t>(wide[i + 1]);
        if (low >= 0xDC00 && low <= 0xDFFF) {
          cp = 0x10000 + ((cp - 0xD800) << 10) + (low - 0xDC00);
          ++i;
        }
      }
      kana |= (cp >= 0x3040 && cp <= 0x30FF) || (cp >= 0x31F0 && cp <= 0x31FF);
      hangul |= (cp >= 0x1100 && cp <= 0x11FF) || (cp >= 0x3130 && cp <= 0x318F) ||
                (cp >= 0xAC00 && cp <= 0xD7AF);
      han |= (cp >= 0x3400 && cp <= 0x4DBF) || (cp >= 0x4E00 && cp <= 0x9FFF) ||
             (cp >= 0xF900 && cp <= 0xFAFF) || (cp >= 0x20000 && cp <= 0x323AF);
    }
    const wchar_t* candidate = hangul ? L"Malgun Gothic" :
        (kana ? L"Yu Gothic UI" : (han ? L"Microsoft YaHei UI" : nullptr));
    if (candidate) {
      auto ui = std::make_unique<Gdiplus::FontFamily>(candidate);
      if (ui->IsAvailable()) return ui;
    }
  }
  auto segoe = std::make_unique<Gdiplus::FontFamily>(L"Segoe UI");
  if (segoe->IsAvailable()) return segoe;
  return std::unique_ptr<Gdiplus::FontFamily>(
      Gdiplus::FontFamily::GenericSansSerif()->Clone());
}

void DrawDropShadow(Gdiplus::Graphics& g, const Gdiplus::RectF& card,
                    float radius, float blur_px, float opacity) {
  constexpr int kLayers = 6;
  for (int i = kLayers; i >= 1; --i) {
    const float t = static_cast<float>(i) / static_cast<float>(kLayers);
    const float exp = blur_px * 0.6f * t;
    const BYTE a = static_cast<BYTE>(std::clamp(
        std::lround(opacity * (1.0f - t * 0.76f) * 0.28f * 255.0f), 0L, 255L));
    if (a == 0) continue;
    Gdiplus::GraphicsPath path;
    AddRoundedRect(path, Gdiplus::RectF(card.X - exp, card.Y - exp * 0.35f + blur_px * 0.22f,
                                        card.Width + exp * 2.0f, card.Height + exp * 1.45f),
                   radius + exp * 0.4f);
    Gdiplus::SolidBrush brush(Gdiplus::Color(a, 0, 0, 0));
    g.FillPath(&brush, &path);
  }
}

float DrawWrappedText(Gdiplus::Graphics& g, const std::string& family_name,
                      const std::string& text, float font_px, int font_style,
                      Gdiplus::Color color, const std::string& alignment,
                      const Gdiplus::RectF& bounds, int max_lines = 0,
                      bool paint = true) {
  if (text.empty() || bounds.Width <= 1.0f || bounds.Height <= 1.0f) return 0.0f;
  const std::wstring wide = Utf8ToWide(text);
  if (wide.empty()) return 0.0f;
  const auto family = ResolveFontFamily(family_name, text);
  Gdiplus::Font font(family.get(), std::max(6.0f, font_px), font_style, Gdiplus::UnitPixel);
  Gdiplus::StringFormat fmt;
  fmt.SetAlignment(ParseAlignment(alignment));
  fmt.SetLineAlignment(Gdiplus::StringAlignmentNear);
  fmt.SetTrimming(Gdiplus::StringTrimmingEllipsisCharacter);
  fmt.SetFormatFlags(Gdiplus::StringFormatFlagsLineLimit);

  float limit_h = bounds.Height;
  if (max_lines > 0) {
    const float line_h = std::max(font.GetHeight(&g), font_px * 1.2f);
    limit_h = std::min(limit_h, std::ceil(line_h * static_cast<float>(max_lines) + 1.0f));
  }
  const Gdiplus::RectF layout_bounds(bounds.X, bounds.Y, bounds.Width, limit_h);
  Gdiplus::RectF measured;
  g.MeasureString(wide.c_str(), static_cast<INT>(wide.size()), &font, layout_bounds, &fmt, &measured);
  const float draw_h = std::min(limit_h, std::ceil(measured.Height));
  if (draw_h <= 0.5f) return 0.0f;
  if (paint) {
    Gdiplus::SolidBrush brush(color);
    g.DrawString(wide.c_str(), static_cast<INT>(wide.size()), &font,
                 Gdiplus::RectF(bounds.X, bounds.Y, bounds.Width, draw_h), &fmt, &brush);
  }
  return draw_h;
}

struct BlockStyle { float mul; double alpha; int font_style; float gap; };
BlockStyle StyleForBlock(const std::string& type, float scale) {
  if (type == "heading") return {1.10f, 1.0, Gdiplus::FontStyleBold, 10.0f * scale};
  if (type == "quote") return {1.12f, 1.0, Gdiplus::FontStyleRegular, 10.0f * scale};
  if (type == "caption" || type == "metadata")
    return {0.82f, 0.92, Gdiplus::FontStyleRegular, 6.0f * scale};
  return {1.0f, 1.0, Gdiplus::FontStyleRegular, 8.0f * scale};
}

std::string BlockText(const DesktopWidgetBlock& block) {
  if (block.type != "metadata" || !block.text.empty()) return block.text;
  if (!block.label.empty() && !block.value.empty()) return block.label + ": " + block.value;
  return !block.value.empty() ? block.value : block.label;
}

void DrawContent(Gdiplus::Graphics& g, const Gdiplus::RectF& content,
                 const DesktopWidgetPayload& p, float scale) {
  if (content.Width <= 2.0f || content.Height <= 2.0f) return;
  const Gdiplus::GraphicsState saved = g.Save();
  g.SetClip(content);
  const float base_px = std::clamp(static_cast<float>(p.font_size * scale), 8.0f, 144.0f);
  float y = content.Y;
  const float bottom = content.GetBottom();

  if (p.blocks.empty() && p.empty_state) {
    if (!p.empty_state->title.empty()) {
      y += DrawWrappedText(g, p.font_family, p.empty_state->title, base_px * 1.10f,
                           Gdiplus::FontStyleBold, MakeColor(p.text_color), p.alignment,
                           Gdiplus::RectF(content.X, y, content.Width, bottom - y)) + 6.0f * scale;
    }
    if (!p.empty_state->detail.empty() && y < bottom) {
      DrawWrappedText(g, p.font_family, p.empty_state->detail, base_px * 0.82f,
                      Gdiplus::FontStyleRegular, MakeColor(p.text_color, 0.92), p.alignment,
                      Gdiplus::RectF(content.X, y, content.Width, bottom - y));
    }
    g.Restore(saved);
    return;
  }

  auto tail_height = [&](size_t start) {
    float height = 0.0f;
    for (size_t i = start; i < p.blocks.size(); ++i) {
      const auto& tail = p.blocks[i];
      if (tail.type == "divider") { height += 11.0f * scale; continue; }
      const auto style = StyleForBlock(tail.type, scale);
      const float px = tail.font_size ? static_cast<float>(*tail.font_size * scale) : base_px * style.mul;
      const int lines = tail.type == "caption" || tail.type == "metadata" ? 2 : 1;
      const float measured = DrawWrappedText(g, p.font_family, BlockText(tail), px, style.font_style,
          MakeColor(p.text_color), p.alignment, Gdiplus::RectF(0, 0, content.Width, content.Height),
          tail.max_lines > 0 ? std::min(lines, tail.max_lines) : lines, false);
      if (measured > 0.5f) height += measured + style.gap;
    }
    return height;
  };
  for (size_t index = 0; index < p.blocks.size(); ++index) {
    const auto& block = p.blocks[index];
    if (y >= bottom - 1.0f) break;
    if (block.type == "divider") {
      if (y + 5.0f * scale < bottom) {
        Gdiplus::Pen pen(MakeColor(p.text_color, 0.16), std::max(1.0f, scale * 0.75f));
        g.DrawLine(&pen, content.X, y + 5.0f * scale, content.GetRight(), y + 5.0f * scale);
      }
      y += 11.0f * scale;
      continue;
    }
    const BlockStyle bs = StyleForBlock(block.type, scale);
    const float px = block.font_size ? static_cast<float>(*block.font_size * scale) : base_px * bs.mul;
    const uint32_t col = block.text_color.value_or(p.text_color);
    const std::string& align = block.alignment ? *block.alignment : p.alignment;
    const std::string rendered = BlockText(block);
    const float following = tail_height(index + 1);
    const bool has_author = block.type == "quote" && !block.attribution.empty();
    const float author_height = has_author ? 10.0f * scale + DrawWrappedText(
        g, p.font_family, block.attribution, base_px * 0.82f, Gdiplus::FontStyleRegular,
        MakeColor(col), align, Gdiplus::RectF(0, 0, content.Width, content.Height), 2, false) : 0;
    // Reserve actual measured author/caption lines before laying out long prose.
    const float reserve = std::min(following + author_height + (following > 0 ? bs.gap : 0),
                                   (bottom - y) * 0.65f);
    const float drawn = DrawWrappedText(
        g, p.font_family, rendered, px, bs.font_style, MakeColor(col, block.text_color ? 1.0 : bs.alpha),
        align, Gdiplus::RectF(content.X, y, content.Width, bottom - y - reserve), block.max_lines);
    if (drawn > 0.5f) {
      y += drawn;
      if (has_author && y + 10.0f * scale < bottom) {
        y += 10.0f * scale;
        const float attr_h = DrawWrappedText(
            g, p.font_family, block.attribution, base_px * 0.82f, Gdiplus::FontStyleRegular,
            MakeColor(col, block.text_color ? 1.0 : 0.92), align,
            Gdiplus::RectF(content.X, y, content.Width,
                std::max(0.0f, bottom - y - std::min(following, (bottom - y) * 0.65f))), 2);
        y += attr_h;
      }
      y += bs.gap;
    }
  }
  g.Restore(saved);
}

void PaintWidget(Gdiplus::Graphics& g, const DesktopWidgetPayload& p,
                 int w, int h, float scale) {
  const float blur_px = std::clamp(static_cast<float>(p.shadow_blur * scale), 0.0f, 24.0f);
  const float shadow_pad = p.shadow_enabled && p.shadow_opacity > 0.01 && blur_px > 0.5f
      ? std::min(blur_px * 0.75f, std::min(static_cast<float>(w), static_cast<float>(h)) * 0.15f)
      : 0.0f;
  const float border_px = std::clamp(static_cast<float>(p.border_width * scale), 0.0f, 12.0f);
  const float inset = shadow_pad + border_px * 0.5f;
  Gdiplus::RectF card(inset, inset, std::max(1.0f, static_cast<float>(w) - inset * 2.0f),
                      std::max(1.0f, static_cast<float>(h) - inset * 2.0f));
  const float radius = std::max(0.0f, static_cast<float>(p.border_radius * scale));

  if (shadow_pad > 0.5f)
    DrawDropShadow(g, card, radius, blur_px, static_cast<float>(std::clamp(p.shadow_opacity, 0.0, 1.0)));
  Gdiplus::GraphicsPath card_path;
  AddRoundedRect(card_path, card, radius);
  Gdiplus::SolidBrush bg(MakeColor(p.background_color, p.has_background_opacity ? p.background_opacity : 1.0,
                                   p.has_background_opacity));
  g.FillPath(&bg, &card_path);
  if (border_px > 0.05f) { Gdiplus::Pen border(MakeColor(p.border_color), border_px); g.DrawPath(&border, &card_path); }
  const float pad = std::max(0.0f, static_cast<float>(p.padding * scale));
  DrawContent(g, Gdiplus::RectF(card.X + pad, card.Y + pad, std::max(0.0f, card.Width - pad * 2.0f),
                                std::max(0.0f, card.Height - pad * 2.0f)), p, scale);
}

}  // namespace

bool RenderDesktopWidgetToLayeredWindow(HWND hwnd, const DesktopWidgetPayload& p) {
  if (!hwnd) return false;
  const int w = std::clamp(p.width, 1, 8192);
  const int h = std::clamp(p.height, 1, 8192);
  const float scale = static_cast<float>(std::clamp(p.dpi_scale, 0.5, 4.0));

  HDC screen_dc = GetDC(nullptr);
  if (!screen_dc) return false;
  HDC mem_dc = CreateCompatibleDC(screen_dc);
  if (!mem_dc) { ReleaseDC(nullptr, screen_dc); return false; }

  BITMAPINFO bmi{};
  bmi.bmiHeader = {sizeof(BITMAPINFOHEADER), w, -h, 1, 32, BI_RGB, 0, 0, 0, 0, 0};
  void* bits = nullptr;
  HBITMAP dib = CreateDIBSection(screen_dc, &bmi, DIB_RGB_COLORS, &bits, nullptr, 0);
  if (!dib || !bits) { DeleteDC(mem_dc); ReleaseDC(nullptr, screen_dc); return false; }
  std::memset(bits, 0, static_cast<size_t>(w) * static_cast<size_t>(h) * 4);

  {
    Gdiplus::Bitmap surface(w, h, w * 4, PixelFormat32bppPARGB, static_cast<BYTE*>(bits));
    Gdiplus::Graphics g(&surface);
    g.SetSmoothingMode(Gdiplus::SmoothingModeAntiAlias);
    g.SetPixelOffsetMode(Gdiplus::PixelOffsetModeHighQuality);
    g.SetTextRenderingHint(Gdiplus::TextRenderingHintAntiAliasGridFit);

    PaintWidget(g, p, w, h, scale);
  }

  HGDIOBJ prev = SelectObject(mem_dc, dib);
  POINT pt_src{0, 0}, pt_dst{p.x, p.y};
  SIZE wnd_size{w, h};
  BLENDFUNCTION blend{AC_SRC_OVER, 0, 255, AC_SRC_ALPHA};
  const BOOL ok = UpdateLayeredWindow(hwnd, screen_dc, &pt_dst, &wnd_size, mem_dc, &pt_src, 0, &blend, ULW_ALPHA);
  SelectObject(mem_dc, prev); DeleteObject(dib); DeleteDC(mem_dc); ReleaseDC(nullptr, screen_dc);
  return ok == TRUE;
}
