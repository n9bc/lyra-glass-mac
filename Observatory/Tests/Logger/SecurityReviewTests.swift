import Foundation
import Testing
@testable import Observatory

/// Frequencies from files and feeds can be anything a number parser accepts. None may crash Lyra.
struct AbsurdFrequencyTests {
    /// As text, the way a file or a feed carries them.
    static let absurd = ["1e300", "inf", "nan", "1e15", "-7"]

    @Test(arguments: [1e300, .infinity, -.infinity, .nan, 1e15, -7, 0])
    func bandIsUnknownNotACrash(_ value: Double) {
        #expect(BandHelper.band(khz: value) == BandHelper.unknown)
        #expect(BandHelper.band(mhz: value) == BandHelper.unknown)
        #expect(SafeFrequency.khz(value) == nil && SafeFrequency.hz(khz: value) == nil)
    }

    @Test func usableFrequenciesPass() {
        #expect(SafeFrequency.khz(14074) == 14074)
        #expect(SafeFrequency.hz(khz: 14074.5) == 14_074_500)
        #expect(BandHelper.band(khz: 14074) == "20m" && BandHelper.band(mhz: 10_489.5) == "3cm")
    }

    private static func record(_ freq: String, band: String? = nil) -> String {
        "<CALL:4>K1AB<QSO_DATE:8>20260101<TIME_ON:4>1200<MODE:2>CW"
            + (band.map { "<BAND:\($0.utf8.count)>\($0)" } ?? "") + "<FREQ:\(freq.utf8.count)>\(freq)<EOR>\n"
    }

    @Test(arguments: absurd)
    func anAdifImportDropsTheFrequency(_ freq: String) async throws {
        let store = try LoggerTest.store()
        for band in [nil, "20m"] {
            let report = try await AdifImporter(store: store).run(Data(Self.record(freq, band: band).utf8), options: .init(skipDuplicates: false))
            #expect(report.imported == 1, "\(freq)")
        }
        #expect(try await store.all().allSatisfy { $0.frequency == nil })
    }

    @Test(arguments: absurd)
    func aWatchedFileGoesOnPastIt(_ freq: String) async throws {
        let folder = LoggerTest.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appending(path: "wsjtx_log.adi").path
        try Data(Self.record(freq).utf8).write(to: URL(filePath: path))
        let store = try LoggerTest.store()
        let monitor = AdifFileMonitor(importer: AdifImporter(store: store), state: nil)
        #expect(await monitor.check([path]).first?.imported == 1)
        #expect(await monitor.offset(of: path) > 0, "read once, not again at every launch")
        #expect(try await store.all().first?.frequency == nil)
    }

    @Test(arguments: absurd)
    func anRbnSpotIsRefused(_ freq: String) {
        let now = UtcTime.make(2026, 6, 1, 18, 31)
        #expect(RbnSpot.parse("DX de W3OA-#:  \(freq)  K5XYZ  CW  24 dB  22 WPM  CQ  1830Z", now: now) == nil)
        #expect(RbnSpot.parse("DX de W3OA-#:  14025.1  K5XYZ  CW  24 dB  22 WPM  CQ  1830Z", now: now)?.band == "20m")
    }

