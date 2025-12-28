#include <iostream>
#include <unistd.h>
#include <arpa/inet.h>
#include <sys/socket.h>
#include <cstring>

int main() {
    int sockfd = socket(AF_INET, SOCK_STREAM, 0);
    if (sockfd < 0) {
        perror("Socket creation failed");
        return -1;
    }

    struct sockaddr_in serverAddr;
    memset(&serverAddr, 0, sizeof(serverAddr));

    serverAddr.sin_family = AF_INET;
    serverAddr.sin_port = htons(12345);  // Server's port
    serverAddr.sin_addr.s_addr = inet_addr("127.0.0.1"); // Localhost (change to actual server IP if not on localhost)

    // Debug: Check if server is reachable
    std::cout << "Trying to connect to server at 127.0.0.1:12345..." << std::endl;

    // Connect to the server
    if (connect(sockfd, (struct sockaddr*)&serverAddr, sizeof(serverAddr)) < 0) {
        perror("Connection failed");
        close(sockfd);
        return -1;
    }

    // Debug: Successful connection
    std::cout << "Successfully connected to the server!" << std::endl;

    // Receive data from the server
    char buffer[1024];
    ssize_t bytesRead = recv(sockfd, buffer, sizeof(buffer), 0);
    if (bytesRead < 0) {
        perror("Error receiving data");
        close(sockfd);
        return -1;
    }

    buffer[bytesRead] = '\0'; // Null-terminate the received string
    std::cout << "Received from server: " << buffer << std::endl;

    close(sockfd);
    return 0;
}

