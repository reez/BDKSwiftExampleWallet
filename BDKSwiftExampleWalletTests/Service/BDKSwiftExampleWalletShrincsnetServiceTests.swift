//
//  BDKSwiftExampleWalletShrincsnetServiceTests.swift
//  BDKSwiftExampleWalletTests
//
//  Created by Matthew Ramsden on 12/10/26.
//

import XCTest

@testable import BDKSwiftExampleWallet

final class BDKSwiftExampleWalletShrincsnetServiceTests: XCTestCase {

    func testOnlyTheNodesOwnRefusalCountsAsOne() {
        let txid = String(repeating: "ab", count: 32)
        let refused = #"{"error":"sendrawtransaction RPC error: {\"code\":-26}"}"#
        let scriptError = "mandatory-script-verify-flag-failed (Invalid P-521 Schnorr signature)"
        let rows: [(status: Int, body: String, expected: ShrincsnetBroadcast?)] = [
            (200, txid, .accepted(txid: txid)),
            (200, String(repeating: "cd", count: 32), nil),
            (200, "", nil),
            (400, refused, .refused(reason: refused)),
            (400, scriptError, .refused(reason: scriptError)),
            (502, refused, nil),
            (400, #"{"error":"{\"code\":-26}"}"#, nil),
            (400, #"{"error":"sendrawtransaction RPC error: {\"code\":-25}"}"#, nil),
            (400, #"{"error":"sendrawtransaction RPC error: {\"code\":-260}"}"#, nil),
            (400, "<html>Bad request</html>", nil),
            (400, txid, nil),
        ]

        for row in rows {
            XCTAssertEqual(
                ShrincsnetBroadcast.reading(status: row.status, body: row.body, txid: txid),
                row.expected,
                "\(row.status): \(row.body)"
            )
        }
    }

}
