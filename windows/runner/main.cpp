#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include <algorithm>

#include "flutter_window.h"
#include "utils.h"

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  // Centred on the primary screen, 1440 x 900 (or smaller screens' 90 %).
  // Work area in logical pixels (Win32Window scales by the DPI itself).
  RECT work{0, 0, 1920, 1080};
  ::SystemParametersInfo(SPI_GETWORKAREA, 0, &work, 0);
  const UINT dpi = ::GetDpiForSystem();
  const int screen_w = ::MulDiv(work.right - work.left, 96, static_cast<int>(dpi));
  const int screen_h = ::MulDiv(work.bottom - work.top, 96, static_cast<int>(dpi));
  const unsigned int w = static_cast<unsigned int>((std::min)(1440, screen_w * 9 / 10));
  const unsigned int h = static_cast<unsigned int>((std::min)(900, screen_h * 9 / 10));
  Win32Window::Point origin((screen_w - static_cast<int>(w)) / 2, (screen_h - static_cast<int>(h)) / 2);
  Win32Window::Size size(w, h);
  if (!window.Create(L"COMICS STUDIO", origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  return EXIT_SUCCESS;
}
