//
//  BDKSwiftExampleWalletShrincsnetWalletServiceTests.swift
//  BDKSwiftExampleWalletTests
//
//  Created by Matthew Ramsden on 12/10/26.
//

import BitcoinDevKit
import ShrincsnetSigning
import XCTest

@testable import BDKSwiftExampleWallet

final class BDKSwiftExampleWalletShrincsnetWalletServiceTests: XCTestCase {

    func testSignerSeedFollowsFromTheRecoveryWords() throws {
        // Worked out apart from this code, in Python: BIP39's seed with no passphrase, then
        // BIP32's hardened steps m/360'/1'/0'.
        let rows = [
            (
                Array(repeating: "abandon", count: 11).joined(separator: " ") + " about",
                "e9dd68860c870cb588c0e5f5e108343a6ded075d7bfa09ba3ead84b646d87b63"
            ),
            (
                "legal winner thank year wave sausage worth useful legal winner thank yellow",
                "ccce27c420c232e728cd10918487c210c8eb290dda3099ebdf727e30a50c3fbf"
            ),
        ]

        for (words, expected) in rows {
            for networkKind in [NetworkKind.test, .main] {
                let seed = try ShrincsnetWalletService.seed(
                    mnemonic: Mnemonic.fromString(mnemonic: words),
                    networkKind: networkKind
                )
                XCTAssertEqual(Array(seed).hexString, expected, words)
            }
        }
    }

    func testReceiveAddressIsTheSignersAndTheSameAfterAStart() async throws {
        let seed = Data((0..<32).map { UInt8($0) })
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let signer = try ShrincsnetSigner(seed: seed, policy: .statelessOnly)
        let expected = [signer.newAddress(), signer.newAddress(), signer.newAddress()]
        var listed: [String: [ShrincsnetTransaction]] = [:]
        var hexes: [String: String] = [:]
        let client = ShrincsnetClient(
            transactionHex: { hexes[$0] },
            addressTransactions: { address, _ in listed[address] ?? [] },
            isTripwireTripped: { false },
            broadcast: { _, txid in .accepted(txid: txid) }
        )
        let unreachable = ShrincsnetClient(
            transactionHex: { _ in throw ShrincsnetServiceError.invalidURL },
            addressTransactions: { _, _ in throw ShrincsnetServiceError.invalidURL },
            isTripwireTripped: { throw ShrincsnetServiceError.invalidURL },
            broadcast: { _, _ in throw ShrincsnetServiceError.invalidURL }
        )
        let count = { defaults.integer(forKey: ShrincsnetWalletService.addressCountKey) }

        // A wallet that has been paid nothing shows its first address, however often asked.
        let wallet = try ShrincsnetWalletService(
            seed: seed,
            shrincsnetClient: client,
            defaults: defaults
        )
        XCTAssertEqual(wallet.nextUnusedAddress(), expected[0])
        XCTAssertEqual(wallet.nextUnusedAddress(), expected[0])
        XCTAssertEqual(count(), 1)
        try await wallet.sync()
        XCTAssertEqual(wallet.nextUnusedAddress(), expected[0])
        XCTAssertEqual(count(), 1)

        // Once the first address is paid, the wallet shows the second.
        var raw = Data([2, 0, 0, 0, 1]) + Data(repeating: 0x11, count: 32)
        raw += Data([0, 0, 0, 0, 0, 0xFD, 0xFF, 0xFF, 0xFF, 1])
        raw += withUnsafeBytes(of: UInt64(100_000).littleEndian) { Data($0) }
        raw += Data([34]) + expected[0].scriptPubkey + Data([0, 0, 0, 0])
        let txid = try Transaction(transactionBytes: raw).computeTxid().description
        hexes[txid] = Array(raw).hexString
        listed[expected[0].address] = [
            ShrincsnetTransaction(
                txid: txid,
                vin: [.init(txid: String(repeating: "11", count: 32), vout: 0, prevout: nil)],
                fee: 165,
                weight: 657,
                status: .init(confirmed: false, blockHeight: nil, blockHash: nil, blockTime: nil)
            )
        ]
        try await wallet.sync()
        XCTAssertEqual(wallet.nextUnusedAddress(), expected[1])
        XCTAssertEqual(count(), 2)

        // After a start of the app the wallet shows the same address, before it has asked
        // the explorer anything.
        let restarted = try ShrincsnetWalletService(
            seed: seed,
            shrincsnetClient: unreachable,
            defaults: defaults
        )
        XCTAssertEqual(restarted.nextUnusedAddress(), expected[1])
        XCTAssertEqual(restarted.balance().total.toSat(), 0)
        XCTAssertEqual(count(), 2)

        // And once it has asked, it shows what the first wallet showed.
        let synced = try ShrincsnetWalletService(
            seed: seed,
            shrincsnetClient: client,
            defaults: defaults
        )
        try await synced.sync()
        XCTAssertEqual(synced.balance().total.toSat(), 100_000)
        XCTAssertEqual(synced.nextUnusedAddress(), expected[1])
        XCTAssertEqual(count(), 2)

        // A paid address that was never looked at still counts: the wallet is paid on its
        // second address, and is closed before it shows its third.
        var second = Data([2, 0, 0, 0, 1]) + Data(repeating: 0x22, count: 32)
        second += Data([0, 0, 0, 0, 0, 0xFD, 0xFF, 0xFF, 0xFF, 1])
        second += withUnsafeBytes(of: UInt64(70_000).littleEndian) { Data($0) }
        second += Data([34]) + expected[1].scriptPubkey + Data([0, 0, 0, 0])
        let secondTxid = try Transaction(transactionBytes: second).computeTxid().description
        hexes[secondTxid] = Array(second).hexString
        listed[expected[1].address] = [
            ShrincsnetTransaction(
                txid: secondTxid,
                vin: [.init(txid: String(repeating: "22", count: 32), vout: 0, prevout: nil)],
                fee: 165,
                weight: 657,
                status: .init(confirmed: false, blockHeight: nil, blockHash: nil, blockTime: nil)
            )
        ]
        try await synced.sync()
        XCTAssertEqual(count(), 3)
        let closedEarly = try ShrincsnetWalletService(
            seed: seed,
            shrincsnetClient: unreachable,
            defaults: defaults
        )
        XCTAssertEqual(closedEarly.nextUnusedAddress(), expected[2])

        // How far a wallet has got is kept apart from its seed: with nothing kept, the same
        // seed starts at its first address again.
        let otherSuite = UUID().uuidString
        let otherDefaults = try XCTUnwrap(UserDefaults(suiteName: otherSuite))
        defer { otherDefaults.removePersistentDomain(forName: otherSuite) }
        let fresh = try ShrincsnetWalletService(
            seed: seed,
            shrincsnetClient: unreachable,
            defaults: otherDefaults
        )
        XCTAssertEqual(fresh.nextUnusedAddress(), expected[0])
    }

    func testSyncShowsWhatTheExplorerLists() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var listed: [String: [ShrincsnetTransaction]] = [:]
        var hexes: [String: String] = [:]
        var isExplorerDown = false
        let wallet = try ShrincsnetWalletService(
            seed: Data((0..<32).map { UInt8($0) }),
            shrincsnetClient: ShrincsnetClient(
                transactionHex: { hexes[$0] },
                addressTransactions: { address, _ in
                    if isExplorerDown {
                        throw ShrincsnetServiceError.explorer(status: 500, body: "")
                    }
                    return listed[address] ?? []
                },
                isTripwireTripped: { false },
                broadcast: { _, txid in .accepted(txid: txid) }
            ),
            defaults: defaults
        )
        // A transaction as the faucet makes one: it pays `value` to `script` and the rest of
        // its own coin back to itself. With it, the explorer's account of it at `height`, or
        // unconfirmed.
        let payment: (Data, UInt64, UInt8, UInt32?) throws -> ShrincsnetTransaction = {
            script,
            value,
            tag,
            height in
            let faucet = Data([0x51, 0x20]) + Data(repeating: 0x6D, count: 32)
            var raw = Data([2, 0, 0, 0, 1]) + Data(repeating: tag, count: 32)
            raw += Data([0, 0, 0, 0, 0, 0xFD, 0xFF, 0xFF, 0xFF, 2])
            raw += withUnsafeBytes(of: value.littleEndian) { Data($0) }
            raw += Data([34]) + script
            raw += withUnsafeBytes(of: (5_000_000_000 - value - 165).littleEndian) { Data($0) }
            raw += Data([34]) + faucet + Data([0, 0, 0, 0])
            let txid = try Transaction(transactionBytes: raw).computeTxid().description
            hexes[txid] = Array(raw).hexString
            return ShrincsnetTransaction(
                txid: txid,
                vin: [
                    .init(
                        txid: Array(repeating: tag, count: 32).hexString,
                        vout: 0,
                        prevout: .init(
                            scriptPubkey: "00140e94af3271e954b314b1909eba9151ccfbd4b182",
                            value: 5_000_000_000
                        )
                    )
                ],
                fee: 165,
                weight: 657,
                status: .init(
                    confirmed: height != nil,
                    blockHeight: height,
                    blockHash: height.map { _ in String(repeating: "ab", count: 32) },
                    blockTime: height.map { _ in 1_796_939_798 }
                )
            )
        }

        // The first address is paid in a block. The second is paid and not yet in one.
        let first = wallet.nextUnusedAddress()
        let confirmed = try payment(first.scriptPubkey, 100_000, 0x11, 1_232)
        listed[first.address] = [confirmed]
        try await wallet.sync()
        let second = wallet.nextUnusedAddress()
        let unconfirmed = try payment(second.scriptPubkey, 40_000, 0x22, nil)
        // A transaction the explorer lists and cannot give the bytes of is left out.
        let missing = try payment(second.scriptPubkey, 7_000, 0x33, nil)
        hexes[missing.txid] = nil
        listed[second.address] = [unconfirmed, missing]
        var inspected: [(script: Data, total: UInt64)] = []
        try await wallet.sync { script, total in inspected.append((script.toBytes(), total)) }

        XCTAssertEqual(Set(inspected.map(\.script)), [first.scriptPubkey, second.scriptPubkey])
        XCTAssertEqual(inspected.map(\.total), [2, 2])

        let balance = wallet.balance()
        XCTAssertEqual(balance.confirmed.toSat(), 100_000)
        XCTAssertEqual(balance.untrustedPending.toSat(), 40_000)
        XCTAssertEqual(balance.trustedPending.toSat(), 0)
        XCTAssertEqual(balance.immature.toSat(), 0)
        XCTAssertEqual(balance.trustedSpendable.toSat(), 100_000)
        XCTAssertEqual(balance.total.toSat(), 140_000)

        // Newest first: what is not in a block yet, then the block.
        let transactions = wallet.transactions()
        XCTAssertEqual(
            transactions.map { $0.transaction.computeTxid().description },
            [unconfirmed.txid, confirmed.txid]
        )
        guard case .unconfirmed = transactions[0].chainPosition,
            case .confirmed(let blockTime, _) = transactions[1].chainPosition
        else { return XCTFail("the first is unconfirmed, the second confirmed") }
        XCTAssertEqual(blockTime.blockId.height, 1_232)
        XCTAssertEqual(blockTime.confirmationTime, 1_796_939_798)

        let confirmedTransaction = transactions[1].transaction
        let details = try XCTUnwrap(wallet.txDetails(txid: confirmedTransaction.computeTxid()))
        XCTAssertEqual(details.received.toSat(), 100_000)
        XCTAssertEqual(details.sent.toSat(), 0)
        XCTAssertEqual(details.balanceDelta, 100_000)
        XCTAssertEqual(details.fee?.toSat(), 165)
        // 165 sats over 657 weight units is 251 sats for each thousand.
        XCTAssertEqual(details.feeRate?.toSatPerKwu(), 251)
        XCTAssertEqual(details.tx.computeTxid().description, confirmed.txid)
        XCTAssertNil(
            wallet.txDetails(txid: try Txid.fromString(hex: String(repeating: "07", count: 32)))
        )

        let unspent = wallet.listUnspent().sorted { $0.derivationIndex < $1.derivationIndex }
        XCTAssertEqual(
            unspent.map(\.outpoint.txid.description),
            [confirmed.txid, unconfirmed.txid]
        )
        XCTAssertEqual(unspent.map(\.outpoint.vout), [0, 0])
        XCTAssertEqual(unspent.map { $0.txout.value.toSat() }, [100_000, 40_000])
        XCTAssertEqual(
            unspent.map { $0.txout.scriptPubkey.toBytes() },
            [first.scriptPubkey, second.scriptPubkey]
        )
        XCTAssertEqual(unspent.map(\.derivationIndex), [0, 1])
        XCTAssertEqual(unspent.map(\.isSpent), [false, false])

