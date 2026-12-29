#include "flutter_window.h"

#include <dwmapi.h>

#include <optional>

#include "flutter/generated_plugin_registrant.h"

namespace {
// Undocumented uxtheme messages that paint the legacy Vista/Aero-Basic caption
// and frame directly onto the window DC, bypassing WM_NCPAINT (e.g. when
// refocusing after DWM/GPU surface pressure or during maximize/restore).
constexpr UINT kWmNcUahDrawCaption = 0x00AE;
constexpr UINT kWmNcUahDrawFrame = 0x00AF;
}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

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
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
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
    case WM_NCPAINT:
    case kWmNcUahDrawCaption:
    case kWmNcUahDrawFrame:
      // bitsdojo_window owns the frame via BDW_CUSTOM_FRAME (WM_NCCALCSIZE
      // strips the native titlebar while keeping WS_CAPTION for Aero Snap and
      // maximize animations). Suppress both WM_NCPAINT and uxtheme's direct
      // Aero-Basic caption/frame draws; DWM composites shadows independently.
      return 0;
    case WM_NCACTIVATE:
      // Returning TRUE tells Windows to proceed with activation/deactivation
      // without invoking DefWindowProc's legacy non-client titlebar repaint.
      if (!IsIconic(hwnd)) {
        return TRUE;
      }
      break;
    case WM_DWMCOMPOSITIONCHANGED:
    case WM_THEMECHANGED:
      // bitsdojo_window only extends the DWM frame once in WM_CREATE. If DWM
      // resets or evicts surfaces (e.g. under heavy VRAM pressure), re-apply
      // the 1px margin whenever the window is not in WS_POPUP fullscreen.
      if ((GetWindowLongPtr(hwnd, GWL_STYLE) & WS_POPUP) == 0) {
        const MARGINS margins = {0, 0, 1, 0};
        DwmExtendFrameIntoClientArea(hwnd, &margins);
      }
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
