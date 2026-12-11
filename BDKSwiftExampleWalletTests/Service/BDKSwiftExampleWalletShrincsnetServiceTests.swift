//
//  BDKSwiftExampleWalletShrincsnetServiceTests.swift
//  BDKSwiftExampleWalletTests
//
//  Created by Matthew Ramsden on 12/10/26.
//

import BitcoinDevKit
import ShrincsnetSigning
import XCTest

@testable import BDKSwiftExampleWallet

final class BDKSwiftExampleWalletShrincsnetServiceTests: XCTestCase {

    func testFaucetWorkKnownAnswers() throws {
        // Worked out apart from this code, with Python's hashlib.
        let zeros = (0..<6).map {
            ShrincsnetFaucetWork.leadingZeroBits(challenge: "abc", nonce: UInt64($0))
        }
        XCTAssertEqual(zeros, [1, 0, 3, 4, 2, 0])

        XCTAssertEqual(try ShrincsnetFaucetWork.nonce(challenge: "challenge", bits: 8), 20)
        XCTAssertEqual(try ShrincsnetFaucetWork.nonce(challenge: "challenge", bits: 12), 1_891)
        XCTAssertEqual(try ShrincsnetFaucetWork.nonce(challenge: "challenge", bits: 13), 7_805)
    }

    func testFaucetWorkRefusesMoreThanItCanDo() {
        XCTAssertThrowsError(try ShrincsnetFaucetWork.nonce(challenge: "challenge", bits: 33)) {
            XCTAssertEqual($0 as? ShrincsnetServiceError, .tooMuchWork(bits: 33))
        }
        XCTAssertThrowsError(try ShrincsnetFaucetWork.nonce(challenge: "challenge", bits: 300)) {
            XCTAssertEqual($0 as? ShrincsnetServiceError, .tooMuchWork(bits: 300))
        }
    }

    func testFaucetWorkStopsWhenCancelled() async {
        // 32 bits is hours of work, so this ends only because it was cancelled.
        let work = Task { try ShrincsnetFaucetWork.nonce(challenge: "challenge", bits: 32) }
        work.cancel()
        let result = await work.result

        XCTAssertThrowsError(try result.get()) {
            XCTAssertTrue($0 is CancellationError)
        }
    }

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

    func testSpendThroughP521Leaf() async throws {
        let spender = try ShrincsnetSpender(seed: Data(repeating: 0x42, count: 32))
        let address = await spender.newAddress()
        let change = await spender.newAddress()
        let coin = ShrincsnetCoin(
            outpoint: OutPoint(
                txid: try Txid.fromString(hex: String(repeating: "07", count: 32)),
                vout: 3
            ),
            txout: TxOut(
                value: Amount.fromSat(satoshi: 100_000),
                scriptPubkey: Script(rawOutputScript: address.scriptPubkey)
            ),
            address: address
        )

        let spend = try await spender.spendP521(
            coin: coin,
            amount: 60_000,
            change: change,
            feeRate: 5
        )
        let size = try await spender.measure(spend)
        let changeCoin = try await spender.coin(paidBy: spend.transaction, to: change)
        let transaction = try Transaction(
            transactionBytes: Data(spend.transaction.hexStringToByteArray())
        )

        XCTAssertEqual(spend.fee, 925)
        XCTAssertEqual(size.witness, [132, 68, 33])
        XCTAssertEqual(size.vsize, 185)
        XCTAssertEqual(transaction.computeTxid().description, spend.txid)
        XCTAssertEqual(transaction.input().count, 1)
        XCTAssertEqual(
            transaction.input().first?.previousOutput.txid.description,
            String(repeating: "07", count: 32)
        )
        XCTAssertEqual(transaction.input().first?.previousOutput.vout, 3)
        XCTAssertEqual(transaction.input().first?.sequence, 0xFFFF_FFFD)
        XCTAssertEqual(transaction.output().map { $0.value.toSat() }, [60_000, 39_075])
        XCTAssertEqual(transaction.output().last?.scriptPubkey.toBytes(), change.scriptPubkey)
        XCTAssertEqual(changeCoin?.outpoint.txid.description, spend.txid)
        XCTAssertEqual(changeCoin?.outpoint.vout, 1)
        XCTAssertEqual(changeCoin?.txout.value.toSat(), 39_075)
        XCTAssertEqual(changeCoin?.address, change)
    }

