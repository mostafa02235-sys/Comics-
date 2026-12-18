#include "ocr_channel.h"

#include <flutter/standard_method_codec.h>

#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Globalization.h>
#include <winrt/Windows.Graphics.Imaging.h>
#include <winrt/Windows.Media.Ocr.h>
#include <winrt/Windows.Storage.Streams.h>
#include <winrt/Windows.Storage.h>

#include <algorithm>
#include <thread>
#include <vector>

namespace {

using flutter::EncodableList;
using flutter::EncodableMap;
using flutter::EncodableValue;

namespace wf = winrt::Windows::Foundation;
namespace wg = winrt::Windows::Globalization;
namespace wi = winrt::Windows::Graphics::Imaging;
namespace wo = winrt::Windows::Media::Ocr;
namespace ws = winrt::Windows::Storage;

std::wstring Utf8ToWide(const std::string& s) {
  if (s.empty()) return std::wstring();
  int n = ::MultiByteToWideChar(CP_UTF8, 0, s.data(), static_cast<int>(s.size()), nullptr, 0);
  std::wstring out(n, L'\0');
  ::MultiByteToWideChar(CP_UTF8, 0, s.data(), static_cast<int>(s.size()), out.data(), n);
  return out;
}

const std::string* StringArg(const EncodableMap& args, const char* key) {
  auto it = args.find(EncodableValue(key));
  if (it == args.end()) return nullptr;
  return std::get_if<std::string>(&it->second);
}

EncodableValue Box(double l, double t, double r, double b) {
  return EncodableValue(EncodableList{EncodableValue(l), EncodableValue(t), EncodableValue(r), EncodableValue(b)});
}

// English first (the comics are English); then the user's languages.
wo::OcrEngine CreateEngine(const std::wstring& language) {
  if (!language.empty()) {
    wg::Language lang{winrt::hstring(language)};
    if (wo::OcrEngine::IsLanguageSupported(lang)) {
      auto e = wo::OcrEngine::TryCreateFromLanguage(lang);
      if (e) return e;
    }
  }
  for (auto const& l : wo::OcrEngine::AvailableRecognizerLanguages()) {
    std::wstring tag(l.LanguageTag().c_str());
    if (tag.rfind(L"en", 0) == 0) {
      auto e = wo::OcrEngine::TryCreateFromLanguage(l);
      if (e) return e;
    }
  }
  return nullptr;
}

}  // namespace

OcrChannel::OcrChannel(flutter::BinaryMessenger* messenger, HWND window) : window_(window) {
  channel_ = std::make_unique<flutter::MethodChannel<EncodableValue>>(
      messenger, "comics_studio/ocr", &flutter::StandardMethodCodec::GetInstance());
  channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<EncodableValue>> result) {
        const auto* args = std::get_if<EncodableMap>(call.arguments());
        if (call.method_name() == "languages") {
          EncodableList out;
          try {
            for (auto const& l : wo::OcrEngine::AvailableRecognizerLanguages()) {
              out.push_back(EncodableValue(winrt::to_string(l.LanguageTag())));
            }
          } catch (...) {
          }
          result->Success(EncodableValue(out));
          return;
        }
        if (call.method_name() == "recognize") {
          const std::string* path = args ? StringArg(*args, "path") : nullptr;
          if (!path) {
            result->Error("bad_args", "path is required");
            return;
          }
          const std::string* lang = args ? StringArg(*args, "language") : nullptr;
          Recognize(Utf8ToWide(*path), lang ? Utf8ToWide(*lang) : L"en-US", std::move(result));
          return;
        }
        result->NotImplemented();
      });
}

OcrChannel::~OcrChannel() {
  channel_->SetMethodCallHandler(nullptr);
}

