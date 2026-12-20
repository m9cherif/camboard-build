#include "toolbar_window.h"

#include <algorithm>
#include <variant>

namespace {

constexpr int kRestore = 1;
constexpr int kMinimize = 2;
constexpr int kModeBase = 10;
constexpr int kUndo = 20;
constexpr int kRedo = 21;
constexpr int kClear = 22;
constexpr int kSave = 23;
constexpr int kPrevPage = 30;
constexpr int kNextPage = 31;
constexpr int kNewPage = 32;
constexpr int kTogglePause = 40;
constexpr int kSettings = 41;

constexpr const wchar_t* kModes[] = {L"Track", L"Draw", L"Erase", L"Click",
                                     L"Scroll"};

std::wstring Utf8ToWide(const std::string& value) {
  if (value.empty()) return std::wstring();
  int length = MultiByteToWideChar(CP_UTF8, 0, value.c_str(), -1, nullptr, 0);
  if (length <= 1) return std::wstring();
  std::wstring wide(static_cast<size_t>(length), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, value.c_str(), -1, wide.data(), length);
  wide.resize(static_cast<size_t>(length - 1));
  return wide;
}

std::wstring StringValue(const flutter::EncodableMap& map,
                         const char* key,
                         const std::wstring& fallback) {
  const auto it = map.find(flutter::EncodableValue(std::string(key)));
  if (it == map.end()) return fallback;
  const auto* value = std::get_if<std::string>(&it->second);
  return value ? Utf8ToWide(*value) : fallback;
}

bool BoolValue(const flutter::EncodableMap& map,
               const char* key,
               bool fallback) {
  const auto it = map.find(flutter::EncodableValue(std::string(key)));
  if (it == map.end()) return fallback;
  const auto* value = std::get_if<bool>(&it->second);
  return value ? *value : fallback;
}

int IntValue(const flutter::EncodableMap& map, const char* key, int fallback) {
  const auto it = map.find(flutter::EncodableValue(std::string(key)));
  if (it == map.end()) return fallback;
  if (const auto* value = std::get_if<int32_t>(&it->second)) return *value;
  if (const auto* value = std::get_if<int64_t>(&it->second)) return static_cast<int>(*value);
  if (const auto* value = std::get_if<double>(&it->second)) return static_cast<int>(*value);
  return fallback;
}

}  // namespace

ToolbarWindow::ToolbarWindow(Callback callback)
    : callback_(std::move(callback)) {}

ToolbarWindow::~ToolbarWindow() {
  Destroy();
}

DWORD ToolbarWindow::GetWindowStyle() const {
  return WS_POPUP;
}

DWORD ToolbarWindow::GetWindowExStyle() const {
  return WS_EX_TOPMOST | WS_EX_TOOLWINDOW;
}

int ToolbarWindow::GetShowCommand() const {
  return SW_SHOWNOACTIVATE;
}

bool ToolbarWindow::OnCreate() {
  if (!Win32Window::OnCreate()) return false;
  font_ = CreateFontW(-MulDiv(10, Dpi(), 96), 0, 0, 0, FW_SEMIBOLD, FALSE, FALSE,
                      FALSE, DEFAULT_CHARSET, OUT_DEFAULT_PRECIS,
                      CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, DEFAULT_PITCH,
                      L"Segoe UI");
  return true;
}

void ToolbarWindow::OnDestroy() {
  if (font_) {
    DeleteObject(font_);
    font_ = nullptr;
  }
  Win32Window::OnDestroy();
}

void ToolbarWindow::SetState(const flutter::EncodableValue& state) {
  const auto* map = std::get_if<flutter::EncodableMap>(&state);
  if (!map) return;
  mode_ = StringValue(*map, "mode", L"Track");
  paused_ = BoolValue(*map, "paused", false);
  can_undo_ = BoolValue(*map, "canUndo", false);
  can_redo_ = BoolValue(*map, "canRedo", false);
  page_ = IntValue(*map, "page", 1);
  pages_ = std::max(1, IntValue(*map, "pages", 1));
  if (GetHandle()) InvalidateRect(GetHandle(), nullptr, FALSE);
}

void ToolbarWindow::PlacePhysical(int x, int y, int width, int height) {
  HWND hwnd = GetHandle();
  if (!hwnd) return;
  SetWindowPos(hwnd, HWND_TOPMOST, x, y, width, height, SWP_NOACTIVATE);
}

