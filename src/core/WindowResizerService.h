#ifndef WINDOW_RESIZER_SERVICE_H
#define WINDOW_RESIZER_SERVICE_H

#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

void WindowResizerServiceStart(void);
void WindowResizerServiceSetPaused(bool paused);
char *WindowResizerServiceCaptureSnapshot(void);
void WindowResizerRunPreviewHelper(int argc, const char *const *argv);

#ifdef __cplusplus
}
#endif

#endif
