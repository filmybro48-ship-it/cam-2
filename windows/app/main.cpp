#define WIN32_LEAN_AND_MEAN
#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
#include <array>
#include <cstdint>
#include <iostream>
#include <vector>
#pragma comment(lib, "Ws2_32.lib")

static constexpr std::size_t HeaderSize = 24;
static bool read_exact(SOCKET s, char* p, int n) {
    int done = 0;
    while (done < n) { int r = recv(s, p + done, n - done, 0); if (r <= 0) return false; done += r; }
    return true;
}
static std::uint32_t u32(const unsigned char* p) { return std::uint32_t(p[0]) | (std::uint32_t(p[1])<<8) | (std::uint32_t(p[2])<<16) | (std::uint32_t(p[3])<<24); }
int main() {
    WSADATA wsa{}; if (WSAStartup(MAKEWORD(2,2), &wsa) != 0) return 1;
    SOCKET server = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    sockaddr_in addr{}; addr.sin_family = AF_INET; addr.sin_port = htons(50500); addr.sin_addr.s_addr = htonl(INADDR_ANY);
    if (server == INVALID_SOCKET || bind(server, reinterpret_cast<sockaddr*>(&addr), sizeof(addr)) == SOCKET_ERROR || listen(server, 1) == SOCKET_ERROR) {
        std::cerr << "Unable to listen on TCP 50500\n"; WSACleanup(); return 2;
    }
    std::cout << "QBT Camera receiver listening on TCP 50500. Connect phone on the same LAN.\n";
    for (;;) {
        SOCKET client = accept(server, nullptr, nullptr); if (client == INVALID_SOCKET) continue;
        std::cout << "Phone connected. Waiting for QBTN packets...\n";
        for (;;) {
            std::array<unsigned char, HeaderSize> h{};
            if (!read_exact(client, reinterpret_cast<char*>(h.data()), static_cast<int>(h.size()))) break;
            if (h[0]!='Q' || h[1]!='B' || h[2]!='T' || h[3]!='N' || h[4]!=1) { std::cerr << "Invalid packet header\n"; break; }
            const auto type = h[5]; const auto length = u32(h.data()+8);
            if (length > 16u*1024u*1024u) { std::cerr << "Rejected oversized packet\n"; break; }
            std::vector<char> payload(length);
            if (length && !read_exact(client, payload.data(), static_cast<int>(length))) break;
            if (type == 2) std::cout << "Received HEVC access unit: " << length << " bytes\n";
            else std::cout << "Received packet type " << unsigned(type) << ": " << length << " bytes\n";
        }
        closesocket(client); std::cout << "Phone disconnected.\n";
    }
}
