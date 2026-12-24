// Lyra — HTTP client on NSURLSession (qt-free-engine ticket 03).
//
// Replaces QNetworkAccessManager for the engine's web lookups (solar, weather,
// Spothole, QRV).  One request in, one response out:
//
//   lyra::net::HttpRequest r;
//   r.url = "https://www.hamqsl.com/solarxml.php";
//   r.headers = {{"User-Agent", "Lyra-SDR"}};
//   auto call = lyra::net::send(r, [](const lyra::net::HttpResponse &resp) { ... });
//
// The callback runs on the main thread (the Qt/Cocoa event loop), at most
// once, and never after cancel() has returned.  TLS is verified by the system
// trust store; there is no way to turn that off.
//
// Errors follow QNetworkReply's rules so callers port unchanged: a transport
// failure (no route, timeout, TLS) and an HTTP status of 400 or more both set
// `error`; `status` and `body` are still filled for an HTTP error.

#pragma once

#include <functional>
#include <memory>
#include <string>
#include <utility>
#include <vector>

namespace lyra::net {

struct HttpRequest {
    std::string method = "GET";
    std::string url;
    std::vector<std::pair<std::string, std::string>> headers;
    std::string body;            // sent for POST / PUT
    int timeoutMs = 15000;       // whole transfer
};

struct HttpResponse {
    int status = 0;              // HTTP status; 0 when there was no HTTP reply
    std::string body;
    std::string error;           // empty on success
    bool ok() const { return error.empty(); }
};

using HttpCallback = std::function<void(const HttpResponse &)>;

// A request in flight.  Dropping the last reference does NOT cancel it; call
// cancel() for that.
class HttpCall {
public:
    virtual ~HttpCall() = default;
    // Stops the transfer.  The callback will not run after this returns.
    // Call on the main thread.
    virtual void cancel() = 0;
};

// Starts `req`.  `done` runs on the main thread.
std::shared_ptr<HttpCall> send(const HttpRequest &req, HttpCallback done);

// Runs `req` and waits for it, on any thread (including the main thread, for
// a last request at quit).  Never returns later than req.timeoutMs.
HttpResponse sendBlocking(const HttpRequest &req);

} // namespace lyra::net
