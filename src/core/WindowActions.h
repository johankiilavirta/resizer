#ifndef WINDOW_ACTIONS_H
#define WINDOW_ACTIONS_H

#include <vector>
#include "Config.h"
#include "WindowResizer.h"

void followApp(pid_t pid);
void runAction(Action action, const Snapshot& snapshot);
void pickWindows(const std::vector<Window>& targets);
Window recentWindow(int number);

#endif
