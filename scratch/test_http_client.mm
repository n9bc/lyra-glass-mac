// lyra::net HttpClient (NSURLSession) against a tiny HTTP server on
// 127.0.0.1 that this test runs itself, so it needs no network.
//   ctest --test-dir build -R http_client

#include "net/HttpClient.h"

#include <CoreFoundation/CoreFoundation.h>
#include <arpa/inet.h>
#include <netinet/in.h>
#include <pthread.h>
#include <sys/socket.h>
#include <unistd.h>

#include <atomic>
#include <chrono>
#include <cstdio>
#include <string>
#include <thread>

using namespace lyra::net;

static int failures = 0;
#define CHECK(cond)                                                          \
    do {                                                                     \
        if (!(cond)) {                                                       \
            std::fprintf(stderr, "FAIL %s:%d: %s\n", __FILE__, __LINE__,     \
                         #cond);                                             \
            ++failures;                                                      \
        }                                                                    \
    } while (0)

// ---- the server: one connection at a time, enough for these checks -------

static std::string reply(int code, const char *reason, const std::string &body)
{
    return "HTTP/1.1 " + std::to_string(code) + " " + reason +
           "\r\nContent-Type: text/plain\r\nContent-Length: " +
           std::to_string(body.size()) + "\r\nConnection: close\r\n\r\n" + body;
}

static void serveOne(int c)
{
    std::string req;
    char buf[4096];
    size_t need = std::string::npos;
    while (true) {
        const ssize_t n = recv(c, buf, sizeof buf, 0);
        if (n <= 0) break;
        req.append(buf, static_cast<size_t>(n));
        const size_t hdrEnd = req.find("\r\n\r\n");
        if (hdrEnd != std::string::npos && need == std::string::npos) {
            size_t len = 0;
            const size_t cl = req.find("Content-Length: ");
            if (cl != std::string::npos && cl < hdrEnd)
                len = std::stoul(req.substr(cl + 16));
            need = hdrEnd + 4 + len;
        }
        if (need != std::string::npos && req.size() >= need) break;
    }
    const std::string line = req.substr(0, req.find("\r\n"));
    std::string out;
    if (line.rfind("GET /ok ", 0) == 0) {
        out = reply(200, "OK", "hello");
    } else if (line.rfind("GET /404 ", 0) == 0) {
        out = reply(404, "Not Found", "nope");
    } else if (line.rfind("POST /echo ", 0) == 0) {
        const size_t h = req.find("X-Test: ");
        const std::string hv = h == std::string::npos ? "" : req.substr(h + 8, req.find("\r\n", h) - h - 8);
        out = reply(200, "OK", hv + "|" + req.substr(req.find("\r\n\r\n") + 4));
    } else if (line.rfind("GET /slow ", 0) == 0) {
        std::this_thread::sleep_for(std::chrono::milliseconds(2000));
        out = reply(200, "OK", "late");
    } else {
        out = reply(400, "Bad Request", "");
    }
    send(c, out.data(), out.size(), 0);
    close(c);
}

static int startServer(int &port)
{
    const int s = socket(AF_INET, SOCK_STREAM, 0);
    int one = 1;
    setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
    sockaddr_in a{};
    a.sin_family = AF_INET;
    a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    a.sin_port = 0;
    if (bind(s, reinterpret_cast<sockaddr *>(&a), sizeof a) != 0 || listen(s, 8) != 0)
        return -1;
    socklen_t l = sizeof a;
    getsockname(s, reinterpret_cast<sockaddr *>(&a), &l);
    port = ntohs(a.sin_port);
    std::thread([s] {
        while (true) {
            const int c = accept(s, nullptr, nullptr);
            if (c < 0) return;
            std::thread(serveOne, c).detach();
        }
    }).detach();
    return s;
}

// Runs the main run loop until `flag` is set or `ms` pass.
static void runUntil(const std::atomic<bool> &flag, int ms)
{
    const auto end = std::chrono::steady_clock::now() + std::chrono::milliseconds(ms);
    while (!flag && std::chrono::steady_clock::now() < end)
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.02, false);
}

