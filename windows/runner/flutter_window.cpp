#include "flutter_window.h"

#include <optional>

#include "flutter/generated_plugin_registrant.h"

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  // Show the themed Win32 window frame immediately BEFORE booting the Flutter
  // engine & ANGLE/D3D11 surface (~350-500 ms), so clicking the app gives
  // instant visual response with AeroTube's exact canvas color and zero white
  // flash. The Flutter child HWND stays hidden until frame 1 is presented.
  this->Show();
  UpdateWindow(GetHandle());

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());

  HWND child = flutter_controller_->view()->GetNativeWindow();
  // Keep child view hidden until Flutter presents its first frame so the
  // uninitialized child HWND never flashes white over our dark background.
  ShowWindow(child, SW_HIDE);
  SetChildContent(child);

  flutter_controller_->engine()->SetNextFrameCallback([this]() {
    if (flutter_controller_ && flutter_controller_->view()) {
      HWND view_hwnd = flutter_controller_->view()->GetNativeWindow();
      ShowWindow(view_hwnd, SW_SHOW);
      SetFocus(view_hwnd);
    }
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // child view is revealed. It is a no-op if the first frame hasn't completed.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
