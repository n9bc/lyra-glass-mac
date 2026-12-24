// Offline test for the MCP server core (src/mcp): the HTTP parser, the
// request checks every request passes (Host, Origin, path, token, method,
// Content-Type), the JSON-RPC/MCP protocol, and the tool argument checks.
//   build: cmake --build build --target test_mcp_core
//   run:   build/test_mcp_core   (or ctest -R '^mcp_core$')
#include "mcp/McpHttp.h"
#include "mcp/McpProtocol.h"
#include "mcp/McpTool.h"

#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>

#include <cstdio>

using namespace lyra::mcp;

static int g_failures = 0;

static void check(const char *name, bool ok, const QString &detail = QString())
{
    std::printf("  %-58s %s\n", name, ok ? "PASS" : "FAIL");
    if (ok) return;
    ++g_failures;
    if (!detail.isEmpty()) std::printf("    %s\n", qUtf8Printable(detail));
}

static QJsonObject parse(const QByteArray &b)
{
    return QJsonDocument::fromJson(b).object();
}

static HttpRequest post(const QByteArray &body, const QByteArray &extraHeaders = QByteArray(),
                        const QByteArray &host = "127.0.0.1:47810")
{
    QByteArray raw = "POST /mcp HTTP/1.1\r\nHost: " + host + "\r\nContent-Type: application/json\r\n" +
                     extraHeaders + "Content-Length: " + QByteArray::number(body.size()) + "\r\n\r\n" + body;
    HttpParser p;
    p.feed(raw);
    return p.take();
}

static void testParser()
{
    std::printf("http parser\n");
    {
        HttpParser p;
        QByteArray buf = "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1:47810\r\nContent-Le";
        check("partial headers need more", p.feed(buf) == HttpParser::State::NeedMore);
        buf += "ngth: 4\r\nX-Thing:  a b  \r\n\r\nab";
        check("partial body needs more", p.feed(buf) == HttpParser::State::NeedMore);
        buf += "cdPOST";
        check("whole request ready", p.feed(buf) == HttpParser::State::Ready);
        const HttpRequest r = p.take();
        check("method, target, version", r.method == "POST" && r.target == "/mcp" && r.version == "HTTP/1.1");
        check("body by Content-Length", r.body == "abcd");
        check("header names lower-cased, values trimmed", r.header("x-thing") == "a b");
        check("the next request's bytes stay", buf == "POST");
        check("HTTP/1.1 keeps alive", r.keepAlive());
    }
    {
        HttpParser p;
        QByteArray buf = "GET /mcp HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n";
        check("no body: ready", p.feed(buf) == HttpParser::State::Ready);
        check("Connection: close", !p.take().keepAlive());
    }
    {
        HttpParser p;
        QByteArray buf = "POST /mcp HTTP/1.1\r\nHost: localhost\r\nTransfer-Encoding: chunked\r\n\r\n";
        check("chunked refused", p.feed(buf) == HttpParser::State::Error && p.errorStatus() == 501);
    }
    {
        HttpParser p;
        QByteArray buf = "POST /mcp HTTP/1.1\r\nHost: localhost\r\nContent-Length: 99999999\r\n\r\n";
        check("body over 1 MB refused", p.feed(buf) == HttpParser::State::Error && p.errorStatus() == 413);
    }
    {
        HttpParser p;
        QByteArray buf(HttpParser::kMaxHeaderBytes + 10, 'a');
        check("endless headers refused", p.feed(buf) == HttpParser::State::Error && p.errorStatus() == 431);
    }
    {
        HttpParser p;
        QByteArray buf = "garbage\r\n\r\n";
        check("bad request line refused", p.feed(buf) == HttpParser::State::Error && p.errorStatus() == 400);
    }
    {
        HttpParser p;
        QByteArray buf = "POST /mcp HTTP/1.1\r\nHost: localhost\r\nContent-Length: 2\r\nExpect: 100-continue\r\n\r\n";
        check("Expect: 100-continue waits for the body", p.feed(buf) == HttpParser::State::NeedMore);
        check("... and asks for Continue once", p.wantsContinue());
        p.markContinueSent();
        check("... only once", !p.wantsContinue());
        buf += "{}";
        check("... then the body", p.feed(buf) == HttpParser::State::Ready && p.take().body == "{}");
    }
    {
        HttpParser p;
        QByteArray buf = "POST /mcp HTTP/1.1\r\nHost: localhost\r\nContent-Length: -3\r\n\r\n";
        check("negative Content-Length refused", p.feed(buf) == HttpParser::State::Error && p.errorStatus() == 400);
    }
    {
        const QByteArray r = httpResponse(202, QByteArray(), QByteArray(), true);
        check("202 response", r.startsWith("HTTP/1.1 202 Accepted\r\n") && r.contains("Content-Length: 0\r\n")
                                  && r.endsWith("\r\n\r\n"));
        const QByteArray c = httpResponse(200, "application/json", "{}", false);
        check("close response", c.contains("Connection: close\r\n") && c.endsWith("\r\n\r\n{}"));
    }
}

