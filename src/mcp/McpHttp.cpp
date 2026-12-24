// Lyra — MCP server HTTP.  See McpHttp.h.

#include "mcp/McpHttp.h"

#include <QByteArrayList>

namespace lyra::mcp {

QByteArray HttpRequest::header(const QByteArray &lowerName) const
{
    for (const auto &h : headers)
        if (h.first == lowerName) return h.second;
    return {};
}

bool HttpRequest::hasHeader(const QByteArray &lowerName) const
{
    for (const auto &h : headers)
        if (h.first == lowerName) return true;
    return false;
}

bool HttpRequest::keepAlive() const
{
    const QByteArray c = header("connection").toLower();
    if (version == "HTTP/1.0") return c.contains("keep-alive");
    return !c.contains("close");
}

HttpParser::State HttpParser::fail(int status, const QByteArray &text)
{
    errorStatus_ = status;
    errorText_ = text;
    return State::Error;
}

HttpParser::State HttpParser::feed(QByteArray &buf)
{
    if (errorStatus_) return State::Error;
    if (ready_) return State::Ready;

    if (!headersDone_) {
        // Tolerate stray CRLFs between requests (RFC 9112 2.2).
        while (buf.startsWith("\r\n")) buf.remove(0, 2);
        const qsizetype end = buf.indexOf("\r\n\r\n");
        if (end < 0) {
            if (buf.size() > kMaxHeaderBytes) return fail(431, "request headers too large");
            return State::NeedMore;
        }
        if (end > kMaxHeaderBytes) return fail(431, "request headers too large");
        const QByteArray head = buf.left(end);
        buf.remove(0, end + 4);

        const QByteArrayList lines = head.split('\n');
        const QByteArrayList start = lines.value(0).trimmed().split(' ');
        if (start.size() != 3 || !start.at(2).startsWith("HTTP/1."))
            return fail(400, "malformed request line");
        req_ = HttpRequest{};
        req_.method = start.at(0);
        req_.target = start.at(1);
        req_.version = start.at(2);
        for (int i = 1; i < lines.size(); ++i) {
            const QByteArray line = lines.at(i).trimmed();
            if (line.isEmpty()) continue;
            const qsizetype colon = line.indexOf(':');
            if (colon <= 0) return fail(400, "malformed header line");
            const QByteArray name = line.left(colon).trimmed().toLower();
            if (name.contains(' ') || name.contains('\t')) return fail(400, "malformed header name");
            req_.headers.append({name, line.mid(colon + 1).trimmed()});
        }
        if (req_.hasHeader("transfer-encoding"))
            return fail(501, "chunked request bodies are not supported; send Content-Length");
        bodyLen_ = 0;
        if (req_.hasHeader("content-length")) {
            bool ok = false;
            const qlonglong n = req_.header("content-length").toLongLong(&ok);
            if (!ok || n < 0) return fail(400, "bad Content-Length");
            if (n > kMaxBodyBytes) return fail(413, "request body too large (1 MB at most)");
            bodyLen_ = qsizetype(n);
        }
        expectContinue_ = req_.header("expect").toLower() == "100-continue";
        headersDone_ = true;
    }

    if (buf.size() < bodyLen_) return State::NeedMore;
    req_.body = buf.left(bodyLen_);
    buf.remove(0, bodyLen_);
    ready_ = true;
    return State::Ready;
}

HttpRequest HttpParser::take()
{
    HttpRequest r = std::move(req_);
    req_ = HttpRequest{};
    headersDone_ = false;
    ready_ = false;
    expectContinue_ = false;
    continueSent_ = false;
    bodyLen_ = 0;
    return r;
}

QByteArray httpReasonPhrase(int status)
{
    switch (status) {
    case 100: return "Continue";
    case 200: return "OK";
    case 202: return "Accepted";
    case 204: return "No Content";
    case 400: return "Bad Request";
    case 401: return "Unauthorized";
    case 403: return "Forbidden";
    case 404: return "Not Found";
    case 405: return "Method Not Allowed";
    case 406: return "Not Acceptable";
    case 408: return "Request Timeout";
    case 413: return "Content Too Large";
    case 415: return "Unsupported Media Type";
    case 421: return "Misdirected Request";
    case 431: return "Request Header Fields Too Large";
    case 500: return "Internal Server Error";
    case 501: return "Not Implemented";
    case 503: return "Service Unavailable";
    default: return "Status";
    }
}

QByteArray httpResponse(int status, const QByteArray &contentType, const QByteArray &body,
                        bool keepAlive, const HttpHeaders &extra)
{
    QByteArray out;
    out.reserve(body.size() + 256);
    out += "HTTP/1.1 " + QByteArray::number(status) + ' ' + httpReasonPhrase(status) + "\r\n";
    if (!contentType.isEmpty()) out += "Content-Type: " + contentType + "\r\n";
    out += "Content-Length: " + QByteArray::number(body.size()) + "\r\n";
    out += "Cache-Control: no-store\r\n";
    out += keepAlive ? "Connection: keep-alive\r\n" : "Connection: close\r\n";
    for (const auto &h : extra) out += h.first + ": " + h.second + "\r\n";
    out += "\r\n";
    out += body;
    return out;
}

namespace {

// The host part of "host[:port]" or "[v6][:port]", and the port (-1 if none,
// -2 if malformed).
void splitHostPort(const QByteArray &hp, QByteArray *host, int *port)
{
    *port = -1;
    QByteArray rest;
    if (hp.startsWith('[')) {
        const qsizetype close = hp.indexOf(']');
        if (close < 0) {
            *host = hp;
            *port = -2;
            return;
        }
        *host = hp.left(close + 1);
        rest = hp.mid(close + 1);
    } else {
        const qsizetype colon = hp.lastIndexOf(':');
        if (colon < 0) {
            *host = hp;
            return;
        }
        *host = hp.left(colon);
        rest = hp.mid(colon);
    }
    if (rest.isEmpty()) return;
    if (!rest.startsWith(':')) {
        *port = -2;
        return;
    }
    bool ok = false;
    const int p = rest.mid(1).toInt(&ok);
    *port = (ok && p > 0 && p < 65536) ? p : -2;
}

bool isLoopbackName(const QByteArray &host)
{
    const QByteArray h = host.toLower();
    return h == "localhost" || h == "127.0.0.1" || h == "[::1]";
}

// Constant-time comparison, so the token cannot be found a byte at a time.
bool sameSecret(const QByteArray &a, const QByteArray &b)
{
    if (a.size() != b.size()) return false;
    unsigned char diff = 0;
    for (qsizetype i = 0; i < a.size(); ++i) diff |= uchar(a.at(i)) ^ uchar(b.at(i));
    return diff == 0;
}

}  // namespace

bool isLoopbackHost(const QByteArray &hostHeader, quint16 port)
{
    QByteArray host;
    int p = -1;
    splitHostPort(hostHeader.trimmed(), &host, &p);
    if (p == -2) return false;
    if (!isLoopbackName(host)) return false;
    return p == -1 || p == int(port);
}

bool isLoopbackOrigin(const QByteArray &origin)
{
    const QByteArray o = origin.trimmed().toLower();
    QByteArray rest;
    if (o.startsWith("http://")) rest = o.mid(7);
    else if (o.startsWith("https://")) rest = o.mid(8);
    else return false;
    if (rest.contains('/')) return false;
    QByteArray host;
    int p = -1;
    splitHostPort(rest, &host, &p);
    return p != -2 && isLoopbackName(host);
}

Admission admit(const HttpRequest &r, quint16 port, const QByteArray &token)
{
    Admission a;
    // The Host check first: a DNS-rebinding page reaches us under its own name.
    if (!isLoopbackHost(r.header("host"), port)) {
        a.status = 421;
        a.text = "this server answers only to localhost, 127.0.0.1 or [::1]";
        return a;
    }
    if (r.hasHeader("origin") && !isLoopbackOrigin(r.header("origin"))) {
        a.status = 403;
        a.text = "requests from web pages are refused";
        return a;
    }
    QByteArray path = r.target;
    const qsizetype q = path.indexOf('?');
    if (q >= 0) path.truncate(q);
    if (path != "/mcp" && path != "/mcp/") {
        a.status = 404;
        a.text = "the MCP endpoint is /mcp";
        return a;
    }
    if (!token.isEmpty()) {
        const QByteArray auth = r.header("authorization");
        const bool ok = auth.size() > 7 && auth.left(7).toLower() == "bearer "
                        && sameSecret(auth.mid(7).trimmed(), token);
        if (!ok) {
            a.status = 401;
            a.text = "this server needs its access token (Authorization: Bearer <token>)";
            a.extra.append(qMakePair(QByteArray("WWW-Authenticate"), QByteArray("Bearer realm=\"lyra\"")));
            return a;
        }
    }
    if (r.method != "POST") {
        a.status = 405;
        a.text = "only POST: this server offers no event stream and no sessions";
        a.extra.append(qMakePair(QByteArray("Allow"), QByteArray("POST")));
        return a;
    }
    // A web page can send text/plain across origins without asking first;
    // application/json it cannot, so a page never gets a request through.
    const QByteArray ct = r.header("content-type").toLower();
    if (!ct.startsWith("application/json")) {
        a.status = 415;
        a.text = "the body must be JSON (Content-Type: application/json)";
        return a;
    }
    return a;
}

}  // namespace lyra::mcp