    @Test(arguments: absurd)
    func aPotaSpotHasNoFrequency(_ freq: String) throws {
        let spots = try PotaSpot.parse(Data(#"[{"spotId":1,"activator":"K1AB","frequency":"\#(freq)","reference":"US-0001"}]"#.utf8))
        #expect(spots.count == 1 && spots[0].frequencyKhz == nil && spots[0].frequencyHz == nil)
    }

    @Test(arguments: absurd)
    func aLotwRecordLeavesTheDownlinkBandOut(_ freq: String) {
        let q = LoggerTest.qso("K1AB") { $0.adifExtra["FREQ_RX"] = freq }
        let record = QslAdif.record(q, fields: QslAdif.lotw, stationCallsign: "N0CALL")
        #expect(!record.contains("BAND_RX"))
    }

    @Test(arguments: absurd)
    func aSatelliteContactHasNoFrequency(_ hz: String) throws {
        let message = try #require(SatMessage("SAT,QSO,SO-50,K5P,EM12,FM,,59,57,\(hz),\(hz),Bob"))
        guard case .qso(let sat) = message else { Issue.record("not a contact"); return }
        let q = sat.logged(at: UtcTime.make(2026, 6, 1, 12), country: nil, continent: nil)
        #expect(q.frequency == nil && q.band == "" && q.adifExtra["FREQ_RX"] == nil)
    }

    @Test(arguments: absurd)
    func aTypedFrequencyIsNotANumber(_ mhz: String) {
        #expect(LogFrequency.parseMhz(mhz) == nil)
        #expect(throws: LogFrequency.FillError.notANumber) { try LogFrequency.fill(mhz, band: "20m") }
    }

    /// A log written before this check may already hold such a value.
    @Test(arguments: [1e300, .infinity, .nan, 1e18])
    func contestFilesWriteNoFrequency(_ khz: Double) {
        let q = LoggerTest.qso("DL1ABC", mode: "CW") { $0.frequency = khz }
        let definition = ContestSeeds.all.first { $0.id == "cq-ww-cw" }!
        let info = ContestN1mm.contactInfo(definition, q, myCall: "N9BC", operatorCall: nil, prefix: "DL")
        #expect(info.contains("<rxfreq>0</rxfreq>"))
        let log = ContestCabrillo.log(definition, session: ContestSession(), contacts: [q], callsign: "N9BC")
        #expect(log.contains("QSO: 14030 "))
    }
}

/// The satellite controller's datagrams can be forged on the LAN, as any UDP contact can.
struct SatelliteContactTrustTests {
    @Test func aContactArrivesUnconfirmedAndIsNotUploaded() async throws {
        let store = try LoggerTest.store()
        let uploads = LogBookTests.FakeUploads()
        let book = LogBook(store: store, uploads: uploads)
        let sat = SatController(http: FakeHttpTransport(status: 404, ""),
                                logbook: .unconfirmed(into: book, entity: { _ in nil }, place: { _ in (nil, nil) }, position: { nil }))
        await sat.takeAdif("<CALL:5>VP8XY<QSO_DATE:8>20260601<TIME_ON:4>1200<BAND:3>2m<MODE:2>FM<SAT_NAME:5>SO-50"
                           + "<QSL_RCVD:1>Y<LOTW_QSL_RCVD:1>Y<LOTW_QSLRDATE:8>20260602<EQSL_QSL_RCVD:1>Y<QRZCOM_QSO_UPLOAD_STATUS:1>Y<EOR>")
        await sat.take("SAT,QSO,SO-50,K5P,EM12,FM,,59,57,145850000,436795000,Bob")
        let log = try await store.all()
        #expect(Set(log.map(\.callsign)) == ["VP8XY", "K5P"])
        for q in log {
            #expect(q.qsl == nil && !ConfirmationPolicy.any(q) && q.lotwSyncStatus == .notSynced && q.qrzSyncStatus == .notSynced)
            #expect(q.qslSync == nil && !q.adifExtra.contains { $0.name.uppercased().contains("QSL") })
        }
        #expect(uploads.started.withLock { $0.isEmpty })
    }
}

/// A UDP port is open to whatever arrives at it.
struct UdpListenerLimitTests {
    /// Sends one datagram from a socket of its own, so from a port of its own.
    private static func sendFromNewPort(_ data: [UInt8], to port: Int, host: String = "127.0.0.1") {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        defer { close(fd) }
        var to = sockaddr_in()
        to.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        to.sin_family = sa_family_t(AF_INET)
        to.sin_port = in_port_t(port).bigEndian
        inet_pton(AF_INET, host, &to.sin_addr)
        _ = withUnsafePointer(to: &to) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(fd, data, data.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
    }

    @Test func manySendersDoNotGrowWithoutLimit() async throws {
        let listener = try await UdpListener.start(port: 0, localOnly: true)
        defer { listener.stop() }
        let heard = Locked(0)
        let reading = Task { for await _ in listener.datagrams { heard.withLock { $0 += 1 } } }
        defer { reading.cancel() }
        for n in 1...5_000 {
            Self.sendFromNewPort([1], to: listener.port)
            #expect(listener.peerCount <= UdpListener.maxPeers)
            // Paced, so the loopback buffer does not simply drop them.
            if n % 10 == 0 { try await Task.sleep(for: .milliseconds(2)) }
        }
        // Quiet for a moment once they start: everything that will arrive has.
        _ = try await LoggerTest.eventually(within: 10) { heard.withLock { $0 } > 0 }
        var last = -1
        while heard.withLock({ $0 }) != last {
            last = heard.withLock { $0 }
            try await Task.sleep(for: .milliseconds(500))
        }
        #expect(last > UdpListener.maxPeers, "enough senders arrived to test the cap: \(last)")
        #expect(listener.peerCount <= UdpListener.maxPeers)
    }

    @Test func aLocalOnlyPortIsNotReachedByThisMacsNetworkAddress() async throws {
        let listener = try await UdpListener.start(port: 0, localOnly: true)
        defer { listener.stop() }
        #expect(listener.port > 0)
        var iterator = listener.datagrams.makeAsyncIterator()
        let networkAddresses = WsjtxSocket.multicastInterfaces().filter { $0 != WsjtxPeer.loopback }.map { a -> String in
            var addr = in_addr(s_addr: a), text = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            inet_ntop(AF_INET, &addr, &text, socklen_t(text.count))
            return String(cString: text)
        }
        // Without a network interface up there is only the loopback half to check.
        for host in networkAddresses { Self.sendFromNewPort(Array("outside".utf8), to: listener.port, host: host) }
        try await Task.sleep(for: .milliseconds(100))
        Self.sendFromNewPort(Array("inside".utf8), to: listener.port)
        #expect(await iterator.next().map { String(decoding: $0.data, as: UTF8.self) } == "inside")
    }
}

struct UdpPeerTableTests {
    final class Connection {}
    let start = ContinuousClock.now

    @Test func theSameSenderAgainLetsTheOldConnectionGo() {
        var table = UdpPeerTable<String, Connection>(limit: 3, idle: .seconds(60))
        let first = Connection(), second = Connection()
        #expect(table.add(first, for: "a", at: start).isEmpty)
        #expect(table.add(second, for: "a", at: start) .map(ObjectIdentifier.init) == [ObjectIdentifier(first)])
        #expect(table.count == 1 && table.connection(for: "a") === second)
        table.remove(first, for: "a")
        #expect(table.connection(for: "a") === second, "the old one's ending does not remove the new")
    }

    @Test func itNeverHoldsMoreThanItsLimit() {
        var table = UdpPeerTable<Int, Connection>(limit: 3, idle: .seconds(60))
        let c = (0..<5).map { _ in Connection() }
        for n in 0..<3 { _ = table.add(c[n], for: n, at: start + .seconds(n)) }
        table.heard(c[0], for: 0, at: start + .seconds(10))
        // The least recently heard goes first, then anyone quiet for a minute.
        #expect(table.add(c[3], for: 3, at: start + .seconds(11)).map(ObjectIdentifier.init) == [ObjectIdentifier(c[1])])
        #expect(table.add(c[4], for: 4, at: start + .seconds(80)).count == 3)
        #expect(table.count == 1)
        #expect(table.removeAll().map(ObjectIdentifier.init) == [ObjectIdentifier(c[4])] && table.count == 0)
    }

    @Test func aStoppedListenerHoldsNoSender() async throws {
        let listener = try await UdpListener.start(port: 0, localOnly: true)
        let sender = try UdpSender(host: "127.0.0.1", port: listener.port)
        defer { sender.close() }
        try await sender.send(Data([1]))
        var iterator = listener.datagrams.makeAsyncIterator()
        _ = await iterator.next()
        #expect(listener.peerCount == 1)
        listener.stop()
        #expect(listener.peerCount == 0)
    }
}

/// A device on the network can send a line that never ends.
struct LineLimitTests {
    @Test func aDeviceLineTooLongIsDropped() async throws {
        let server = try await TcpServer.start()
        defer { server.stop() }
        async let accepted = server.connections.first { _ in true }
        let channel = try await TcpLineChannel.connect(host: "127.0.0.1", port: server.port, timeout: 2)
        defer { channel.close() }
        let device = try #require(await accepted)
        try await device.send(String(repeating: "A", count: 100_000) + "\r\nOK\r\n")
        #expect(await channel.nextLine(within: .seconds(5)) == "OK")
    }
}

/// A crafted file must not take minutes: every stated length below is wrong in a way that used to
/// send the parser over most of the file for each field.
struct AdifParserCostTests {
    static let size = 1_000_000

    static func repeated(_ piece: String) -> String {
        String(repeating: piece, count: size / piece.utf8.count)
    }

    static let crafted: [(String, String)] = [
        ("lengths past the end", repeated("<A:999999>x")),
        ("lengths into the middle", repeated("<A:400000>x ")),
        ("lengths onto one long name", repeated("<A:\(size / 2)>x").prefix(size / 2) + "<" + String(repeating: "N", count: size / 2)),
        ("lengths onto one long space", repeated("<A:\(size / 2)>x").prefix(size / 2) + String(repeating: " ", count: size / 2) + "x"),
        ("record ends inside values", repeated("<A:30><EOR><B:1>y<EOH><EOR>z ")),
        ("long digit runs", repeated("<A:" + String(repeating: "9", count: 60) + "x")),
    ]

    @Test(arguments: crafted.map(\.0))
    func aCraftedFileParsesQuickly(_ name: String) {
        let text = Self.crafted.first { $0.0 == name }!.1
        let started = Self.threadCpuSeconds()
        var records = 0
        for _ in AdifParser(text) { records += 1 }
        let spent = Self.threadCpuSeconds() - started
        // This thread's own CPU time, so other tests running alongside do not count. About a quarter of a second in
        // a debug build; before, each of these took minutes.
        #expect(spent < 2, "\(name): \(spent) s, \(records) records")
    }

    private static func threadCpuSeconds() -> Double {
        var t = timespec()
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &t)
        return Double(t.tv_sec) + Double(t.tv_nsec) / 1e9
    }
}

/// A contest's id becomes a file name in the operator's Contests folder.
struct ContestIdTests {
    static let valid = #"{"name":"Club Test","bands":["40M"],"modes":["CW"],"rcvdExchange":[{"key":"rst","type":"Rst"}]}"#

    @Test func onlyPlainIdsAreLoaded() throws {
        let folder = LoggerTest.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["club", "Bad Name", "UPPER", "dot.ted"] {
            try Data(Self.valid.utf8).write(to: folder.appending(path: name + ".json"))
        }
        let catalog = ContestCatalog(folder: folder)
        #expect(catalog.all.filter { !$0.builtin }.map(\.id) == ["club"])
        #expect(catalog.unreadable == ["Bad Name.json", "UPPER.json", "dot.ted.json"])
    }

    @Test func anIdThatLeadsOutIsRefusedBeforeAnyPathIsMade() throws {
        let folder = LoggerTest.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        var catalog = ContestCatalog(folder: folder.appending(path: "Contests"))
        #expect(throws: ContestError.self) { try catalog.delete("../x") }
        #expect(!ContestCatalog.isValidId("../../x") && !ContestCatalog.isValidId("") && ContestCatalog.isValidId("cq-ww-cw"))
        // A name in another script still gives a plain id.
        let saved = try catalog.save(ContestDefinition(name: "Été Ünïcode", bands: ["20M"], modes: ["CW"],
                                                       rcvdExchange: [ContestField(key: "serial", label: "Nr", type: .serial)]))
        #expect(ContestCatalog.isValidId(saved.id))
    }
}

/// A redirect carries the request's headers, the Authorization header and API keys among them.
struct RedirectTests {
    @Test(arguments: [
        ("https://api.example.test/v1/chat", "https://api.example.test/v2/chat", true),
        ("http://localhost:11434/api", "http://localhost:11434/v1/api", true),
        ("http://localhost:11434/api", "https://localhost:11434/api", true),
        ("https://api.example.test/v1", "http://api.example.test/v1", false),
        ("https://api.example.test/v1", "https://evil.example.test/v1", false),
        ("https://api.example.test/v1", "https://API.example.test/v1", true),
        ("https://api.example.test/v1", "https://api.example.test:8443/v1", false),
        ("https://api.example.test/v1", "ftp://api.example.test/v1", false),
    ])
    func onlyTheSameHostAndNoDowngrade(_ from: String, _ to: String, _ allowed: Bool) {
        #expect(RedirectGuard.allows(from: URL(string: from)!, to: URL(string: to)!) == allowed)
    }

    @Test func theSessionRefusesARedirectThatWouldLeakTheKey() async {
        var original = URLRequest(url: URL(string: "https://api.example.test/v1/chat")!)
        original.setValue("Bearer sk-test-000", forHTTPHeaderField: "Authorization")
        // Never started: nothing is sent.
        let task = URLSession(configuration: .ephemeral).dataTask(with: original)
        let response = HTTPURLResponse(url: original.url!, statusCode: 302, httpVersion: nil, headerFields: nil)!
        func follow(_ to: String) async -> URLRequest? {
            var next = original
            next.url = URL(string: to)
            return await RedirectGuard().urlSession(URLSession.shared, task: task, willPerformHTTPRedirection: response, newRequest: next)
        }
        #expect(await follow("http://api.example.test/v1/chat") == nil)
        #expect(await follow("https://elsewhere.example.test/v1/chat") == nil)
        #expect(await follow("https://api.example.test/v2/chat")?.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test-000")
    }
}
