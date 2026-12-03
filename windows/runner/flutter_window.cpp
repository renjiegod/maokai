#include "flutter_window.h"

#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <shobjidl.h>
#include <wrl/client.h>

#include <optional>
#include <utility>

#include "flutter/generated_plugin_registrant.h"
#include "utils.h"

namespace {

void PickVideoFolder(
    HWND owner,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  using flutter::EncodableMap;
  using flutter::EncodableValue;
  using Microsoft::WRL::ComPtr;

  ComPtr<IFileOpenDialog> dialog;
  HRESULT status = CoCreateInstance(
      CLSID_FileOpenDialog, nullptr, CLSCTX_INPROC_SERVER,
      IID_PPV_ARGS(dialog.GetAddressOf()));
  if (SUCCEEDED(status)) {
    FILEOPENDIALOGOPTIONS options;
    status = dialog->GetOptions(&options);
    if (SUCCEEDED(status)) {
      status = dialog->SetOptions(options | FOS_PICKFOLDERS | FOS_FORCEFILESYSTEM |
                                   FOS_NOCHANGEDIR | FOS_PATHMUSTEXIST);
    }
  }
  if (SUCCEEDED(status)) {
    status = dialog->Show(owner);
  }
  if (status == HRESULT_FROM_WIN32(ERROR_CANCELLED)) {
    result->Success();
    return;
  }
  ComPtr<IShellItem> selection;
  if (SUCCEEDED(status)) {
    status = dialog->GetResult(selection.GetAddressOf());
  }
  PWSTR path = nullptr;
  if (SUCCEEDED(status)) {
    status = selection->GetDisplayName(SIGDN_FILESYSPATH, &path);
  }
  if (FAILED(status) || path == nullptr) {
    result->Error("picker");
    return;
  }
  std::unique_ptr<wchar_t, decltype(&CoTaskMemFree)> selected_path(
      path, CoTaskMemFree);
  result->Success(EncodableValue(EncodableMap{
      {EncodableValue("path"), EncodableValue(Utf8FromUtf16(selected_path.get()))},
  }));
}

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
  flutter::MethodChannel<flutter::EncodableValue> update_channel(
      flutter_controller_->engine()->messenger(), "maokai/update",
      &flutter::StandardMethodCodec::GetInstance());
  update_channel.SetMethodCallHandler([](const auto& call, auto result) {
    using flutter::EncodableMap;
    using flutter::EncodableValue;
    if (call.method_name() != "build") {
      result->NotImplemented();
      return;
    }
    result->Success(EncodableValue(EncodableMap{
        {EncodableValue("version"), EncodableValue(FLUTTER_VERSION)},
        {EncodableValue("asset"),
         EncodableValue("Maokai-Windows-x64-Setup.exe")},
    }));
  });
  flutter::MethodChannel<flutter::EncodableValue> local_videos(
      flutter_controller_->engine()->messenger(), "maokai/local_video_files",
      &flutter::StandardMethodCodec::GetInstance());
  local_videos.SetMethodCallHandler([this](const auto& call, auto result) {
    if (call.method_name() == "pickFolder") {
      PickVideoFolder(GetHandle(), std::move(result));
      return;
    }
    result->NotImplemented();
  });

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
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
