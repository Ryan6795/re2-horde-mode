// horde_net: a REFramework plugin that gives the horde mod's Lua scripts a network connection.
// REFramework's Lua has no sockets, so this registers a global table `hordenet` in its Lua state.
//
// It speaks only the relay's framing (see server/internal/relay): every frame is a 2-byte big-endian
// body length and a body. What the bodies mean is up to the scripts and the relay.
//
//   hordenet.connect(host, port)  -> true | false, error   start connecting (does not block)
//   hordenet.status()             -> "closed" | "connecting" | "open", last error or nil
//   hordenet.send(body)           -> true | false, error   queue one frame (body is a Lua string)
//   hordenet.recv()               -> array of bodies received since the last call
//   hordenet.close()
//
// Nothing here blocks or uses threads: the socket is non-blocking and all work happens inside the
// calls above, which the script makes from the game thread once a frame.
//
// Targets RE2 (2019) ray-tracing build with REFramework's RE2 build (TDB 70).

#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>

#include <cstdint>
#include <string>
#include <vector>

#include <reframework/API.h>

#include <lua.hpp>

namespace {

const size_t MAX_BODY = 16 * 1024;          // same limit as the relay
const size_t MAX_UNSENT = 1024 * 1024;      // a connection this far behind is dead

enum class State { Closed, Connecting, Open };

SOCKET g_socket = INVALID_SOCKET;
State g_state = State::Closed;
std::string g_error;
std::string g_in;   // bytes received, not yet split into frames
std::string g_out;  // bytes queued, not yet sent
bool g_wsa_started = false;

std::string wsa_error(const char* what, int code) {
    return std::string(what) + " failed (winsock error " + std::to_string(code) + ")";
}

void close_socket(const std::string& why) {
    if (g_socket != INVALID_SOCKET) {
        closesocket(g_socket);
        g_socket = INVALID_SOCKET;
    }
    g_state = State::Closed;
    g_in.clear();
    g_out.clear();
    if (!why.empty()) g_error = why;
}

// Moves a connecting socket to open (or closed) once the connect has finished.
void update_connecting() {
    if (g_state != State::Connecting) return;
    fd_set writable, failed;
    FD_ZERO(&writable);
    FD_ZERO(&failed);
    FD_SET(g_socket, &writable);
    FD_SET(g_socket, &failed);
    timeval no_wait{0, 0};
    const int ready = select(0, nullptr, &writable, &failed, &no_wait);
    if (ready == SOCKET_ERROR) {
        close_socket(wsa_error("select", WSAGetLastError()));
    } else if (ready > 0 && FD_ISSET(g_socket, &failed)) {
        int code = 0;
        int size = sizeof(code);
        getsockopt(g_socket, SOL_SOCKET, SO_ERROR, (char*)&code, &size);
        close_socket(wsa_error("connect", code));
    } else if (ready > 0 && FD_ISSET(g_socket, &writable)) {
        g_state = State::Open;
    }
}

void flush_out() {
    while (g_state == State::Open && !g_out.empty()) {
        const int sent = send(g_socket, g_out.data(), (int)min(g_out.size(), (size_t)65536), 0);
        if (sent > 0) {
            g_out.erase(0, (size_t)sent);
        } else {
            const int code = WSAGetLastError();
            if (code != WSAEWOULDBLOCK) close_socket(wsa_error("send", code));
            return;
        }
    }
}

void read_in() {
    char buffer[16384];
    while (g_state == State::Open) {
        const int got = recv(g_socket, buffer, sizeof(buffer), 0);
        if (got > 0) {
            g_in.append(buffer, (size_t)got);
        } else if (got == 0) {
            close_socket("the relay closed the connection");
        } else {
            const int code = WSAGetLastError();
            if (code != WSAEWOULDBLOCK) close_socket(wsa_error("recv", code));
            return;
        }
    }
}

void pump() {
    update_connecting();
    flush_out();
    read_in();
}

int l_connect(lua_State* L) {
    const char* host = luaL_checkstring(L, 1);
    const int port = (int)luaL_checkinteger(L, 2);
    close_socket("");
    g_error.clear();

    if (!g_wsa_started) {
        WSADATA data;
        const int code = WSAStartup(MAKEWORD(2, 2), &data);
        if (code != 0) {
            g_error = wsa_error("WSAStartup", code);
            lua_pushboolean(L, false);
            lua_pushstring(L, g_error.c_str());
            return 2;
        }
        g_wsa_started = true;
    }

    addrinfo hints{};
    hints.ai_family = AF_INET;
    hints.ai_socktype = SOCK_STREAM;
    hints.ai_protocol = IPPROTO_TCP;
    addrinfo* found = nullptr;
    // Name lookup is the one call here that can take a moment; it runs once, when the player connects.
    const int lookup = getaddrinfo(host, std::to_string(port).c_str(), &hints, &found);
    if (lookup != 0 || found == nullptr) {
        g_error = wsa_error("address lookup", lookup);
        lua_pushboolean(L, false);
        lua_pushstring(L, g_error.c_str());
        return 2;
    }

    g_socket = socket(found->ai_family, found->ai_socktype, found->ai_protocol);
    if (g_socket == INVALID_SOCKET) {
        g_error = wsa_error("socket", WSAGetLastError());
        freeaddrinfo(found);
        lua_pushboolean(L, false);
        lua_pushstring(L, g_error.c_str());
        return 2;
    }
    u_long non_blocking = 1;
    ioctlsocket(g_socket, FIONBIO, &non_blocking);
    BOOL no_delay = TRUE;
    setsockopt(g_socket, IPPROTO_TCP, TCP_NODELAY, (const char*)&no_delay, sizeof(no_delay));

    const int result = connect(g_socket, found->ai_addr, (int)found->ai_addrlen);
    const int code = result == 0 ? 0 : WSAGetLastError();
    freeaddrinfo(found);
    if (result == 0) {
        g_state = State::Open;
    } else if (code == WSAEWOULDBLOCK) {
        g_state = State::Connecting;
    } else {
        close_socket(wsa_error("connect", code));
        lua_pushboolean(L, false);
        lua_pushstring(L, g_error.c_str());
        return 2;
    }
    lua_pushboolean(L, true);
    return 1;
}

int l_status(lua_State* L) {
    pump();
    lua_pushstring(L, g_state == State::Open ? "open" : g_state == State::Connecting ? "connecting" : "closed");
    if (g_error.empty()) {
        lua_pushnil(L);
    } else {
        lua_pushstring(L, g_error.c_str());
    }
    return 2;
}

int l_send(lua_State* L) {
    size_t size = 0;
    const char* body = luaL_checklstring(L, 1, &size);
    if (g_state == State::Closed) {
        lua_pushboolean(L, false);
        lua_pushstring(L, "not connected");
        return 2;
    }
    if (size == 0 || size > MAX_BODY) {
        lua_pushboolean(L, false);
        lua_pushstring(L, "a frame body must be 1 to 16384 bytes");
        return 2;
    }
    if (g_out.size() + size + 2 > MAX_UNSENT) {
        close_socket("the connection fell too far behind");
        lua_pushboolean(L, false);
        lua_pushstring(L, g_error.c_str());
        return 2;
    }
    g_out.push_back((char)((size >> 8) & 0xFF));
    g_out.push_back((char)(size & 0xFF));
    g_out.append(body, size);
    pump();
    lua_pushboolean(L, true);
    return 1;
}

int l_recv(lua_State* L) {
    pump();
    lua_newtable(L);
    int count = 0;
    size_t at = 0;
    while (g_in.size() - at >= 2) {
        const size_t size = ((size_t)(uint8_t)g_in[at] << 8) | (size_t)(uint8_t)g_in[at + 1];
        if (size == 0 || size > MAX_BODY) {
            close_socket("the relay sent a bad frame");
            break;
        }
        if (g_in.size() - at - 2 < size) break;
        lua_pushlstring(L, g_in.data() + at + 2, size);
        lua_rawseti(L, -2, ++count);
        at += 2 + size;
    }
    if (g_state != State::Closed) g_in.erase(0, at);
    return 1;
}

int l_close(lua_State*) {
    close_socket("");
    g_error.clear();
    return 0;
}

void on_lua_state_created(lua_State* L) {
    lua_newtable(L);
    lua_pushcfunction(L, l_connect);
    lua_setfield(L, -2, "connect");
    lua_pushcfunction(L, l_status);
    lua_setfield(L, -2, "status");
    lua_pushcfunction(L, l_send);
    lua_setfield(L, -2, "send");
    lua_pushcfunction(L, l_recv);
    lua_setfield(L, -2, "recv");
    lua_pushcfunction(L, l_close);
    lua_setfield(L, -2, "close");
    lua_setglobal(L, "hordenet");
}

// Scripts are reloaded with a new Lua state; a connection made by the old scripts must not linger.
void on_lua_state_destroyed(lua_State*) {
    close_socket("");
}

} // namespace

extern "C" __declspec(dllexport) void reframework_plugin_required_version(REFrameworkPluginVersion* version) {
    version->major = REFRAMEWORK_PLUGIN_VERSION_MAJOR;
    version->minor = REFRAMEWORK_PLUGIN_VERSION_MINOR;
    version->patch = REFRAMEWORK_PLUGIN_VERSION_PATCH;
}

extern "C" __declspec(dllexport) bool reframework_plugin_initialize(const REFrameworkPluginInitializeParam* param) {
    const REFrameworkPluginFunctions* functions = param->functions;
    return functions->on_lua_state_created(on_lua_state_created) &&
           functions->on_lua_state_destroyed(on_lua_state_destroyed);
}