int ToolbarWindow::Dpi() {
  HWND hwnd = GetHandle();
  if (!hwnd) return 96;
  UINT dpi = GetDpiForWindow(hwnd);
  return dpi == 0 ? 96 : static_cast<int>(dpi);
}

std::vector<ToolbarWindow::Row> ToolbarWindow::BuildRows() const {
  std::vector<Row> rows;
  rows.push_back({kRestore, RowKind::button, L"Restore", true, false});
  rows.push_back({kMinimize, RowKind::button, L"Minimize", true, false});
  rows.push_back({0, RowKind::separator, L"", false, false});
  for (int i = 0; i < 5; i++) {
    rows.push_back({kModeBase + i, RowKind::button, kModes[i], true,
                    mode_ == kModes[i]});
  }
  rows.push_back({0, RowKind::separator, L"", false, false});
  rows.push_back({kUndo, RowKind::button, L"Undo", can_undo_, false});
  rows.push_back({kRedo, RowKind::button, L"Redo", can_redo_, false});
  rows.push_back({kClear, RowKind::button, L"Clear", can_undo_, false});
  rows.push_back({kSave, RowKind::button, L"Save", true, false});
  rows.push_back({0, RowKind::separator, L"", false, false});
  rows.push_back({kPrevPage, RowKind::button, L"Prev", pages_ > 1, false});
  rows.push_back({0, RowKind::label,
                  std::to_wstring(page_) + L"/" + std::to_wstring(pages_), true,
                  false});
  rows.push_back({kNextPage, RowKind::button, L"Next", pages_ > 1, false});
  rows.push_back({kNewPage, RowKind::button, L"New page", true, false});
  rows.push_back({0, RowKind::separator, L"", false, false});
  rows.push_back({kTogglePause, RowKind::button, paused_ ? L"Resume" : L"Pause",
                  true, false});
  rows.push_back({kSettings, RowKind::button, L"Settings", true, false});
  return rows;
}

int ToolbarWindow::HitTest(int x, int y) {
  HWND hwnd = GetHandle();
  if (!hwnd) return 0;
  RECT client = {};
  GetClientRect(hwnd, &client);
  const int dpi = Dpi();
  const int margin = MulDiv(6, dpi, 96);
  const int gap = MulDiv(2, dpi, 96);
  int top = margin;
  for (const Row& row : BuildRows()) {
    if (row.kind == RowKind::separator) {
      top += MulDiv(5, dpi, 96);
      continue;
    }
    const int height = MulDiv(row.kind == RowKind::label ? 19 : 28, dpi, 96);
    if (y >= top && y < top + height && x >= margin && x < client.right - margin) {
      return row.kind == RowKind::button && row.enabled ? row.id : 0;
    }
    top += height + gap;
  }
  return 0;
}

void ToolbarWindow::Activate(int id) {
  if (id == kRestore) {
    callback_("restoreMain", flutter::EncodableMap());
    return;
  }
  if (id == kMinimize) {
    callback_("minimizeMain", flutter::EncodableMap());
    return;
  }
  std::string action;
  flutter::EncodableMap arguments;
  if (id >= kModeBase && id < kModeBase + 5) {
    action = "setMode";
    const std::string mode = id == kModeBase
                                 ? "Track"
                                 : (id == kModeBase + 1
                                        ? "Draw"
                                        : (id == kModeBase + 2
                                               ? "Erase"
                                               : (id == kModeBase + 3 ? "Click"
                                                                      : "Scroll")));
    arguments[flutter::EncodableValue("mode")] = flutter::EncodableValue(mode);
  } else if (id == kUndo) {
    action = "undo";
  } else if (id == kRedo) {
    action = "redo";
  } else if (id == kClear) {
    action = "clear";
  } else if (id == kSave) {
    action = "save";
  } else if (id == kPrevPage) {
    action = "prevPage";
  } else if (id == kNextPage) {
    action = "nextPage";
  } else if (id == kNewPage) {
    action = "newPage";
  } else if (id == kTogglePause) {
    action = "togglePause";
  } else if (id == kSettings) {
    action = "settings";
  }
  if (action.empty()) return;
  arguments[flutter::EncodableValue("action")] = flutter::EncodableValue(action);
  callback_("command", arguments);
}

