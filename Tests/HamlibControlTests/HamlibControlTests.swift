import XCTest
@testable import HamlibControl

final class HamlibControlTests: XCTestCase {

    let sampleList = """
     Rig #  Mfg                    Model                   Version         Status      Macro
         1  Hamlib                 Dummy                   20221128.0      Stable      RIG_MODEL_DUMMY
         2  Hamlib                 NET rigctl              20230328.0      Stable      RIG_MODEL_NETRIGCTL
         5  TRXManager             TRXManager 5.7.630+     20210613.0      Stable      RIG_MODEL_TRXMANAGER_RIG
      1035  Yaesu                  FT-991                  20230328.15     Stable      RIG_MODEL_FT991
      3081  Icom                   IC-9700                 20230109.11     Stable      RIG_MODEL_IC9700
     25016  Rohde&Schwarz          XK852                   20210720.0      Alpha       RIG_MODEL_XK852
    """

    func testParseModelList() {
        let models = RigctldProcess.parseModelList(sampleList)
        XCTAssertEqual(models.count, 6)
        XCTAssertEqual(models[0], RigModelInfo(id: 1, manufacturer: "Hamlib", model: "Dummy", version: "20221128.0", status: "Stable"))
        XCTAssertEqual(models[2].model, "TRXManager 5.7.630+")
        XCTAssertEqual(models[4].displayName, "Icom IC-9700")
        XCTAssertEqual(models[5].status, "Alpha")
    }

    func testParseOldStyleList() {
        let old = """
         Rig #  Mfg                    Model                   Version         Status
           122  Yaesu                  FT-817                  0.5.1           Beta
        """
        let models = RigctldProcess.parseModelList(old)
        XCTAssertEqual(models.first?.id, 122)
        XCTAssertEqual(models.first?.model, "FT-817")
    }

    func testSplitArguments() {
        XCTAssertEqual(RigctldProcess.splitArguments(#"-v --set-conf="a=1,b=2" 'x y'"#), ["-v", "--set-conf=a=1,b=2", "x y"])
        XCTAssertEqual(RigctldProcess.splitArguments("   "), [])
    }

    func testLaunchArguments() {
        var c = RigctldLaunchConfiguration()
        c.model = 3081
        c.serialPort = "/dev/cu.usbserial-1"
        c.baudRate = 115200
        c.civAddress = "A2"
        c.pttType = .rts
        c.tcpPort = 4533
        c.extraArguments = "-v"
        let a = c.arguments()
        XCTAssertEqual(Array(a.prefix(6)), ["-m", "3081", "-r", "/dev/cu.usbserial-1", "-s", "115200"])
        XCTAssertTrue(a.contains("-c") && a.contains("0xA2"))
        XCTAssertEqual(a[a.firstIndex(of: "-P")! + 1], "RTS")
        XCTAssertEqual(a[a.firstIndex(of: "-p")! + 1], "/dev/cu.usbserial-1")
        XCTAssertEqual(a[a.firstIndex(of: "-t")! + 1], "4533")
        XCTAssertEqual(a.last, "-v")

        var net = RigctldLaunchConfiguration()
        net.model = 2
        net.serialPort = "192.168.1.5:4532"
        XCTAssertFalse(net.arguments().contains("-s"))
    }

    func testSMeterText() {
        XCTAssertEqual(RigStatus(strength: 0).sMeterText, "S9")
        XCTAssertEqual(RigStatus(strength: 12).sMeterText, "S9+12")
        XCTAssertEqual(RigStatus(strength: -24).sMeterText, "S5")
        XCTAssertEqual(RigStatus(strength: -80).sMeterText, "S0")
    }

    func testConnectFailureIsReported() {
        let c = RigctldClient()
        XCTAssertThrowsError(try c.connect(host: "127.0.0.1", port: 1, timeout: 0.5))
        XCTAssertFalse(c.isConnected)
        XCTAssertThrowsError(try c.getFrequency()) { XCTAssertEqual($0 as? RigctlError, .notConnected) }
    }

    // MARK: Integration with a real rigctld (Dummy rig), skipped when Hamlib is absent.

    private func launchDummy(extra: String = "", port: UInt16) throws -> RigctldProcess {
        guard RigctldProcess.locateExecutable() != nil else {
            throw XCTSkip("rigctld not installed")
        }
        var cfg = RigctldLaunchConfiguration()
        cfg.model = 1
        cfg.pttType = .rig
        cfg.tcpPort = port
        cfg.extraArguments = extra
        let p = RigctldProcess()
        try p.start(cfg)
        XCTAssertTrue(p.waitUntilListening(host: "127.0.0.1", port: port), "rigctld did not start: \(p.recentOutput)")
        return p
    }

    func testDummyRigRoundTrip() throws {
        let proc = try launchDummy(port: 45321)
        defer { proc.stop() }
        let c = RigctldClient()
        try c.connect(host: "127.0.0.1", port: 45321)
        XCTAssertFalse(c.vfoMode)
        try c.setFrequency(14_230_000)
        XCTAssertEqual(try c.getFrequency(), 14_230_000)
        try c.setMode("USB", passband: 0)
        XCTAssertEqual(try c.getMode().mode, "USB")
        try c.setPTT(true)
        XCTAssertEqual(try c.getPTT(), true)
        try c.setPTT(false)
        XCTAssertEqual(try c.getPTT(), false)
        let s = try c.status()
        XCTAssertEqual(s.frequency, 14_230_000)
        XCTAssertNotNil(s.strength)
        c.disconnect()
    }

    func testDummyRigVFOMode() throws {
        let proc = try launchDummy(extra: "--vfo", port: 45322)
        defer { proc.stop() }
        let c = RigctldClient()
        try c.connect(host: "127.0.0.1", port: 45322)
        XCTAssertTrue(c.vfoMode)
        try c.setFrequency(7_171_000)
        XCTAssertEqual(try c.getFrequency(), 7_171_000)
    }

    func testListModelsFromRealRigctld() throws {
        guard let exe = RigctldProcess.locateExecutable() else { throw XCTSkip("rigctld not installed") }
        let models = try RigctldProcess.listModels(executable: exe)
        XCTAssertGreaterThan(models.count, 100)
        XCTAssertTrue(models.contains { $0.id == 1 && $0.model == "Dummy" })
    }
}
