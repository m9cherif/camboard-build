#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include <memory>
#include <optional>
#include <string>

#include "toolbar_window.h"
#include "win32_window.h"

// A window that hosts the main Flutter view and its floating toolbar.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;

  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      window_channel_;

  std::unique_ptr<ToolbarWindow> toolbar_;
  std::optional<flutter::EncodableValue> toolbar_state_;
  bool toolbar_mode_ = false;
  bool toolbar_restore_maximized_ = false;
  WINDOWPLACEMENT toolbar_placement_ = {};
  RECT toolbar_restore_rect_ = {};

  void HandleWindowCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);
  void HandleToolbarCall(const std::string& method,
                         const flutter::EncodableMap& arguments);
  void CreateToolbar();
  void ShowToolbar();
  void HideToolbar();
  void PositionToolbar();
  void RestoreMainWindow();
  void MinimizeMainWindow();
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