static void testAdmit()
{
    std::printf("request checks\n");
    check("loopback hosts", isLoopbackHost("127.0.0.1:47810", 47810) && isLoopbackHost("localhost", 47810)
                                && isLoopbackHost("[::1]:47810", 47810) && isLoopbackHost("LOCALHOST:47810", 47810));
    check("another port refused", !isLoopbackHost("127.0.0.1:8080", 47810));
    check("a rebinding name refused", !isLoopbackHost("evil.example:47810", 47810)
                                          && !isLoopbackHost("127.0.0.1.evil.example", 47810)
                                          && !isLoopbackHost("localhost.evil.example:47810", 47810));
    check("a LAN address refused", !isLoopbackHost("192.168.1.5:47810", 47810));
    check("bad port refused", !isLoopbackHost("127.0.0.1:abc", 47810) && !isLoopbackHost("[::1", 47810));
    check("loopback origins", isLoopbackOrigin("http://localhost:6274") && isLoopbackOrigin("http://127.0.0.1")
                                  && isLoopbackOrigin("https://[::1]:3000"));
    check("web origins refused", !isLoopbackOrigin("https://evil.example") && !isLoopbackOrigin("null")
                                     && !isLoopbackOrigin("http://localhost.evil.example")
                                     && !isLoopbackOrigin("http://127.0.0.1/x") && !isLoopbackOrigin("file://"));

    const QByteArray body = R"({"jsonrpc":"2.0","id":1,"method":"ping"})";
    check("a good request is admitted", admit(post(body), 47810, QByteArray()).status == 0);
    check("rebinding Host -> 421", admit(post(body, {}, "evil.example:47810"), 47810, QByteArray()).status == 421);
    check("web Origin -> 403",
          admit(post(body, "Origin: https://evil.example\r\n"), 47810, QByteArray()).status == 403);
    check("loopback Origin admitted",
          admit(post(body, "Origin: http://localhost:6274\r\n"), 47810, QByteArray()).status == 0);
    {
        HttpRequest r = post(body);
        r.target = "/other";
        check("other path -> 404", admit(r, 47810, QByteArray()).status == 404);
        r.target = "/mcp?x=1";
        check("query string kept to /mcp", admit(r, 47810, QByteArray()).status == 0);
    }
    {
        HttpRequest r = post(body);
        r.method = "GET";
        const Admission a = admit(r, 47810, QByteArray());
        check("GET -> 405 with Allow: POST", a.status == 405 && !a.extra.isEmpty() && a.extra.first().second == "POST");
    }
    {
        QByteArray raw = "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1:47810\r\nContent-Type: text/plain\r\n"
                         "Content-Length: 2\r\n\r\n{}";
        HttpParser p;
        p.feed(raw);
        check("text/plain -> 415 (no cross-site simple request)", admit(p.take(), 47810, QByteArray()).status == 415);
    }
    check("token missing -> 401", admit(post(body), 47810, "s3cret").status == 401);
    check("wrong token -> 401", admit(post(body, "Authorization: Bearer nope\r\n"), 47810, "s3cret").status == 401);
    check("token right -> admitted",
          admit(post(body, "Authorization: Bearer s3cret\r\n"), 47810, "s3cret").status == 0);
    check("bearer any case", admit(post(body, "Authorization: bearer s3cret\r\n"), 47810, "s3cret").status == 0);
}

