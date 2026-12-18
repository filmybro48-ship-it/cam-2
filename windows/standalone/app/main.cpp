#define WIN32_LEAN_AND_MEAN
#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
#include <iostream>
#include <string>
#include <vector>
#include <cstdint>
#include <algorithm>
#include <cstring>
#include <chrono>
#include <filesystem>
#pragma comment(lib, "Ws2_32.lib")

static constexpr uint32_t MAX_PACKET=16u*1024u*1024u;
static bool recvExact(SOCKET s, uint8_t* p, int n) {
  int done=0; while(done<n) { int r=recv(s,reinterpret_cast<char*>(p+done),n-done,0); if(r<=0)return false; done+=r; } return true;
}
static uint16_t be16(const uint8_t*p){return uint16_t(p[0]<<8|p[1]);}
static uint32_t be32(const uint8_t*p){return uint32_t(p[0])<<24|uint32_t(p[1])<<16|uint32_t(p[2])<<8|p[3];}
static uint64_t be64(const uint8_t*p){return uint64_t(be32(p))<<32|be32(p+4);}
static void putBE64(uint8_t*p,uint64_t v){for(int i=7;i>=0;--i){p[i]=uint8_t(v);v>>=8;}}
static bool sendPacket(SOCKET s,uint8_t type,uint64_t pts,const std::vector<uint8_t>&payload){
  uint8_t h[20]={'O','B','S','C',1,type,0,0}; putBE64(h+8,pts);
  uint32_t n=uint32_t(payload.size()); h[16]=uint8_t(n>>24);h[17]=uint8_t(n>>16);h[18]=uint8_t(n>>8);h[19]=uint8_t(n);
  auto sendAll=[&](const char*p,int len){int d=0;while(d<len){int r=send(s,p+d,len-d,0);if(r<=0)return false;d+=r;}return true;};
  return sendAll(reinterpret_cast<char*>(h),20)&&(n==0||sendAll(reinterpret_cast<const char*>(payload.data()),int(n)));
}
struct Player {
  HANDLE input=INVALID_HANDLE_VALUE; PROCESS_INFORMATION pi{};
  bool start(const std::wstring& exe,const std::string& codec){
    SECURITY_ATTRIBUTES sa{sizeof(sa),nullptr,TRUE}; HANDLE readPipe=nullptr,writePipe=nullptr;
    if(!CreatePipe(&readPipe,&writePipe,&sa,0))return false;
    SetHandleInformation(writePipe,HANDLE_FLAG_INHERIT,0);
    std::wstring fmt=codec=="hevc"?L"hevc":L"h264";
    std::wstring cmd=L"\""+exe+L"\" -hide_banner -loglevel warning -fflags nobuffer -flags low_delay -framedrop -sync video -f "+fmt+L" -i pipe:0";
    STARTUPINFOW si{};si.cb=sizeof(si);si.dwFlags=STARTF_USESTDHANDLES|STARTF_USESHOWWINDOW;si.wShowWindow=SW_SHOW;si.hStdInput=readPipe;si.hStdOutput=GetStdHandle(STD_OUTPUT_HANDLE);si.hStdError=GetStdHandle(STD_ERROR_HANDLE);
    BOOL ok=CreateProcessW(exe.c_str(),cmd.data(),nullptr,nullptr,TRUE,CREATE_NO_WINDOW,nullptr,nullptr,&si,&pi);
    CloseHandle(readPipe); if(!ok){CloseHandle(writePipe);return false;} input=writePipe;return true;
  }
  bool write(const uint8_t*p,size_t n){while(n){DWORD w=0;DWORD chunk=DWORD(std::min<size_t>(n,1u<<20));if(!WriteFile(input,p,chunk,&w,nullptr)||w==0)return false;p+=w;n-=w;}return true;}
  ~Player(){if(input!=INVALID_HANDLE_VALUE)CloseHandle(input);if(pi.hProcess){WaitForSingleObject(pi.hProcess,1500);if(WaitForSingleObject(pi.hProcess,0)==WAIT_TIMEOUT)TerminateProcess(pi.hProcess,0);CloseHandle(pi.hProcess);CloseHandle(pi.hThread);}}
};
static std::wstring exePath(const wchar_t* name){wchar_t p[MAX_PATH]{};GetModuleFileNameW(nullptr,p,MAX_PATH);std::filesystem::path x(p);return (x.parent_path()/name).wstring();}
int main(int argc,char**argv){
  std::string ip; if(argc>1)ip=argv[1];else{std::cout<<"QBT Camera PC Receiver (LensLink OBSC v1)\nEnter iPhone IP shown in QBT Camera: ";std::getline(std::cin,ip);}
  if(ip.empty()){std::cerr<<"No iPhone IP supplied. Usage: qbt_receiver.exe 192.168.1.20\n";return 2;}
  WSADATA w{};if(WSAStartup(MAKEWORD(2,2),&w)){std::cerr<<"Winsock init failed\n";return 3;}
  SOCKET s=socket(AF_INET,SOCK_STREAM,IPPROTO_TCP);sockaddr_in a{};a.sin_family=AF_INET;a.sin_port=htons(9979);
  if(inet_pton(AF_INET,ip.c_str(),&a.sin_addr)!=1){std::cerr<<"Invalid IPv4 address\n";closesocket(s);WSACleanup();return 4;}
  std::cout<<"Connecting to iPhone "<<ip<<":9979 ...\n";
  if(connect(s,reinterpret_cast<sockaddr*>(&a),sizeof(a))==SOCKET_ERROR){std::cerr<<"Connection failed. Ensure phone and PC share Wi-Fi, QBT Camera is open and streaming, and Windows Firewall allows this app.\n";closesocket(s);WSACleanup();return 5;}
  std::cout<<"Connected. Waiting for camera stream...\n";
  Player player;std::string codec;uint64_t packets=0;bool started=false;
  for(;;){
    uint8_t h[20];if(!recvExact(s,h,20)){std::cout<<"Phone disconnected.\n";break;}
    if(std::memcmp(h,"OBSC",4)!=0||h[4]!=1){std::cerr<<"Invalid OBSC header; closing connection.\n";break;}
    uint8_t type=h[5];uint64_t pts=be64(h+8);uint32_t n=be32(h+16);if(n>MAX_PACKET){std::cerr<<"Oversized packet rejected.\n";break;}
    std::vector<uint8_t> p(n);if(n&&!recvExact(s,p.data(),int(n))){std::cerr<<"Truncated packet.\n";break;}
    if(type==1){std::string hello(p.begin(),p.end());std::cout<<"Phone: "<<hello<<"\n";}
    else if(type==2){std::string cfg(p.begin(),p.end());codec=(cfg.find("\"codec\"")!=std::string::npos&&cfg.find("hevc")!=std::string::npos)?"hevc":"h264";std::cout<<"Stream format: "<<cfg<<"\n";if(!started){auto ff=exePath(L"ffplay.exe");if(!std::filesystem::exists(ff)){std::cerr<<"ffplay.exe missing. Extract the complete QBT Camera Windows package.\n";break;}if(!player.start(ff,codec)){std::cerr<<"Could not start ffplay decoder.\n";break;}started=true;std::cout<<"Decoder launched ("<<codec<<").\n";}}
    else if(type==3){if(!started){std::cerr<<"Video arrived before VIDEO_CONFIG; waiting for config.\n";continue;}if(!player.write(p.data(),p.size())){std::cerr<<"Video decoder closed its input.\n";break;}if((++packets%300)==0)std::cout<<"Decoded input access units received: "<<packets<<"\r"<<std::flush;}
    else if(type==5){std::vector<uint8_t> echo(8);putBE64(echo.data(),pts);sendPacket(s,6,uint64_t(std::chrono::steady_clock::now().time_since_epoch().count()),echo);}
    else if(type==8){std::string state(p.begin(),p.end());std::cout<<"Camera state: "<<state<<"\n";}
  }
  closesocket(s);WSACleanup();return 0;
}