    func testSpendThroughShrincsLeaf() async throws {
        let spender = try ShrincsnetSpender(seed: Data(repeating: 0x42, count: 32))
        let address = await spender.newAddress()
        let change = await spender.newAddress()
        let coin = ShrincsnetCoin(
            outpoint: OutPoint(
                txid: try Txid.fromString(hex: String(repeating: "07", count: 32)),
                vout: 3
            ),
            txout: TxOut(
                value: Amount.fromSat(satoshi: 100_000),
                scriptPubkey: Script(rawOutputScript: address.scriptPubkey)
            ),
            address: address
        )

        let spend = try await spender.spendShrincs(
            coin: coin,
            amount: 60_000,
            change: change,
            feeRate: 5
        )
        let size = try await spender.measure(spend)
        let transaction = try Transaction(
            transactionBytes: Data(spend.transaction.hexStringToByteArray())
        )

        XCTAssertEqual(spend.fee, 1_427)
        XCTAssertEqual(size.witness, [549, 51, 33])
        XCTAssertEqual(size.vsize, 286)
        XCTAssertEqual(transaction.computeTxid().description, spend.txid)
        XCTAssertEqual(transaction.input().first?.previousOutput.vout, 3)
        XCTAssertEqual(transaction.input().first?.sequence, 0xFFFF_FFFD)
        XCTAssertEqual(transaction.output().map { $0.value.toSat() }, [60_000, 38_573])
        XCTAssertEqual(transaction.output().last?.scriptPubkey.toBytes(), change.scriptPubkey)
    }

    func testOneSignatureBitChangedIsInTheSignatureAndNowhereElse() async throws {
        for throughShrincs in [false, true] {
            let spender = try ShrincsnetSpender(seed: Data(repeating: 0x42, count: 32))
            let address = await spender.newAddress()
            let change = await spender.newAddress()
            let coin = ShrincsnetCoin(
                outpoint: OutPoint(
                    txid: try Txid.fromString(hex: String(repeating: "07", count: 32)),
                    vout: 0
                ),
                txout: TxOut(
                    value: Amount.fromSat(satoshi: 100_000),
                    scriptPubkey: Script(rawOutputScript: address.scriptPubkey)
                ),
                address: address
            )
            let spend =
                throughShrincs
                ? try await spender.spendShrincs(
                    coin: coin,
                    amount: 60_000,
                    change: change,
                    feeRate: 5
                )
                : try await spender.spendP521(
                    coin: coin,
                    amount: 60_000,
                    change: change,
                    feeRate: 5
                )

            let broken = try await spender.withOneSignatureBitChanged(spend)
            let original = try Transaction(
                transactionBytes: Data(spend.transaction.hexStringToByteArray())
            ).input()[0].witness
            let changed = try Transaction(
                transactionBytes: Data(broken.hexStringToByteArray())
            )
            let witness = changed.input()[0].witness
            let differences = zip(original[0], witness[0]).enumerated().filter {
                $0.element.0 != $0.element.1
            }

            XCTAssertEqual(changed.computeTxid().description, spend.txid)
            XCTAssertEqual(witness.count, 3)
            XCTAssertEqual(witness[0].count, original[0].count)
            XCTAssertEqual(differences.map(\.offset), [100])
            XCTAssertEqual(
                differences.map { ($0.element.0 ^ $0.element.1).nonzeroBitCount },
                [1]
            )
            XCTAssertEqual(Array(witness.dropFirst()), Array(original.dropFirst()))
        }
    }

    func testCoinIsNotFoundInATransactionThatDoesNotPayTheAddress() async throws {
        let spender = try ShrincsnetSpender(seed: Data(repeating: 0x42, count: 32))
        let address = await spender.newAddress()
        let change = await spender.newAddress()
        let stranger = await spender.newAddress()
        let coin = ShrincsnetCoin(
            outpoint: OutPoint(
                txid: try Txid.fromString(hex: String(repeating: "07", count: 32)),
                vout: 0
            ),
            txout: TxOut(
                value: Amount.fromSat(satoshi: 100_000),
                scriptPubkey: Script(rawOutputScript: address.scriptPubkey)
            ),
            address: address
        )
        let spend = try await spender.spendP521(
            coin: coin,
            amount: 60_000,
            change: change,
            feeRate: 5
        )

        let found = try await spender.coin(paidBy: spend.transaction, to: stranger)

        XCTAssertNil(found)
    }

    func testCoinRefusesWhatIsNotATransaction() async throws {
        let spender = try ShrincsnetSpender(seed: Data(repeating: 0x42, count: 32))
        let address = await spender.newAddress()

        for notATransaction in ["", "not hex", "<html>Bad gateway</html>", "0200"] {
            do {
                _ = try await spender.coin(paidBy: notATransaction, to: address)
                XCTFail("took \(notATransaction)")
            } catch {}
        }
    }

}
