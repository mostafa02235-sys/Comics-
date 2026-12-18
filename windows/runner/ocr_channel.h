#ifndef RUNNER_OCR_CHANNEL_H_
#define RUNNER_OCR_CHANNEL_H_

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <windows.h>

#include <map>
#include <memory>
#include <mutex>
#include <string>

// Text recognition with the OCR engine built into Windows 10 / 11
// (Windows.Media.Ocr). Replaces Google ML Kit, which only exists on
// Android / iOS.
//
// Channel "comics_studio/ocr":
//   recognize {path, language?} -> {lines: [{text, box: [l,t,r,b],
//                                    words: [[l,t,r,b], ...]}],
//                                   language, width, height}
//   languages {}                -> [bcp47, ...] installed OCR languages
//
// Recognition runs on a worker thread (WinRT async calls must not block the
// UI thread); the result is handed back on the UI thread through a window
// message.
class OcrChannel {
 public:
  OcrChannel(flutter::BinaryMessenger* messenger, HWND window);
  ~OcrChannel();

  // Returns true when [message] was an OCR completion handled here.
  bool HandleWindowMessage(UINT message, WPARAM wparam, LPARAM lparam);

  static constexpr UINT kDoneMessage = WM_APP + 0x4F43;  // "OC"

 private:
  struct Outcome {
    bool ok = false;
    std::string error_code;
    std::string error;
    flutter::EncodableValue value;
  };

  void Recognize(const std::wstring& path, const std::wstring& language,
                 std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
  HWND window_;
  std::mutex mutex_;
  int next_id_ = 1;
  std::map<int, std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>> pending_;
  std::map<int, Outcome> done_;
};

#endif  // RUNNER_OCR_CHANNEL_H_
