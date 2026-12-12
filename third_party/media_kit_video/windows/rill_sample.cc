// rill patch (Task 41): reading the displayed frame, shrunk on the GPU, for the
// app's black-bar detection. Called through dart:ffi from the app's own isolate,
// so no platform channel and no mpv call are involved.

#include "video_output_manager.h"

// Writes the frame the player at |handle| last drew, at most |max_height| tall,
// as tightly packed BGRA into |out|. Returns 1 on success.
extern "C" __declspec(dllexport) int32_t rill_video_sample(
    int64_t handle, uint8_t* out, uint64_t capacity, int32_t max_height,
    int32_t* out_width, int32_t* out_height) {
  auto* manager = VideoOutputManager::instance();
  if (manager == nullptr || out == nullptr || out_width == nullptr ||
      out_height == nullptr) {
    return 0;
  }
  try {
    return manager->Sample(handle, out, static_cast<size_t>(capacity),
                           max_height, out_width, out_height)
               ? 1
               : 0;
  } catch (...) {
    return 0;
  }
}
