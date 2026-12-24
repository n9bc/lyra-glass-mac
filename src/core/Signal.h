// Lyra — lyra::core::Signal: a Qt-free signal for the engine's behavioural
// wiring (ticket 04, qt-free-engine).  It has the semantics of a Qt direct
// connection, so wiring can move off QObject::connect without changing order:
//
//  - fire() calls the connected slots right away, in connect order, with the
//    fired arguments.
//  - A slot disconnected during an emission is not called later in it; a
//    slot connected during an emission runs from the next one on.
//  - fire() may recurse; a slot may destroy the signal's owner, and the rest
//    of that emission is then skipped.
//  - Same thread only: connect, disconnect and fire on one thread.  Calls
//    onto another thread are a separate seam (tickets 05/06).
//
// connect() returns a Connection, a weak handle: disconnect() it, or hold it
// in a ScopedConnection (a member of the receiving object) that disconnects
// when destroyed.  There is no receiver base class.
//
// The method is fire(), not emit(): Qt defines `emit` as a macro in every
// file that includes a Qt header.
#pragma once

#include <cstddef>
#include <functional>
#include <memory>
#include <type_traits>
#include <utility>
#include <vector>

namespace lyra::core {

namespace detail {

struct SignalStateBase {
    int firing = 0;   // nesting depth of fire()
    virtual ~SignalStateBase() = default;
    virtual void purge() = 0;   // drop dead slots (only when not firing)
};

struct SlotLink {
    bool alive = true;
    std::weak_ptr<SignalStateBase> owner;
    virtual ~SlotLink() = default;
};

} // namespace detail

class Connection {
public:
    Connection() = default;

    void disconnect()
    {
        if (auto link = link_.lock()) {
            if (link->alive) {
                link->alive = false;
                if (auto owner = link->owner.lock(); owner && owner->firing == 0)
                    owner->purge();
            }
        }
        link_.reset();
    }

    bool connected() const
    {
        const auto link = link_.lock();
        return link && link->alive && !link->owner.expired();
    }

private:
    template <class...> friend class Signal;
    explicit Connection(std::weak_ptr<detail::SlotLink> link) : link_(std::move(link)) {}
    std::weak_ptr<detail::SlotLink> link_;
};

// Disconnects when destroyed or assigned over.  Move-only.
class ScopedConnection {
public:
    ScopedConnection() = default;
    ScopedConnection(Connection c) : c_(std::move(c)) {}
    ScopedConnection(ScopedConnection &&o) noexcept : c_(std::exchange(o.c_, Connection())) {}
    ScopedConnection &operator=(ScopedConnection &&o) noexcept
    {
        if (this != &o) {
            c_.disconnect();
            c_ = std::exchange(o.c_, Connection());
        }
        return *this;
    }
    ScopedConnection(const ScopedConnection &) = delete;
    ScopedConnection &operator=(const ScopedConnection &) = delete;
    ~ScopedConnection() { c_.disconnect(); }

    bool connected() const { return c_.connected(); }
    void disconnect() { c_.disconnect(); }
    // Stop owning it: the connection stays up.
    Connection release() { return std::exchange(c_, Connection()); }

private:
    Connection c_;
};

template <class... Args>
class Signal {
public:
    using Slot = std::function<void(Args...)>;

    Signal() = default;
    Signal(const Signal &) = delete;
    Signal &operator=(const Signal &) = delete;

    ~Signal()
    {
        // Skip the rest of an emission in progress, and report every
        // connection as gone (the state may outlive us inside fire()).
        for (auto &e : state_->entries)
            e->alive = false;
    }

    template <class F>
    Connection connect(F &&fn)
    {
        auto e = std::make_shared<Entry>();
        e->fn = Slot(std::forward<F>(fn));
        e->owner = state_;
        if (state_->firing == 0)
            state_->purge();
        state_->entries.push_back(e);
        return Connection(std::weak_ptr<detail::SlotLink>(e));
    }

    void fire(Args... args)
    {
        // Hold the state: a slot may destroy this Signal.
        const std::shared_ptr<State> st = state_;
        ++st->firing;
        const std::size_t n = st->entries.size();   // later connects wait
        for (std::size_t i = 0; i < n; ++i) {
            const std::shared_ptr<Entry> e = st->entries[i];
            if (e->alive)
                e->fn(args...);
        }
        if (--st->firing == 0)
            st->purge();
    }

private:
    struct Entry : detail::SlotLink {
        Slot fn;
    };
    struct State : detail::SignalStateBase {
        std::vector<std::shared_ptr<Entry>> entries;
        void purge() override
        {
            std::vector<std::shared_ptr<Entry>> keep;
            keep.reserve(entries.size());
            for (auto &e : entries) {
                if (e->alive)
                    keep.push_back(std::move(e));
                else
                    e->fn = nullptr;   // let go of the captures now
            }
            entries.swap(keep);
        }
    };

    std::shared_ptr<State> state_ = std::make_shared<State>();
};

} // namespace lyra::core