void OcrChannel::Recognize(const std::wstring& path, const std::wstring& language,
                           std::unique_ptr<flutter::MethodResult<EncodableValue>> result) {
  int id;
  {
    std::lock_guard<std::mutex> lock(mutex_);
    id = next_id_++;
    pending_[id] = std::move(result);
  }
  HWND window = window_;
  std::thread([this, id, path, language, window]() {
    Outcome out;
    try {
      winrt::init_apartment(winrt::apartment_type::multi_threaded);
    } catch (...) {
      // Already initialised on this thread: fine.
    }
    try {
      auto engine = CreateEngine(language);
      if (!engine) {
        out.error_code = "no_language";
        out.error =
            "The English text recognition of Windows is not installed. Open Settings > Time & language > "
            "Language & region, add English (United States), and make sure 'Optical character recognition' "
            "is included.";
      } else {
        auto file = ws::StorageFile::GetFileFromPathAsync(winrt::hstring(path)).get();
        auto stream = file.OpenAsync(ws::FileAccessMode::Read).get();
        auto decoder = wi::BitmapDecoder::CreateAsync(stream).get();
        auto bitmap =
            decoder.GetSoftwareBitmapAsync(wi::BitmapPixelFormat::Bgra8, wi::BitmapAlphaMode::Premultiplied).get();
        const uint32_t max_dim = wo::OcrEngine::MaxImageDimension();
        if (static_cast<uint32_t>(bitmap.PixelWidth()) > max_dim ||
            static_cast<uint32_t>(bitmap.PixelHeight()) > max_dim) {
          out.error_code = "too_large";
          out.error = "Image is larger than the Windows OCR limit";
        } else {
          auto res = engine.RecognizeAsync(bitmap).get();
          EncodableList lines;
          for (auto const& line : res.Lines()) {
            double l = 1e12, t = 1e12, r = -1e12, b = -1e12;
            EncodableList words;
            for (auto const& w : line.Words()) {
              auto rc = w.BoundingRect();
              const double wl = rc.X, wt = rc.Y, wr = rc.X + rc.Width, wb = rc.Y + rc.Height;
              words.push_back(Box(wl, wt, wr, wb));
              l = (std::min)(l, wl);
              t = (std::min)(t, wt);
              r = (std::max)(r, wr);
              b = (std::max)(b, wb);
            }
            if (words.empty()) continue;
            lines.push_back(EncodableValue(EncodableMap{
                {EncodableValue("text"), EncodableValue(winrt::to_string(line.Text()))},
                {EncodableValue("box"), Box(l, t, r, b)},
                {EncodableValue("words"), EncodableValue(words)},
            }));
          }
          out.ok = true;
          out.value = EncodableValue(EncodableMap{
              {EncodableValue("lines"), EncodableValue(lines)},
              {EncodableValue("language"), EncodableValue(winrt::to_string(engine.RecognizerLanguage().LanguageTag()))},
              {EncodableValue("width"), EncodableValue(static_cast<int>(bitmap.PixelWidth()))},
              {EncodableValue("height"), EncodableValue(static_cast<int>(bitmap.PixelHeight()))},
          });
        }
      }
    } catch (winrt::hresult_error const& e) {
      out.error_code = "ocr_failed";
      out.error = winrt::to_string(e.message());
    } catch (std::exception const& e) {
      out.error_code = "ocr_failed";
      out.error = e.what();
    } catch (...) {
      out.error_code = "ocr_failed";
      out.error = "Unknown error in Windows OCR";
    }
    {
      std::lock_guard<std::mutex> lock(mutex_);
      done_[id] = std::move(out);
    }
    ::PostMessage(window, kDoneMessage, static_cast<WPARAM>(id), 0);
  }).detach();
}

bool OcrChannel::HandleWindowMessage(UINT message, WPARAM wparam, LPARAM) {
  if (message != kDoneMessage) return false;
  const int id = static_cast<int>(wparam);
  std::unique_ptr<flutter::MethodResult<EncodableValue>> result;
  Outcome out;
  {
    std::lock_guard<std::mutex> lock(mutex_);
    auto p = pending_.find(id);
    auto d = done_.find(id);
    if (p == pending_.end() || d == done_.end()) return true;
    result = std::move(p->second);
    out = std::move(d->second);
    pending_.erase(p);
    done_.erase(d);
  }
  if (out.ok) {
    result->Success(out.value);
  } else {
    result->Error(out.error_code, out.error);
  }
  return true;
}