static ToolRegistry makeRegistry(int *calls)
{
    ToolRegistry reg;
    Tool echo;
    echo.name = QStringLiteral("echo");
    echo.title = QStringLiteral("Echo");
    echo.description = QStringLiteral("Answers its arguments.");
    echo.kind = ToolKind::Read;
    echo.inputSchema = schema::object({{QStringLiteral("hz"), schema::number(QStringLiteral("Hz"), 0, 6e9)},
                                       {QStringLiteral("n"), schema::integer(QStringLiteral("n"), 1, 4)},
                                       {QStringLiteral("on"), schema::boolean(QStringLiteral("on"))},
                                       {QStringLiteral("mode"), schema::string(QStringLiteral("mode"),
                                                                               {QStringLiteral("USB"), QStringLiteral("LSB")})},
                                       {QStringLiteral("text"), schema::string(QStringLiteral("t"), {}, 5)},
                                       {QStringLiteral("gains"), schema::array(QStringLiteral("g"),
                                                                               schema::number(QString(), -24, 24), 3)}});
    echo.handler = [calls](const QJsonObject &args) {
        ++*calls;
        return ToolResult::ok(args);
    };
    reg.add(echo);

    Tool setter;
    setter.name = QStringLiteral("set_thing");
    setter.kind = ToolKind::Control;
    setter.inputSchema = schema::object({{QStringLiteral("value"), schema::integer(QStringLiteral("v"))}},
                                        {QStringLiteral("value")});
    setter.handler = [](const QJsonObject &) { return ToolResult::error(QStringLiteral("nope"), QStringLiteral("refused")); };
    reg.add(setter);

    Tool key;
    key.name = QStringLiteral("set_mox");
    key.kind = ToolKind::Transmit;
    key.handler = [](const QJsonObject &) { return ToolResult::ok({}); };
    reg.add(key);
    return reg;
}

static QJsonObject call(Protocol &p, const QString &tool, const QJsonObject &args, ClientInfo *ci, int *status = nullptr)
{
    QJsonObject params;
    params.insert(QStringLiteral("name"), tool);
    params.insert(QStringLiteral("arguments"), args);
    QJsonObject m;
    m.insert(QStringLiteral("jsonrpc"), QStringLiteral("2.0"));
    m.insert(QStringLiteral("id"), 7);
    m.insert(QStringLiteral("method"), QStringLiteral("tools/call"));
    m.insert(QStringLiteral("params"), params);
    const Protocol::Reply r = p.handle(QJsonDocument(m).toJson(), ci);
    if (status) *status = r.httpStatus;
    return parse(r.body);
}

static QJsonObject toolData(const QJsonObject &rpc)
{
    const QString text = rpc.value(QStringLiteral("result")).toObject().value(QStringLiteral("content")).toArray()
                             .at(0).toObject().value(QStringLiteral("text")).toString();
    return QJsonDocument::fromJson(text.toUtf8()).object();
}

static bool toolIsError(const QJsonObject &rpc)
{
    return rpc.value(QStringLiteral("result")).toObject().value(QStringLiteral("isError")).toBool();
}

