#pragma once

#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

void WindowResizerServiceStart(void);
void WindowResizerServiceSetPaused(bool paused);
bool WindowResizerServiceIsAccessibilityTrusted(void);
char *WindowResizerServiceCaptureSnapshot(void);
void WindowResizerRunPreviewHelper(int argc, const char *const *argv);

#ifdef __cplusplus
}
#endif
