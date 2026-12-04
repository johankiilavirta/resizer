// WindowResizerService.h - the part of the app that handles the shortcuts
// (event tap, focus tracking, window actions, window picker). Plain C, so the
// SwiftUI side can call it through the bridging header.
#ifndef WINDOW_RESIZER_SERVICE_H
#define WINDOW_RESIZER_SERVICE_H

#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

// Call once, after the app has finished launching (main thread). Asks for
// Accessibility permission if needed and starts as soon as it is granted.
void WindowResizerServiceStart(void);

// While the settings panel records a new shortcut, hotkeys pass through to it
// instead of being acted on (and swallowed). Main thread.
void WindowResizerServiceSetPaused(bool paused);

// The windows on screen now, front to back, as JSON: the "windows" of a
// snapshot in config.json. Main thread. NULL if there are none or Accessibility
// isn't granted. Free the result with free().
char *WindowResizerServiceCaptureSnapshot(void);

#ifdef __cplusplus
}
#endif

#endif
