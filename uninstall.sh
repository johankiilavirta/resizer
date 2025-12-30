#!/bin/bash
# WindowResizer Uninstall Script

echo "Uninstalling WindowResizer..."

# Unload all agents
launchctl unload ~/Library/LaunchAgents/com.windowresizer.*.plist 2>/dev/null

# Remove plist files
rm -f ~/Library/LaunchAgents/com.windowresizer.*.plist

echo "Done! WindowResizer will no longer start on login."
