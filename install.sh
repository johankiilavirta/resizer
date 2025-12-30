#!/bin/bash
# WindowResizer Install Script
# Run from the WindowResizerClaude directory

INSTALL_PATH="$(cd "$(dirname "$0")" && pwd)"

echo "Installing WindowResizer from: $INSTALL_PATH"

# Create LaunchAgents directory if needed
mkdir -p ~/Library/LaunchAgents

# Copy and configure all plist files
for plist in com.windowresizer.*.plist; do
    sed "s|__INSTALL_PATH__|$INSTALL_PATH|g" "$plist" > ~/Library/LaunchAgents/"$plist"
    echo "Installed: $plist"
done

# Unload any existing agents (ignore errors if not loaded)
launchctl unload ~/Library/LaunchAgents/com.windowresizer.*.plist 2>/dev/null

# Load all agents
launchctl load ~/Library/LaunchAgents/com.windowresizer.server.plist
launchctl load ~/Library/LaunchAgents/com.windowresizer.client.plist
launchctl load ~/Library/LaunchAgents/com.windowresizer.toolbar.plist

echo ""
echo "Done! WindowResizer will now start on login."
echo "To check status: launchctl list | grep windowresizer"