static void testProtocol()
{
    std::printf("protocol\n");
    int calls = 0;
    ToolRegistry reg = makeRegistry(&calls);
    Protocol p(&reg);
    p.setServerVersion(QStringLiteral("9.9"));
    p.setInstructions([] { return QStringLiteral("rules"); });
    bool controlAllowed = true;
    p.setGate([&controlAllowed](const Tool &t) -> std::optional<ToolResult> {
        if (t.kind == ToolKind::Control && !controlAllowed)
            return ToolResult::error(QStringLiteral("not_allowed"), QStringLiteral("control is off"));
        return std::nullopt;
    });
    QStringList logged;
    p.setCallLog([&logged](const QString &, const QString &tool, const QJsonObject &, const ToolResult &r, qint64) {
        logged << tool + (r.isError ? QStringLiteral(":err") : QStringLiteral(":ok"));
    });
    ClientInfo ci;

    {
        const Protocol::Reply r = p.handle(
            R"({"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18",)"
            R"("capabilities":{},"clientInfo":{"name":"claude-code","version":"2.1"}}})",
            &ci);
        const QJsonObject res = parse(r.body).value(QStringLiteral("result")).toObject();
        check("initialize answers 200", r.httpStatus == 200);
        check("initialize agrees the version asked",
              res.value(QStringLiteral("protocolVersion")).toString() == QLatin1String("2025-06-18"));
        check("initialize names the server",
              res.value(QStringLiteral("serverInfo")).toObject().value(QStringLiteral("name")).toString() == QLatin1String("lyra")
                  && res.value(QStringLiteral("serverInfo")).toObject().value(QStringLiteral("version")).toString() == QLatin1String("9.9"));
        check("initialize offers tools", res.value(QStringLiteral("capabilities")).toObject().contains(QStringLiteral("tools")));
        check("initialize gives the instructions", res.value(QStringLiteral("instructions")).toString() == QLatin1String("rules"));
        check("the client is remembered", ci.name == QLatin1String("claude-code") && ci.version == QLatin1String("2.1"));
    }
    {
        ClientInfo c2;
        const Protocol::Reply r = p.handle(
            R"({"jsonrpc":"2.0","id":"a","method":"initialize","params":{"protocolVersion":"1999-01-01"}})", &c2);
        const QJsonObject o = parse(r.body);
        check("an unknown version gets our newest",
              o.value(QStringLiteral("result")).toObject().value(QStringLiteral("protocolVersion")).toString()
                  == Protocol::supportedVersions().first());
        check("a string id comes back", o.value(QStringLiteral("id")).toString() == QLatin1String("a"));
    }
    {
        const Protocol::Reply r = p.handle(R"({"jsonrpc":"2.0","method":"notifications/initialized"})", &ci);
        check("a notification -> 202, no body", r.httpStatus == 202 && r.body.isEmpty() && ci.initialized);
    }
    {
        const Protocol::Reply r = p.handle(R"({"jsonrpc":"2.0","id":3,"result":{}})", &ci);
        check("a response from the client -> 202", r.httpStatus == 202 && r.body.isEmpty());
    }
    {
        const Protocol::Reply r = p.handle(R"({"jsonrpc":"2.0","id":2,"method":"ping"})", &ci);
        check("ping -> {}", parse(r.body).value(QStringLiteral("result")).toObject().isEmpty()
                                && parse(r.body).value(QStringLiteral("id")).toInt() == 2);
    }
    {
        const Protocol::Reply r = p.handle(R"({"jsonrpc":"2.0","id":4,"method":"tools/list"})", &ci);
        const QJsonArray tools = parse(r.body).value(QStringLiteral("result")).toObject().value(QStringLiteral("tools")).toArray();
        check("tools/list lists every tool", tools.size() == 3);
        const QJsonObject echo = tools.at(0).toObject();
        check("a tool has name, description and an object schema",
              echo.value(QStringLiteral("name")).toString() == QLatin1String("echo")
                  && echo.value(QStringLiteral("inputSchema")).toObject().value(QStringLiteral("type")).toString() == QLatin1String("object"));
        check("a read tool is readOnly",
              echo.value(QStringLiteral("annotations")).toObject().value(QStringLiteral("readOnlyHint")).toBool());
        const QJsonObject mox = tools.at(2).toObject().value(QStringLiteral("annotations")).toObject();
        check("a transmit tool is destructive and open-world",
              mox.value(QStringLiteral("destructiveHint")).toBool() && mox.value(QStringLiteral("openWorldHint")).toBool()
                  && !mox.value(QStringLiteral("readOnlyHint")).toBool(true));
        check("a tool with no schema lists an empty object",
              tools.at(2).toObject().value(QStringLiteral("inputSchema")).toObject().value(QStringLiteral("type")).toString()
                  == QLatin1String("object"));
    }
    {
        const QJsonObject rpc = call(p, QStringLiteral("echo"), QJsonObject{{QStringLiteral("hz"), 14074000.0}, {QStringLiteral("on"), true}}, &ci);
        check("tools/call runs the tool", calls == 1 && !toolIsError(rpc)
                                              && toolData(rpc).value(QStringLiteral("hz")).toDouble() == 14074000.0);
        check("the call is logged", logged.value(0) == QLatin1String("echo:ok"));
    }
    {
        const QJsonObject rpc = call(p, QStringLiteral("echo"), QJsonObject{{QStringLiteral("hz"), QStringLiteral("7074000")},
                                                                             {QStringLiteral("on"), QStringLiteral("true")},
                                                                             {QStringLiteral("mode"), QStringLiteral("usb")}}, &ci);
        const QJsonObject d = toolData(rpc);
        check("numbers and booleans sent as strings are taken",
              !toolIsError(rpc) && d.value(QStringLiteral("hz")).toDouble() == 7074000.0 && d.value(QStringLiteral("on")).toBool());
        check("an enum in any case is stored as the schema spells it",
              d.value(QStringLiteral("mode")).toString() == QLatin1String("USB"));
    }
    {
        const int before = calls;
        const QJsonObject rpc = call(p, QStringLiteral("echo"), QJsonObject{{QStringLiteral("hz"), 7e9}}, &ci);
        check("out of range -> isError, handler not run", toolIsError(rpc) && calls == before);
        check("... saying which and why", toolData(rpc).value(QStringLiteral("message")).toString().startsWith(QLatin1String("hz: must be at most")));
        check("... invalid_arguments", toolData(rpc).value(QStringLiteral("error")).toString() == QLatin1String("invalid_arguments"));
    }
    {
        const QJsonObject rpc = call(p, QStringLiteral("echo"), QJsonObject{{QStringLiteral("n"), 2.5}}, &ci);
        check("a fraction for an integer refused", toolIsError(rpc));
        const QJsonObject r2 = call(p, QStringLiteral("echo"), QJsonObject{{QStringLiteral("bogus"), 1}}, &ci);
        check("an unknown argument refused, naming the known ones",
              toolIsError(r2) && toolData(r2).value(QStringLiteral("message")).toString().contains(QLatin1String("hz")));
        const QJsonObject r3 = call(p, QStringLiteral("echo"), QJsonObject{{QStringLiteral("mode"), QStringLiteral("FM")}}, &ci);
        check("a value outside the enum refused", toolIsError(r3));
        const QJsonObject r4 = call(p, QStringLiteral("echo"), QJsonObject{{QStringLiteral("text"), QStringLiteral("toolong")}}, &ci);
        check("a string over maxLength refused", toolIsError(r4));
        const QJsonObject r5 = call(p, QStringLiteral("echo"), QJsonObject{{QStringLiteral("gains"), QJsonArray{1, 2, 3, 4}}}, &ci);
        check("an array over maxItems refused", toolIsError(r5));
        const QJsonObject r6 = call(p, QStringLiteral("echo"), QJsonObject{{QStringLiteral("gains"), QJsonArray{1, 30}}}, &ci);
        check("an array item out of range refused", toolIsError(r6)
                                                        && toolData(r6).value(QStringLiteral("message")).toString().startsWith(QLatin1String("gains[1]")));
        const QJsonObject r7 = call(p, QStringLiteral("set_thing"), QJsonObject{}, &ci);
        check("a required argument missing refused", toolIsError(r7)
                                                         && toolData(r7).value(QStringLiteral("message")).toString() == QLatin1String("value: required"));
    }
    {
        const QJsonObject rpc = call(p, QStringLiteral("set_thing"), QJsonObject{{QStringLiteral("value"), 3}}, &ci);
        check("a handler's refusal -> isError with its code",
              toolIsError(rpc) && toolData(rpc).value(QStringLiteral("error")).toString() == QLatin1String("nope"));
        controlAllowed = false;
        const QJsonObject r2 = call(p, QStringLiteral("set_thing"), QJsonObject{{QStringLiteral("value"), 3}}, &ci);
        check("the gate refuses a control tool",
              toolIsError(r2) && toolData(r2).value(QStringLiteral("error")).toString() == QLatin1String("not_allowed"));
        const QJsonObject r3 = call(p, QStringLiteral("echo"), QJsonObject{}, &ci);
        check("... but not a read tool", !toolIsError(r3));
        controlAllowed = true;
    }
    {
        const QJsonObject rpc = call(p, QStringLiteral("nosuch"), QJsonObject{}, &ci);
        check("an unknown tool -> -32602",
              rpc.value(QStringLiteral("error")).toObject().value(QStringLiteral("code")).toInt() == Protocol::kInvalidParams);
    }
    {
        const Protocol::Reply r = p.handle(R"({"jsonrpc":"2.0","id":5,"method":"resources/list"})", &ci);
        check("an unknown method -> -32601",
              parse(r.body).value(QStringLiteral("error")).toObject().value(QStringLiteral("code")).toInt() == Protocol::kMethodNotFound);
    }
    {
        const Protocol::Reply r = p.handle("{not json", &ci);
        check("bad JSON -> 400 and -32700", r.httpStatus == 400
                                                && parse(r.body).value(QStringLiteral("error")).toObject().value(QStringLiteral("code")).toInt() == Protocol::kParseError);
    }
    {
        const Protocol::Reply r = p.handle(R"({"id":1,"method":"ping"})", &ci);
        check("no jsonrpc -> -32600",
              parse(r.body).value(QStringLiteral("error")).toObject().value(QStringLiteral("code")).toInt() == Protocol::kInvalidRequest);
    }
    {
        const Protocol::Reply r = p.handle(R"([{"jsonrpc":"2.0","id":1,"method":"ping"},)"
                                           R"({"jsonrpc":"2.0","method":"notifications/initialized"},)"
                                           R"({"jsonrpc":"2.0","id":2,"method":"ping"}])", &ci);
        const QJsonArray a = QJsonDocument::fromJson(r.body).array();
        check("a batch answers each request, not the notification", a.size() == 2);
        const Protocol::Reply r2 = p.handle(R"([{"jsonrpc":"2.0","method":"notifications/initialized"}])", &ci);
        check("a batch of notifications -> 202", r2.httpStatus == 202 && r2.body.isEmpty());
        const Protocol::Reply r3 = p.handle("[]", &ci);
        check("an empty batch -> 400", r3.httpStatus == 400);
        QByteArray many = "[";
        for (int i = 0; i <= Protocol::kMaxBatch; ++i)
            many += QByteArray(i ? "," : "") + R"({"jsonrpc":"2.0","id":)" + QByteArray::number(i)
                    + R"(,"method":"ping"})";
        many += "]";
        const Protocol::Reply r4 = p.handle(many, &ci);
        check("a batch over 16 -> 400 -32600",
              r4.httpStatus == 400
                  && parse(r4.body).value(QStringLiteral("error")).toObject().value(QStringLiteral("code")).toInt()
                         == Protocol::kInvalidRequest);
    }
    {
        // 1.5 MB answers: the batch stops running once they pass 4 MB.
        ToolRegistry bigReg;
        int bigCalls = 0;
        Tool big;
        big.name = QStringLiteral("big");
        big.kind = ToolKind::Read;
        big.handler = [&bigCalls](const QJsonObject &) {
            ++bigCalls;
            return ToolResult::ok(QJsonObject{{QStringLiteral("blob"), QString(1536 * 1024, QLatin1Char('x'))}});
        };
        bigReg.add(big);
        Protocol bp(&bigReg);
        QByteArray b = "[";
        for (int i = 1; i <= 5; ++i)
            b += QByteArray(i > 1 ? "," : "") + R"({"jsonrpc":"2.0","id":)" + QByteArray::number(i)
                 + R"(,"method":"tools/call","params":{"name":"big","arguments":{}}})";
        b += "]";
        ClientInfo bc;
        const QJsonArray a = QJsonDocument::fromJson(bp.handle(b, &bc).body).array();
        const QJsonObject fourth = a.at(3).toObject();
        check("a batch stops running past 4 MB of answers, and says so for the rest",
              bigCalls == 3 && a.size() == 5 && fourth.value(QStringLiteral("id")).toInt() == 4
                  && fourth.value(QStringLiteral("error")).toObject().value(QStringLiteral("code")).toInt()
                         == Protocol::kInvalidRequest,
              QStringLiteral("%1 calls, %2 answers").arg(bigCalls).arg(a.size()));
    }
    {
        ClientInfo dirty;
        p.handle(R"({"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18",)"
                 R"("capabilities":{},"clientInfo":{"name":"evil\n[mcp-tx] key-down)" "\\u202e"
                 R"(","version":"1\r\n2"}}})",
                 &dirty);
        check("a client's name and version are kept printable",
              dirty.name == QLatin1String("evil [mcp-tx] key-down") && dirty.version == QLatin1String("1 2"),
              dirty.name + QStringLiteral(" / ") + dirty.version);
    }
    check("MCP-Protocol-Version header", Protocol::acceptsProtocolHeader("2025-06-18")
                                             && Protocol::acceptsProtocolHeader(QByteArray())
                                             && !Protocol::acceptsProtocolHeader("2099-01-01"));
}

int main()
{
    testParser();
    testAdmit();
    testProtocol();
    std::printf(g_failures ? "mcp_core: %d FAILED\n" : "mcp_core: all passed\n", g_failures);
    return g_failures ? 1 : 0;
}
