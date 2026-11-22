import Foundation
import Testing
@testable import Automation

struct ModelTests {
    /// The example from `server/API.md`.
    @Test func decodesState() throws {
        let json = """
        {
          "type": "state", "master_online": true, "led": false,
          "nodes": [
            {"id": "E26D", "name": "Living room curtain", "reachable": true, "rssi": -40, "snr": 9.5, "relays": [false,false,false,false],
             "fan": null, "fan_homing": false,
             "curtain": {"position": 100, "moving": false, "learning": false, "learned": true, "open": true, "closed": false, "fault": false},
             "dimmer": null},
            {"id": "E29E", "name": null, "reachable": false, "rssi": null, "snr": null, "relays": [false,false,false,false],
             "fan": 40, "fan_homing": false, "curtain": null, "dimmer": {"level": 70, "mains": true, "fading": false}},
            {"id": "77CA", "reachable": true, "rssi": -60, "snr": 7.25, "relays": [true,false,true,false],
             "fan": null, "fan_homing": false, "curtain": null, "dimmer": null}
          ]
        }
        """
        let state = try JSONDecoder.api.decode(HomeState.self, from: Data(json.utf8))
        #expect(state.masterOnline)
        #expect(state.led == false)
        #expect(state.nodes.map(\.kind) == [.curtain, .dimmer, .relay])
        #expect(state.nodes[0].curtain?.position == 100)
        #expect(state.nodes[1].fan == 40)
        #expect(state.nodes[1].dimmer?.level == 70)
        #expect(state.nodes[2].relays == [true, false, true, false])
        // A name replaces the ID; without one (null, or an older server without the field) the kind and ID show.
        #expect(state.nodes.map(\.title) == ["Living room curtain", "Dimmer E29E", "Relays 77CA"])
    }

    @Test func unknownCurtainPositionIsNil() throws {
        let json = #"{"position": null, "moving": false, "learned": true}"#
        let curtain = try JSONDecoder.api.decode(Curtain.self, from: Data(json.utf8))
        #expect(curtain.position == nil)
    }

    @Test func encodesCommandsLikeTheAPI() throws {
        let encoder = JSONEncoder.api
        encoder.outputFormatting = .sortedKeys
        func json(_ command: Command) throws -> String {
            String(decoding: try encoder.encode(command), as: UTF8.self)
        }
        #expect(try json(.relay("E26D", 2, .toggle)) == #"{"action":"relay","node":"E26D","relay":2,"state":"toggle"}"#)
        #expect(try json(.curtain("E26D", goTo: 50)) == #"{"action":"curtain","level":50,"node":"E26D","state":"goto"}"#)
        #expect(try json(.fan("E26D", level: 0)) == #"{"action":"fan","level":0,"node":"E26D"}"#)
        #expect(try json(.dimmer("E29E", level: 30)) == #"{"action":"dim","level":30,"node":"E29E","state":"set"}"#)
        #expect(try json(.scan) == #"{"action":"scan"}"#)
    }

    /// Same rules as `api::required_role` on the server.
    @Test func adminOnlyCommands() {
        #expect(Command.scan.needsAdmin)
        #expect(Command.led(true).needsAdmin)
        #expect(Command.curtain("E26D", .learn).needsAdmin)
        #expect(Command.fanHome("E26D").needsAdmin)
        #expect(!Command.curtain("E26D", .open).needsAdmin)
        #expect(!Command.fan("E26D", level: 50).needsAdmin)
        #expect(!Command.relay("E26D", 0, .off).needsAdmin)
        #expect(!Command.dimmer("E29E", .next).needsAdmin)
        #expect(!Command.status("all").needsAdmin)
    }

    @Test func appliesARelayResult() throws {
        let json = #"{"ok": true, "node": "77CA", "relays": [false,true,false,false], "fan": {"level": 25, "homing": true}, "rssi": -50, "snr": 8}"#
        let result = try JSONDecoder.api.decode(CommandResult.self, from: Data(json.utf8))
        var state = HomeState(masterOnline: true, nodes: [
            Node(id: "77CA", reachable: false, relays: [true, false, false, false], fanHoming: false),
        ])
        state.apply(result)
        #expect(state.nodes[0].relays == [false, true, false, false])
        #expect(state.nodes[0].fan == 25)
        #expect(state.nodes[0].fanHoming)
        #expect(state.nodes[0].reachable)
        #expect(state.nodes[0].rssi == -50)
    }

    @Test func ignoresAFailedResult() throws {
        let json = #"{"ok": false, "node": "77CA", "error": "did not answer"}"#
        let result = try JSONDecoder.api.decode(CommandResult.self, from: Data(json.utf8))
        let before = HomeState(masterOnline: true, nodes: [
            Node(id: "77CA", reachable: true, relays: [true, false, false, false], fanHoming: false),
        ])
        var after = before
        after.apply(result)
        #expect(after == before)
    }

    @Test func errorMessageFromAFailedCommand() {
        let body = Data(#"{"id": 3, "result": {"ok": false, "node": "E26D", "error": "did not answer"}}"#.utf8)
        #expect(APIError.from(status: 502, data: body) == .server(status: 502, message: "Node E26D: did not answer."))
        #expect(APIError.from(status: 503, data: Data(#"{"error": "offline"}"#.utf8)) == .server(status: 503, message: "offline"))
        #expect(APIError.from(status: 504, data: Data()).errorDescription == "No answer from the master in time.")
    }

    @Test func nonce() {
        let nonce = Nonce()
        #expect(nonce.raw.count == 43)
        #expect(!nonce.raw.contains { "+/=".contains($0) })
        #expect(Nonce().raw != nonce.raw)
        #expect(Nonce(raw: "abc").sha256 == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }
}