int main()
{
    int port = 0;
    if (startServer(port) < 0) {
        std::fprintf(stderr, "could not start the test server\n");
        return 1;
    }
    const std::string base = "http://127.0.0.1:" + std::to_string(port);

    {   // GET, delivered on the main thread
        std::atomic<bool> done{false};
        HttpResponse got;
        bool onMain = false;
        HttpRequest r;
        r.url = base + "/ok";
        send(r, [&](const HttpResponse &resp) {
            got = resp;
            onMain = pthread_main_np() != 0;
            done = true;
        });
        runUntil(done, 5000);
        CHECK(done);
        CHECK(onMain);
        CHECK(got.ok() && got.status == 200 && got.body == "hello");
    }
    {   // An HTTP error status is an error, with status and body kept
        std::atomic<bool> done{false};
        HttpResponse got;
        HttpRequest r;
        r.url = base + "/404";
        send(r, [&](const HttpResponse &resp) { got = resp; done = true; });
        runUntil(done, 5000);
        CHECK(done);
        CHECK(!got.ok() && got.status == 404 && got.body == "nope");
    }
    {   // POST sends the body and the headers
        std::atomic<bool> done{false};
        HttpResponse got;
        HttpRequest r;
        r.method = "POST";
        r.url = base + "/echo";
        r.headers = {{"X-Test", "abc"}, {"Content-Type", "application/json"}};
        r.body = "{\"a\":1}";
        send(r, [&](const HttpResponse &resp) { got = resp; done = true; });
        runUntil(done, 5000);
        CHECK(done);
        CHECK(got.ok() && got.body == "abc|{\"a\":1}");
    }
    {   // Timeout
        std::atomic<bool> done{false};
        HttpResponse got;
        HttpRequest r;
        r.url = base + "/slow";
        r.timeoutMs = 300;
        const auto t0 = std::chrono::steady_clock::now();
        send(r, [&](const HttpResponse &resp) { got = resp; done = true; });
        runUntil(done, 5000);
        const auto ms = std::chrono::duration_cast<std::chrono::milliseconds>(
            std::chrono::steady_clock::now() - t0).count();
        CHECK(done);
        CHECK(!got.ok() && got.status == 0);
        CHECK(ms < 1500);
    }
    {   // Cancel: the callback never runs
        std::atomic<bool> called{false};
        HttpRequest r;
        r.url = base + "/slow";
        auto call = send(r, [&](const HttpResponse &) { called = true; });
        call->cancel();
        std::atomic<bool> never{false};
        runUntil(never, 2500);
        CHECK(!called);
    }
    {   // Connection refused
        std::atomic<bool> done{false};
        HttpResponse got;
        HttpRequest r;
        r.url = "http://127.0.0.1:1/x";
        send(r, [&](const HttpResponse &resp) { got = resp; done = true; });
        runUntil(done, 5000);
        CHECK(done);
        CHECK(!got.ok() && got.status == 0);
    }
    {   // Blocking, on the main thread and off it
        HttpRequest r;
        r.url = base + "/ok";
        const HttpResponse a = sendBlocking(r);
        CHECK(a.ok() && a.body == "hello");
        HttpResponse b;
        std::thread([&] { b = sendBlocking(r); }).join();
        CHECK(b.ok() && b.body == "hello");
        r.url = base + "/slow";
        r.timeoutMs = 300;
        const auto t0 = std::chrono::steady_clock::now();
        const HttpResponse c = sendBlocking(r);
        const auto ms = std::chrono::duration_cast<std::chrono::milliseconds>(
            std::chrono::steady_clock::now() - t0).count();
        CHECK(!c.ok() && ms < 1500);
    }

    if (failures) {
        std::fprintf(stderr, "%d failure(s)\n", failures);
        return 1;
    }
    std::printf("http_client: ok\n");
    return 0;
}
