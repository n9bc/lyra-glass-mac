// Lyra — HTTP client on NSURLSession.  See HttpClient.h.  Built with ARC.

#include "net/HttpClient.h"

#import <Foundation/Foundation.h>

#include <atomic>

namespace lyra::net {

namespace {

NSURLSession *session()
{
    // One process-wide session.  Completion handlers run on its own serial
    // queue, never the main thread, so sendBlocking() can wait on the main
    // thread without deadlocking.
    static NSURLSession *s = [] {
        NSURLSessionConfiguration *c = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        c.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
        c.HTTPCookieStorage = nil;
        c.URLCache = nil;
        NSOperationQueue *q = [[NSOperationQueue alloc] init];
        q.maxConcurrentOperationCount = 1;
        q.name = @"lyra.net.http";
        return [NSURLSession sessionWithConfiguration:c delegate:nil delegateQueue:q];
    }();
    return s;
}

NSString *ns(const std::string &s)
{
    return [[NSString alloc] initWithBytes:s.data() length:s.size()
                                  encoding:NSUTF8StringEncoding] ?: @"";
}

std::string str(NSString *s)
{
    const char *c = s.UTF8String;
    return c ? std::string(c) : std::string();
}

// Builds the request; nil (with `error` set) for a URL NSURL won't take.
NSURLRequest *makeRequest(const HttpRequest &r, std::string &error)
{
    NSURL *url = [NSURL URLWithString:ns(r.url)];
    if (url == nil || url.scheme == nil) {
        error = "invalid URL";
        return nil;
    }
    NSMutableURLRequest *q = [NSMutableURLRequest requestWithURL:url];
    q.HTTPMethod = ns(r.method);
    q.timeoutInterval = std::max(1, r.timeoutMs) / 1000.0;
    for (const auto &[k, v] : r.headers)
        [q setValue:ns(v) forHTTPHeaderField:ns(k)];
    if (!r.body.empty())
        q.HTTPBody = [NSData dataWithBytes:r.body.data() length:r.body.size()];
    return q;
}

HttpResponse toResponse(NSData *data, NSURLResponse *resp, NSError *err)
{
    HttpResponse out;
    if (data.length)
        out.body.assign(static_cast<const char *>(data.bytes), data.length);
    if ([resp isKindOfClass:[NSHTTPURLResponse class]])
        out.status = static_cast<int>(static_cast<NSHTTPURLResponse *>(resp).statusCode);
    if (err) {
        out.error = err.code == NSURLErrorTimedOut ? std::string("timed out")
                                                   : str(err.localizedDescription);
        if (out.error.empty()) out.error = "network error";
        out.status = 0;
    } else if (out.status >= 400) {
        out.error = "HTTP " + std::to_string(out.status);
    }
    return out;
}

HttpResponse timedOut()
{
    HttpResponse r;
    r.error = "timed out";
    return r;
}

// A request in flight.  While it waits, its callback holds a reference to
// it, so a caller may drop the handle; finish() and cancel() let go.
class Call final : public HttpCall, public std::enable_shared_from_this<Call> {
public:
    void start(NSURLRequest *req, int timeoutMs, HttpCallback done)
    {
        // The pending callback keeps this call alive until it is used up.
        std::shared_ptr<Call> self = shared_from_this();
        done_ = [self, done = std::move(done)](const HttpResponse &r) { if (done) done(r); };
        if (req == nil) return;
        std::weak_ptr<Call> weak = self;
        task_ = [session() dataTaskWithRequest:req
                             completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
            HttpResponse resp = toResponse(d, r, e);
            dispatch_async(dispatch_get_main_queue(), ^{
                if (auto c = weak.lock()) c->finish(resp);
            });
        }];
        // NSURLRequest's timeout is an idle timeout; this caps the whole
        // transfer the way QNetworkRequest::setTransferTimeout did.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                     static_cast<int64_t>(timeoutMs) * NSEC_PER_MSEC),
                       dispatch_get_main_queue(), ^{
            if (auto c = weak.lock()) {
                [c->task_ cancel];
                c->finish(timedOut());
            }
        });
        [task_ resume];
    }

    void cancel() override
    {
        [task_ cancel];
        HttpCallback drop = std::move(done_);   // may hold the last reference:
        done_ = nullptr;                        // released when `drop` goes
    }

    // Main thread.  Runs the callback once.
    void finish(const HttpResponse &resp)
    {
        if (!done_) return;
        HttpCallback cb = std::move(done_);
        done_ = nullptr;
        cb(resp);   // `this` may be gone once cb is destroyed; touch nothing after
    }

private:
    HttpCallback done_;
    NSURLSessionDataTask *task_ = nil;
};

} // namespace

std::shared_ptr<HttpCall> send(const HttpRequest &req, HttpCallback done)
{
    auto call = std::make_shared<Call>();
    std::string error;
    NSURLRequest *q = makeRequest(req, error);
    call->start(q, std::max(1, req.timeoutMs), std::move(done));
    if (q == nil) {
        HttpResponse r;
        r.error = error;
        std::weak_ptr<Call> weak = call;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (auto c = weak.lock()) c->finish(r);
        });
    }
    return call;
}

HttpResponse sendBlocking(const HttpRequest &req)
{
    std::string error;
    NSURLRequest *q = makeRequest(req, error);
    if (q == nil) {
        HttpResponse r;
        r.error = error;
        return r;
    }
    __block HttpResponse out;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    NSURLSessionDataTask *task =
        [session() dataTaskWithRequest:q
                     completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        out = toResponse(d, r, e);
        dispatch_semaphore_signal(sem);
    }];
    [task resume];
    const long waited = dispatch_semaphore_wait(
        sem, dispatch_time(DISPATCH_TIME_NOW,
                           static_cast<int64_t>(std::max(1, req.timeoutMs)) * NSEC_PER_MSEC));
    if (waited != 0) {
        [task cancel];
        // The cancelled task still signals; wait for it so `out` is not
        // written after we return.
        dispatch_semaphore_wait(sem, DISPATCH_TIME_FOREVER);
        return timedOut();
    }
    return out;
}

} // namespace lyra::net
