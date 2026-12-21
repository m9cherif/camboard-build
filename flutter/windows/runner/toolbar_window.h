#ifndef RUNNER_TOOLBAR_WINDOW_H_
#define RUNNER_TOOLBAR_WINDOW_H_

#include <flutter/standard_method_codec.h>
#include <windows.h>

#include <functional>
#include <string>
#include <vector>

#include "win32_window.h"

// A small native Win32 toolbar window. It deliberately does not host a second
// Flutter engine: multiple Flutter engines in the same process have proven
// fragile with the WebRTC/MediaPipe native plugins used by the main engine.
class ToolbarWindow : public Win32Window {
 public:
  using Callback = std::function<void(const std::string& method,
                                      const flutter::EncodableMap& arguments)>;

  explicit ToolbarWindow(Callback callback);
  ~ToolbarWindow() override;

  void SetState(const flutter::EncodableValue& state);
  void PlacePhysical(int x, int y, int width, int height);

 protected:
  bool OnCreate() override;
  void OnDestroy() override;
  DWORD GetWindowStyle() const override;
  DWORD GetWindowExStyle() const override;
  int GetShowCommand() const override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  enum class RowKind { button, label, separator };

  struct Row {
    int id = 0;
    RowKind kind = RowKind::button;
    std::wstring label;
    bool enabled = true;
    bool selected = false;
  };

  Callback callback_;
  HFONT font_ = nullptr;
  HFONT icon_font_ = nullptr;
  int hovered_id_ = -1;

  std::wstring mode_ = L"Track";
  bool paused_ = false;
  bool can_undo_ = false;
  bool can_redo_ = false;
  int page_ = 1;
  int pages_ = 1;

  std::vector<Row> BuildRows() const;
  int Dpi();
  int HitTest(int x, int y);
  void Activate(int id);
  void Paint(HWND window);
  void DrawRow(HDC dc, const Row& row, const RECT& rect, int dpi) const;
};

#endif  // RUNNER_TOOLBAR_WINDOW_H_