void ToolbarWindow::DrawRow(HDC dc, const Row& row, const RECT& rect,
                            int dpi) const {
  if (row.kind == RowKind::separator) {
    RECT line = rect;
    line.top = (rect.top + rect.bottom) / 2;
    line.bottom = line.top + 1;
    HBRUSH brush = CreateSolidBrush(RGB(221, 229, 240));
    FillRect(dc, &line, brush);
    DeleteObject(brush);
    return;
  }
  if (row.kind == RowKind::label) {
    SetBkMode(dc, TRANSPARENT);
    SetTextColor(dc, RGB(52, 64, 84));
    DrawTextW(dc, row.label.c_str(), -1, const_cast<RECT*>(&rect),
              DT_CENTER | DT_VCENTER | DT_SINGLELINE);
    return;
  }
  const bool hovered = hovered_id_ == row.id && row.enabled;
  COLORREF background = RGB(247, 249, 252);
  COLORREF text = row.enabled ? RGB(71, 84, 103) : RGB(152, 162, 179);
  if (row.selected) {
    background = RGB(36, 87, 214);
    text = RGB(255, 255, 255);
  } else if (hovered) {
    background = RGB(234, 240, 255);
  }
  HBRUSH brush = CreateSolidBrush(background);
  HBRUSH old_brush = static_cast<HBRUSH>(SelectObject(dc, brush));
  RoundRect(dc, rect.left, rect.top, rect.right, rect.bottom,
            MulDiv(8, dpi, 96), MulDiv(8, dpi, 96));
  SelectObject(dc, old_brush);
  DeleteObject(brush);
  SetBkMode(dc, TRANSPARENT);
  SetTextColor(dc, text);
  DrawTextW(dc, row.label.c_str(), -1, const_cast<RECT*>(&rect),
            DT_CENTER | DT_VCENTER | DT_SINGLELINE);
}

void ToolbarWindow::Paint(HWND window) {
  PAINTSTRUCT paint = {};
  HDC dc = BeginPaint(window, &paint);
  RECT client = {};
  GetClientRect(window, &client);
  HBRUSH background = CreateSolidBrush(RGB(247, 249, 252));
  FillRect(dc, &client, background);
  DeleteObject(background);
  HGDIOBJ old_font = SelectObject(dc, font_);
  const int dpi = Dpi();
  const int margin = MulDiv(6, dpi, 96);
  const int gap = MulDiv(2, dpi, 96);
  int top = margin;
  for (const Row& row : BuildRows()) {
    if (row.kind == RowKind::separator) {
      RECT line = {margin, top, client.right - margin, top + 1};
      DrawRow(dc, row, line, dpi);
      top += MulDiv(5, dpi, 96);
      continue;
    }
    const int height = MulDiv(row.kind == RowKind::label ? 19 : 28, dpi, 96);
    RECT rect = {margin, top, client.right - margin, top + height};
    DrawRow(dc, row, rect, dpi);
    top += height + gap;
  }
  SelectObject(dc, old_font);
  EndPaint(window, &paint);
}

LRESULT ToolbarWindow::MessageHandler(HWND hwnd, UINT const message,
                                      WPARAM const wparam,
                                      LPARAM const lparam) noexcept {
  switch (message) {
    case WM_PAINT:
      Paint(hwnd);
      return 0;
    case WM_ERASEBKGND:
      return 1;
    case WM_MOUSEMOVE: {
      const int x = static_cast<short>(LOWORD(lparam));
      const int y = static_cast<short>(HIWORD(lparam));
      const int hovered = HitTest(x, y);
      if (hovered != hovered_id_) {
        hovered_id_ = hovered;
        InvalidateRect(hwnd, nullptr, FALSE);
      }
      TRACKMOUSEEVENT track = {sizeof(track), TME_LEAVE, hwnd, 0};
      TrackMouseEvent(&track);
      return 0;
    }
    case WM_MOUSELEAVE:
      if (hovered_id_ != -1) {
        hovered_id_ = -1;
        InvalidateRect(hwnd, nullptr, FALSE);
      }
      return 0;
    case WM_LBUTTONDOWN: {
      const int id = HitTest(static_cast<short>(LOWORD(lparam)), static_cast<short>(HIWORD(lparam)));
      if (id != 0) Activate(id);
      return 0;
    }
    case WM_SYSCOMMAND:
      if ((wparam & 0xFFF0) == SC_CLOSE) return 0;
      break;
  }
  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
