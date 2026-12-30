// Narrow fallback for flutter_secure_storage_windows on Build Tools without
// ATL. The legacy credential names use the process ANSI code page, as ATL does.
#pragma once

#include <windows.h>

#include <string>
#include <vector>

class CA2W final {
 private:
  std::vector<wchar_t> buffer_;

 public:
  wchar_t* const m_psz;

  explicit CA2W(const char* value)
      : buffer_(Size(value)), m_psz(buffer_.data()) {
    if (value) {
      MultiByteToWideChar(CP_ACP, 0, value, -1, m_psz,
                          static_cast<int>(buffer_.size()));
    }
  }

  CA2W(const CA2W&) = delete;
  CA2W& operator=(const CA2W&) = delete;

 private:
  static size_t Size(const char* value) {
    const int n = value ? MultiByteToWideChar(CP_ACP, 0, value, -1, nullptr, 0) : 0;
    return n > 0 ? static_cast<size_t>(n) : 1;
  }
};

inline std::string CW2A(const wchar_t* value) {
  if (!value) return {};
  const int size = WideCharToMultiByte(CP_ACP, 0, value, -1, nullptr, 0,
                                       nullptr, nullptr);
  if (size < 1) return {};
  std::vector<char> text(static_cast<size_t>(size));
  if (!WideCharToMultiByte(CP_ACP, 0, value, -1, text.data(), size,
                           nullptr, nullptr)) return {};
  return std::string(text.data());
}
