#define WIN32_LEAN_AND_MEAN
#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
#include <atomic>
#include <cstdint>
#include <cstring>
#include <filesystem>
#include <iterator>
#include <string>
#include <thread>
#include <vector>
#include <algorithm>

#pragma comment(lib, "Ws2_32.lib")

namespace {
constexpr UINT WM_APP_STATUS = WM_APP + 1;
constexpr UINT WM_APP_DONE = WM_APP + 2;
constexpr uint32_t MaxPacketSize = 16u * 1024u * 1024u;
constexpr uint16_t QbtPort = 50500;

HWND gWindow = nullptr;
HWND gAddress = nullptr;
HWND gStatus = nullptr;
HWND gConnect = nullptr;
std::thread gWorker;
std::atomic<bool> gStop{false};
std::atomic<SOCKET> gSocket{INVALID_SOCKET};
bool gWorkerActive = false;

void SetStatus(const std::wstring& value) {
    if (gWindow) {
        auto* copy = new std::wstring(value);
        if (!PostMessageW(gWindow, WM_APP_STATUS, 0, reinterpret_cast<LPARAM>(copy))) delete copy;
    }
}

bool ReceiveExact(SOCKET socket, uint8_t* data, int length) {
    int received = 0;
    while (received < length && !gStop.load()) {
        const int count = recv(socket, reinterpret_cast<char*>(data + received), length - received, 0);
        if (count <= 0) return false;
        received += count;
    }
    return received == length;
}

bool SendExact(SOCKET socket, const uint8_t* data, int length) {
    int sent = 0;
    while (sent < length && !gStop.load()) {
        const int count = send(socket, reinterpret_cast<const char*>(data + sent), length - sent, 0);
        if (count <= 0) return false;
        sent += count;
    }
    return sent == length;
}

uint32_t ReadLE32(const uint8_t* p) {
    return uint32_t(p[0]) | (uint32_t(p[1]) << 8) | (uint32_t(p[2]) << 16) | (uint32_t(p[3]) << 24);
}

class FfplayPipe {
public:
    bool Start(bool audio = false) {
        SECURITY_ATTRIBUTES security{sizeof(SECURITY_ATTRIBUTES), nullptr, TRUE};
        HANDLE readPipe = nullptr;
        HANDLE writePipe = nullptr;
        if (!CreatePipe(&readPipe, &writePipe, &security, 1u << 20)) return false;
        SetHandleInformation(writePipe, HANDLE_FLAG_INHERIT, 0);

        HANDLE nullHandle = CreateFileW(L"NUL", GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE,
                                        &security, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
        if (nullHandle == INVALID_HANDLE_VALUE) {
            CloseHandle(readPipe);
            CloseHandle(writePipe);
            return false;
        }

        const std::filesystem::path exePath = std::filesystem::path(GetExePath()).parent_path() / L"ffplay.exe";
        if (!std::filesystem::exists(exePath)) {
            CloseHandle(readPipe);
            CloseHandle(writePipe);
            CloseHandle(nullHandle);
            SetStatus(L"ffplay.exe is missing. Extract the complete QBT Camera package.");
            return false;
        }

        std::wstring command = L"\"" + exePath.wstring() + L"\" -hide_banner -loglevel warning ";
        if (audio) {
            command += L"-nodisp -f s16le -ar 48000 -ac 1 -i pipe:0";
        } else {
            command += L"-fflags nobuffer -flags low_delay -framedrop -sync video -an "
                       L"-f h264 -i pipe:0 -window_title \"QBT Camera Preview\"";
        }
        STARTUPINFOW startup{};
        startup.cb = sizeof(startup);
        startup.dwFlags = STARTF_USESTDHANDLES | STARTF_USESHOWWINDOW;
        startup.wShowWindow = SW_HIDE;
        startup.hStdInput = readPipe;
        startup.hStdOutput = nullHandle;
        startup.hStdError = nullHandle;

        const BOOL created = CreateProcessW(exePath.c_str(), command.data(), nullptr, nullptr, TRUE,
                                             CREATE_NO_WINDOW, nullptr, exePath.parent_path().c_str(),
                                             &startup, &process_);
        CloseHandle(readPipe);
        CloseHandle(nullHandle);
        if (!created) {
            CloseHandle(writePipe);
            return false;
        }
        input_ = writePipe;
        return true;
    }

    bool Write(const uint8_t* data, size_t length) {
        while (length > 0) {
            DWORD written = 0;
            const DWORD chunk = static_cast<DWORD>(std::min<size_t>(length, 1u << 20));
            if (!WriteFile(input_, data, chunk, &written, nullptr) || written == 0) return false;
            data += written;
            length -= written;
        }
        return true;
    }

    ~FfplayPipe() {
        if (input_) {
            CloseHandle(input_);
            input_ = nullptr;
        }
        if (process_.hProcess) {
            WaitForSingleObject(process_.hProcess, 1500);
            if (WaitForSingleObject(process_.hProcess, 0) == WAIT_TIMEOUT) TerminateProcess(process_.hProcess, 0);
            CloseHandle(process_.hProcess);
            CloseHandle(process_.hThread);
        }
    }

private:
    static std::wstring GetExePath() {
        wchar_t path[MAX_PATH]{};
        GetModuleFileNameW(nullptr, path, MAX_PATH);
        return path;
    }
    HANDLE input_ = nullptr;
    PROCESS_INFORMATION process_{};
};

void ReceiverThread(std::wstring address) {
    WSADATA wsa{};
    if (WSAStartup(MAKEWORD(2, 2), &wsa) != 0) {
        SetStatus(L"Windows networking could not start.");
        PostMessageW(gWindow, WM_APP_DONE, 0, 0);
        return;
    }

    SOCKET socketHandle = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    if (socketHandle == INVALID_SOCKET) {
        WSACleanup();
        SetStatus(L"Could not create a network socket.");
        PostMessageW(gWindow, WM_APP_DONE, 0, 0);
        return;
    }
    gSocket.store(socketHandle);

    sockaddr_in endpoint{};
    endpoint.sin_family = AF_INET;
    endpoint.sin_port = htons(QbtPort);
    if (InetPtonW(AF_INET, address.c_str(), &endpoint.sin_addr) != 1) {
        closesocket(socketHandle);
        gSocket.store(INVALID_SOCKET);
        WSACleanup();
        SetStatus(L"Enter the iPhone's IPv4 address shown in QBT Camera.");
        PostMessageW(gWindow, WM_APP_DONE, 0, 0);
        return;
    }

    SetStatus(L"Connecting to iPhone on port 50500...");
    if (connect(socketHandle, reinterpret_cast<sockaddr*>(&endpoint), sizeof(endpoint)) == SOCKET_ERROR) {
        closesocket(socketHandle);
        gSocket.store(INVALID_SOCKET);
        WSACleanup();
        if (!gStop.load()) SetStatus(L"Connection failed. Keep QBT Camera open and check that both devices use the same Wi-Fi.");
        PostMessageW(gWindow, WM_APP_DONE, 0, 0);
        return;
    }

    SetStatus(L"Connected. Waiting for the iPhone video stream...");
    FfplayPipe player;
    FfplayPipe audioPlayer;
    bool playerStarted = false;
    bool audioStarted = false;
    uint32_t frameCount = 0;

    while (!gStop.load()) {
        uint8_t header[20]{};
        if (!ReceiveExact(socketHandle, header, sizeof(header))) break;
        if (std::memcmp(header, "QBTV", 4) != 0) {
            SetStatus(L"The iPhone sent an unknown packet format. Update QBT Camera on both devices.");
            break;
        }

        const uint8_t packetType = header[4];
        const uint32_t payloadLength = ReadLE32(header + 8);
        if (payloadLength > MaxPacketSize) {
            SetStatus(L"Rejected an oversized network packet.");
            break;
        }

        std::vector<uint8_t> payload(payloadLength);
        if (payloadLength && !ReceiveExact(socketHandle, payload.data(), static_cast<int>(payloadLength))) break;

        if (packetType == 1) { // H.264 Annex-B video access unit
            if (!playerStarted) {
                if (!player.Start()) {
                    SetStatus(L"Could not start the video decoder. Check the QBT Camera package files.");
                    break;
                }
                playerStarted = true;
                SetStatus(L"Live video connected. Preview opens in a separate window.");
            }
            if (!player.Write(payload.data(), payload.size())) {
                SetStatus(L"The video decoder stopped unexpectedly.");
                break;
            }

            ++frameCount;
            const uint8_t ack[8] = {
                'Q','B','T','K',
                static_cast<uint8_t>(frameCount),
                static_cast<uint8_t>(frameCount >> 8),
                static_cast<uint8_t>(frameCount >> 16),
                static_cast<uint8_t>(frameCount >> 24)
            };
            if (!SendExact(socketHandle, ack, sizeof(ack))) break;
        } else if (packetType == 2) {
            // JSON capabilities/state message. Its payload is intentionally not interpreted here.
            if (!playerStarted) SetStatus(L"Phone connected. Camera is ready; waiting for video...");
        } else if (packetType == 3) {
            if (!audioStarted) {
                if (!audioPlayer.Start(true)) {
                    SetStatus(L"Video is connected; audio playback could not be started.");
                } else {
                    audioStarted = true;
                }
            }
            if (audioStarted && !audioPlayer.Write(payload.data(), payload.size())) {
                audioStarted = false;
            }
        } else if (packetType == 4) {
            // Auxiliary depth/matte stream is reserved for future PC-side background processing.
        }
    }

    gSocket.store(INVALID_SOCKET);
    shutdown(socketHandle, SD_BOTH);
    closesocket(socketHandle);
    WSACleanup();
    if (!gStop.load()) SetStatus(L"Disconnected. Check the phone and network, then reconnect.");
    PostMessageW(gWindow, WM_APP_DONE, 0, 0);
}

void StartOrStop() {
    if (gWorkerActive) {
        gStop.store(true);
        const SOCKET s = gSocket.load();
        if (s != INVALID_SOCKET) shutdown(s, SD_BOTH);
        SetWindowTextW(gConnect, L"Disconnecting...");
        EnableWindow(gConnect, FALSE);
        return;
    }

    if (gWorker.joinable()) gWorker.join();
    wchar_t address[128]{};
    GetWindowTextW(gAddress, address, static_cast<int>(std::size(address)));
    if (!address[0]) {
        SetStatus(L"Enter the iPhone's Wi-Fi IP address first.");
        return;
    }

    gStop.store(false);
    gWorkerActive = true;
    SetWindowTextW(gConnect, L"Disconnect");
    SetStatus(L"Starting connection...");
    gWorker = std::thread(ReceiverThread, std::wstring(address));
}

LRESULT CALLBACK WindowProc(HWND window, UINT message, WPARAM wParam, LPARAM lParam) {
    switch (message) {
    case WM_CREATE:
        CreateWindowW(L"STATIC", L"Connect to your iPhone's QBT Camera stream",
                      WS_CHILD | WS_VISIBLE, 22, 20, 440, 24, window, nullptr, nullptr, nullptr);
        gAddress = CreateWindowExW(WS_EX_CLIENTEDGE, L"EDIT", L"192.168.1.100",
                      WS_CHILD | WS_VISIBLE | ES_AUTOHSCROLL, 22, 55, 280, 30, window,
                      reinterpret_cast<HMENU>(1001), nullptr, nullptr);
        gConnect = CreateWindowW(L"BUTTON", L"Connect",
                      WS_CHILD | WS_VISIBLE | BS_PUSHBUTTON, 316, 55, 130, 30, window,
                      reinterpret_cast<HMENU>(1002), nullptr, nullptr);
        gStatus = CreateWindowW(L"STATIC", L"Ready. Open QBT Camera on your iPhone first.",
                      WS_CHILD | WS_VISIBLE, 22, 105, 450, 48, window, nullptr, nullptr, nullptr);
        CreateWindowW(L"STATIC", L"Wi-Fi required • TCP 50500 • H.264 live preview",
                      WS_CHILD | WS_VISIBLE, 22, 160, 450, 22, window, nullptr, nullptr, nullptr);
        return 0;
    case WM_COMMAND:
        if (LOWORD(wParam) == 1002) {
            if (!gWorkerActive) StartOrStop();
            else StartOrStop();
        }
        return 0;
    case WM_APP_STATUS: {
        auto* value = reinterpret_cast<std::wstring*>(lParam);
        if (value) {
            SetWindowTextW(gStatus, value->c_str());
            delete value;
        }
        return 0;
    }
    case WM_APP_DONE:
        gWorkerActive = false;
        SetWindowTextW(gConnect, L"Connect");
        EnableWindow(gConnect, TRUE);
        if (gWorker.joinable()) gWorker.join();
        return 0;
    case WM_CLOSE:
        gStop.store(true);
        if (const SOCKET s = gSocket.load(); s != INVALID_SOCKET) shutdown(s, SD_BOTH);
        if (gWorker.joinable()) gWorker.join();
        DestroyWindow(window);
        return 0;
    case WM_DESTROY:
        PostQuitMessage(0);
        return 0;
    }
    return DefWindowProcW(window, message, wParam, lParam);
}
}

int WINAPI wWinMain(HINSTANCE instance, HINSTANCE, PWSTR, int showCommand) {
    const wchar_t className[] = L"QBT_CAMERA_DESKTOP_WINDOW";
    WNDCLASSW windowClass{};
    windowClass.lpfnWndProc = WindowProc;
    windowClass.hInstance = instance;
    windowClass.hCursor = LoadCursorW(nullptr, IDC_ARROW);
    windowClass.hbrBackground = reinterpret_cast<HBRUSH>(COLOR_WINDOW + 1);
    windowClass.lpszClassName = className;
    if (!RegisterClassW(&windowClass)) return 1;

    gWindow = CreateWindowExW(0, className, L"QBT Camera", WS_OVERLAPPED | WS_CAPTION |
        WS_SYSMENU | WS_MINIMIZEBOX, CW_USEDEFAULT, CW_USEDEFAULT, 500, 245,
        nullptr, nullptr, instance, nullptr);
    if (!gWindow) return 2;

    ShowWindow(gWindow, showCommand);
    UpdateWindow(gWindow);
    MSG message{};
    while (GetMessageW(&message, nullptr, 0, 0) > 0) {
        TranslateMessage(&message);
        DispatchMessageW(&message);
    }
    return static_cast<int>(message.wParam);
}