        let values = wallet.sentAndReceived(tx: confirmedTransaction)
        XCTAssertEqual(values.received.toSat(), 100_000)
        XCTAssertEqual(values.sent.toSat(), 0)
        XCTAssertEqual(try wallet.calculateFee(tx: confirmedTransaction).toSat(), 165)
        // 165 sats over the 137 vbytes of the transaction made above, rounded up.
        XCTAssertEqual(try wallet.calculateFeeRate(tx: confirmedTransaction), 2)
        // A transaction the wallet has not seen: one input, and one output of a single sat.
        let stranger = try Transaction(
            transactionBytes: Data([2, 0, 0, 0, 1]) + Data(repeating: 0x44, count: 32)
                + Data([0, 0, 0, 0, 0, 0xFD, 0xFF, 0xFF, 0xFF, 1, 1, 0, 0, 0, 0, 0, 0, 0])
                + Data([1, 0x51, 0, 0, 0, 0])
        )
        XCTAssertThrowsError(try wallet.calculateFee(tx: stranger)) {
            XCTAssertEqual($0 as? ShrincsnetServiceError, .notBuiltHere)
        }

        // An explorer that does not answer leaves what the wallet shows as it was.
        isExplorerDown = true
        do {
            try await wallet.sync()
            XCTFail("the explorer is down")
        } catch {
            XCTAssertEqual(
                error as? ShrincsnetServiceError,
                .explorer(status: 500, body: "")
            )
        }
        XCTAssertEqual(wallet.balance().total.toSat(), 140_000)
        XCTAssertEqual(wallet.transactions().count, 2)
    }

    func testOneWalletBuildsBothShrincsBackups() throws {
        let key = DescriptorSecretKey(
            networkKind: .test,
            mnemonic: Mnemonic(wordCount: .words12),
            password: nil
        )
        let wallet = try Wallet(
            descriptor: Descriptor.newBip86(
                secretKey: key,
                keychainKind: .external,
                networkKind: .test
            ),
            changeDescriptor: Descriptor.newBip86(
                secretKey: key,
                keychainKind: .internal,
                networkKind: .test
            ),
            network: .signet,
            persister: Persister.newInMemory()
        )
        let payTo = try Address(
            address: "tb1qw508d6qejxtdg4y5r3zarvary0c5xw7kxpjzsx",
            network: .signet
        ).scriptPubkey()

        // The app uses stateless signatures. A signer kept alive for this test can also
        // spend once with each key's first stateful signature.
        for policy in [SigningPolicy.statelessOnly, .stateful] {
            let stateful = policy == .stateful
            let signer = try ShrincsnetSigner(
                seed: Data(repeating: stateful ? 1 : 2, count: 32),
                policy: policy
            )
            let txid = try Txid.fromBytes(bytes: Data(repeating: stateful ? 3 : 4, count: 32))
            let rows:
                [(
                    address: SignerAddress, witness: [Int], opcode: UInt8, control: UInt8,
                    weight: UInt64
                )] = [
                    (
                        signer.newAddress(), [stateful ? 549 : 5_778, 51, 33], 0xAC, 0xC3,
                        stateful ? 1_141 : 6_370
                    ),
                    (
                        signer.newHashcoverAddress(), [stateful ? 548 : 5_777, 50, 33], 0xD2, 0xC1,
                        stateful ? 1_139 : 6_368
                    ),
                ]
            let change = signer.newAddress()
            for (index, row) in rows.enumerated() {
                let coin = ShrincsnetCoin(
                    outpoint: OutPoint(txid: txid, vout: UInt32(index)),
                    txout: TxOut(
                        value: Amount.fromSat(satoshi: 100_000),
                        scriptPubkey: Script(rawOutputScript: row.address.scriptPubkey)
                    ),
                    address: row.address
                )
                let budget = try signer.shrincsBudget(address: coin.address.address)
                XCTAssertEqual(budget.signatureBytes, stateful ? 548 : 5_777)
                let psbt = try ShrincsnetPsbt.build(
                    wallet: wallet,
                    coin: coin,
                    satisfactionWeight: budget.satisfactionWeight,
                    payTo: payTo,
                    amount: 60_000,
                    change: change,
                    feeRate: 4
                )
                let fee = try psbt.fee()
                let signed = try signer.signShrincs(
                    psbt: psbt.serialize(),
                    address: coin.address.address,
                    signatureBytes: budget.signatureBytes
                )
                let tx = try Transaction(
                    transactionBytes: Data(signed.transaction.hexStringToByteArray())
                )
                let witness = try XCTUnwrap(tx.input().first?.witness)
                XCTAssertEqual(witness.map(\.count), row.witness)
                XCTAssertEqual(witness.dropFirst().first?.last, row.opcode)
                XCTAssertEqual(witness.last?.first, row.control)
                XCTAssertEqual(tx.computeTxid(), try psbt.extractTx().computeTxid())
                XCTAssertEqual(tx.weight(), row.weight)
                XCTAssertEqual(signed.fee, fee)
                XCTAssertEqual(fee, tx.weight())  // At 4 sat/vB each weight unit costs one sat.
            }
        }
    }

    func testOfflineWaystoneSpendsAndRestoredBalance() throws {
        let key = DescriptorSecretKey(
            networkKind: .test,
            mnemonic: Mnemonic(wordCount: .words12),
            password: nil
        )
        let wallet = try Wallet(
            descriptor: Descriptor.newBip86(
                secretKey: key,
                keychainKind: .external,
                networkKind: .test
            ),
            changeDescriptor: Descriptor.newBip86(
                secretKey: key,
                keychainKind: .internal,
                networkKind: .test
            ),
            network: .signet,
            persister: Persister.newInMemory()
        )
        let payTo = try Address(
            address: "tb1qw508d6qejxtdg4y5r3zarvary0c5xw7kxpjzsx",
            network: .signet
        ).scriptPubkey()
        let txid = try Txid.fromBytes(bytes: Data(repeating: 51, count: 32))
        // The two policies simulate a first spend and a restore without the counters.
        // Only the in-memory wallet and synthetic outpoint above are used.
        let cases: [(Bool, UInt64, UInt8)] = [
            (false, 100_000, 92), (true, 100_000, 93), (true, 65_000, 94),
        ]
        for (withBackup, sats, seedByte) in cases {
            let seed = Data(repeating: seedByte, count: 32)
            let first = try WaystoneOfflineSigner(seed: seed, policy: .stateful)
            let restored = try WaystoneOfflineSigner(seed: seed, policy: .statelessOnly)
            let source = try first.newAddress(withBackup: withBackup)
            let change = try first.newAddress(withBackup: withBackup)
            XCTAssertEqual(try restored.newAddress(withBackup: withBackup), source)
            XCTAssertEqual(try restored.newAddress(withBackup: withBackup), change)

            for (signer, recovered) in [(first, false), (restored, true)] {
                for leaf in [ShrincsnetLeaf.p521, .shrincs] {
                    let coin = ShrincsnetCoin(
                        outpoint: OutPoint(txid: txid, vout: 0),
                        txout: TxOut(
                            value: Amount.fromSat(satoshi: sats),
                            scriptPubkey: Script(rawOutputScript: source.scriptPubkey)
                        ),
                        address: source
                    )
                    if leaf == .shrincs && !withBackup {
                        XCTAssertThrowsError(try signer.shrincsBudget(address: source.address))
                        continue
                    }
                    let insufficient = leaf == .shrincs && recovered && sats == 65_000
                    do {
                        let (plan, signed) = try ShrincsnetPsbt.signOfflineWaystone(
                            wallet: wallet,
                            signer: signer,
                            coin: coin,
                            leaf: leaf,
                            payTo: payTo,
                            amount: 60_000,
                            change: change,
                            feeRate: 4
                        )
                        XCTAssertFalse(insufficient)
                        let tx = try Transaction(transactionBytes: signed.transactionBytes)
                        let witness = try XCTUnwrap(tx.input().first?.witness)
                        let expected: UInt64
                        switch leaf {
                        case .p521:
                            expected = withBackup ? 739 : 707
                            XCTAssertEqual(witness.map(\.count), [131, 69, withBackup ? 33 : 1])
                        case .shrincs:
                            expected = recovered ? 6_369 : 1_140
                            XCTAssertEqual(witness.map(\.count), [recovered ? 5_777 : 548, 51, 33])
                        }
                        XCTAssertEqual(tx.computeTxid(), try plan.extractTx().computeTxid())
                        XCTAssertEqual(try plan.fee(), expected)
                        XCTAssertEqual(signed.fee, expected)
                        XCTAssertEqual(tx.weight(), expected)
                        XCTAssertEqual(tx.output().first?.value.toSat(), 60_000)
                        XCTAssertEqual(tx.output().last?.value.toSat(), sats - 60_000 - expected)
                        XCTAssertEqual(
                            tx.output().last?.scriptPubkey.toBytes(),
                            change.scriptPubkey
                        )
                    } catch CreateTxError.CoinSelection(let message) where insufficient {
                        // BDK drops change before reporting the minimum needed for the payment.
                        XCTAssertTrue(message.contains("Insufficient funds"), message)
                        XCTAssertTrue(message.contains("0.00066197 BTC"), message)
                    }
                }
            }
        }
    }

    /// Same one-input payment and change type as the six physical-phone benchmark cases.
    /// Timing stays in the release harness. This checks the signed bytes and fees offline.
    func testStandaloneHashcoverAndFlaggedSpendsAtFourSatsPerVbyte() throws {
        let key = DescriptorSecretKey(
            networkKind: .test,
            mnemonic: Mnemonic(wordCount: .words12),
            password: nil
        )
        let wallet = try Wallet(
            descriptor: Descriptor.newBip86(
                secretKey: key,
                keychainKind: .external,
                networkKind: .test
            ),
            changeDescriptor: Descriptor.newBip86(
                secretKey: key,
                keychainKind: .internal,
                networkKind: .test
            ),
            network: .signet,
            persister: Persister.newInMemory()
        )
        let payTo = try Address(
            address: "tb1qw508d6qejxtdg4y5r3zarvary0c5xw7kxpjzsx",
            network: .signet
        ).scriptPubkey()
        let txid = try Txid.fromBytes(bytes: Data(repeating: 51, count: 32))
        let cases:
            [(hashcover: Bool, backupBytes: UInt64?, witness: [Int], control: UInt8, fee: UInt64)] =
                [
                    (false, nil, [132, 68, 33], 0xC5, 739),
                    (false, 548, [549, 51, 33], 0xC3, 1_141),
                    (false, 5_777, [5_778, 51, 33], 0xC3, 6_370),
                    (true, nil, [64, 34, 33], 0xC1, 637),
                    (true, 548, [548, 50, 33], 0xC1, 1_139),
                    (true, 5_777, [5_777, 50, 33], 0xC1, 6_368),
                ]
        for (index, row) in cases.enumerated() {
            let signer = try ShrincsnetSigner(
                seed: Data(repeating: UInt8(70 + index), count: 32),
                policy: row.backupBytes == 548 ? .stateful : .statelessOnly
            )
            let address: SignerAddress
            let change: SignerAddress
            let everydayWeight: UInt64
            if row.hashcover {
                let source = signer.newStandaloneHashcoverAddress()
                let destination = signer.newStandaloneHashcoverAddress()
                // The app's PSBT builder accepts SignerAddress and reads only its script.
                // These addresses have no P-521 leaf. Pass the actual weight separately.
                address = SignerAddress(
                    address: source.address,
                    scriptPubkey: source.scriptPubkey,
                    p521SatisfactionWeight: 0
                )
                change = SignerAddress(
                    address: destination.address,
                    scriptPubkey: destination.scriptPubkey,
                    p521SatisfactionWeight: 0
                )
                everydayWeight = source.secp256k1SatisfactionWeight
            } else {
                address = signer.newAddress()
                change = signer.newAddress()
                everydayWeight = address.p521SatisfactionWeight
            }
            let coin = ShrincsnetCoin(
                outpoint: OutPoint(txid: txid, vout: 0),
                txout: TxOut(
                    value: Amount.fromSat(satoshi: 100_000),
                    scriptPubkey: Script(rawOutputScript: address.scriptPubkey)
                ),
                address: address
            )
            let weight: UInt64
            if let bytes = row.backupBytes {
                let budget = try signer.shrincsBudget(address: address.address)
                XCTAssertEqual(budget.signatureBytes, bytes)
                weight = budget.satisfactionWeight
            } else {
                weight = everydayWeight
            }
            let psbt = try ShrincsnetPsbt.build(
                wallet: wallet,
                coin: coin,
                satisfactionWeight: weight,
                payTo: payTo,
                amount: 60_000,
                change: change,
                feeRate: 4
            )
            let signed: SignedSpend
            if let bytes = row.backupBytes {
                signed = try signer.signShrincs(
                    psbt: psbt.serialize(),
                    address: address.address,
                    signatureBytes: bytes
                )
            } else if row.hashcover {
                signed = try signer.signSecp256k1(psbt: psbt.serialize(), address: address.address)
            } else {
                signed = try signer.signP521(psbt: psbt.serialize(), address: address.address)
            }
            let tx = try Transaction(
                transactionBytes: Data(signed.transaction.hexStringToByteArray())
            )
            let witness = try XCTUnwrap(tx.input().first?.witness)
            XCTAssertEqual(witness.map(\.count), row.witness)
            XCTAssertEqual(witness.last?.first, row.control)
            XCTAssertEqual(
                witness.dropFirst().first?.last,
                row.hashcover && row.backupBytes != nil ? 0xD2 : 0xAC
            )
            XCTAssertEqual(tx.computeTxid(), try psbt.extractTx().computeTxid())
            XCTAssertEqual(tx.weight(), row.fee)
            XCTAssertEqual(try psbt.fee(), row.fee)
            XCTAssertEqual(signed.fee, row.fee)
            let outputs = tx.output()
            XCTAssertEqual(outputs.count, 2)
            XCTAssertEqual(outputs.first?.scriptPubkey.toBytes(), payTo.toBytes())
            XCTAssertEqual(outputs.first?.value.toSat(), 60_000)
            XCTAssertEqual(outputs.last?.scriptPubkey.toBytes(), change.scriptPubkey)
            XCTAssertEqual(outputs.last?.value.toSat(), 40_000 - row.fee)
        }
    }

    func testSendThroughEachLeaf() async throws {
        // What Settings holds, whether the Tripwire has tripped, and the spend that follows:
        // the sizes of its witness, its weight once signed, and the fee BDK set for it before
        // it was signed, at 5 sats a vbyte.
        let rows: [(stored: String?, tripped: Bool, witness: [Int], weight: UInt64, fee: UInt64)] =
            [
                (nil, false, [132, 68, 33], 739, 925),
                ("p521", false, [132, 68, 33], 739, 925),
                ("shrincs", false, [5_778, 51, 33], 6_370, 7_963),
                ("p521", true, [5_778, 51, 33], 6_370, 7_963),
                ("neither", false, [132, 68, 33], 739, 925),
            ]

        for row in rows {
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            defaults.set(row.stored, forKey: ShrincsnetLeaf.storageKey)
            var listed: [String: [ShrincsnetTransaction]] = [:]
            var hexes: [String: String] = [:]
            var broadcasts: [(hex: String, txid: String)] = []
            let service = try ShrincsnetWalletService(
                seed: Data((0..<32).map { UInt8($0) }),
                shrincsnetClient: ShrincsnetClient(
                    transactionHex: { hexes[$0] },
                    addressTransactions: { address, _ in listed[address] ?? [] },
                    isTripwireTripped: { row.tripped },
                    broadcast: { hex, txid in
                        broadcasts.append((hex, txid))
                        return .accepted(txid: txid)
                    }
                ),
                defaults: defaults
            )
            let key = DescriptorSecretKey(
                networkKind: .test,
                mnemonic: Mnemonic(wordCount: .words12),
                password: nil
            )
            let wallet = try Wallet(
                descriptor: Descriptor.newBip86(
                    secretKey: key,
                    keychainKind: .external,
                    networkKind: .test
                ),
                changeDescriptor: Descriptor.newBip86(
                    secretKey: key,
                    keychainKind: .internal,
                    networkKind: .test
                ),
                network: .signet,
                persister: Persister.newInMemory()
            )
            let payTo = "tb1qw508d6qejxtdg4y5r3zarvary0c5xw7kxpjzsx"
            let payToScript = try Address(address: payTo, network: .signet).scriptPubkey().toBytes()

            // The wallet's first address is paid 100,000 sats, in a block.
            let first = service.nextUnusedAddress()
            var raw = Data([2, 0, 0, 0, 1]) + Data(repeating: 0x11, count: 32)
            raw += Data([0, 0, 0, 0, 0, 0xFD, 0xFF, 0xFF, 0xFF, 1])
            raw += withUnsafeBytes(of: UInt64(100_000).littleEndian) { Data($0) }
            raw += Data([34]) + first.scriptPubkey + Data([0, 0, 0, 0])
            let fundingTxid = try Transaction(transactionBytes: raw).computeTxid().description
            hexes[fundingTxid] = Array(raw).hexString
            let funding = ShrincsnetTransaction(
                txid: fundingTxid,
                vin: [.init(txid: String(repeating: "11", count: 32), vout: 0, prevout: nil)],
                fee: 165,
                weight: 657,
                status: .init(
                    confirmed: true,
                    blockHeight: 1_232,
                    blockHash: String(repeating: "ab", count: 32),
                    blockTime: 1_796_939_798
                )
            )
            listed[first.address] = [funding]
            try await service.sync()
            let change = service.nextUnusedAddress()
            let changeValue = 40_000 - row.fee

            // Built: the fee is known before anything is signed.
            let psbt = try service.buildTransaction(
                wallet: wallet,
                address: payTo,
                amount: 60_000,
                feeRate: 5,
                network: .signet
            )
            let unsigned = try psbt.extractTx()
            XCTAssertEqual(try service.calculateFee(tx: unsigned).toSat(), row.fee)
            XCTAssertEqual(service.sentAndReceived(tx: unsigned).sent.toSat(), 100_000)
            XCTAssertEqual(service.sentAndReceived(tx: unsigned).received.toSat(), changeValue)
            XCTAssertEqual(service.balance().total.toSat(), 100_000)
            XCTAssertTrue(broadcasts.isEmpty)

            // Sent: their node is handed the signed transaction.
            let txid = try await service.send(psbt: psbt)
            XCTAssertEqual(broadcasts.count, 1)
            let sent = try Transaction(
                transactionBytes: Data(broadcasts[0].hex.hexStringToByteArray())
            )
            XCTAssertEqual(txid.description, unsigned.computeTxid().description)
            XCTAssertEqual(broadcasts[0].txid, txid.description)
            XCTAssertEqual(sent.computeTxid().description, txid.description)
            XCTAssertEqual(sent.input().count, 1)
            XCTAssertEqual(sent.input().first?.witness.map(\.count), row.witness)
            XCTAssertEqual(sent.input().first?.previousOutput.txid.description, fundingTxid)
            XCTAssertEqual(sent.input().first?.previousOutput.vout, 0)
            XCTAssertEqual(sent.output().map { $0.value.toSat() }, [60_000, changeValue])
            XCTAssertEqual(
                sent.output().map { $0.scriptPubkey.toBytes() },
                [payToScript, change.scriptPubkey]
            )
            XCTAssertEqual(sent.weight(), row.weight)

            // The wallet shows the spend at once: the coin is gone and the change is its own.
            let after = service.balance()
            XCTAssertEqual(after.confirmed.toSat(), 0)
            XCTAssertEqual(after.trustedPending.toSat(), changeValue)
            XCTAssertEqual(after.untrustedPending.toSat(), 0)
            XCTAssertEqual(after.total.toSat(), changeValue)
            XCTAssertEqual(
                service.transactions().map { $0.transaction.computeTxid().description },
                [txid.description, fundingTxid]
            )
            let details = try XCTUnwrap(service.txDetails(txid: txid))
            XCTAssertEqual(details.sent.toSat(), 100_000)
            XCTAssertEqual(details.received.toSat(), changeValue)
            XCTAssertEqual(details.balanceDelta, -Int64(60_000 + row.fee))
            XCTAssertEqual(details.fee?.toSat(), row.fee)
            XCTAssertEqual(
                service.listUnspent().map(\.outpoint.txid.description),
                [txid.description]
            )
            XCTAssertEqual(service.listUnspent().map(\.outpoint.vout), [1])
            XCTAssertEqual(service.listUnspent().map(\.derivationIndex), [1])
            XCTAssertNotEqual(service.nextUnusedAddress(), change)
            XCTAssertNotEqual(service.nextUnusedAddress(), first)
            XCTAssertEqual(defaults.integer(forKey: ShrincsnetWalletService.addressCountKey), 3)

            // A transaction is sent once.
            do {
                _ = try await service.send(psbt: psbt)
                XCTFail("the spend was already sent")
            } catch {
                XCTAssertEqual(error as? ShrincsnetServiceError, .notBuiltHere)
            }
            XCTAssertEqual(broadcasts.count, 1)

            // The explorer has not heard of the spend yet. The wallet goes on showing it.
            try await service.sync()
            XCTAssertEqual(service.balance().confirmed.toSat(), 0)
            XCTAssertEqual(service.balance().total.toSat(), changeValue)
            XCTAssertEqual(service.transactions().count, 2)
            XCTAssertNotEqual(service.nextUnusedAddress(), change)

            // The explorer lists the spend, first as not yet in a block and then in one. Now
            // the wallet shows the explorer's account of it.
            let inBlock = ShrincsnetTransaction.Status(
                confirmed: true,
                blockHeight: 1_233,
                blockHash: String(repeating: "cd", count: 32),
                blockTime: 1_796_940_000
            )
            let spends = [false, true].map { isInBlock in
                ShrincsnetTransaction(
                    txid: txid.description,
                    vin: [
                        .init(
                            txid: fundingTxid,
                            vout: 0,
                            prevout: .init(
                                scriptPubkey: Array(first.scriptPubkey).hexString,
                                value: 100_000
                            )
                        )
                    ],
                    fee: row.fee,
                    weight: sent.weight(),
                    status: isInBlock
                        ? inBlock
                        : .init(confirmed: false, blockHeight: nil, blockHash: nil, blockTime: nil)
                )
            }
            listed[first.address] = [spends[0], funding]
            listed[change.address] = [spends[0]]
            try await service.sync()
            XCTAssertEqual(service.balance().confirmed.toSat(), 0)
            XCTAssertEqual(service.balance().trustedPending.toSat(), changeValue)
            XCTAssertEqual(service.balance().untrustedPending.toSat(), 0)
            XCTAssertEqual(service.transactions().count, 2)
            XCTAssertEqual(service.listUnspent().map(\.outpoint.vout), [1])

            listed[first.address] = [spends[1], funding]
            listed[change.address] = [spends[1]]
            try await service.sync()
            XCTAssertEqual(service.balance().confirmed.toSat(), changeValue)
            XCTAssertEqual(service.balance().trustedPending.toSat(), 0)
            XCTAssertEqual(service.balance().total.toSat(), changeValue)
            XCTAssertEqual(
                service.transactions().map { $0.transaction.computeTxid().description },
                [txid.description, fundingTxid]
            )
            guard case .confirmed(let blockTime, _) = service.transactions()[0].chainPosition
            else { return XCTFail("the spend is in a block") }
            XCTAssertEqual(blockTime.blockId.height, 1_233)
            let listedDetails = try XCTUnwrap(service.txDetails(txid: txid))
            XCTAssertEqual(listedDetails.sent.toSat(), 100_000)
            XCTAssertEqual(listedDetails.received.toSat(), changeValue)
            XCTAssertEqual(listedDetails.fee?.toSat(), row.fee)
            XCTAssertEqual(service.listUnspent().map(\.outpoint.vout), [1])
            XCTAssertEqual(service.listUnspent().map(\.derivationIndex), [1])

            // From here the explorer is the one to say. If it stops listing the spend, the
            // wallet stops showing it.
            listed[first.address] = [funding]
            listed[change.address] = []
            try await service.sync()
            XCTAssertEqual(service.balance().confirmed.toSat(), 100_000)
            XCTAssertEqual(service.transactions().count, 1)
        }
    }

    func testASecondSendSpendsTheFirstOnesChangeOnce() async throws {
        // Two sends, one after the other. The second spends the change of the first, so only
        // the change of the second is left. The explorer is asked about one address at a
        // time, and its answers need not agree. So each row is what it lists by the time the
        // wallet asks: the first send at the address that was paid, either send at the
        // address of the first one's change, and the second send at the address of its own
        // change. Each row for a sync and for a full scan.
        let rows: [(atPaid: Bool, atChange: [Int], atLastChange: Bool)] = [
            (false, [], false),
            (false, [], true),
            (false, [0], false),
            (false, [0], true),
            (false, [1], false),
            (false, [1], true),
            (false, [0, 1], false),
            (false, [0, 1], true),
            (true, [], false),
            (true, [], true),
            (true, [0], false),
            (true, [0], true),
            (true, [1], false),
            (true, [1], true),
            (true, [0, 1], false),
            (true, [0, 1], true),
        ]

        for row in rows {
            for isFullScan in [false, true] {
                let suite = UUID().uuidString
                let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
                defer { defaults.removePersistentDomain(forName: suite) }
                var listed: [String: [ShrincsnetTransaction]] = [:]
                var hexes: [String: String] = [:]
                var broadcasts: [(hex: String, txid: String)] = []
                let service = try ShrincsnetWalletService(
                    seed: Data((0..<32).map { UInt8($0) }),
                    shrincsnetClient: ShrincsnetClient(
                        transactionHex: { hexes[$0] },
                        addressTransactions: { address, _ in listed[address] ?? [] },
                        isTripwireTripped: { false },
                        broadcast: { hex, txid in
                            broadcasts.append((hex, txid))
                            return .accepted(txid: txid)
                        }
                    ),
                    defaults: defaults
                )
                let key = DescriptorSecretKey(
                    networkKind: .test,
                    mnemonic: Mnemonic(wordCount: .words12),
                    password: nil
                )
                let wallet = try Wallet(
                    descriptor: Descriptor.newBip86(
                        secretKey: key,
                        keychainKind: .external,
                        networkKind: .test
                    ),
                    changeDescriptor: Descriptor.newBip86(
                        secretKey: key,
                        keychainKind: .internal,
                        networkKind: .test
                    ),
                    network: .signet,
                    persister: Persister.newInMemory()
                )
                let name = "\(row), full scan \(isFullScan)"
                let block = ShrincsnetTransaction.Status(
                    confirmed: true,
                    blockHeight: 1_232,
                    blockHash: String(repeating: "ab", count: 32),
                    blockTime: 1_796_939_798
                )

                // The wallet's first address is paid 100,000 sats, in a block.
                let first = service.nextUnusedAddress()
                var raw = Data([2, 0, 0, 0, 1]) + Data(repeating: 0x11, count: 32)
                raw += Data([0, 0, 0, 0, 0, 0xFD, 0xFF, 0xFF, 0xFF, 1])
                raw += withUnsafeBytes(of: UInt64(100_000).littleEndian) { Data($0) }
                raw += Data([34]) + first.scriptPubkey + Data([0, 0, 0, 0])
                let fundingTxid = try Transaction(transactionBytes: raw).computeTxid().description
                hexes[fundingTxid] = Array(raw).hexString
                let funding = ShrincsnetTransaction(
                    txid: fundingTxid,
                    vin: [.init(txid: String(repeating: "11", count: 32), vout: 0, prevout: nil)],
                    fee: 165,
                    weight: 657,
                    status: block
                )
                listed[first.address] = [funding]
                try await service.sync()

                // Each send through the P-521 leaf costs 925 sats, and pays its change to the
                // wallet's next address.
                var sends: [(txid: String, change: SignerAddress)] = []
                for amount in [UInt64(30_000), 20_000] {
                    let change = service.nextUnusedAddress()
                    let psbt = try service.buildTransaction(
                        wallet: wallet,
                        address: "tb1qw508d6qejxtdg4y5r3zarvary0c5xw7kxpjzsx",
                        amount: amount,
                        feeRate: 5,
                        network: .signet
                    )
                    let txid = try await service.send(psbt: psbt).description
                    hexes[txid] = broadcasts.last?.hex
                    sends.append((txid, change))
                }
                let left: UInt64 = 100_000 - 30_000 - 925 - 20_000 - 925

                let unused = service.nextUnusedAddress()

                // The explorer's account of each send, in a block.
                let firstSend = ShrincsnetTransaction(
                    txid: sends[0].txid,
                    vin: [
                        .init(
                            txid: fundingTxid,
                            vout: 0,
                            prevout: .init(
                                scriptPubkey: Array(first.scriptPubkey).hexString,
                                value: 100_000
                            )
                        )
                    ],
                    fee: 925,
                    weight: 739,
                    status: block
                )
                let secondSend = ShrincsnetTransaction(
                    txid: sends[1].txid,
                    vin: [
                        .init(
                            txid: sends[0].txid,
                            vout: 1,
                            prevout: .init(
                                scriptPubkey: Array(sends[0].change.scriptPubkey).hexString,
                                value: 100_000 - 30_000 - 925
                            )
                        )
                    ],
                    fee: 925,
                    weight: 739,
                    status: block
                )
                // Newest first, as the explorer lists them.
                listed[first.address] = (row.atPaid ? [firstSend] : []) + [funding]
                listed[sends[0].change.address] = row.atChange.reversed().map {
                    [firstSend, secondSend][$0]
                }
                listed[sends[1].change.address] = row.atLastChange ? [secondSend] : []

                if isFullScan {
                    try await service.fullScan()
                } else {
                    try await service.sync()
                }

                XCTAssertEqual(
                    service.listUnspent().map(\.outpoint.txid.description),
                    [sends[1].txid],
                    name
                )
                XCTAssertEqual(service.listUnspent().map(\.outpoint.vout), [1], name)
                XCTAssertEqual(service.listUnspent().map { $0.txout.value.toSat() }, [left], name)
                XCTAssertEqual(service.listUnspent().map(\.derivationIndex), [2], name)
                XCTAssertEqual(service.balance().total.toSat(), left, name)
                // The change is in a block once the explorer lists the second send anywhere.
                XCTAssertEqual(
                    service.balance().confirmed.toSat(),
                    row.atChange.contains(1) || row.atLastChange ? left : 0,
                    name
                )
                XCTAssertEqual(service.transactions().count, 3, name)
                // The change is used even when the explorer lists the spend only at its input.
                XCTAssertEqual(service.nextUnusedAddress(), unused, name)
            }
        }
    }

    func testAnOverlappingSendBroadcastsAndRecordsTheTransactionOnce() async throws {
        enum SyncTiming: CaseIterable {
            case afterReply, duringBroadcast, beforeBuild
        }
        for timing in SyncTiming.allCases {
            let listedBeforeReply = timing != .afterReply
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            var listed: [String: [ShrincsnetTransaction]] = [:]
            var hexes: [String: String] = [:]
            let (started, start) = AsyncStream<(String, String)>.makeStream()
            let (released, release) = AsyncStream<Void>.makeStream()
            let (asked, ask) = AsyncStream<Void>.makeStream()
            let (answered, answer) = AsyncStream<Void>.makeStream()
            var pauseHistory = false
            let lock = NSLock()
            var broadcasts = 0
            let service = try ShrincsnetWalletService(
                seed: Data((0..<32).map { UInt8($0) }),
                shrincsnetClient: ShrincsnetClient(
                    transactionHex: { hexes[$0] },
                    addressTransactions: { address, _ in
                        if pauseHistory {
                            pauseHistory = false
                            ask.yield()
                            for await _ in answered { break }
                        }
                        return listed[address] ?? []
                    },
                    isTripwireTripped: { false },
                    broadcast: { hex, txid in
                        let first = lock.withLock {
                            broadcasts += 1
                            return broadcasts == 1
                        }
                        if first {
                            start.yield((hex, txid))
                            for await _ in released { break }
                        }
                        return .accepted(txid: txid)
                    }
                ),
                defaults: defaults
            )
            let key = DescriptorSecretKey(
                networkKind: .test,
                mnemonic: Mnemonic(wordCount: .words12),
                password: nil
            )
            let wallet = try Wallet(
                descriptor: Descriptor.newBip86(
                    secretKey: key,
                    keychainKind: .external,
                    networkKind: .test
                ),
                changeDescriptor: Descriptor.newBip86(
                    secretKey: key,
                    keychainKind: .internal,
                    networkKind: .test
                ),
                network: .signet,
                persister: Persister.newInMemory()
            )
            let payTo = "tb1qw508d6qejxtdg4y5r3zarvary0c5xw7kxpjzsx"
            let first = service.nextUnusedAddress()
            var raw = Data([2, 0, 0, 0, 1]) + Data(repeating: 0x11, count: 32)
            raw += Data([0, 0, 0, 0, 0, 0xFD, 0xFF, 0xFF, 0xFF, 1])
            raw += withUnsafeBytes(of: UInt64(100_000).littleEndian) { Data($0) }
            raw += Data([34]) + first.scriptPubkey + Data([0, 0, 0, 0])
            let funding = try Transaction(transactionBytes: raw)
            let fundingTxid = funding.computeTxid().description
            hexes[fundingTxid] = Array(raw).hexString
            listed[first.address] = [
                ShrincsnetTransaction(
                    txid: fundingTxid,
                    vin: [.init(txid: String(repeating: "11", count: 32), vout: 0, prevout: nil)],
                    fee: 165,
                    weight: 657,
                    status: .init(
                        confirmed: true,
                        blockHeight: 1_232,
                        blockHash: String(repeating: "ab", count: 32),
                        blockTime: 1_796_939_798
                    )
                )
            ]
            try await service.sync()
            // The sync only asks about the funding address. The change address does
            // not exist until the payment is built while that question is outstanding.
            var earlySync: Task<Void, Error>?
            defer { answer.finish() }
            if timing == .beforeBuild {
                pauseHistory = true
                earlySync = Task {
                    defer { ask.finish() }
                    try await service.sync()
                }
                for await _ in asked { break }
            }
            let psbt = try service.buildTransaction(
                wallet: wallet,
                address: payTo,
                amount: 60_000,
                feeRate: 5,
                network: .signet
            )

            let change = service.nextUnusedAddress()
            // Keep the first broadcast open while the same payment is submitted again.
            let sending = Task {
                defer { start.finish() }
                return try await service.send(psbt: psbt)
            }
            defer { release.finish() }
            for await (hex, id) in started {
                if listedBeforeReply {
                    // A sync can already see the transaction while the node's reply is in flight.
                    hexes[id] = hex
                    let spend = ShrincsnetTransaction(
                        txid: id,
                        vin: [.init(txid: fundingTxid, vout: 0, prevout: nil)],
                        fee: 925,
                        weight: 739,
                        status: .init(
                            confirmed: true,
                            blockHeight: 1_233,
                            blockHash: String(repeating: "cd", count: 32),
                            blockTime: 1_796_940_000
                        )
                    )
                    listed[first.address, default: []].append(spend)
                    if let earlySync {
                        answer.yield()
                        try await earlySync.value
                    } else {
                        try await service.sync()
                    }
                    XCTAssertEqual(service.balance().confirmed.toSat(), 39_075)
                }
                break
            }
            do {
                _ = try await service.send(psbt: psbt)
                XCTFail("the same transaction is already being sent")
            } catch {
                XCTAssertEqual(error as? ShrincsnetServiceError, .sendInProgress)
            }
            release.yield()
            let txid = try await sending.value
            XCTAssertEqual(broadcasts, 1)
            XCTAssertEqual(service.balance().total.toSat(), 39_075)
            XCTAssertEqual(
                service.listUnspent().map(\.outpoint.txid.description),
                [txid.description]
            )

            XCTAssertNotEqual(service.nextUnusedAddress(), change)

            // Keep a confirmation seen during the broadcast. Otherwise replay the pending spend once.
            XCTAssertEqual(service.balance().confirmed.toSat(), listedBeforeReply ? 39_075 : 0)
            try await service.sync()
            XCTAssertEqual(service.balance().total.toSat(), 39_075)
            XCTAssertEqual(
                service.listUnspent().map(\.outpoint.txid.description),
                [txid.description]
            )
        }
    }

    func testARefusedSpendChangesNothing() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var listed: [String: [ShrincsnetTransaction]] = [:]
        var hexes: [String: String] = [:]
        var answer: Result<ShrincsnetBroadcast?, ShrincsnetServiceError> = .success(nil)
        var broadcasts = 0
        let service = try ShrincsnetWalletService(
            seed: Data((0..<32).map { UInt8($0) }),
            shrincsnetClient: ShrincsnetClient(
                transactionHex: { hexes[$0] },
                addressTransactions: { address, _ in listed[address] ?? [] },
                isTripwireTripped: { false },
                broadcast: { _, txid in
                    broadcasts += 1
                    return try answer.get() ?? .accepted(txid: txid)
                }
            ),
            defaults: defaults
        )
        let key = DescriptorSecretKey(
            networkKind: .test,
            mnemonic: Mnemonic(wordCount: .words12),
            password: nil
        )
        let wallet = try Wallet(
            descriptor: Descriptor.newBip86(
                secretKey: key,
                keychainKind: .external,
                networkKind: .test
            ),
            changeDescriptor: Descriptor.newBip86(
                secretKey: key,
                keychainKind: .internal,
                networkKind: .test
            ),
            network: .signet,
            persister: Persister.newInMemory()
        )
        let payTo = "tb1qw508d6qejxtdg4y5r3zarvary0c5xw7kxpjzsx"
        let first = service.nextUnusedAddress()
        var raw = Data([2, 0, 0, 0, 1]) + Data(repeating: 0x11, count: 32)
        raw += Data([0, 0, 0, 0, 0, 0xFD, 0xFF, 0xFF, 0xFF, 1])
        raw += withUnsafeBytes(of: UInt64(100_000).littleEndian) { Data($0) }
        raw += Data([34]) + first.scriptPubkey + Data([0, 0, 0, 0])
        let funding = try Transaction(transactionBytes: raw)
        let fundingTxid = funding.computeTxid().description
        hexes[fundingTxid] = Array(raw).hexString
        listed[first.address] = [
            ShrincsnetTransaction(
                txid: fundingTxid,
                vin: [.init(txid: String(repeating: "11", count: 32), vout: 0, prevout: nil)],
                fee: 165,
                weight: 657,
                status: .init(
                    confirmed: true,
                    blockHeight: 1_232,
                    blockHash: String(repeating: "ab", count: 32),
                    blockTime: 1_796_939_798
                )
            )
        ]
        try await service.sync()
        let psbt = try service.buildTransaction(
            wallet: wallet,
            address: payTo,
            amount: 60_000,
            feeRate: 5,
            network: .signet
        )

        // Their node refuses, or the explorer says something that is not an answer.
        let failures: [(answer: ShrincsnetBroadcast?, thrown: ShrincsnetServiceError)] = [
            (.refused(reason: "no"), .refused("no")),
            (nil, .explorer(status: 502, body: "bad gateway")),
        ]
        for (index, failure) in failures.enumerated() {
            answer = failure.answer.map { .success($0) } ?? .failure(failure.thrown)
            do {
                _ = try await service.send(psbt: psbt)
                XCTFail("the spend was not taken")
            } catch {
                XCTAssertEqual(error as? ShrincsnetServiceError, failure.thrown)
            }
            XCTAssertEqual(broadcasts, index + 1)
            XCTAssertEqual(service.balance().confirmed.toSat(), 100_000)
            XCTAssertEqual(service.balance().total.toSat(), 100_000)
            XCTAssertEqual(service.transactions().count, 1)
            XCTAssertEqual(service.listUnspent().map(\.outpoint.txid.description), [fundingTxid])
        }

        // A PSBT of the same coin that the wallet did not build is not signed or sent.
        let ownCoin = ShrincsnetCoin(
            outpoint: OutPoint(txid: funding.computeTxid(), vout: 0),
            txout: funding.output()[0],
            address: first
        )
        let foreign = try ShrincsnetPsbt.build(
            wallet: wallet,
            coin: ownCoin,
            satisfactionWeight: first.p521SatisfactionWeight,
            payTo: try Address(address: payTo, network: .signet).scriptPubkey(),
            amount: 61_000,
            change: service.nextUnusedAddress(),
            feeRate: 5
        )
        answer = .success(nil)
        do {
            _ = try await service.send(psbt: foreign)
            XCTFail("the wallet did not build this")
        } catch {
            XCTAssertEqual(error as? ShrincsnetServiceError, .notBuiltHere)
        }
        XCTAssertEqual(broadcasts, 2)

        // What was refused can be sent again.
        let txid = try await service.send(psbt: psbt)
        XCTAssertEqual(broadcasts, 3)
        XCTAssertEqual(txid.description, try psbt.extractTx().computeTxid().description)
        XCTAssertEqual(service.balance().total.toSat(), 39_075)
    }

    func testBuildSpendsTheSmallestCoinThatCoversTheAmountAndTheFee() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var listed: [String: [ShrincsnetTransaction]] = [:]
        var hexes: [String: String] = [:]
        let service = try ShrincsnetWalletService(
            seed: Data((0..<32).map { UInt8($0) }),
            shrincsnetClient: ShrincsnetClient(
                transactionHex: { hexes[$0] },
                addressTransactions: { address, _ in listed[address] ?? [] },
                isTripwireTripped: { false },
                broadcast: { _, txid in .accepted(txid: txid) }
            ),
            defaults: defaults
        )
        let key = DescriptorSecretKey(
            networkKind: .test,
            mnemonic: Mnemonic(wordCount: .words12),
            password: nil
        )
        let wallet = try Wallet(
            descriptor: Descriptor.newBip86(
                secretKey: key,
                keychainKind: .external,
                networkKind: .test
            ),
            changeDescriptor: Descriptor.newBip86(
                secretKey: key,
                keychainKind: .internal,
                networkKind: .test
            ),
            network: .signet,
            persister: Persister.newInMemory()
        )

        // Three coins on the wallet's first address, not listed in order of size.
        let first = service.nextUnusedAddress()
        var coins: [UInt64: String] = [:]
        for (tag, value) in [(UInt8(0x11), UInt64(50_000)), (0x22, 100_000), (0x33, 60_300)] {
            var raw = Data([2, 0, 0, 0, 1]) + Data(repeating: tag, count: 32)
            raw += Data([0, 0, 0, 0, 0, 0xFD, 0xFF, 0xFF, 0xFF, 1])
            raw += withUnsafeBytes(of: value.littleEndian) { Data($0) }
            raw += Data([34]) + first.scriptPubkey + Data([0, 0, 0, 0])
            let txid = try Transaction(transactionBytes: raw).computeTxid().description
            hexes[txid] = Array(raw).hexString
            coins[value] = txid
            listed[first.address, default: []].append(
                ShrincsnetTransaction(
                    txid: txid,
                    vin: [
                        .init(
                            txid: Array(repeating: tag, count: 32).hexString,
                            vout: 0,
                            prevout: nil
                        )
                    ],
                    fee: 165,
                    weight: 657,
                    status: .init(
                        confirmed: true,
                        blockHeight: 1_232,
                        blockHash: String(repeating: "ab", count: 32),
                        blockTime: 1_796_939_798
                    )
                )
            )
        }
        try await service.sync()
        XCTAssertEqual(service.balance().total.toSat(), 210_300)

        // The amount, the fee rate, and the coin spent. BDK's fee for a P-521 spend with no
        // change is 143 sats at 1 sat a vbyte, so a coin covers an amount up to 143 sats under
        // its value.
        let rows: [(amount: UInt64, feeRate: UInt64, coin: UInt64?)] = [
            (40_000, 1, 50_000),
            (49_857, 1, 50_000),
            (49_858, 1, 60_300),
            (50_000, 1, 60_300),
            (55_000, 1, 60_300),
            (60_000, 5, 100_000),
            (60_300, 1, 100_000),
            (99_857, 1, 100_000),
            (99_858, 1, nil),
            (100_000, 1, nil),
            (100_001, 1, nil),
        ]
        for row in rows {
            do {
                let psbt = try service.buildTransaction(
                    wallet: wallet,
                    address: "tb1qw508d6qejxtdg4y5r3zarvary0c5xw7kxpjzsx",
                    amount: row.amount,
                    feeRate: row.feeRate,
                    network: .signet
                )
                let inputs = try psbt.extractTx().input()
                XCTAssertEqual(inputs.count, 1, "\(row)")
                XCTAssertEqual(
                    inputs.first?.previousOutput.txid.description,
                    row.coin.flatMap { coins[$0] },
                    "\(row)"
                )
                XCTAssertEqual(try psbt.extractTx().output().first?.value.toSat(), row.amount)
            } catch {
                XCTAssertNil(row.coin, "\(row)")
                XCTAssertEqual(
                    error as? ShrincsnetServiceError,
                    .noCoinCovers(amount: row.amount),
                    "\(row)"
                )
            }
        }
        // Building spends nothing.
        XCTAssertEqual(service.balance().total.toSat(), 210_300)
    }

    func testFullScanWalksTheAddressesInOrderAndStopsAfterThreeUnpaid() async throws {
        let seed = Data((0..<32).map { UInt8($0) })
        let signer = try ShrincsnetSigner(seed: seed, policy: .statelessOnly)
        let addresses = (0..<9).map { _ in signer.newAddress() }
        // How many addresses the wallet kept before, the addresses that have been paid, and
        // then: the addresses asked about, the address shown next, and how many are kept.
        let rows: [(kept: Int, paid: [Int], asked: [Int], next: Int, keeps: Int)] = [
            (0, [], [0, 1, 2], 0, 1),
            (0, [0, 1, 3, 7], [0, 1, 2, 3, 4, 5, 6], 4, 5),
            (0, [2], [0, 1, 2, 3, 4, 5], 3, 4),
            (0, [0, 1, 2, 3, 4, 5], [0, 1, 2, 3, 4, 5, 6, 7, 8], 6, 7),
            (6, [], [0, 1, 2, 3, 4, 5], 0, 6),
            (2, [4], [0, 1, 2], 0, 2),
            (5, [4], [0, 1, 2, 3, 4, 5, 6, 7], 5, 6),
        ]

        for row in rows {
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            defaults.set(row.kept, forKey: ShrincsnetWalletService.addressCountKey)
            var listed: [String: [ShrincsnetTransaction]] = [:]
            var hexes: [String: String] = [:]
            for index in row.paid {
                var raw = Data([2, 0, 0, 0, 1]) + Data(repeating: UInt8(index), count: 32)
                raw += Data([0, 0, 0, 0, 0, 0xFD, 0xFF, 0xFF, 0xFF, 1])
                raw += withUnsafeBytes(of: UInt64(10_000 + index).littleEndian) { Data($0) }
                raw += Data([34]) + addresses[index].scriptPubkey + Data([0, 0, 0, 0])
                let txid = try Transaction(transactionBytes: raw).computeTxid().description
                hexes[txid] = Array(raw).hexString
                listed[addresses[index].address] = [
                    ShrincsnetTransaction(
                        txid: txid,
                        vin: [
                            .init(
                                txid: Array(repeating: UInt8(index), count: 32).hexString,
                                vout: 0,
                                prevout: nil
                            )
                        ],
                        fee: 165,
                        weight: 657,
                        status: .init(
                            confirmed: true,
                            blockHeight: 1_232,
                            blockHash: String(repeating: "ab", count: 32),
                            blockTime: 1_796_939_798
                        )
                    )
                ]
            }
            var asked: [String] = []
            let wallet = try ShrincsnetWalletService(
                seed: seed,
                shrincsnetClient: ShrincsnetClient(
                    transactionHex: { hexes[$0] },
                    addressTransactions: { address, after in
                        // An address that has been paid is asked about again, for the
                        // page after. Only the first question for each is kept.
                        if after == nil {
                            asked.append(address)
                        }
                        return listed[address] ?? []
                    },
                    isTripwireTripped: { false },
                    broadcast: { _, txid in .accepted(txid: txid) }
                ),
                defaults: defaults
            )

            var inspected: [(index: UInt32, script: Data)] = []
            try await wallet.fullScan { index, script in inspected.append((index, script.toBytes()))
            }

            XCTAssertEqual(asked, row.asked.map { addresses[$0].address }, "\(row)")
            XCTAssertEqual(inspected.map(\.index), row.asked.map { UInt32($0) }, "\(row)")
            XCTAssertEqual(
                inspected.map(\.script),
                row.asked.map { addresses[$0].scriptPubkey },
                "\(row)"
            )
            let found = row.paid.filter { row.asked.contains($0) }
            XCTAssertEqual(
                wallet.balance().total.toSat(),
                found.reduce(0) { $0 + UInt64(10_000 + $1) },
                "\(row)"
            )
            XCTAssertEqual(
                wallet.listUnspent().map(\.derivationIndex).sorted(),
                found.map { UInt32($0) },
                "\(row)"
            )
            XCTAssertEqual(wallet.nextUnusedAddress(), addresses[row.next], "\(row)")
            XCTAssertEqual(
                defaults.integer(forKey: ShrincsnetWalletService.addressCountKey),
                row.keeps,
                "\(row)"
            )
        }
    }

    func testEveryPageOfAnAddressesHistoryIsRead() async throws {
        let seed = Data((0..<32).map { UInt8($0) })
        let signer = try ShrincsnetSigner(seed: seed, policy: .statelessOnly)
        let address = signer.newAddress()
        // Payments to the wallet's first address, newest first: number `index` is of
        // 10,000 sats and `index` more.
        var hexes: [String: String] = [:]
        let payments = try (0..<25).map { index in
            var raw = Data([2, 0, 0, 0, 1]) + Data(repeating: UInt8(index), count: 32)
            raw += Data([0, 0, 0, 0, 0, 0xFD, 0xFF, 0xFF, 0xFF, 1])
            raw += withUnsafeBytes(of: UInt64(10_000 + index).littleEndian) { Data($0) }
            raw += Data([34]) + address.scriptPubkey + Data([0, 0, 0, 0])
            let txid = try Transaction(transactionBytes: raw).computeTxid().description
            hexes[txid] = Array(raw).hexString
            return ShrincsnetTransaction(
                txid: txid,
                vin: [
                    .init(
                        txid: Array(repeating: UInt8(index), count: 32).hexString,
                        vout: 0,
                        prevout: nil
                    )
                ],
                fee: 165,
                weight: 657,
                status: .init(
                    confirmed: true,
                    blockHeight: UInt32(1_300 - index),
                    blockHash: String(repeating: "ab", count: 32),
                    blockTime: 1_796_939_798
                )
            )
        }
        // How many times the address has been paid, and the payments the explorer is then
        // asked for the page after. It gives ten a page. Each row for a sync and for a full
        // scan.
        let rows: [(paid: Int, after: [Int])] = [
            (0, []),
            (1, [0]),
            (9, [8]),
            (10, [9]),
            (11, [9, 10]),
            (25, [9, 19, 24]),
        ]

        for row in rows {
            for isFullScan in [false, true] {
                let suite = UUID().uuidString
                let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
                defer { defaults.removePersistentDomain(forName: suite) }
                let paid = Array(payments.prefix(row.paid))
                var questions: [String?] = []
                let wallet = try ShrincsnetWalletService(
                    seed: seed,
                    shrincsnetClient: ShrincsnetClient(
                        transactionHex: { hexes[$0] },
                        addressTransactions: { asked, after in
                            guard asked == address.address else { return [] }
                            questions.append(after)
                            // As shrincsnet's explorer answers: the ten after a
                            // transaction, and the first ten when that transaction is the
                            // newest or is not one of the address's.
                            let index = paid.firstIndex { $0.txid == after } ?? 0
                            let start = index == 0 ? 0 : index + 1
                            return Array(paid[start..<min(start + 10, paid.count)])
                        },
                        isTripwireTripped: { false },
                        broadcast: { _, txid in .accepted(txid: txid) }
                    ),
                    defaults: defaults
                )
                XCTAssertEqual(wallet.nextUnusedAddress(), address)
                let name = "\(row), full scan \(isFullScan)"

                if isFullScan {
                    try await wallet.fullScan()
                } else {
                    try await wallet.sync()
                }

                XCTAssertEqual(questions, [nil] + row.after.map { paid[$0].txid }, name)
                XCTAssertEqual(wallet.transactions().count, row.paid, name)
                XCTAssertEqual(
                    Set(wallet.listUnspent().map(\.outpoint.txid.description)),
                    Set(paid.map(\.txid)),
                    name
                )
                XCTAssertEqual(
                    wallet.balance().total.toSat(),
                    (0..<row.paid).reduce(0) { $0 + UInt64(10_000 + $1) },
                    name
                )
            }
        }
    }

    func testTheExplorerIsAskedAboutOneAddressAtATime() async throws {
        let seed = Data((0..<32).map { UInt8($0) })
        let signer = try ShrincsnetSigner(seed: seed, policy: .statelessOnly)
        let addresses = (0..<6).map { _ in signer.newAddress() }
        // Which way the wallet asks, how many addresses it kept before, and the addresses
        // asked about. Nothing has been paid.
        let rows: [(fullScan: Bool, kept: Int, asked: [Int])] = [
            (false, 0, []),
            (false, 1, [0]),
            (false, 4, [0, 1, 2, 3]),
            (false, 6, [0, 1, 2, 3, 4, 5]),
            (true, 0, [0, 1, 2]),
            (true, 4, [0, 1, 2, 3]),
        ]

        for row in rows {
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            defaults.set(row.kept, forKey: ShrincsnetWalletService.addressCountKey)
            let lock = NSLock()
            var asked: [String] = []
            var waiting = 0
            var mostWaiting = 0
            let wallet = try ShrincsnetWalletService(
                seed: seed,
                shrincsnetClient: ShrincsnetClient(
                    transactionHex: { _ in nil },
                    addressTransactions: { address, _ in
                        lock.withLock {
                            asked.append(address)
                            waiting += 1
                            mostWaiting = max(mostWaiting, waiting)
                        }
                        // Long enough for a second question to arrive, if one is on its way.
                        try await Task.sleep(nanoseconds: 20_000_000)
                        lock.withLock { waiting -= 1 }
                        return []
                    },
                    isTripwireTripped: { false },
                    broadcast: { _, txid in .accepted(txid: txid) }
                ),
                defaults: defaults
            )

            if row.fullScan {
                try await wallet.fullScan()
            } else {
                try await wallet.sync()
            }

            XCTAssertEqual(asked, row.asked.map { addresses[$0].address }, "\(row)")
            XCTAssertEqual(mostWaiting, row.asked.isEmpty ? 0 : 1, "\(row)")
        }
    }

    func testAnAnswerAskedForEarlierDoesNotReplaceALaterOne() async throws {
        let seed = Data((0..<32).map { UInt8($0) })
        let signer = try ShrincsnetSigner(seed: seed, policy: .statelessOnly)
        let address = signer.newAddress()
        // A payment of 100,000 sats to the wallet's first address, in a block.
        var raw = Data([2, 0, 0, 0, 1]) + Data(repeating: 0x11, count: 32)
        raw += Data([0, 0, 0, 0, 0, 0xFD, 0xFF, 0xFF, 0xFF, 1])
        raw += withUnsafeBytes(of: UInt64(100_000).littleEndian) { Data($0) }
        raw += Data([34]) + address.scriptPubkey + Data([0, 0, 0, 0])
        let txid = try Transaction(transactionBytes: raw).computeTxid().description
        let payment = ShrincsnetTransaction(
            txid: txid,
            vin: [.init(txid: String(repeating: "11", count: 32), vout: 0, prevout: nil)],
            fee: 165,
            weight: 657,
            status: .init(
                confirmed: true,
                blockHeight: 1_232,
                blockHash: String(repeating: "ab", count: 32),
                blockTime: 1_796_939_798
            )
        )
        // The way the wallet asks first, and the way it asks again before the first answer
        // is back. The first question was asked before the payment, and is answered last.
        let rows: [(isFirstFullScan: Bool, isSecondFullScan: Bool)] = [
            (false, false),
            (false, true),
            (true, false),
            (true, true),
        ]

        for row in rows {
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let lock = NSLock()
            var questions = 0
            let (reached, reach) = AsyncStream<Void>.makeStream()
            let (released, release) = AsyncStream<Void>.makeStream()
            let wallet = try ShrincsnetWalletService(
                seed: seed,
                shrincsnetClient: ShrincsnetClient(
                    transactionHex: { $0 == txid ? Array(raw).hexString : nil },
                    addressTransactions: { asked, _ in
                        let isFirst = lock.withLock {
                            questions += 1
                            return questions == 1
                        }
                        guard isFirst else { return asked == address.address ? [payment] : [] }
                        // The very first question waits, and is answered with what was true
                        // when it was asked: nothing had been paid.
                        reach.yield()
                        for await _ in released { break }
                        return []
                    },
                    isTripwireTripped: { false },
                    broadcast: { _, txid in .accepted(txid: txid) }
                ),
                defaults: defaults
            )
            XCTAssertEqual(wallet.nextUnusedAddress(), address)

            let first = Task {
                if row.isFirstFullScan {
                    try await wallet.fullScan()
                } else {
                    try await wallet.sync()
                }
            }
            for await _ in reached { break }
            if row.isSecondFullScan {
                try await wallet.fullScan()
            } else {
                try await wallet.sync()
            }
            XCTAssertEqual(wallet.balance().total.toSat(), 100_000, "\(row)")

            release.yield()
            try await first.value

            XCTAssertEqual(wallet.balance().total.toSat(), 100_000, "\(row)")
            XCTAssertEqual(
                wallet.transactions().map { $0.transaction.computeTxid().description },
                [txid],
                "\(row)"
            )
            XCTAssertEqual(wallet.listUnspent().map(\.outpoint.vout), [0], "\(row)")
        }
    }

    func testEachAddressKeepsTheAnswerToItsLatestQuestion() async throws {
        let seed = Data((0..<32).map { UInt8($0) })
        let signer = try ShrincsnetSigner(seed: seed, policy: .statelessOnly)
        let addresses = (0..<3).map { _ in signer.newAddress() }
        // A payment to each of the wallet's first three addresses, in a block.
        let values: [UInt64] = [100_000, 20_001, 10_002]
        var hexes: [String: String] = [:]
        var payments: [ShrincsnetTransaction] = []
        for (index, value) in values.enumerated() {
            var raw = Data([2, 0, 0, 0, 1]) + Data(repeating: UInt8(index + 1), count: 32)
            raw += Data([0, 0, 0, 0, 0, 0xFD, 0xFF, 0xFF, 0xFF, 1])
            raw += withUnsafeBytes(of: value.littleEndian) { Data($0) }
            raw += Data([34]) + addresses[index].scriptPubkey + Data([0, 0, 0, 0])
            let txid = try Transaction(transactionBytes: raw).computeTxid().description
            hexes[txid] = Array(raw).hexString
            payments.append(
                ShrincsnetTransaction(
                    txid: txid,
                    vin: [
                        .init(
                            txid: Array(repeating: UInt8(index + 1), count: 32).hexString,
                            vout: 0,
                            prevout: nil
                        )
                    ],
                    fee: 165,
                    weight: 657,
                    status: .init(
                        confirmed: true,
                        blockHeight: 1_232,
                        blockHash: String(repeating: "ab", count: 32),
                        blockTime: 1_796_939_798
                    )
                )
            )
        }
        // The way the wallet asks first, and the way it asks again before the first answer
        // is back. A wallet that has kept no addresses knows its first alone: a sync asks
        // about that one, and a full scan about the ones after it too. The third address was
        // paid before anything is asked. The first is paid once the first question is on its
        // way, and the second once the second question is answered. Then: the addresses
        // whose coins the wallet shows when both are answered, how many addresses it keeps,
        // and the coins it shows after a start of the app and a sync.
        let rows:
            [(
                isFirstFullScan: Bool, isSecondFullScan: Bool, shows: [Int], keeps: Int,
                afterAStart: [Int]
            )] = [
                (false, false, [0], 2, [0, 1]),
                (false, true, [0, 2], 4, [0, 1, 2]),
                (true, false, [0, 1, 2], 4, [0, 1, 2]),
                (true, true, [0, 1, 2], 4, [0, 1, 2]),
            ]

        for row in rows {
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let lock = NSLock()
            var questions = 0
            var listed = [addresses[2].address: [payments[2]]]
            let (reached, reach) = AsyncStream<Void>.makeStream()
            let (released, release) = AsyncStream<Void>.makeStream()
            let client = ShrincsnetClient(
                transactionHex: { hexes[$0] },
                addressTransactions: { asked, _ in
                    // Every question is answered with what was true when it was asked.
                    let (isFirst, answer) = lock.withLock {
                        questions += 1
                        return (questions == 1, listed[asked] ?? [])
                    }
                    guard isFirst else { return answer }
                    // The very first question waits for its answer.
                    reach.yield()
                    for await _ in released { break }
                    return answer
                },
                isTripwireTripped: { false },
                broadcast: { _, txid in .accepted(txid: txid) }
            )
            let wallet = try ShrincsnetWalletService(
                seed: seed,
                shrincsnetClient: client,
                defaults: defaults
            )
            XCTAssertEqual(wallet.nextUnusedAddress(), addresses[0])

            let first = Task {
                if row.isFirstFullScan {
                    try await wallet.fullScan()
                } else {
                    try await wallet.sync()
                }
            }
            for await _ in reached { break }
            lock.withLock { listed[addresses[0].address] = [payments[0]] }
            if row.isSecondFullScan {
                try await wallet.fullScan()
            } else {
                try await wallet.sync()
            }
            XCTAssertEqual(
                wallet.listUnspent().map(\.derivationIndex).sorted(),
                row.isSecondFullScan ? [0, 2] : [0],
                "\(row)"
            )

            lock.withLock { listed[addresses[1].address] = [payments[1]] }
            release.yield()
            try await first.value

            XCTAssertEqual(
                wallet.listUnspent().map(\.derivationIndex).sorted(),
                row.shows.map { UInt32($0) },
                "\(row)"
            )
            XCTAssertEqual(
                wallet.balance().total.toSat(),
                row.shows.reduce(0) { $0 + values[$1] },
                "\(row)"
            )
            XCTAssertEqual(wallet.transactions().count, row.shows.count, "\(row)")
            XCTAssertEqual(
                defaults.integer(forKey: ShrincsnetWalletService.addressCountKey),
                row.keeps,
                "\(row)"
            )

            // A start of the app makes the kept addresses again, and a sync asks about them.
            let again = try ShrincsnetWalletService(
                seed: seed,
                shrincsnetClient: client,
                defaults: defaults
            )
            try await again.sync()
            XCTAssertEqual(
                again.listUnspent().map(\.derivationIndex).sorted(),
                row.afterAStart.map { UInt32($0) },
                "\(row)"
            )
            XCTAssertEqual(
                again.balance().total.toSat(),
                row.afterAStart.reduce(0) { $0 + values[$1] },
                "\(row)"
            )
        }
    }

    func testTheTripwiresAnswerToTheLatestQuestionStands() async throws {
        let seed = Data((0..<32).map { UInt8($0) })
        let signer = try ShrincsnetSigner(seed: seed, policy: .statelessOnly)
        let address = signer.newAddress()
        // A payment of 100,000 sats to the wallet's first address, in a block.
        var raw = Data([2, 0, 0, 0, 1]) + Data(repeating: 0x11, count: 32)
        raw += Data([0, 0, 0, 0, 0, 0xFD, 0xFF, 0xFF, 0xFF, 1])
        raw += withUnsafeBytes(of: UInt64(100_000).littleEndian) { Data($0) }
        raw += Data([34]) + address.scriptPubkey + Data([0, 0, 0, 0])
        let txid = try Transaction(transactionBytes: raw).computeTxid().description
        let payment = ShrincsnetTransaction(
            txid: txid,
            vin: [.init(txid: String(repeating: "11", count: 32), vout: 0, prevout: nil)],
            fee: 165,
            weight: 657,
            status: .init(
                confirmed: true,
                blockHeight: 1_232,
                blockHash: String(repeating: "ab", count: 32),
                blockTime: 1_796_939_798
            )
        )
        // What the explorer says of the Tripwire: to a sync that is over before the rest, to
        // the first question, and to the second, which is asked later and answered sooner.
        // No answer is a request that fails. Then: whether the wallet takes the Tripwire as
        // tripped once the second is answered, and once both are.
        let rows:
            [(before: Bool, first: Bool?, second: Bool?, afterSecond: Bool, afterBoth: Bool)] = [
                (false, true, true, true, true),
                (false, true, false, false, false),
                (false, false, true, true, true),
                (false, false, false, false, false),
                (false, nil, true, true, true),
                (false, nil, false, false, false),
                (false, true, nil, false, true),
                (false, false, nil, false, false),
                (false, nil, nil, false, false),
                (true, nil, nil, true, true),
                (true, false, nil, true, false),
                (true, nil, false, false, false),
                (true, false, true, true, true),
            ]
        // Each row for every way of asking first and asking again: a sync or a full scan.
        let ways: [(isFirstFullScan: Bool, isSecondFullScan: Bool)] = [
            (false, false),
            (false, true),
            (true, false),
            (true, true),
        ]

        for row in rows {
            for way in ways {
                let suite = UUID().uuidString
                let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
                defer { defaults.removePersistentDomain(forName: suite) }
                let lock = NSLock()
                var questions = 0
                let (reached, reach) = AsyncStream<Void>.makeStream()
                let (released, release) = AsyncStream<Void>.makeStream()
                let service = try ShrincsnetWalletService(
                    seed: seed,
                    shrincsnetClient: ShrincsnetClient(
                        transactionHex: { $0 == txid ? Array(raw).hexString : nil },
                        addressTransactions: { asked, _ in
                            asked == address.address ? [payment] : []
                        },
                        isTripwireTripped: {
                            let question = lock.withLock {
                                questions += 1
                                return questions
                            }
                            let answer: Bool?
                            switch question {
                            case 1:
                                answer = row.before
                            case 2:
                                // The first question waits for its answer.
                                reach.yield()
                                for await _ in released { break }
                                answer = row.first
                            default:
                                answer = row.second
                            }
                            guard let answer else { throw ShrincsnetServiceError.invalidURL }
                            return answer
                        },
                        broadcast: { _, txid in .accepted(txid: txid) }
                    ),
                    defaults: defaults
                )
                let key = DescriptorSecretKey(
                    networkKind: .test,
                    mnemonic: Mnemonic(wordCount: .words12),
                    password: nil
                )
                let wallet = try Wallet(
                    descriptor: Descriptor.newBip86(
                        secretKey: key,
                        keychainKind: .external,
                        networkKind: .test
                    ),
                    changeDescriptor: Descriptor.newBip86(
                        secretKey: key,
                        keychainKind: .internal,
                        networkKind: .test
                    ),
                    network: .signet,
                    persister: Persister.newInMemory()
                )
                let name = "\(row), \(way)"
                XCTAssertEqual(service.nextUnusedAddress(), address)
                try await service.sync()

                let first = Task {
                    if way.isFirstFullScan {
                        try await service.fullScan()
                    } else {
                        try await service.sync()
                    }
                }
                for await _ in reached { break }
                if way.isSecondFullScan {
                    try await service.fullScan()
                } else {
                    try await service.sync()
                }
                // Settings holds no choice, so a payment is built for the P-521 leaf: 925
                // sats at 5 sats a vbyte. Once the Tripwire has tripped it is built for
                // SHRINCS, and costs 7,963.
                var psbt = try service.buildTransaction(
                    wallet: wallet,
                    address: "tb1qw508d6qejxtdg4y5r3zarvary0c5xw7kxpjzsx",
                    amount: 30_000,
                    feeRate: 5,
                    network: .signet
                )
                XCTAssertEqual(
                    try service.calculateFee(tx: psbt.extractTx()).toSat(),
                    row.afterSecond ? 7_963 : 925,
                    name
                )

                release.yield()
                try await first.value

                psbt = try service.buildTransaction(
                    wallet: wallet,
                    address: "tb1qw508d6qejxtdg4y5r3zarvary0c5xw7kxpjzsx",
                    amount: 30_000,
                    feeRate: 5,
                    network: .signet
                )
                XCTAssertEqual(
                    try service.calculateFee(tx: psbt.extractTx()).toSat(),
                    row.afterBoth ? 7_963 : 925,
                    name
                )
            }
        }
    }

    func testTheExplorersBytesMustBeTheTransactionAskedFor() async throws {
        let seed = Data((0..<32).map { UInt8($0) })
        let signer = try ShrincsnetSigner(seed: seed, policy: .statelessOnly)
        let address = signer.newAddress()
        // A transaction that pays `value` to the wallet's first address and ends in
        // `lockTime`.
        let raw: (UInt64, [UInt8]) -> Data = { value, lockTime in
            var raw = Data([2, 0, 0, 0, 1]) + Data(repeating: 0x11, count: 32)
            raw += Data([0, 0, 0, 0, 0, 0xFD, 0xFF, 0xFF, 0xFF, 1])
            raw += withUnsafeBytes(of: value.littleEndian) { Data($0) }
            raw += Data([34]) + address.scriptPubkey + Data(lockTime)
            return raw
        }
        // The explorer lists one transaction, which pays the address 100,000 sats in a block.
        let paid = raw(100_000, [0, 0, 0, 0x65])
        let txid = try Transaction(transactionBytes: paid).computeTxid().description
        let hex = Array(paid).hexString
        let listed = ShrincsnetTransaction(
            txid: txid,
            vin: [
                .init(
                    txid: [UInt8](repeating: 0x11, count: 32).hexString,
                    vout: 0,
                    prevout: .init(
                        scriptPubkey: "00140e94af3271e954b314b1909eba9151ccfbd4b182",
                        value: 5_000_000_000
                    )
                )
            ],
            fee: 165,
            weight: 657,
            status: .init(
                confirmed: true,
                blockHeight: 1_232,
                blockHash: String(repeating: "ab", count: 32),
                blockTime: 1_796_939_798
            )
        )
        // What the explorer gives when asked for that transaction's bytes, whether the wallet
        // shows it, and the error where one is set. Each row for a sync and for a full scan.
        let rows: [(given: String, isShown: Bool, error: ShrincsnetServiceError?)] = [
            (hex, true, nil),
            (Array(raw(900_000, [0, 0, 0, 0x65])).hexString, false, .wrongTransaction(txid: txid)),
            (Array(raw(100_000, [0, 0, 0, 0x06])).hexString, false, .wrongTransaction(txid: txid)),
            (String(hex.dropLast()), false, nil),
            ("zz", false, nil),
        ]

        for (index, row) in rows.enumerated() {
            for isFullScan in [false, true] {
                let suite = UUID().uuidString
                let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
                defer { defaults.removePersistentDomain(forName: suite) }
                let wallet = try ShrincsnetWalletService(
                    seed: seed,
                    shrincsnetClient: ShrincsnetClient(
                        transactionHex: { $0 == txid ? row.given : nil },
                        addressTransactions: { asked, _ in asked == address.address ? [listed] : []
                        },
                        isTripwireTripped: { false },
                        broadcast: { _, txid in .accepted(txid: txid) }
                    ),
                    defaults: defaults
                )
                XCTAssertEqual(wallet.nextUnusedAddress(), address)
                let name = "row \(index), full scan \(isFullScan)"

                var thrown: Error?
                do {
                    if isFullScan {
                        try await wallet.fullScan()
                    } else {
                        try await wallet.sync()
                    }
                } catch {
                    thrown = error
                }

                let shown = wallet.transactions().map { $0.transaction.computeTxid().description }
                if row.isShown {
                    XCTAssertNil(thrown, name)
                    XCTAssertEqual(shown, [txid], name)
                    XCTAssertEqual(wallet.balance().total.toSat(), 100_000, name)
                } else {
                    XCTAssertNotNil(thrown, name)
                    if let error = row.error {
                        XCTAssertEqual(thrown as? ShrincsnetServiceError, error, name)
                    }
                    XCTAssertEqual(shown, [], name)
                    XCTAssertEqual(wallet.balance().total.toSat(), 0, name)
                }
            }
        }
    }

    func testCoinsAndWhatIsSpentAreReadFromTheBytes() async throws {
        let seed = Data((0..<32).map { UInt8($0) })
        let signer = try ShrincsnetSigner(seed: seed, policy: .statelessOnly)
        let address = signer.newAddress()
        let stranger = Data([0x51, 0x20]) + Data(repeating: 0x6D, count: 32)
        let block = ShrincsnetTransaction.Status(
            confirmed: true,
            blockHeight: 1_232,
            blockHash: String(repeating: "ab", count: 32),
            blockTime: 1_796_939_798
        )
        // The first transaction has three outputs: a stranger's, then two of the wallet's, of
        // 100,000 and 7,000 sats.
        var first = Data([2, 0, 0, 0, 1]) + Data(repeating: 0x11, count: 32)
        first += Data([0, 0, 0, 0, 0, 0xFD, 0xFF, 0xFF, 0xFF, 3])
        first += withUnsafeBytes(of: UInt64(5_000).littleEndian) { Data($0) }
        first += Data([34]) + stranger
        first += withUnsafeBytes(of: UInt64(100_000).littleEndian) { Data($0) }
        first += Data([34]) + address.scriptPubkey
        first += withUnsafeBytes(of: UInt64(7_000).littleEndian) { Data($0) }
        first += Data([34]) + address.scriptPubkey + Data([0, 0, 0, 0])
        let firstTxid = try Transaction(transactionBytes: first).computeTxid().description
        let funding = ShrincsnetTransaction(
            txid: firstTxid,
            vin: [.init(txid: String(repeating: "11", count: 32), vout: 0, prevout: nil)],
            fee: 165,
            weight: 829,
            status: block
        )
        // The second spends output 1 of the first, the 100,000 sats, and pays a stranger.
        var second = Data([2, 0, 0, 0, 1]) + Data(firstTxid.hexStringToByteArray().reversed())
        second += Data([1, 0, 0, 0, 0, 0xFD, 0xFF, 0xFF, 0xFF, 1])
        second += withUnsafeBytes(of: UInt64(99_000).littleEndian) { Data($0) }
        second += Data([34]) + stranger + Data([0, 0, 0, 0])
        let secondTxid = try Transaction(transactionBytes: second).computeTxid().description
        // What the explorer's account says the second transaction spends, whether the
        // explorer gives its bytes, and the outputs of the first that the wallet then holds.
        // Its account only counts while the bytes are missing. Each row for a sync and for a
        // full scan.
        let rows: [(txid: String, vout: UInt32, hasBytes: Bool, held: [UInt32])] = [
            (firstTxid, 1, true, [2]),
            (firstTxid, 2, true, [2]),
            (String(repeating: "cc", count: 32), 0, true, [2]),
            (firstTxid, 1, false, [2]),
            (firstTxid, 2, false, [1]),
        ]

        for (index, row) in rows.enumerated() {
            for isFullScan in [false, true] {
                let suite = UUID().uuidString
                let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
                defer { defaults.removePersistentDomain(forName: suite) }
                var listed = [funding]
                var hexes = [firstTxid: Array(first).hexString]
                let wallet = try ShrincsnetWalletService(
                    seed: seed,
                    shrincsnetClient: ShrincsnetClient(
                        transactionHex: { hexes[$0] },
                        addressTransactions: { asked, _ in asked == address.address ? listed : [] },
                        isTripwireTripped: { false },
                        broadcast: { _, txid in .accepted(txid: txid) }
                    ),
                    defaults: defaults
                )
                XCTAssertEqual(wallet.nextUnusedAddress(), address)
                let name = "row \(index), full scan \(isFullScan)"
                let ask = {
                    if isFullScan {
                        try await wallet.fullScan()
                    } else {
                        try await wallet.sync()
                    }
                }
                let values: [UInt32: UInt64] = [1: 100_000, 2: 7_000]

                // Both of the wallet's outputs are found where the bytes have them.
                try await ask()
                let before = wallet.listUnspent().sorted { $0.outpoint.vout < $1.outpoint.vout }
                XCTAssertEqual(before.map(\.outpoint.vout), [1, 2], name)
                XCTAssertEqual(before.map { $0.txout.value.toSat() }, [100_000, 7_000], name)
                XCTAssertEqual(wallet.balance().total.toSat(), 107_000, name)
                XCTAssertEqual(
                    wallet.txDetails(txid: try Txid.fromString(hex: firstTxid))?.received.toSat(),
                    107_000,
                    name
                )

                listed = [
                    ShrincsnetTransaction(
                        txid: secondTxid,
                        vin: [
                            .init(
                                txid: row.txid,
                                vout: row.vout,
                                prevout: .init(
                                    scriptPubkey: Array(address.scriptPubkey).hexString,
                                    value: 100_000
                                )
                            )
                        ],
                        fee: 1_000,
                        weight: 449,
                        status: block
                    ),
                    funding,
                ]
                hexes[secondTxid] = row.hasBytes ? Array(second).hexString : nil
                try await ask()

                let held = wallet.listUnspent().sorted { $0.outpoint.vout < $1.outpoint.vout }
                XCTAssertEqual(held.map(\.outpoint.vout), row.held, name)
                XCTAssertEqual(
                    held.map(\.outpoint.txid.description),
                    row.held.map { _ in firstTxid },
                    name
                )
                XCTAssertEqual(
                    held.map { $0.txout.value.toSat() },
                    row.held.compactMap { values[$0] },
                    name
                )
                XCTAssertEqual(
                    held.map { $0.txout.scriptPubkey.toBytes() },
                    row.held.map { _ in address.scriptPubkey },
                    name
                )
                XCTAssertEqual(
                    wallet.balance().total.toSat(),
                    row.held.compactMap { values[$0] }.reduce(0, +),
                    name
                )
                XCTAssertEqual(wallet.transactions().count, row.hasBytes ? 2 : 1, name)
            }
        }
    }

    func testTheExplorersAccountOfATransactionIsRead() throws {
        // What shrincsnet's explorer answered for an address on 2026-12-10, with the witness
        // items and the long words of each script cut short. Then a coinbase that is not in a
        // block, in Esplora's shape.
        let answer = #"""
            [{"txid":"f5d4ea4bebec3ffd9ba0201dfac7d4d338f96e0bba32567db98bd5c0f32909a4","version":2,
            "locktime":1231,"size":246,"weight":657,"fee":165,"vin":[{"is_coinbase":false,
            "prevout":{"value":5000000000,
            "scriptpubkey":"00140e94af3271e954b314b1909eba9151ccfbd4b182",
            "scriptpubkey_address":"tb1qp6227vn3a92tx993jz0t4y23enaafvvz2q0xnl",
            "scriptpubkey_asm":"OP_0 OP_PUSHBYTES_20 0e94af3271e954b3",
            "scriptpubkey_type":"v0_p2wpkh"},"scriptsig":"","scriptsig_asm":"",
            "sequence":4294967293,
            "txid":"a7925be4113c1aa8ee564c3f48adec1324164f3a4b2b5c280171cb67b8dd515e","vout":0,
            "witness":["30440220","0384918a"],"inner_redeemscript_asm":"",
            "inner_witnessscript_asm":""}],"vout":[{"value":100000,
            "scriptpubkey":"522013b52f845aa5f2f61a717d0983d1dbcb4733bd0e4d0941b5ea8fed2dda3f7ece",
            "scriptpubkey_address":"tb1zzw6jlpz65he0vxn305yc85wmedrn80gwf5y5rd023lkjmk3l0m8q3vptuv",
            "scriptpubkey_asm":"OP_PUSHNUM_2 OP_PUSHBYTES_32 13b52f845aa5f2f6",
            "scriptpubkey_type":"v2_p2mr"},{"value":4999899835,
            "scriptpubkey":"51206d030edcc13f0c1f701d1f1dd1b81b6bb4d119a4641413d3bea6066557327b9b",
            "scriptpubkey_address":"tb1pd5psahxp8uxp7uqaruwarwqmdw6dzxdyvs2p85a75crx24ej0wdsrlj5d6",
            "scriptpubkey_asm":"OP_PUSHNUM_1 OP_PUSHBYTES_32 6d030edcc13f0c1f",
            "scriptpubkey_type":"v1_p2tr"}],"status":{"confirmed":true,"block_height":1232,
            "block_hash":"0000032932c2a3e6aeb06cc564e8781acfd80b60d0d0386784cf49938a75cbb8",
            "block_time":1796939798}},
            {"txid":"f153bb8b88baf52f687b339661db15b1bb8bc7398ec9534c0997c0da94fea6ba","version":2,
            "locktime":0,"size":364,"weight":739,"fee":925,"vin":[{"is_coinbase":false,
            "prevout":{"value":100000,
            "scriptpubkey":"522013b52f845aa5f2f61a717d0983d1dbcb4733bd0e4d0941b5ea8fed2dda3f7ece",
            "scriptpubkey_address":"tb1zzw6jlpz65he0vxn305yc85wmedrn80gwf5y5rd023lkjmk3l0m8q3vptuv",
            "scriptpubkey_asm":"OP_PUSHNUM_2 OP_PUSHBYTES_32 13b52f845aa5f2f6",
            "scriptpubkey_type":"v2_p2mr"},"scriptsig":"","scriptsig_asm":"","sequence":4294967293,
            "txid":"f5d4ea4bebec3ffd9ba0201dfac7d4d338f96e0bba32567db98bd5c0f32909a4","vout":0,
            "witness":["0008e5f4","4201ead6","c53166ec"],"inner_redeemscript_asm":"",
            "inner_witnessscript_asm":"OP_PUSHBYTES_66 01ead649 OP_CHECKSIG"}],
            "vout":[{"value":60000,"scriptpubkey":"0014d1a727ee95f07261a650d459a50f97cebf00a456",
            "scriptpubkey_address":"tb1q6xnj0m547pexrfjs63v62ruhe6lspfzkvgtz2h",
            "scriptpubkey_asm":"OP_0 OP_PUSHBYTES_20 d1a727ee95f07261",
            "scriptpubkey_type":"v0_p2wpkh"},{"value":39075,
            "scriptpubkey":"52203b955eb05e0783abb0228dd5b6cc8af600bda6be8c5c16b0965639d334c71eda",
            "scriptpubkey_address":"tb1z8w24avz7q7p6hvpz3h2mdny27cqtmf4733wpdvyk2cuaxdx8rmdq7nymm6",
            "scriptpubkey_asm":"OP_PUSHNUM_2 OP_PUSHBYTES_32 3b955eb05e0783ab",
            "scriptpubkey_type":"v2_p2mr"}],"status":{"confirmed":true,"block_height":1232,
            "block_hash":"0000032932c2a3e6aeb06cc564e8781acfd80b60d0d0386784cf49938a75cbb8",
            "block_time":1796939798}},
            {"txid":"0101010101010101010101010101010101010101010101010101010101010101","version":2,
            "locktime":0,"size":150,"weight":600,"fee":0,"vin":[{"is_coinbase":true,"prevout":null,
            "scriptsig":"02d004","scriptsig_asm":"OP_PUSHBYTES_2 d004","sequence":4294967295,
            "txid":"0000000000000000000000000000000000000000000000000000000000000000",
            "vout":4294967295,"witness":["00"]}],"vout":[{"value":5000000000,
            "scriptpubkey":"51206d030edcc13f0c1f701d1f1dd1b81b6bb4d119a4641413d3bea6066557327b9b",
            "scriptpubkey_type":"v1_p2tr"}],"status":{"confirmed":false}}]
            """#

        let transactions = try JSONDecoder().decode(
            [ShrincsnetTransaction].self,
            from: Data(answer.utf8)
        )

        let block = ShrincsnetTransaction.Status(
            confirmed: true,
            blockHeight: 1_232,
            blockHash: "0000032932c2a3e6aeb06cc564e8781acfd80b60d0d0386784cf49938a75cbb8",
            blockTime: 1_796_939_798
        )
        let address = "522013b52f845aa5f2f61a717d0983d1dbcb4733bd0e4d0941b5ea8fed2dda3f7ece"
        XCTAssertEqual(
            transactions,
            [
                ShrincsnetTransaction(
                    txid: "f5d4ea4bebec3ffd9ba0201dfac7d4d338f96e0bba32567db98bd5c0f32909a4",
                    vin: [
                        .init(
                            txid:
                                "a7925be4113c1aa8ee564c3f48adec1324164f3a4b2b5c280171cb67b8dd515e",
                            vout: 0,
                            prevout: .init(
                                scriptPubkey: "00140e94af3271e954b314b1909eba9151ccfbd4b182",
                                value: 5_000_000_000
                            )
                        )
                    ],
                    fee: 165,
                    weight: 657,
                    status: block
                ),
                ShrincsnetTransaction(
                    txid: "f153bb8b88baf52f687b339661db15b1bb8bc7398ec9534c0997c0da94fea6ba",
                    vin: [
                        .init(
                            txid:
                                "f5d4ea4bebec3ffd9ba0201dfac7d4d338f96e0bba32567db98bd5c0f32909a4",
                            vout: 0,
                            prevout: .init(scriptPubkey: address, value: 100_000)
                        )
                    ],
                    fee: 925,
                    weight: 739,
                    status: block
                ),
                ShrincsnetTransaction(
                    txid: String(repeating: "01", count: 32),
                    vin: [
                        .init(
                            txid: String(repeating: "00", count: 32),
                            vout: 4_294_967_295,
                            prevout: nil
                        )
                    ],
                    fee: 0,
                    weight: 600,
                    status: .init(
                        confirmed: false,
                        blockHeight: nil,
                        blockHash: nil,
                        blockTime: nil
                    )
                ),
            ]
        )
    }

    @MainActor
    func testChoosingP2MRAtOnboardingChoosesShrincsnet() {
        // P2MR coins only exist on shrincsnet, whatever was chosen before.
        let rows: [(network: Network, clientType: BlockchainClientType)] = [
            (.bitcoin, .esplora),
            (.testnet, .esplora),
            (.testnet4, .esplora),
            (.regtest, .esplora),
            (.signet, .esplora),
            (.signet, .kyoto),
        ]

        for row in rows {
            let viewModel = OnboardingViewModel(bdkClient: .mock)
            viewModel.selectedNetwork = row.network
            viewModel.selectedClientType = row.clientType
            XCTAssertNotEqual(viewModel.selectedURL, "https://mempool.shrincsnet.com/api")

            viewModel.selectedAddressType = .p2mr

            XCTAssertEqual(viewModel.selectedNetwork, .signet, "\(row)")
            XCTAssertEqual(viewModel.selectedClientType, .esplora, "\(row)")
            XCTAssertEqual(viewModel.selectedURL, "https://mempool.shrincsnet.com/api", "\(row)")
            XCTAssertTrue(viewModel.availableURLs.contains(viewModel.selectedURL), "\(row)")
        }

        // The other address types choose no server.
        for addressType in [AddressType.bip84, .bip86] {
            let viewModel = OnboardingViewModel(bdkClient: .mock)
            viewModel.selectedNetwork = .bitcoin
            let server = viewModel.selectedURL

            viewModel.selectedAddressType = addressType

            XCTAssertEqual(viewModel.selectedNetwork, .bitcoin)
            XCTAssertEqual(viewModel.selectedURL, server)
        }
    }

    @MainActor
    func testAP2MRWalletOffersNoDescriptorBackup() {
        // Whether a wallet of each address type is restored by its descriptors. A P2MR
        // wallet's are the Taproot ones BDK builds its spends with, which are never paid.
        let rows: [(addressType: AddressType, hasDescriptorBackup: Bool)] = [
            (.bip86, true),
            (.bip84, true),
            (.p2mr, false),
        ]
        XCTAssertEqual(rows.map(\.addressType), AddressType.allCases)
        for row in rows {
            XCTAssertEqual(row.addressType.hasDescriptorBackup, row.hasDescriptorBackup, "\(row)")
        }

        // The recovery screen asks which kind of wallet it is showing.
        let viewModel = WalletRecoveryViewModel(bdkClient: .mock)
        XCTAssertNil(viewModel.addressType)
        viewModel.getBackupInfo(network: .signet)
        XCTAssertEqual(viewModel.addressType, .bip86)
    }

    func testP2MRIsAnAddressTypeOnShrincsnetAlone() {
        XCTAssertEqual(AddressType(stringValue: "p2mr"), .p2mr)
        XCTAssertEqual(AddressType(rawValue: "p2mr"), .p2mr)
        XCTAssertEqual(AddressType.p2mr.description, "p2mr")
        XCTAssertEqual(AddressType.p2mr.displayName, "P2MR (Post-Quantum)")
        XCTAssertEqual(AddressType.allCases, [.bip86, .bip84, .p2mr])

        let shrincsnet = "https://mempool.shrincsnet.com/api"
        XCTAssertEqual(Constants.Networks.Signet.Shrincsnet.esploraServers, [shrincsnet])
        XCTAssertEqual(
            Constants.Networks.Signet.Shrincsnet.explorer,
            "https://mempool.shrincsnet.com"
        )
        XCTAssertEqual(
            Constants.Networks.Signet.allEsploraServers.filter { $0 == shrincsnet },
            [shrincsnet]
        )
        XCTAssertEqual(
            Constants.Config.SignetNetwork.shrincsnet.defaultFaucet,
            URL(string: "https://faucet.shrincsnet.com")
        )

        // Each Signet server, and the Signet it is taken for.
        let regular = Constants.Networks.Signet.Regular.esploraServers
        let mutiny = Constants.Networks.Signet.Mutiny.esploraServers
        XCTAssertFalse(regular.isEmpty)
        XCTAssertFalse(mutiny.isEmpty)
        for server in Constants.Networks.Signet.allEsploraServers + ["https://example.com/api"] {
            let expected: Constants.Config.SignetNetwork =
                server == shrincsnet ? .shrincsnet : mutiny.contains(server) ? .custom : .regular
            XCTAssertEqual(
                Constants.Config.SignetNetwork.from(esploraURL: server),
                expected,
                server
            )
        }
    }
}
