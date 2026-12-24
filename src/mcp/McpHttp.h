// Lyra — MCP server HTTP: the little HTTP/1.1 the Streamable HTTP transport
// needs, and the checks every request passes before it reaches the protocol.
//
// The parser takes bytes as they arrive on one connection and yields whole
// requests: headers up to 16 KB, a body by Content-Length up to 1 MB (no
// chunked bodies), keep-alive by default as HTTP/1.1 has it.
//
// admit() is the door: the path must be /mcp, the Host header a loopback name
// with this port (a DNS-rebinding page names its own host), an Origin header
// (sent by browsers) a loopback origin, and, when a token is set, the
// Authorization header "Bearer <token>".  Only POST reaches the protocol; GET
// and DELETE answer 405, since this server offers no event stream and no
// sessions.  Plain C++ and Qt Core.

#pragma once

#include <QByteArray>
#include <QList>
#include <QPair>

namespace lyra::mcp {

using HttpHeaders = QList<QPair<QByteArray, QByteArray>>;

struct HttpRequest {
    QByteArray method;     // "POST"
    QByteArray target;     // "/mcp"
    QByteArray version;    // "HTTP/1.1"
    HttpHeaders headers;   // names lower-cased, values trimmed
    QByteArray body;

    // The first header of that (lower-case) name; empty when absent.
    QByteArray header(const QByteArray &lowerName) const;
    bool hasHeader(const QByteArray &lowerName) const;
    // HTTP/1.1 keeps the connection unless "Connection: close"; 1.0 closes
    // unless "Connection: keep-alive".
    bool keepAlive() const;
};

class HttpParser {
public:
    enum class State { NeedMore, Ready, Error };

    static constexpr int kMaxHeaderBytes = 16 * 1024;
    static constexpr int kMaxBodyBytes = 1024 * 1024;

    // Consumes what it can from buf.  Ready: take() the request (more bytes
    // may remain in buf for the next one).  Error: errorStatus()/errorText()
    // say why; answer and close.
    State feed(QByteArray &buf);
    HttpRequest take();

    // Headers are in, the body is not, and the client sent
    // "Expect: 100-continue": answer "100 Continue" once.
    bool wantsContinue() const { return headersDone_ && expectContinue_ && !continueSent_; }
    // A request's headers are in and its body is still arriving.
    bool midRequest() const { return headersDone_; }
    void markContinueSent() { continueSent_ = true; }

    int errorStatus() const { return errorStatus_; }
    QByteArray errorText() const { return errorText_; }

private:
    State fail(int status, const QByteArray &text);

    HttpRequest req_;
    bool headersDone_ = false;
    bool ready_ = false;
    bool expectContinue_ = false;
    bool continueSent_ = false;
    qsizetype bodyLen_ = 0;
    int errorStatus_ = 0;
    QByteArray errorText_;
};

QByteArray httpReasonPhrase(int status);

// A whole response.  Content-Length always; Connection: close when !keepAlive.
QByteArray httpResponse(int status, const QByteArray &contentType, const QByteArray &body,
                        bool keepAlive, const HttpHeaders &extra = {});

struct Admission {
    int status = 0;          // 0: admitted; else the status to answer
    QByteArray text;         // why, for the body and the log
    HttpHeaders extra;       // e.g. Allow, WWW-Authenticate
};

// The checks above.  token empty: no Authorization needed.
Admission admit(const HttpRequest &r, quint16 port, const QByteArray &token);

// The Host header names this machine's loopback: localhost, 127.0.0.1 or
// [::1], with this port or none.
bool isLoopbackHost(const QByteArray &hostHeader, quint16 port);
// The Origin header is a loopback origin (http or https, any port).
bool isLoopbackOrigin(const QByteArray &origin);

}  // namespace lyra::mcp
