#include <iostream>
#include <map>
#include <termios.h>
#include <unistd.h>
#include <arpa/inet.h>
#include <sys/socket.h>
#include <cstring>
#include <ApplicationServices/ApplicationServices.h>
#include <IOKit/hid/IOHIDLib.h>

// ===============================
// Terminal Settings for Raw Mode
// ===============================
void setRawTerminal() {
    struct termios term;
    tcgetattr(STDIN_FILENO, &term);
    term.c_lflag &= ~ECHO;    // Disable echo
    term.c_lflag &= ~ICANON;  // Disable canonical mode
    tcsetattr(STDIN_FILENO, TCSANOW, &term);
}

void resetTerminal() {
    struct termios term;
    tcgetattr(STDIN_FILENO, &term);
    term.c_lflag |= ECHO;     // Enable echo
    term.c_lflag |= ICANON;   // Enable canonical mode
    tcsetattr(STDIN_FILENO, TCSANOW, &term);
}

// ===============================
// Keycode Mapping
// ===============================
std::string keycodeToString(int keycode) {
    static std::map<int, std::string> keycodeMap = {
        {0, "A"}, {1, "S"}, {2, "D"}, {3, "F"}, {4, "H"}, {5, "G"},
        {6, "Z"}, {7, "X"}, {8, "C"}, {9, "V"}, {11, "B"}, {12, "Q"},
        {13, "W"}, {14, "E"}, {15, "R"}, {16, "Y"}, {17, "T"}, {18, "1"},
        {19, "2"}, {20, "3"}, {21, "4"}, {22, "6"}, {23, "5"}, {24, "="},
        {25, "9"}, {26, "7"}, {27, "-"}, {28, "8"}, {29, "0"}, {30, "]"},
        {31, "O"}, {32, "U"}, {33, "["}, {34, "I"}, {35, "P"}, {37, "L"},
        {38, "J"}, {39, "'"}, {40, "K"}, {41, ";"}, {42, "\\"}, {43, ","},
        {44, "/"}, {45, "N"}, {46, "M"}, {47, "."}, {48, "\t"}, {49, " "},
        {50, "`"}, {51, "Delete"}, {53, "Esc"}
    };

    auto it = keycodeMap.find(keycode);
    return it != keycodeMap.end() ? it->second : "";
}

// ===============================
// TCP Client Function
// ===============================
void fetchFocusedAppInfoFromServer() {
    const char* SERVER_IP = "127.0.0.1"; // Localhost
    const int SERVER_PORT = 12345;       // Match server port

    int clientSocket = socket(AF_INET, SOCK_STREAM, 0);
    if (clientSocket == -1) {
        perror("Error creating socket");
        return;
    }

    sockaddr_in serverAddr{};
    serverAddr.sin_family = AF_INET;
    serverAddr.sin_port = htons(SERVER_PORT);
    if (inet_pton(AF_INET, SERVER_IP, &serverAddr.sin_addr) <= 0) {
        perror("Invalid address or address not supported");
        close(clientSocket);
        return;
    }

    if (connect(clientSocket, (struct sockaddr*)&serverAddr, sizeof(serverAddr)) == -1) {
        perror("Connection failed");
        close(clientSocket);
        return;
    }

    std::cout << "Connected to server. Fetching focused application info...\n";

    char buffer[1024] = {0};
    ssize_t bytesReceived = recv(clientSocket, buffer, sizeof(buffer) - 1, 0);
    if (bytesReceived == -1) {
        perror("Error receiving data from server");
    } else {
        buffer[bytesReceived] = '\0'; // Null-terminate the string
        std::cout << "Server response: " << buffer << std::endl;
    }

    close(clientSocket);
}

// ===============================
// Keyboard Event Callback
// ===============================
CGEventRef eventCallback(CGEventTapProxy proxy, CGEventType type, CGEventRef event, void *refcon) {
    if (type == kCGEventKeyDown) {
        int keycode = (int)CGEventGetIntegerValueField(event, kCGKeyboardEventKeycode);
        std::string keyChar = keycodeToString(keycode);
        
        std::cout << "Key pressed: " << keyChar << std::endl;

        // Trigger server call if 'F' key is pressed
        if (keyChar == "F") {
            std::cout << "Triggering server connection...\n";
            fetchFocusedAppInfoFromServer();
        }
    }
    return event;
}

// ===============================
// Main Function
// ===============================
int main() {
    setRawTerminal();
    atexit(resetTerminal); // Ensure terminal resets on exit

    // Set up a global event tap
    CFMachPortRef eventTap = CGEventTapCreate(kCGSessionEventTap,
                                              kCGHeadInsertEventTap,
                                              kCGEventTapOptionDefault,
                                              CGEventMaskBit(kCGEventKeyDown),
                                              eventCallback,
                                              nullptr);
    if (!eventTap) {
        std::cerr << "Failed to create event tap!" << std::endl;
        return 1;
    }

    CFRunLoopSourceRef runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, eventTap, 0);
    CFRunLoopAddSource(CFRunLoopGetCurrent(), runLoopSource, kCFRunLoopCommonModes);
    CGEventTapEnable(eventTap, true);

    std::cout << "Listening for key presses... Press 'F' to fetch focused app info from server.\n";
    CFRunLoopRun();

    return 0;
}

