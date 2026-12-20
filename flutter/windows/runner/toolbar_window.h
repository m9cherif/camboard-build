#ifndef RUNNER_TOOLBAR_WINDOW_H_
#define RUNNER_TOOLBAR_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include <functional>
#include <memory>
#include <optional>
#include <string>

#include "win32_window.h"

class ToolbarWindow : public Win32Window {
 public:
  using Callback = std::function<void(const std::string& method,
                                      const flutter::EncodableMap& arguments)>;

  ToolbarWindow(const flutter::DartProject& project, Callback callback);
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
  flutter::DartProject project_;
  Callback callback_;
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
  std::optional<flutter::EncodableValue> pending_state_;
  bool ready_ = false;

  void SendState();
};

#endif  // RUNNER_TOOLBAR_WINDOW_H_
